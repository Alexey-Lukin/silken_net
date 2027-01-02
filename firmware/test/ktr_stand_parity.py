#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""ktr_stand_parity.py — [FW.70 · HW.54] стендовий скрипт KTR проти СПРАВЖНЬОЇ консолі образу.

firmware/scripts/bench/07_ktr_stand.py шле консолі логера `M` і пише рядки `#M,…` у CSV. Його
головний цикл уперше побіг би з платою на столі: тестів у скрипта немає, а формат `#M` живе у
двох домах (друкує logger_console.h, читає скрипт). Тут замість послідовного порту — труба до
`test_logger_journal --console-serve`: по той бік сидить той самий код консолі, що й в образі.

Що судить:
  1. цикл `run` набирає рівно задану кількість ДОБРИХ рядків і виходить із кодом 0;
  2. рядки самого CSV — те, що віддав шов measure (секунди плати, показ, код, суми, температура,
     NA), номер вікна росте на кожному банері `#S`, час Mac не спадає;
  3. підсумок рахується (рядок зі збоєм датчика враховано, вікна пораховано);
  4. образ без датчика — консоль каже `ERR,M`, код 2, жодного рядка;
  5. фікстура консолі завершується з кодом 0 (під ASan — без звіту);
  6. збійний байт у буфері плати ще до першого `M` запису не обриває, а образ, що на `M` знає лише «?» чи віддає рядок без
     країв вибірок, — код 2;
  7. ✅ — лише за добрих рядків: німа плата й самі збої датчика успіхом не друкуються;
  8. порт, що зник посеред прогону, чи диск, що перестав писати, підсумку не забирає (код 5), а порт чи файл, що не
     відкрився, — код 1 і рядок, не трейсбек;
  9. коди −4 і −5 та стеля розмаху в скрипті — ті самі, що в pot_dendro.h.

Стеля: труба не UART — форму сміття на справжній лінії судить стенд (аркуш
docs/protocols/hardware/ktr_home_stand_sheet.md), а таймінги вікна (5 с · 60 с · 10 хв) і скид плати між
вікнами — сцена `stand` віртуальної плати (tools/firmware/virtual_board/run.py) на зібраному образі. Скид тут — банер після кожних чотирьох
команд. Потребує Python ≥ 3.10 і POSIX (`select` на трубі).

    ktr_stand_parity.py <test_logger_journal> <07_ktr_stand.py>
"""
import argparse
import csv
import importlib.util
import io
import os
import re
import resource
import select
import subprocess
import sys
import tempfile
import time
from pathlib import Path
from unittest import mock

GOOD_ROWS = 9          # разом зі збійним виміром — 10 рядків у трьох вікнах
CMDS_PER_WINDOW = 4    # FX_WINDOW_CMDS фікстури


class PipeSerial:
    """Те, що `run` бере від pyserial: write() і read() з тайм-аутом; усе прочитане — ще й у tap."""

    def __init__(self, binary: str, mode: str):
        self.proc = subprocess.Popen([binary, mode], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
        self.tap = b""

    def write(self, data: bytes) -> None:
        self.proc.stdin.write(data)
        self.proc.stdin.flush()

    def read(self, n: int) -> bytes:
        ready, _, _ = select.select([self.proc.stdout], [], [], 0.2)
        chunk = os.read(self.proc.stdout.fileno(), n) if ready else b""
        self.tap += chunk
        return chunk

    def close(self) -> int:
        """EOF на stdin фікстури, решта її виводу — у tap; повертає її код виходу (зависла — вбити)."""
        try:
            rest, _ = self.proc.communicate(timeout=10)
        except subprocess.TimeoutExpired:
            self.proc.kill()
            self.proc.communicate()
            raise
        self.tap += rest
        return self.proc.returncode


class Canned:
    """Порт, що на кожен запис віддає те саме: образ, старіший за команду `M`, або німа плата."""

    def __init__(self, answer: bytes):
        self.answer, self.out = answer, b""

    def write(self, data: bytes) -> None:
        self.out += self.answer

    def read(self, n: int) -> bytes:
        time.sleep(0.005)
        out, self.out = self.out, b""
        return out


class Unplugged(Canned):
    """Плата відповідає рядком `#M`, а після rows рядків кабель вискакує — як у pyserial: read() кидає OSError."""

    def __init__(self, rows: int):
        super().__init__(b"#M,946684805,20007,0,1024000,307200,2150,3995,4004,1197,1203\n")
        self.left = rows

    def __enter__(self):
        return self

    def __exit__(self, *_) -> None:
        pass

    def read(self, n: int) -> bytes:
        out = super().read(n)
        self.left -= bool(out)
        if self.left < 0:
            raise OSError(6, "Device not configured")
        return out


def cli(stand, port, out: str = "noise.csv", disk: int | None = None) -> tuple[int, str]:
    """main() скрипта на підставному pyserial: port — відкритий порт або виняток, з яким він не відкрився; disk — скільки байтів ОС
    дозволить записати у файл."""
    said, (soft, hard) = io.StringIO(), resource.getrlimit(resource.RLIMIT_FSIZE)
    with tempfile.TemporaryDirectory() as tmp, mock.patch.object(sys, "stdout", said), \
            mock.patch.dict(sys.modules, serial=mock.Mock(Serial=mock.Mock(side_effect=[port]))), \
            mock.patch.object(sys, "argv", ["07", "--port", "x", "--interval", "0.01", "--minutes", "1",
                                            "--out", str(Path(tmp) / out)]):
        resource.setrlimit(resource.RLIMIT_FSIZE, (soft if disk is None else disk, hard))
        try:
            rc = stand.main()
        except OSError as e:
            rc = f"трейсбек {type(e).__name__}"
        finally:
            resource.setrlimit(resource.RLIMIT_FSIZE, (soft, hard))
    return rc, said.getvalue()


def fail(msg: str) -> int:
    print(f"❌ ktr_stand parity: {msg}")
    return 1


def drive(stand, binary: str, mode: str, count: int, stray: bytes = b""):
    ser, sink, rows = PipeSerial(binary, mode), io.StringIO(), []
    if stray:
        ser.write(stray)
    args = argparse.Namespace(interval=0.01, minutes=None, count=count)   # не 0: на збої цикл крутився б без паузи
    try:
        rc = stand.run(ser, csv.writer(sink), sink, args, rows)
    finally:
        child = ser.close()
    return rc, rows, sink.getvalue(), ser.tap.decode("ascii"), child


def canned(stand, answer: bytes, seconds: float):
    rows = []
    args = argparse.Namespace(interval=0.05, minutes=seconds / 60, count=None)
    return stand.run(Canned(answer), csv.writer(io.StringIO()), io.StringIO(), args, rows), rows


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    binary, script = sys.argv[1], sys.argv[2]
    spec = importlib.util.spec_from_file_location("ktr_stand", script)
    stand = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(stand)
    quiet = io.StringIO()   # `run` друкує кожен рядок — у зеленому прогоні це шум
    stdout, sys.stdout = sys.stdout, quiet
    try:
        rc, rows, sheet, tap, child = drive(stand, binary, "--console-serve", GOOD_ROWS)
        rc_ns, rows_ns, _, tap_ns, child_ns = drive(stand, binary, "--console-serve-nosensor", 3)
        rc_st, rows_st, _, tap_st, child_st = drive(stand, binary, "--console-serve", 3, stray=b"x")
        rc_old, rows_old = canned(stand, b"?\n", 5.0)
        rc_bare, rows_bare = canned(stand, b"#M,946684805,20007,0,1024000,307200,2150\n", 5.0)
        rc_torn, rows_torn = canned(stand, b"#M,946684805,20007,0,1024000,307200,2150,3995,4004,1197,1203\n"
                                           b"#M,946684805,20007,0,1024000,307200,2150399540041197\n", 0.3)
        rc_dumb, rows_dumb = canned(stand, b"", 0.2)
    finally:
        sys.stdout = stdout

    # 0 — фікстура (код консолі образу) завершилась чисто: під ASan падіння після потрібних рядків теж червоне
    if child != 0 or child_ns != 0 or child_st != 0:
        return fail(f"фікстура консолі вийшла з кодом {child} (з датчиком), {child_ns} (без датчика) і {child_st} (зі сміттям), чекав 0")

    # 1 — цикл дійшов до кінця й набрав саме ДОБРІ рядки
    if rc != 0:
        return fail(f"run повернув {rc}, чекав 0; вивід скрипта: {quiet.getvalue()[-400:]!r}")
    if sum(map(stand.good, rows)) != GOOD_ROWS:
        return fail(f"добрих рядків {sum(map(stand.good, rows))}, чекав рівно {GOOD_ROWS} — `--count` лічить не ті рядки")

    # 2 — рядки дорівнюють відданому швом measure, вікно росте на банері
    # W: секунди годинника, показ, код, сума збудження, сума повзунка, °C×100, краї вибірок — вхід рядка `#M`
    written = [ln[4:].split(",") for ln in tap.splitlines() if ln.startswith("# W,")]
    sheet_rows = list(csv.reader(io.StringIO(sheet)))
    if len(sheet_rows) != len(rows) or len(rows) > len(written):
        return fail(f"CSV: рядків {len(sheet_rows)}, у памʼяті {len(rows)}, шов measure віддав {len(written)}")
    col = {name: i for i, name in enumerate(stand.FIELDS)}
    order = stand.FIELDS[2:]                                                # порядок полів рядка W
    last_host = 0.0
    for k, (line, w) in enumerate(zip(sheet_rows, written, strict=False)):   # зайві M після стопу — без рядка
        if len(line) != len(stand.FIELDS):
            return fail(f"CSV, рядок {k}: полів {len(line)}, чекав {len(stand.FIELDS)}")
        got = [line[col[f]] for f in order]
        if got != w:
            return fail(f"CSV, рядок {k}: у файлі {dict(zip(order, got, strict=True))}, шов measure віддав {w}")
        if int(line[col["segment"]]) != 1 + k // CMDS_PER_WINDOW:
            return fail(f"CSV, рядок {k}: вікно {line[col['segment']]}, чекав {1 + k // CMDS_PER_WINDOW} — "
                        "банер `#S` не лічиться")
        if float(line[col["host_unix"]]) < last_host:
            return fail(f"CSV, рядок {k}: час Mac {line[col['host_unix']]} менший за попередній")
        last_host = float(line[col["host_unix"]])
    if sum(line[col["reading"]] == "NA" for line in sheet_rows) != 1:
        return fail("збій датчика: чекав рівно один рядок CSV із показом NA")

    # 3 — підсумок
    summary = stand.summary(rows)
    windows = 1 + (len(rows) - 1) // CMDS_PER_WINDOW
    if f"рядків {len(rows)}, із кодом ≠ 0: 1, вікон {windows}" not in summary or "σ всередині вікон" not in summary:
        return fail(f"підсумок: {summary!r}")

    # 4 — образ без датчика: консоль каже саме «ERR,M», скрипт зупиняється з кодом 2
    if rc_ns != 2 or rows_ns or "ERR,M" not in tap_ns.splitlines():
        return fail(f"образ без датчика: код {rc_ns}, рядків {len(rows_ns)}, «ERR,M» у виводі консолі: "
                    f"{'ERR,M' in tap_ns.splitlines()} — чекав 2, 0 і так")

    # 6 — збійний байт: консоль образу справді відповіла «?», а скрипт дійшов до кінця; стара прошивка — ні
    if "?" not in tap_st.splitlines() or rc_st != 0 or sum(map(stand.good, rows_st)) != 3:
        return fail(f"збійний байт перед першим `M`: код {rc_st}, добрих рядків {sum(map(stand.good, rows_st))}, "
                    f"«?» у виводі консолі: {'?' in tap_st.splitlines()} — чекав 0, 3 і так")
    if rc_old != 2 or rows_old:
        return fail(f"образ, що на `M` каже лише «?»: код {rc_old}, рядків {len(rows_old)} — чекав 2 і 0")
    if rc_bare != 2 or rows_bare or "старіший" not in quiet.getvalue():
        return fail(f"образ без країв вибірок: код {rc_bare}, рядків {len(rows_bare)} — чекав 2, 0 і слово «старіший»")
    if rc_torn != 0 or not rows_torn:
        return fail(f"рядок, у якому шнур загубив коми, посеред добрих: код {rc_torn}, рядків {len(rows_torn)} — чекав 0 і хоч один")

    # 7 — галочка. Рядки зі збоєм датчика — з того самого прогону, що й добрі
    bad = [r for r in rows if not stand.good(r)]
    fine = [r for r in rows if stand.good(r)]
    got = [stand.outcome(rc_dumb, rows_dumb), stand.outcome(0, bad), stand.outcome(0, rows), stand.outcome(0, fine), stand.outcome(130, fine)]
    want = [("⚠️ ", 3), ("⚠️ ", 3), ("⚠️ ", 0), ("✅", 0), ("⚠️ ", 130)]
    if rows_dumb or not bad or got != want:
        return fail(f"позначка підсумку (німа плата · самі збої · один збій · усі добрі · Ctrl-C): {got}, чекав {want}")
    # 8 — порт: зник посеред прогону · не відкрився
    rc_gone, said = cli(stand, Unplugged(12))
    if rc_gone != 5 or "рядків 12, із кодом ≠ 0: 0" not in said or "σ всередині вікон" not in said:
        return fail(f"порт зник після 12 рядків: код {rc_gone}, чекав 5 і підсумок 12 рядків; вивід: {said[-400:]!r}")
    rc_none, said = cli(stand, OSError(2, "could not open port x"))
    if rc_none != 1 or "could not open port" not in said or "термінал" not in said:
        return fail(f"порт не відкрився: код {rc_none}, чекав 1 і рядок про порт; вивід: {said[-200:]!r}")
    rc_full, said = cli(stand, Unplugged(10**6), disk=600)
    if rc_full != 5 or "File too large" not in said or "σ всередині вікон" not in said:
        return fail(f"диск перестав писати: код {rc_full}, чекав 5 і підсумок; вивід: {said[-400:]!r}")
    rc_dir, said = cli(stand, Unplugged(10**6), out="теки немає/noise.csv")
    if rc_dir != 1 or "No such file" not in said or "термінал" in said:
        return fail(f"файл не відкрився: код {rc_dir}, чекав 1 і рядок про файл, не про порт; вивід: {said[-200:]!r}")
    # 9 — сталі
    header = (Path(__file__).parent.parent / "common/pot_dendro.h").read_text()
    for name, here in (("POT_ERR_OPEN", stand.OPEN), ("POT_ERR_FLICKER", stand.FLICKER), ("POT_DENDRO_SPREAD_MAX", stand.SPREAD_MAX)):
        there = re.findall(rf"^#define {name}\s+\(?(-?\d+)u?\)?", header, re.M)
        if there != [str(here)]:
            return fail(f"{name}: у pot_dendro.h {there}, у 07_ktr_stand.py {here}")
    print(f"✅ ktr_stand parity: {len(rows)} рядків `#M` із консолі прошивки дійшли в CSV ({windows} вікна, "
          f"збій датчика, збійний байт, образ без датчика чи старий → код 2, німа плата → код 3, порт зник чи диск повний → "
          f"підсумок і код 5)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
