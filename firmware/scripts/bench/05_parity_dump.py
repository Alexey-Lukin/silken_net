#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""05_parity_dump.py — [bench] FW.55 silicon-confirm: parity-дамп плати ↔ host-голден.

QEMU-нога вже довела byte-exact ARM↔x86 на ISA-рівні + фіт у 64КБ SRAM
(клас B, 03_01 §12.7); тут — останнє «той самий дамп на кремнії» (клас C,
RUNBOOK 2.3). Плата стрімить раунди нескінченно (PARITY-BEGIN → C-лінії →
PARITY-COMPLETE → heap/stack звіт) — скрипт чіпляється за перший BEGIN, тож RST
після прошивки (сама вона плати не запускає) можна натиснути й до нього, і під час.

    05_parity_dump.py --plan                       # кроки
    05_parity_dump.py --port /dev/cu.usbserial-XXX # дамп + вердикт (FT232BL на J1-13 mini)
    05_parity_dump.py --self-check                 # збирач раунду й вердикт на фейковому порті

Код виходу: 0 = кремній ≡ host (або явний --plan) · 1 = КРЕМНІЙ ≠ host — два раунди однакові між
собою, але не голдену (знахідка) · 2 = вердикту немає (без --port, pyserial чи голдена немає,
порт не відкрився чи зник, голден порожній, маркери не прийшли, PARITY-ABORT на платі, раунди
різняться між собою чи несуть U+FFFD — це транспорт UART, не кремній: кожен раунд стартує з того
самого стану, тож мусить повторюватись байт у байт).

Голден: firmware/build-sim/host.txt (народжує qemu_parity.sh — host-нога
працює і без локального qemu). byte-exact → FW.55 остаточно, а з ним — залишок на кремнії
архівних FW.7/FW.19 (§🗄️ 00_07).
"""

from __future__ import annotations

import argparse
import contextlib
import difflib
import io
import itertools
import re
import sys
import tempfile
import time
from pathlib import Path
from unittest import mock

REPO = Path(__file__).resolve().parents[3]
GOLDEN = REPO / "firmware" / "build-sim" / "host.txt"
CASE = re.compile(r"C\d+ ")  # рядок кейса: «C07 ema=7199 p=05» (firmware/sim/parity_core.h)

PLAN = """\
— план FW.55 silicon-confirm (RUNBOOK 2.3) —
1. firmware/scripts/qemu_parity.sh — host-голден (build-sim/host.txt) +
   parity_wle5.elf; працює і без локального qemu.
2. firmware/scripts/bench/00_flash.sh --elf firmware/build-sim/parity_wle5.elf --execute,
   тоді RST на платі: прошивка її не запускає.
3. 05_parity_dump.py --port /dev/cu.usbserial-XXX  (FT232BL: RX ← J1-13 = PA2 LoRa-E5 mini,
   115200 8N1; на NUCLEO-WL55JC — ST-LINK VCP /dev/tty.usbmodemXXX). На mini адаптер — у Mac раніше за
   USB-C плати, з Mac — після нього (RUNBOOK §6, «День плати mini»): раннер тримає TX2 увесь час. Імʼя
   порту — з `ls /dev/cu.*`, доки USB-C плати ще не в Mac: глоб у --port при двох USB-UART розкривається
   у два аргументи.
4. byte-exact → ✅ silicon-confirm у 00_07 FW.55 (FW.7/FW.19 остаточно);
   плату перешити бойовим образом (00_flash.sh) — parity-runner займає flash.
"""


def collect_round(ser, timeout: float) -> tuple[list[str], list[str]] | None:
    """Чекає PARITY-BEGIN, збирає C-лінії до PARITY-COMPLETE + фіт-звіт після.

    None = за timeout жодного рядка раннера, хоч би що ще йшло в порт: банер іншого
    образу чи сміття не тієї швидкості тишею не бувають. Фолт на платі
    видно як PARITY-ABORT у потоці — раунд переривається з вердиктом 2.
    """
    cases: list[str] = []
    fit: list[str] = []
    in_round = False
    own = time.monotonic()
    while True:
        raw = ser.read_until(b"\n", 4096)  # не readline: той чекає по байту й на потоці без \n не вертається ніколи
        if not raw:
            return None
        line = raw.decode(errors="replace").rstrip()
        print(line[:200])
        if line.startswith("PARITY-") or CASE.match(line):
            own = time.monotonic()
        elif time.monotonic() - own > timeout:
            return None
        if line.startswith("PARITY-BEGIN"):
            cases.clear()
            in_round = True
            continue
        if line.startswith("PARITY-ABORT"):  # і до першого BEGIN: фолт плати, а не «порт мовчить»
            print("❌ плата зловила фолт/VM-збій — дивись маркер вище")
            sys.exit(2)
        if not in_round:
            continue
        if line.startswith("C"):
            cases.append(line)
            continue
        if line.startswith("PARITY-COMPLETE"):
            for _ in range(2):  # PARITY-STACK + PARITY-HEAP одразу після
                raw2 = ser.read_until(b"\n", 4096)
                if not raw2:
                    break
                line2 = raw2.decode(errors="replace").rstrip()
                print(line2)
                if line2.startswith("PARITY-"):
                    fit.append(line2)
            return (cases, fit)


def judge(first: list[str], second: list[str] | None, golden: list[str]) -> int:
    """0 = перший раунд ≡ непорожньому голдену; 1 = другий раунд повторив перший, а голдену ні;
    2 = вердикту немає: голден порожній, другого раунду немає, раунди різні чи несуть U+FFFD."""
    if not golden:
        return 2
    if first == golden:
        return 0
    if second is None or second != first or any("\ufffd" in ln for ln in first):
        return 2
    return 1


def self_check() -> int:
    class FakeSerial:
        def __init__(self, lines):
            self.lines = [ln.encode() + b"\n" for ln in lines]

        def read_until(self, *_):
            return self.lines.pop(0) if self.lines else b""

    class Foreign:
        """Порт, що говорить без кінця, але не раннером: банер логера або потік без жодного \\n."""
        def __init__(self, chunk):
            self.chunk, self.left = chunk, 9

        def read_until(self, *_):
            self.left -= 1
            assert self.left, "збирач не здається"
            return self.chunk

    # приєднання посеред попереднього раунду: його хвіст і COMPLETE — не наш раунд
    stream = ["C7 tail", "PARITY-COMPLETE", "PARITY-STACK 1", "PARITY-HEAP 1", "boot noise",
              "PARITY-BEGIN", "C1 x", "PARITY-BEGIN", "C1 a", "C2 b", "PARITY-COMPLETE",
              "PARITY-STACK 812", "PARITY-HEAP 4096"]  # другий BEGIN починає раунд наново
    # між рядками — 40 с за строку 60: раунд, довший за строк, — живий, доки кожен рядок свій
    with contextlib.redirect_stdout(io.StringIO()), mock.patch.object(time, "monotonic", side_effect=itertools.count(0, 40)):
        cases, fit = collect_round(FakeSerial(stream), 60.0)
        silent = collect_round(FakeSerial(["PARITY-BEGIN", "C1 a"]), 60.0)  # тиша посеред раунду
        foreign = [collect_round(Foreign(c), 60.0) for c in (b"#S,946684805,0,1,0,255,0,0,0\n", b"\xf8\x00C\xe0")]
        aborts = []
        for s in (["PARITY-BEGIN", "C1 a", "PARITY-ABORT hardfault"], ["PARITY-ABORT hardfault"]):
            try:
                collect_round(FakeSerial(s), 60.0)
                aborts.append(None)
            except SystemExit as e:
                aborts.append(e.code)
    assert cases == ["C1 a", "C2 b"] and fit == ["PARITY-STACK 812", "PARITY-HEAP 4096"], (cases, fit)
    assert silent is None and aborts == [2, 2], (silent, aborts)  # ABORT і до першого BEGIN
    assert foreign == [None, None], foreign  # чужа розмова — теж «раннера немає»
    g = ["C1 a", "C2 b"]
    assert judge(g, None, g) == 0                                 # ≡ голдену
    assert judge(["C1 a", "C2 X"], ["C1 a", "C2 X"], g) == 1      # двічі однаково, але не голдену — знахідка
    assert judge(["C1 a", "C2 X"], ["C1 a", "C2 Y"], g) == 2      # раунди різні — транспорт
    assert judge(["C1 a", "C2 \ufffd"], ["C1 a", "C2 \ufffd"], g) == 2  # битий байт — транспорт
    assert judge(["C1 a"], None, g) == 2 and judge([], [], []) == 2       # без другого раунду · порожня множина

    def cli(port) -> tuple[int, str]:
        """main() на підставному pyserial: port — відкритий порт або виняток, з яким він не відкрився."""
        def serial(*_, **__):
            if isinstance(port, OSError):
                raise port
            return contextlib.nullcontext(port)
        with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()) as said:
            golden = Path(tmp) / "host.txt"
            golden.write_text("PARITY-BEGIN\nC1 a\nC2 b\nPARITY-COMPLETE\n")
            with mock.patch.dict(sys.modules, serial=mock.Mock(Serial=serial)), \
                    mock.patch.object(sys, "argv", ["05", "--port", "x", "--golden", str(golden)]):
                return main(), said.getvalue()

    rc, said = cli(FakeSerial(["PARITY-BEGIN", "C1 a", "C2 X", "PARITY-COMPLETE", "PARITY-STACK 1", "PARITY-HEAP 1"] * 2))
    assert rc == 1 and {"-C2 b", "+C2 X"} <= set(said.splitlines()), (rc, said)  # diff — рядками, його несуть у 00_07
    class Unplugged(FakeSerial):
        def read_until(self, *_):
            if not self.lines:
                raise OSError(6, "Device not configured")
            return super().read_until()

    for port in (OSError(16, "Could not exclusively lock port"), Unplugged(["PARITY-BEGIN", "C1 a"])):
        rc, said = cli(port)
        assert rc == 2 and "це порт, не кремній" in said, (rc, said)  # код 1 — лише знахідка
    rc, said = cli(FakeSerial([]))
    assert rc == 2 and "натисни RST" in said and PLAN.index("--execute") < PLAN.index("RST") < PLAN.index("3. "), said
    print("✅ self-check: збирач раунду (шум · тиша · чужа розмова · ABORT) і вердикт (зокрема порожня множина)")
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--port")
    p.add_argument("--baud", type=int, default=115200)
    p.add_argument("--timeout", type=float, default=120.0,
                   help="секунд без жодного рядка раннера; кейс на 16 МГц soft-double — секунди")
    p.add_argument("--golden", type=Path, default=GOLDEN)
    p.add_argument("--plan", action="store_true")
    p.add_argument("--self-check", action="store_true")
    args = p.parse_args()

    if args.self_check:
        return self_check()
    if args.plan or not args.port:
        print(PLAN)
        return 0 if args.plan else 2

    try:
        import serial  # type: ignore
    except ImportError:
        print(f"❌ у {sys.executable} немає pyserial — RUNBOOK §0, рядок «Python»; або --plan")
        return 2

    if not args.golden.exists():
        print(f"❌ голден відсутній: {args.golden} — спершу firmware/scripts/qemu_parity.sh")
        return 2
    golden = [ln for ln in args.golden.read_text().splitlines() if ln.startswith("C")]
    if not golden:
        print(f"❌ голден без жодного кейсу: {args.golden} — порожній дамп дорівнював би порожньому, "
              "і PASS був би на нулі предмета; перегенеруй qemu_parity.sh")
        return 2

    try:
        with serial.Serial(args.port, args.baud, timeout=args.timeout, exclusive=True) as ser:
            round_ = collect_round(ser, args.timeout)
            if round_ is None:
                print("❌ маркери не прийшли — натисни RST на платі; не допомогло — перевір порт, baud і прошивку (00_flash.sh)")
                return 2
            cases, fit = round_
            second = None
            if cases != golden:
                print("… розбіжність — збираю другий раунд, щоб відрізнити транспорт UART від кремнію")
                again = collect_round(ser, args.timeout)
                second = again[0] if again else None
    except OSError as e:  # SerialException — його підклас: порту немає, його тримає інша програма, вискочив кабель
        print(f"❌ вердикту немає: {e} — це порт, не кремній: закрий термінал, що його тримає, звір імʼя й кабель")
        return 2
    code = judge(cases, second, golden)
    if code == 2:
        print(f"❌ вердикту немає: {'другий раунд не прийшов' if second is None else 'раунди різняться між собою чи несуть битий байт'}"
              " — це транспорт UART (дріт, GND, baud), не кремній; повтори")
        return 2
    if code == 1:
        print(f"❌ КРЕМНІЙ ≠ host: два раунди однакові між собою й розходяться з голденом ({len(cases)} ↔ {len(golden)} ліній) — "
              f"це знахідка рівня FW.7/FW.19, неси diff у 00_07:")
        print("\n".join(difflib.unified_diff(golden, cases, "host_golden", "wle5_silicon", lineterm="")))
        return 1

    fit_note = ("; " + ", ".join(fit)) if fit else ""
    print(f"✅ КРЕМНІЙ ≡ host: {len(cases)} зчеплених кейсів byte-exact{fit_note}")
    print("   → silicon-confirm здобуто: ✅ FW.55 (закриває FW.7/FW.19 остаточно) у 00_07;")
    print("   → плату перешити бойовим образом (00_flash.sh).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
