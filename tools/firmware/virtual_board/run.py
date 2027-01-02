#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""Віртуальна плата mini — прогнати ЗІБРАНІ образи Солдата на моделі STM32WLE5 (FW.70 · FW.46).

  run.py --build firmware/build                       вирок: код 0 — усі сцени пройшли (так кличе CI)
  run.py --build firmware/build --only cuts           одна сцена
  run.py --build firmware/build --pty soldier_lora_e5 репетиція дня плати: друкує порт, на якому
                                                      відповідає плата; bench-скрипти беруть його як --port

⛔ Кремнію не атестує (docs/00_03 §3.5, принцип (1)): периферію написано за RM0461, errata й вендорним
HAL. Зелене каже «наш образ робить те, чого вимагає довідник», а не «чип поведеться так само». Межі й
рецепт нової сцени — README.md поруч.
"""
from __future__ import annotations

import argparse
import concurrent.futures as cf
import contextlib
import csv
import importlib.util
import io
import itertools
import os
import re
import struct
import subprocess
import sys
import tempfile
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
REPO = HERE.parents[2]
CMSIS = REPO / "firmware/extern/cmsis-device-wl/Include/stm32wle5xx.h"
BENCH = REPO / "firmware/scripts/bench"
CYCLE, SELFTEST, LOGGER, GATED, QUARTZ, TORN, RADIO = (
    f"soldier_lora_e5{x}" for x in ("_cycle", "_selftest", "", "_gated", "_cycle_lse", "_torn", "_radio"))
UTC0 = 1_798_848_000.0          # 2027-01-02: годинник «ноутбука» біля віртуальної плати
CADENCE_S = 1800                # LOGC_CADENCE_S: вимір що 30 хв
SLEEP_MIN = 99                  # %: частка часу в Stop 2; наяву логер — вікно консолі, старт і частки секунди на тік
TEMP_CENTI, POT = 2140, 27518   # що показують датчики моделі без сценарію; журнал пише кроком 0.5 °C
TEMP_C = "21.5"
PERIPH = "ADC|AES|DBGMCU|EXTI|FLASH|GPIO|I2C|IWDG|PWR|RCC|RNG|RTC|SYSCFG|TAMP|USART"


class ElfImage:
    """Символи й байти .elf — рівно стільки, скільки треба сценам (без arm-none-eabi-nm)."""

    def __init__(self, path: Path):
        self.raw = bytearray(path.read_bytes())
        shoff, = struct.unpack_from("<I", self.raw, 32)
        phoff, = struct.unpack_from("<I", self.raw, 28)
        phnum, _, shnum = struct.unpack_from("<HHH", self.raw, 44)
        self.ph = [struct.unpack_from("<8I", self.raw, phoff + 32 * i) for i in range(phnum)]
        sh = [struct.unpack_from("<10I", self.raw, shoff + 40 * i) for i in range(shnum)]
        tab = next(s for s in sh if s[1] == 2)                       # SHT_SYMTAB
        names = sh[tab[6]][4]
        self.sym: dict[str, tuple[int, int]] = {}
        for at in range(tab[4], tab[4] + tab[5], 16):
            n, value, size = struct.unpack_from("<III", self.raw, at)
            end = self.raw.index(0, names + n)
            self.sym[self.raw[names + n:end].decode()] = (value, size)

    def offset(self, addr: int) -> int:
        """Адреса Flash → зміщення у файлі."""
        return next(p[1] + addr - p[3] for p in self.ph if p[0] == 1 and p[3] <= addr < p[3] + p[4])


class Board:
    """Плата в окремому процесі: послідовний порт (read/write, як pyserial) і команди сценарію."""

    timeout = 0.2

    def __init__(self, exe: Path, elf: Path, *args: str):
        # Не pipe: журнал подій читають аж у close(), і повний pipe спинив би плату посеред сцени
        self.log = tempfile.TemporaryFile()      # noqa: SIM115 — живе довше за цей метод
        self.p = subprocess.Popen([str(exe), str(elf), "-i", *args], stdin=subprocess.PIPE,
                                  stdout=subprocess.PIPE, stderr=self.log)
        self.t, self.rx = 0.0, b""
        self.sleeps = elf.stem in (CYCLE, QUARTZ)      # образ із власним циклом: поза вікном консолі мусить спати
        self.lost = self.halted = self.resets = self.violations = self.flash_ops = 0

    def cmd(self, line: str) -> bytes:
        assert self.p.stdin and self.p.stdout
        self.p.stdin.write((line + "\n").encode())
        self.p.stdin.flush()
        out = b""
        while True:
            chunk = self.p.stdout.readline()
            if not chunk:
                self.halted = 1
                return out
            head, mark, tail = chunk.partition(b"\x01")
            out += head
            if mark:
                f = tail.split()
                self.t = float(f[0])
                self.lost, self.halted, self.resets, self.violations, self.flash_ops = map(int, f[1:6])
                return out

    def run(self, seconds: float) -> None:
        self.rx += self.cmd(f"run +{seconds:.6f}")

    def read(self, n: int = 1) -> bytes:
        if not self.rx:
            self.run(self.timeout)
        got, self.rx = self.rx[:n], self.rx[n:]
        return got

    def write(self, data: bytes) -> int:
        self.rx += self.cmd("raw " + bytes(data).hex())
        return len(data)

    def flush(self) -> None:
        pass

    def word(self, elf: ElfImage, name: str) -> int:
        """int32 з RAM за іменем символу — як `-r32` зонда."""
        return struct.unpack("<i", bytes.fromhex(self.cmd(f"ram {elf.sym[name][0]:x} 4").split()[1].decode()))[0]

    def close(self) -> str:
        """Кінець прогону → журнал подій моделі."""
        assert self.p.stdin
        with contextlib.suppress(OSError):
            self.p.stdin.close()
        self.p.wait()
        with self.log as log:
            log.seek(0)
            return log.read().decode()


class Clock:
    """Модуль `time` для bench-скрипта: годинник плати замість справжнього."""

    def __init__(self, board: Board):
        self.b = board

    def time(self) -> float:
        return UTC0 + self.b.t

    def sleep(self, seconds: float) -> None:
        self.b.run(seconds)

    def __getattr__(self, name: str):
        return getattr(time, name)


def bench(name: str):
    """Справжній bench-скрипт як модуль — сцени кличуть його код, а не копію."""
    spec = importlib.util.spec_from_file_location("bench_" + name, BENCH / f"{name}.py")
    assert spec and spec.loader
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod


def capture(b: Board) -> tuple[int, list[str], str]:
    """Візит до плати: RST → 08_logger_readout.py → (код, рядки файла захоплення, що надрукував скрипт)."""
    r = bench("08_logger_readout")
    r.time = Clock(b)
    b.rx = b""
    b.rx += b.cmd("nrst")
    file, said = io.StringIO(), io.StringIO()
    with contextlib.redirect_stdout(said):
        rc = r.capture(b, file, 120.0)
    return rc, file.getvalue().splitlines(), said.getvalue()


def rows(lines: list[str]) -> list[list[str]]:
    return [x.split(",") for x in lines if x[:1].isdigit()]


# ── сцени: кожна повертає перелік претензій (порожній — пройшла) ───────────────────────────────

def scene_aes(d: Path, _: Path) -> list[str]:
    """Блок AES моделі проти векторів ST — інакше решта сцен судила б нашу фантазію."""
    r = subprocess.run([str(d / "aes_vectors")], capture_output=True, text=True)
    return [] if r.returncode == 0 else ["модель AES розійшлась із векторами ST:\n" + r.stdout[-600:]]


def scene_selftest(d: Path, build: Path) -> list[str]:
    """Образ-самотест (RUNBOOK 2.1 · 2.2 · 2.2б): усі вектори сходяться, датчик відповідає."""
    path = build / f"{SELFTEST}.elf"
    elf, b, bad = ElfImage(path), Board(d / "vboard", path), []
    b.run(1.5)                                   # раніше результату ще немає: POST біжить після старту
    for name, want in (("g_ccm_selftest_failed", 0), ("g_sym_selftest_failed", 0), ("g_bme280_post_rc", 0),
                       ("g_bme280_bus_errors", 0), ("g_bme280_post_t_centi", TEMP_CENTI)):
        if (got := b.word(elf, name)) != want:
            bad.append(f"{name} = {got}, має бути {want}")
    return bad + done(b)


def scene_day(d: Path, build: Path) -> list[str]:
    """Доба власного циклу логера: сон, пробудження, 48 вимірів, жодного порушення довідника."""
    b = Board(d / "vboard", build / f"{CYCLE}.elf")
    b.run(86400)
    bad = [] if b.resets == 1 else [f"скидів за добу — {b.resets - 1}"]
    rc, lines, said = capture(b)
    return bad + judge_rows(rc, lines, said, 48) + done(b)


def scene_cold(d: Path, build: Path) -> list[str]:
    """Мороз: MSI відійшов на −8 % і на +6 % — консоль мусить відповідати."""
    bad = []
    for msi in ("0.92", "1.06"):
        b = Board(d / "vboard", build / f"{CYCLE}.elf", "--msi", msi)
        b.run(1.0)
        for ask in ("S", "M"):
            b.rx += b.cmd(f"send {ask}")
            b.run(0.4)
        text = b.rx.decode("ascii", "replace")
        if text.count("#S,") < 2 or "#M," not in text:
            bad.append(f"MSI × {msi}: консоль глуха — {text[-120:]!r}")
        bad += done(b)
    return bad


def scene_bus(d: Path, build: Path) -> list[str]:
    """Хибний BERR на шині датчика (ES0506 §2.7.2): збій минає, датчик не зависає."""
    bad = []
    for every in ("97", "211"):                  # один збій на вимір: повтор мусить дати температуру
        b = Board(d / "vboard", build / f"{CYCLE}.elf", "--berr", every)
        b.run(86400)
        rc, lines, said = capture(b)
        bad += judge_rows(rc, lines, said, 48) + done(b)
    # Обидві спроби невдалі, а живлення датчика постійне, як на стенді: такий вимір губиться, але
    # шину мусять відпустити — інакше датчик тримав би SDA, і без температури лишились би всі наступні.
    b = Board(d / "vboard", build / f"{CYCLE}.elf", "--berr", "40", "--bme-always")
    b.run(86400)
    log_at = b.violations
    rc, lines, said = capture(b)
    if rc or log_at:
        bad.append(f"постійне живлення: код {rc}, порушень {log_at}")
    if "SDA тримають" in b.close():
        bad.append("постійне живлення: після двох збоїв поспіль датчик лишився тримати SDA")
    return bad


def scene_sda(d: Path, build: Path) -> list[str]:
    """Скид плати посеред читання датчика: наступний вимір мусить мати температуру — і на постійному живленні."""
    bad, held = [], 0
    for ms in range(100):                        # вимір консолі (M) довший за 60 мс: скид — на кожній мілісекунді
        b = Board(d / "vboard", build / f"{LOGGER}.elf")
        b.run(0.8)
        b.cmd("send M")
        b.run(ms / 1000)
        b.cmd("nrst")
        b.run(1.0)
        b.rx = b.cmd("send M")
        b.run(1.5)
        if not re.search(rb"#M,(?:[^,\r\n]+,){5}%d," % TEMP_CENTI, b.rx):
            bad.append(f"скид на {ms} мс виміру: після нього {b.rx[-60:]!r}")
        held += "SDA тримають" in b.close()
    if "BME280_ALWAYS_ON=1" in bme_defs(build) and not held:
        bad.append("жоден скид не застав датчика посеред байта — сцена нічого не судить")
    return bad[:4]


def scene_stand(d: Path, build: Path) -> list[str]:
    """Година шуму датчика: справжній 07_ktr_stand.py крізь скиди вікон консолі; без датчика — не ✅."""
    stand, bad = bench("07_ktr_stand"), []
    for what, minutes, want in (("датчик", 25, 0), ("датчика немає", 2, 3)):
        b, got, said = Board(d / "vboard", build / f"{LOGGER}.elf"), [], io.StringIO()
        b.run(3.0)                                               # скрипт запускають, коли плата вже жива
        b.cmd(f"potcut {7 if want else 0}")
        stand.time = Clock(b)
        args = argparse.Namespace(interval=10.0, minutes=minutes, count=None)
        with contextlib.redirect_stdout(said):
            rc = stand.outcome(stand.run(b, csv.writer(io.StringIO()), io.StringIO(), args, got), got)[1]
        gap = max((q["host_unix"] - p["host_unix"] for p, q in itertools.pairwise(got)), default=0.0)
        windows = len({r["segment"] for r in got})
        if rc != want or "мовчить" in said.getvalue():
            bad.append(f"{what}: код {rc}, а не {want}: {said.getvalue().strip()[-200:]}")
        if windows != 1 + minutes // 10 or gap > 2.5 * args.interval:       # вікно — 10 хв; на зміні губиться один рядок
            bad.append(f"{what}: вікон {windows} за {minutes} хв, найдовша перерва {gap:.0f} с")
        if not want and not all(stand.good(r) and abs(r["reading"] - POT) <= 60 for r in got):
            bad.append(f"{what}: не кожен рядок — код 0 і хід ≈ {POT}")
        if not want and not (s := stand.detrended_sigma(got) or 0.0) * 2 * stand.SELLER_UM <= 5:
            bad.append(f"{what}: σ {s:.1f} відліків — межі А (2σ ≤ 5 мкм) не пройшла б і сама модель")
        bad += done(b)
    return bad


def scene_torn(d: Path, build: Path) -> list[str]:
    """Порваний dw — `#X`, а не вимір: і після давньої виправленої помилки (RM0461 §3.3.3), і коли NMI запізнився, і коли ECCR мовчить."""
    path, bad = build / f"{CYCLE}.elf", []
    # NMI із запізненням, тактів: без витримки вікна він зациклив би старт. Сліпий ECCR (ES0506 §2.2.5): NMI є, біта ECCD немає —
    # обробник, що спершу питав би біт, крутив би старт вічно
    for late, how in ((0, ()), (100, ()), (0, ("--eccr-blind",))):
        b = Board(d / "vboard", path, *how)
        b.run(86400)
        b.cmd(f"ecc1 {ElfImage(path).sym['main'][0] & ~1:x}")
        b.cmd("ecc2 08034050")                   # десятий dw першої сторінки журналу
        b.cmd(f"nmilate {late}")
        rc, lines, said = capture(b)
        claims = judge_rows(rc, lines, said, 46)
        if sum(x.startswith("#X,") for x in lines) != 1:
            claims.append("порваний dw не названо `#X`")
        bad += [f"NMI + {late} тактів{', ECCR сліпий' if how else ''}: {x}" for x in claims + done(b)]
    return bad


def scene_dead_cell(d: Path, build: Path) -> list[str]:
    """Мертва комірка журналу: на місці заголовка образ обходить сторінку, у тілі — пара йде далі; ряд цілий, епоха одна."""
    bad, r = [], bench("08_logger_readout")
    header, body = 0x08034800, 0x08034050        # dw 0 другої сторінки журналу · dw 10 першої
    for cell, how, here, junk in ((header, "", "заголовок не береться", 0), (header, "1", "заголовок «ок», а нечитабельний", 0),
                                  (header, "2", "заголовок «ок», а лягло інше слово", 0), (body, "", "пара не береться", 0),
                                  (body, "1", "пара «ок», а нечитабельна", 1), (body, "2", "пара «ок», а лягло інше слово", 1)):
        b = Board(d / "vboard", build / f"{CYCLE}.elf")
        b.cmd(f"dead {cell:x} {how}")
        b.run(12 * 86400)                        # перша сторінка повна на одинадцяту добу
        rc, lines, said = capture(b)
        text = "\n".join(lines) + "\n"
        got = (r.missed_pages(records := r.parse_capture(text)["dump"]["records"]), sum(x.startswith("#X,") for x in lines),
               len(r.split_epochs(records)))
        claims = judge_rows(rc, lines, said, 12 * 48) + done(b)
        if got != (want := (int(cell == header), junk, 1)):
            claims.append(f"(обійдених сторінок, рядків `#X`, епох живлення) = {got}, а не {want}")
        bad += [f"{here}: {x}" for x in claims]
    return bad


def scene_cuts(d: Path, build: Path) -> list[str]:
    """Обрив живлення на КОЖНІЙ операції Flash від відкриття сторінки: історія ціла, епох дві, журнал пише далі."""
    bad, torn = [], set()
    split = bench("08_logger_readout")
    # Частка обірваного запису: 0.1 — dw ще стертий, 0.6 — ліг цілим, 0.3 — недописаний, і за одних насінь він читається
    # помилкою ECC, а за інших — сміттям без неї
    for op in range(8):                          # 0 стирання · 1 заголовок · 2 якір старту · 3 пара; з 4-ї — після візиту
        for part, seed in (("0.1", op + 3), ("0.3", 1), ("0.3", 4), ("0.3", 8), ("0.6", op + 3)):
            b = Board(d / "vboard", build / f"{CYCLE}.elf", "--seed", str(seed))
            if op > 3:
                b.run(2 * CADENCE_S + 120)
            before = capture(b)[1] if op > 3 else []
            b.cmd(f"cut {op - 4 if op > 3 else op} {part}")
            for _ in range(12):
                b.run(CADENCE_S)
                if b.lost:
                    break
            here = f"операція {op}, частка {part}, насіння {seed}"
            if not b.lost:
                bad.append(f"{here}: обриву не сталось")
            torn.add(b.flash_ops - 1)            # справжній номер обірваної операції, не той, що просили
            b.cmd("por 3")
            at_cut = len(rows(capture(b)[1]))    # лічба — від обриву, не від візиту: до № 7 лягають ще дві пари
            b.run(4 * CADENCE_S + 300)
            rc, lines, said = capture(b)
            if rc:
                bad.append(f"{here}: зчитування — код {rc}: {said.strip()[-160:]}")
            if gone := [x for x in map(tuple, rows(before)) if x not in set(map(tuple, rows(lines)))]:
                bad.append(f"{here}: з історії зникло вимірів — {len(gone)}")
            if (fresh := len(rows(lines)) - at_cut) < 4:                         # чотири каденси по обриві — дві пари
                bad.append(f"{here}: нових вимірів {fresh} — після обриву журнал не пише")
            epochs = split.split_epochs(split.parse_capture("\n".join(lines))["dump"]["records"])
            if len(epochs) > 2:
                bad.append(f"{here}: епох живлення {len(epochs)}, а втрата одна")
            bad += done(b)
    if torn != set(range(8)):
        bad.append(f"обірвано операції Flash № {sorted(torn)}, а не кожну від 0 до 7")
    return bad


def torn_rows(b: Board) -> list[list[str]]:
    """Рядки стенда обривів полями: 1 — номер, 5 — втрат, 6 — чужих скидів, 7 — код, 14–15 — два питання поза вироком (Torn_Format)."""
    return [x.split(",") for x in b.rx.decode("ascii", "replace").split("\n")[:-1] if x.startswith("#T,")]


def scene_storm(d: Path, build: Path) -> list[str]:
    """Стенд обривів (RUNBOOK §6, крок 6): пес рве запис 400 разів поспіль — вирок PASS, і так на кількох насіннях."""
    def run(seed: str) -> list[str]:
        b, bad = Board(d / "vboard", build / f"{TORN}.elf", "--seed", seed), []
        while b",END," not in b.rx and b.t < 600 and not b.halted:
            b.run(20)
        said = torn_rows(b)
        if [x[1] for x in said] != [str(i) for i in range(401)]:
            bad.append(f"обриви йдуть не поспіль: рядків {len(said)}, останній — {said[-1:]}")
        elif said[-1][-1] != "PASS":
            bad.append("вирок стенда: " + ",".join(said[-1]))
        elif said[-1][14:16] != ["0", "0"]:                # модель читає порваний dw щоразу однаково, а NMI не запізнюється
            bad.append("стенд побачив те, чого модель не вміє: " + ",".join(said[-1]))
        b.cmd("nrst")
        b.run(1)
        if torn_rows(b)[-1] != said[-1]:
            bad.append("RST після кінця змінив вирок: " + ",".join(torn_rows(b)[-1]))
        return [f"насіння {seed}: {x}" for x in bad + done(b)]

    with cf.ThreadPoolExecutor() as pool:
        return [x for bad in pool.map(run, ("1", "2", "3")) for x in bad]


def scene_storm_control(d: Path, build: Path) -> list[str]:
    """Контроль стенда обривів: зіпсоване сховище, чужий скид, завислий старт — рядок мусить це назвати."""
    path = build / f"{TORN}.elf"
    elf, bad = ElfImage(path), []
    lost, odd = 5, 6

    def patch(name: str, code: str = "47702000") -> list[str]:      # початок функції: movs r0, #0 · bx lr
        return [f"poke {elf.sym[name][0] & ~1:x} {code}"]

    def phase(b: Board) -> int:                            # третій байт DR9 (Torn.phase)
        return int(b.cmd("r32 4000b124").split()[-1], 16) >> 16 & 0xFF

    def expect(what: str, col: int, code: str, cmds: list[str], at: str = "") -> None:
        """Плата доходить до четвертого рядка здоровою, дістає cmds — і за 60 с мусить поскаржитись полем col."""
        b = Board(d / "vboard", path)
        while len(torn_rows(b)) < 4 and b.t < 10:
            b.run(0.02)
        if at == "boot":                                   # 10 мс від укусу: пес уже йде, а до сховищ старт іще не дійшов
            bites = b.resets
            while b.resets == bites and b.t < 10:
                b.run(0.002)
            b.run(0.01)
        if at == "series":                                 # наступна серія щойно підтвердила перший запис
            while phase(b) != 1 and b.t < 10:              # саме 1: одразу після скиду DR9 ще без такту, а тоді — з минулої серії
                b.run(0.0003)
            while (phase(b) < 2 or b.word(elf, "silken_flash_reading") & 0xFF) and b.t < 10:   # у вікні читання NMI — ECCD, не зависання
                b.run(0.0003)
        clean = torn_rows(b)[-1]
        for line in cmds:
            b.cmd(line)
        end = b.t + 60
        while (said := torn_rows(b)[-1])[col] == "0" and b.t < end and not b.halted:
            b.run(0.5)
        if clean[lost] + clean[odd] != "00" or said[col] == "0" or (code and said[7] != code):
            bad.append(f"{what}: до — {','.join(clean)}, після — {','.join(said)}")
        b.close()

    expect("журнал не пише", lost, "", patch("Logger_ProgramDw"))
    expect("журнал не стирає", lost, "", patch("Logger_ErasePage"))
    expect("KV не пише", lost, "", patch("Soldier_KvProgramDw"))
    expect("KV не стирає", lost, "", patch("Soldier_KvErasePage"))
    expect("перша сторінка журналу зникла", lost, "", ["poke 8034000 0", "poke 8034004 0"])
    expect("запис журналу падає в HardFault", odd, "6", patch("Logger_ProgramDw", "de00de00"))     # udf
    expect("натиснуто RST", odd, "2", ["nrst"])
    expect("старт завис на NMI поза читанням", odd, "4", ["w32 e000ed04 80000000"], at="boot")
    expect("серія зависла, щойно почавши писати", lost, "", ["w32 e000ed04 80000000"], at="series")

    b = Board(d / "vboard", path)                          # збій, а тоді вимкнення: регістрів немає, памʼятає Flash-KV
    b.run(5)
    at = elf.sym["Logger_ProgramDw"][0] & ~1
    b.cmd(f"poke {at:x} de00de00")
    while torn_rows(b)[-1][odd] == "0" and b.t < 20:
        b.run(0.1)
    b.cmd(f"poke {at:x} {struct.unpack_from('<I', elf.raw, elf.offset(at))[0]:x}")
    b.run(1)
    b.rx = b""
    b.cmd("por 5")
    b.run(1)
    if (first := torn_rows(b)[0])[1] != "0" or first[lost:8] != ["0", "1", "6"]:
        bad.append(f"HardFault до вимкнення: перший рядок після — {','.join(first)}, а має нести код 6")
    b.close()

    b = Board(d / "vboard", path)                          # NMI приходить поза вікном читання: старт крутиться до пса
    b.run(5)
    for late in range(1000, 3000, 37):                     # довше за витримку вікна; крок — щоб фаза проти читань була інша
        if b.resets - len(torn_rows(b)) > 1:               # два старти не дійшли до рядка
            break
        b.cmd(f"nmilate {late}")
        b.run(5)
    b.cmd("nmilate 0")
    b.run(40)
    if (row := torn_rows(b)[-1])[odd] == "0" or row[7] != "4":
        bad.append(f"запізнілий NMI: рядок мусить нести код 4 (RUNBOOK §6, крок (6)) — {','.join(row)}")
    b.close()

    b = Board(d / "vboard", path)                          # прошито інший образ без зняття живлення: лічба — його
    b.run(5)
    elf.raw[elf.offset(elf.sym["Logger_Measure"][0] & ~1)] ^= 1
    with tempfile.NamedTemporaryFile(suffix=".elf") as f:
        f.write(elf.raw)
        f.flush()
        was, b.rx = torn_rows(b)[-1], b""
        b.cmd(f"flash {f.name}")
        b.run(1)
    if int(was[1]) < 9 or torn_rows(b)[0][1] != "0":
        bad.append(f"інша збірка продовжила чужу лічбу: {was} → {torn_rows(b)[:1]}")
    b.close()

    b = Board(d / "vboard", path)                          # сторінки стерто посеред прогону, живлення знято аж потім
    b.run(5)
    for word in range(0x08034000, 0x0803E000, 4):
        b.cmd(f"poke {word:x} ffffffff")
    b.cmd("nrst")
    b.run(3)
    ended, b.rx = torn_rows(b)[-1], b""
    b.cmd("por 5")
    b.run(1)
    if ended[-1] != "LOST" or (first := torn_rows(b)[0])[1] != "0" or first[lost:odd + 1] != ["0", "0"]:
        bad.append(f"стерто посеред прогону: {','.join(ended)} → після POR {','.join(torn_rows(b)[0])}")
    b.close()
    return bad


def scene_boot(d: Path, build: Path) -> list[str]:
    """Образи без ключів: банер, вікно консолі, самоскид — і жодного порушення дорогою."""
    bad = []
    for image in (LOGGER, GATED):
        b = Board(d / "vboard", build / f"{image}.elf")
        b.run(7)                                 # вікно 5 с, самоскид, новий банер
        if (n := b.rx.count(b"#S,")) != 2:
            bad.append(f"{image}: банерів за 7 с — {n}, а не 2")
        bad += done(b)
    return bad


def scene_radio(d: Path, build: Path) -> list[str]:
    """Образ дня першого кадру (RUNBOOK 2.1a): кожен RST — кадр CCM і зойк 0x56; з пасткою чи без ключа кластера — тиша."""
    # Радіо модель не знає, тож кожна функція його HAL вертає «вдалося» (movs r0, #0 · bx lr), а дві ще й дописують байт у
    # поле ErrorCode дескриптора: WriteBuffer — довжину кадру, ExecSetCmd — команду передачі SetTx (0x83). Отже 1e831083 —
    # це 30 байтів і передача, тоді 16 і передача. Судимо саме це: лічильник кадрів CCM (DR15) і sync_request_ever ростуть
    # і тоді, коли радіо не дістало нічого. Свідок, якого читає й сам день: FFFF — до радіо не дійшло
    elf, bad = ElfImage(build / f"{RADIO}.elf"), []
    ok = (0x2000, 0x4770)
    trace = {"WriteBuffer": (0x6881, 0x0209, 0x4319, 0x6081, *ok),                 # ErrorCode = ErrorCode << 8 | Size
             "ExecSetCmd": (0x2983, 0xD103, 0x6882, 0x0212, 0x430A, 0x6082, *ok)}  # те саме з Command, лише за 0x83
    for name, (at, _) in elf.sym.items():
        if m := re.fullmatch(r"HAL_SUBGHZ_(Init|ExecSetCmd|ExecGetCmd|(?:Read|Write)(?:Buffer|Registers?))", name):
            code = trace.get(m[1], ok)
            struct.pack_into(f"<{len(code)}H", elf.raw, elf.offset(at & ~1), *code)
    trap = elf.offset(elf.sym["lora_e5_radio_facts_verified"][0])
    if elf.raw[trap]:
        bad.append("пастку фактів модуля знято в самому дереві, а не на час збірки дня (RUNBOOK §0)")
    for what, lifted, keyb in (("пастка на місці", 0, True), ("ключа кластера немає, як на логері", 1, False),
                               ("пастку знято, обидва ключі є", 1, True)):
        elf.raw[trap] = lifted
        with tempfile.NamedTemporaryFile(suffix=".elf") as f:
            f.write(elf.raw)
            f.flush()
            b, sent = Board(d / "vboard", Path(f.name)), []
            for at, magic in ((0x0803E000, 0x4B45594C), *([(0x0803E828, 0x4B455942)] if keyb else [])):  # KEYL · KEYB
                b.cmd(f"poke {at:x} {magic:x}")
                b.cmd(f"poke {at + 4:x} 11111111")
            for _ in range(2):
                b.cmd("nrst")
                b.run(3)
                sent.append((int(b.cmd("r32 4000b13c").split()[-1], 16) & 0xFFFFFF, b.word(elf, "sync_request_ever") & 1,
                             b.cmd(f"r32 {elf.sym['hsubghz'][0] + 8:x}").split()[-1].decode(),
                             f"{b.word(elf, 'lora_e5_radio_dev_errors') & 0xFFFF:04X}"))
            claims = done(b)
        fc, ready = sent[0][0], lifted and keyb
        want = [(fc + i, 1, "1e831083", "0000") if ready else (0, 0, "00000000", "FFFF") for i in range(2)]
        if sent != want or (ready and not fc):
            claims.append(f"(лічильник кадрів CCM, зойк, віддано радіо, свідок радіо) після двох RST — {sent}")
        bad += [f"{what}: {x}" for x in claims]
    return bad


def scene_quartz(d: Path, build: Path) -> list[str]:
    """Годинник від кварцу: доба на ньому; немає чи став — LSI, і журнал пише далі; після образу на LSI — сам на кварц."""
    # Стеля: чи годують пса, доки чекають кварцу, звідси не видно — чекання ≤ ≈ 6 с, а вікно пса ≈ 31 с
    elf, r, bad = build / f"{QUARTZ}.elf", bench("08_logger_readout"), []

    def visit(b: Board, where: str, source: str, epochs: int, n: int) -> float:
        """Візит: останнє поле `#S`, епохи й виміри дампа → на скільки календар відстав від старту плати, с."""
        rc, lines, said = capture(b)
        status = [x.split(",") for x in lines if x.startswith("#S,")]
        if not status:
            bad.append(f"{where}: консоль мовчить (код {rc})")
            return 0.0
        got = (status[-1][-1], len(r.split_epochs(r.parse_capture("\n".join(lines))["dump"]["records"])), len(rows(lines)))
        if rc or got != (source, epochs, n):
            bad.append(f"{where}: (джерело, епох, вимірів) = {got}, а не {(source, epochs, n)}; код {rc} {said.strip()[-120:]}")
        if ("кварц не став" in said) != (source == "2"):
            bad.append(f"{where}: `capture` про відмову кварцу " + ("мовчить" if source == "2" else "каже даремно"))
        return b.t - (int(status[-1][1]) - r.CAL0)

    def armed(b: Board) -> bool:
        """RTC_CR.WUTE — чи армовано таймер пробудження: без нього логер не спить."""
        return bool(int(b.cmd("r32 40002818").split()[-1], 16) & 0x400)

    # LSI на верхньому краї паспорта (DS13105 Table 64): календар від нього втік би за добу на 1.5 год
    b = Board(d / "vboard", elf, "--lsi", "34000")
    b.run(86400)
    if (late := visit(b, "доба на кварці", "1", 1, 48)) > 5:
        bad.append(f"доба на кварці: календар розійшовся з часом на {late:.0f} с")
    bad += done(b)

    # Скиди живому кварцу часу не коштують: мокрий порт чи зайвий RST інакше виводив би годинник за ±200 ppm зчитувача
    b = Board(d / "vboard", elf)
    b.run(3700)
    for _ in range(300):
        b.cmd("nrst")
        b.run(0.15)                                              # HAL_RTC_Init — за ≈ 0.05 с від скиду
    b.run(3700)
    if (late := visit(b, "300 скидів поспіль", "1", 1, 4)) > 5:
        bad.append(f"300 скидів поспіль: календар відстав на {late:.0f} с")
    bad += done(b)

    # Паспорт дає лише типові 2 с старту (DS13105 Table 60): повільнішому кварцу — увесь LSE_STARTUP_TIMEOUT
    b = Board(d / "vboard", elf, "--lse-start", "4.5")
    b.run(3700)
    visit(b, "кварц стартує 4.6 с", "1", 1, 2)
    bad += done(b)

    b = Board(d / "vboard", elf, "--lse", "none")
    b.run(7.0)
    if b"#S," not in b.rx:
        bad.append("кварцу немає: за 7 с банера ще немає, а RUNBOOK 4.1 обіцяє ≈ 6")
    b.run(43193)
    if (late := visit(b, "кварцу немає", "2", 1, 24)) > 10:      # 5.5 с марного чекання, далі LSI моделі — рівно 32 кГц
        bad.append(f"кварцу немає: календар на LSI розійшовся з часом на {late:.0f} с")
    b.run(3700)
    visit(b, "кварцу немає, другий скид", "2", 1, 26)            # календаря не стерто: епоха та сама
    b.cmd("lse 32768")
    visit(b, "кварц ожив, живлення не знімали", "2", 1, 26)
    b.cmd("por 5")
    b.run(3700)
    visit(b, "після зняття живлення", "1", 2, 28)
    # Проба відмови зі стенда (RUNBOOK 4.1), ті самі слова в RCC_BDCR: LSEON = 0, тоді LSEBYP = 1
    b.cmd("nrst")
    b.run(1.0)                                                   # вікно консолі: до сплячої плати SWD не достукається
    for name, at, want in (("RCC_BDCR", "58000090", "0000811b"), ("TAMP_CR1", "4000b000", "fffb0000")):
        if (got := b.cmd(f"r32 {at}").split()[-1].decode()) != want:
            bad.append(f"{name} на живому кварці = {got}, а не {want} (RUNBOOK 4.1)")
    b.cmd("w32 58000090 8118")
    b.run(0.01)
    b.cmd("w32 58000090 811c")
    b.rx = b.cmd("send Q")                                       # і далі плати не чіпають: скидає її пес
    b.run(45)
    if b",2\n" not in b.rx:
        bad.append("проба відмови (RUNBOOK 4.1): за 45 с після `Q` банера з `2` немає")
    visit(b, "кварц погашено через SWD", "2", 2, 28)
    bad += done(b)

    # Чи гасне LSERDY мертвого кварцу, довідник не каже — тож обидва; `cal` — рік ≠ 00, де HAL такту не чекає
    for stop in (("lse 0",), ("lse 0 1",), ("cal 1009843200", "lse 0 1")):
        b = Board(d / "vboard", elf)
        b.run(43200)
        for line in stop:
            b.cmd(line)
        b.run(43200)
        if b.resets != 2:
            bad.append(f"{stop}: скидів після відмови — {b.resets - 1}, а має вистачити одного укусу пса")
        visit(b, f"кварц став посеред доби {stop}", "2", 2, 48)
        bad += done(b)

    # Кварц став до армінгу таймера: домен щойно скинуто, тож армінг іде й без такту (WUTWF = 1, RM0461 §30.6.4) —
    # плата засинає, і скидає її пес
    b = Board(d / "vboard", elf)
    b.run(4)                                                     # кварц став на вікні консолі
    b.cmd("lse 0")
    b.run(20)                                                    # вікно вже скінчилось, а пес іще не кусав
    if not armed(b):
        bad.append("кварц став на вікні консолі першого старту: таймера не армовано — плата лишилась наяву")
    b.run(7180)
    if b.resets != 2:
        bad.append(f"кварц став на вікні консолі першого старту: скидів — {b.resets - 1}, а не один")
    visit(b, "кварц став на вікні консолі першого старту", "2", 1, 4)
    bad += done(b)

    # Те саме на візиті: таймер уже був армований, WUTE пережив скид, і без такту HAL його не переармує — сну немає.
    # Календар стоїть — пес голодний: один укус, і плата спить уже на LSI
    b = Board(d / "vboard", elf)
    b.run(3700)
    b.cmd("nrst")
    b.run(3)
    b.cmd("lse 0")
    b.run(20)
    if armed(b):
        bad.append("кварц став на вікні консолі візиту: таймер переармовано без такту, а WUTWF чекає на такт (RM0461 §30.3.9)")
    b.run(7180)
    if b.resets != 3:
        bad.append(f"кварц став на вікні консолі візиту: скидів після RST — {b.resets - 2}, а не один")
    visit(b, "кварц став на вікні консолі візиту", "2", 2, 6)
    bad += done(b)

    # Кварц затнувся рівно на армінг — WUTE вже погашено, а WUTWF, якому треба ≈ 4 мс такту, ще в дорозі, — і ожив,
    # доки пес чекає: ні скиду, ні нової епохи, і плата знову спить
    b = Board(d / "vboard", elf)
    b.run(3700)
    b.cmd("nrst")
    b.run(5)                                                     # вікно консолі
    for _ in range(5000):
        b.run(0.001)
        if not armed(b):
            break
    else:
        bad.append("кварц затнувся на армінг: за 10 с після RST таймера ніхто не переармовував")
    b.cmd("lse 0")
    b.run(10)
    b.cmd("lse 32768")
    b.run(7200)
    if b.resets != 2:
        bad.append(f"кварц затнувся на армінг: скидів після RST — {b.resets - 2}, а не жодного")
    visit(b, "кварц затнувся на армінг", "1", 1, 6)
    bad += done(b)

    # Просідання VDD: домен живий, кварц розгойдується наново. Чи стоїть доти LSERDY, довідник не каже — тож обидва.
    # Епох дві: BOR — теж «живлення», і зчитувач ділить на ньому з обережності; цілість календаря судить відставання
    for stop in ("lse 0 1", "lse 0"):
        b = Board(d / "vboard", elf)
        b.run(3700)
        b.cmd(stop)
        b.cmd("bor 2")
        b.run(1.5)
        b.cmd("lse 32768")
        b.run(3700)
        if (late := visit(b, f"просідання VDD, кварц ожив за 1.5 с ({stop})", "1", 2, 4)) > 10:
            bad.append(f"просідання VDD ({stop}): календар відстав на {late:.0f} с")
        bad += done(b)

    # Кварц затнувся на 3 с уві сні: ні скиду, ні втрати стану — плата лише спізнюється
    b = Board(d / "vboard", elf)
    b.run(3700)
    b.cmd("lse 0 1")
    b.run(3.0)
    b.cmd("lse 32768")
    b.run(3700)
    resets = b.resets - 1
    late = visit(b, "кварц затнувся на 3 с", "1", 1, 4)
    if resets or late > 8:                                       # 3 с, перший старт кварцу (≈ 2 с) і цілі секунди `#S`
        bad.append(f"кварц затнувся на 3 с: скидів {resets}, календар відстав на {late:.0f} с")
    bad += done(b)

    # Чужий домен: RTC від кварцу, а замість календаря — двійковий лічильник (BIN = 01; так його лишає
    # LoRaWAN-приклад Seeed), і плату прошито без зняття живлення. HAL_RTC_Init такого RTC не переставляє
    b = Board(d / "vboard", elf)
    b.run(3700)
    for line in ("w32 40002824 ca", "w32 40002824 53", "w32 4000280c 180", "w32 4000280c 100", "nrst"):
        b.cmd(line)
    b.run(3700)
    visit(b, "чужий домен без календаря", "1", 2, 4)
    bad += done(b)

    b = Board(d / "vboard", build / f"{CYCLE}.elf")
    b.run(3700)
    visit(b, "образ на LSI", "0", 1, 2)
    b.run(3700)
    b.cmd(f"flash {elf}")
    b.run(3700)
    visit(b, "перша прошивка кварцу поверх LSI", "1", 2, 6)
    return bad + done(b)


def scene_wire(d: Path, build: Path) -> list[str]:
    """Обірваний дріт датчика — код −4 і NA, котрий би не обірвався; полагоджений — знову показ."""
    b, bad = Board(d / "vboard", build / f"{LOGGER}.elf"), []
    b.run(1.0)
    for frac in (0, 0.42, 1):                                    # цілий датчик — не обрив, де б не стояв шток
        for cut, name in ((0, "дроти цілі"), (1, "чорний"), (2, "коричневий"), (4, "синій"), (7, "датчика немає"), (0, "полагоджено")):
            b.cmd(f"pot {frac}")
            b.cmd(f"potcut {cut}")
            b.rx = b.cmd("send M")
            b.run(0.4)
            said = b.rx.decode("ascii", "replace")
            row = said[said.find("#M,"):].split(",")
            if len(row) < 4 or (row[3], row[2] == "NA") != (("-4", True) if cut else ("0", False)):
                bad.append(f"{name}, шток на {frac}: {said.strip()[-80:]!r}")
    return bad + done(b)


def scene_flicker(d: Path, build: Path) -> list[str]:
    """Дріт датчика відходить на одну вибірку й вертається — код −5 і NA, а не зсунутий показ; контакт добрий — знову показ."""
    b, bad = Board(d / "vboard", build / f"{LOGGER}.elf"), []
    b.run(1.0)
    for frac in (0.1, 0.42, 1):
        # вимір — 512 вибірок, середні 256 — повзунок, тож кожна 200-та влучає і в нього. Чорного тут немає: що читає вхід, коли він висить, модель не знає
        for wire, every, name in ((0, 0, "контакт добрий"), (4, 200, "синій"), (2, 200, "коричневий"), (4, 3, "синій, часто"), (2, 100, "коричневий, часто"),
                                  (0, 0, "полагоджено")):
            b.cmd(f"pot {frac}")
            b.cmd(f"potflick {wire} {every}")
            b.rx = b.cmd("send M")
            b.run(0.4)
            said = b.rx.decode("ascii", "replace")
            row = said[said.find("#M,"):].strip().split(",")
            # коричневий у нижній десятій ходу видно лише тоді, коли мить випала на збудження: у повзунку падати нема з чого. Кожна
            # 100-та влучає в обидві половини збудження: тут −5 мусить бути завжди
            may = wire == 2 and every == 200 and frac == 0.1 and len(row) > 3 and row[3] == "0" and abs(int(row[2]) - 65520 * frac) < 100
            if len(row) < 4 or ((row[3], row[2] == "NA") != (("-5", True) if wire else ("0", False)) and not may):
                bad.append(f"{name}, шток на {frac}: {said.strip()[-90:]!r}")
    return bad + done(b)


def scene_light(d: Path, build: Path) -> list[str]:
    """Вогник логера на PA2: спалах ≈ 10 мс на тік, доки пари лягають у Flash; суцільно — лише вікно консолі на старті."""
    tick, bad = 25, []

    def expect(where: str, b: Board, seconds: float, lit: float, starts: int = 0) -> None:
        """Прогнати seconds: спалахи — на lit секунд із них, а ніжка віддана TX консолі ≈ 5 с на старт і більше ніколи."""
        was = [float(x) for x in b.cmd("pa2").split()[1:]]
        b.run(seconds)
        got = [float(x) - y for x, y in zip(b.cmd("pa2").split()[1:], was, strict=True)]
        if abs(got[0] - lit / tick) > (1 if lit else 0):
            bad.append(f"{where}: спалахів {got[0]:.0f}, а не {lit / tick:.0f}")
        if got[4] != starts or not 4.9 * starts <= got[5] <= 5.5 * starts:
            bad.append(f"{where}: вікон консолі {got[4]:.0f} на {got[5]:.1f} с світла, а стартів {starts}, по ≈ 5 с")

    for image in (CYCLE, QUARTZ):
        path = build / f"{image}.elf"
        elf, b = ElfImage(path), Board(d / "vboard", path)
        # Пара лягає на другу мітку: вікно консолі (5 с), старт кварцу (≈ 2 с) і каденс
        expect(f"{image}: до першої пари", b, CADENCE_S, 0, starts=1)
        b.run(2 * tick)
        expect(f"{image}: доба", b, 86400, 86400)
        b.cmd("potcut 7")
        b.cmd("bme 0")
        expect(f"{image}: датчики мовчать, у журнал іде NA", b, 3 * CADENCE_S, 3 * CADENCE_S)
        at = elf.sym["Logger_ProgramDw"][0] & ~1               # запис у Flash відмовляє: movs r0, #0 · bx lr
        b.cmd(f"poke {at:x} 47702000")
        b.run(2 * CADENCE_S)
        expect(f"{image}: Flash не пише", b, 6 * 3600, 0)
        b.cmd(f"poke {at:x} {struct.unpack_from('<I', elf.raw, elf.offset(at))[0]:x}")
        b.run(86400)                                           # пауза журналу — до доби (LOGJ_HOLD_MAX)
        expect(f"{image}: Flash знову пише", b, 3600, 3600)
        for _ in range(6):                                     # скид що 20 хв: у журнал не лягає нічого
            b.cmd("nrst")
            expect(f"{image}: петля скидів", b, 1200, 0, starts=1)
        longest, low, asleep = b.cmd("pa2").split()[2:5]
        if not 9.5 <= float(longest) <= 11.5 or int(low) or int(asleep):
            bad.append(f"{image}: найдовший спалах {float(longest):.1f} мс, PA2 притиснуто в нуль {int(low)} раз, у Stop 2 не в аналозі {int(asleep)}")
        bad += done(b)
    return bad


def scene_control(d: Path, build: Path) -> list[str]:
    """Контроль самих сцен: зіпсований образ МУСИТЬ бути видно — WUTF, якого не гасять, і сон, що не глибокий."""
    bad = []
    elf = ElfImage(build / f"{CYCLE}.elf")       # str rX, [rY, #0x5c] — запис у RTC_SCR
    if not spoil(elf, "HAL_RTCEx_WakeUpTimerIRQHandler", (0xFFC0,), (0x65C0,)):
        return ["у HAL_RTCEx_WakeUpTimerIRQHandler запис у SCR не один: онови контроль"]
    with tempfile.NamedTemporaryFile(suffix=".elf") as f:
        f.write(elf.raw)
        f.flush()
        b = Board(d / "vboard", Path(f.name))
        b.run(120)
        resets = b.resets
        b.close()
    if resets <= 1:
        bad.append("плата з невгашеним WUTF живе без укусу пса — модель осліпла")

    elf = ElfImage(build / f"{CYCLE}.elf")       # orr.w rX, rY, #4 — SLEEPDEEP у SCB_SCR
    if not spoil(elf, "HAL_PWREx_EnterSTOP2Mode", (0xFFF0, 0xF0FF), (0xF040, 0x0004)):
        return [*bad, "у HAL_PWREx_EnterSTOP2Mode SLEEPDEEP ставлять не раз: онови контроль"]
    with tempfile.TemporaryDirectory() as t:
        (Path(t) / f"{CYCLE}.elf").write_bytes(elf.raw)
        if not any(x.startswith("сон:") for x in scene_day(d, Path(t))):
            bad.append("плата, що за добу жодного разу не лягла в Stop 2, пройшла сцену day")
    return bad


def spoil(elf: ElfImage, func: str, mask: tuple[int, ...], want: tuple[int, ...]) -> bool:
    """Забити nop-ами єдине місце функції, де півслова під маскою дають want; не єдине — False."""
    start, size = elf.sym[func]
    at = elf.offset(start & ~1)
    n = len(mask)
    hits = [i for i in range(at, at + size - 2 * n + 2, 2)
            if all(h & m == w for h, m, w in zip(struct.unpack_from(f"<{n}H", elf.raw, i), mask, want, strict=True))]
    if len(hits) != 1:
        return False
    struct.pack_into(f"<{n}H", elf.raw, hits[0], *[0xBF00] * n)
    return True


def judge_rows(rc: int, lines: list[str], said: str, want: int) -> list[str]:
    bad = [f"зчитування: код {rc}: {said.strip()[-200:]}"] if rc else []
    got = rows(lines)
    if len(got) != want:
        bad.append(f"вимірів {len(got)}, а не {want}")
    if na := sum(r[3] != TEMP_C for r in got):
        bad.append(f"температура не {TEMP_C} у {na} вимірах")
    if off := sum(r[2] == "NA" or abs(int(r[2]) - POT) > 60 for r in got):
        bad.append(f"хід не ≈ {POT} у {off} вимірах")
    if steps := {int(q[0]) - int(p[0]) for p, q in itertools.pairwise(got)} - {CADENCE_S, 2 * CADENCE_S, 3 * CADENCE_S}:
        bad.append(f"крок між вимірами {sorted(steps)[:3]} с")
    return bad


def done(b: Board) -> list[str]:
    """Спільний вирок кожної сцени: плата жива, довідника не порушено, а логер із власним циклом спав."""
    halted, violations = b.halted, b.violations
    log = b.close()
    if halted:
        return ["плата зупинилась: " + log.strip()[-300:]]
    bad = []
    if violations:
        kinds = sorted(set(re.findall(r"ПОРУШЕННЯ: (.*)", log)))
        bad.append(f"порушень довідника — {violations}: " + " · ".join(kinds[:4]))
    share = float(re.findall(r"Stop2=\d+ \(([\d.]+)%", log)[-1])
    if b.sleeps and b.t > 600 and share < SLEEP_MIN:       # коротший прогін — саме вікно консолі
        bad.append(f"сон: у Stop 2 — {share:.1f} % із {b.t:.0f} с, а має бути ≥ {SLEEP_MIN}")
    return bad


SCENES = {n[6:]: f for n, f in list(globals().items()) if n.startswith("scene_")}


# ── збірка моделі ────────────────────────────────────────────────────────────────────────────────

def bme_defs(build: Path) -> list[str]:
    """Дефайни термометра, з якими зібрано образи (SILKEN_BME280_DEFS); порожньо — типові."""
    return sorted(set(re.findall(r"BME280_(?:I2C_ADDR_7BIT|ALWAYS_ON)=\w+", (build / "compile_commands.json").read_text())))


def compile_board(out: Path) -> None:
    """bits.h — константи регістрів із вендорного CMSIS-заголовка (сам він на хості не компілюється)."""
    out.mkdir(parents=True, exist_ok=True)
    name = re.compile(rf"#define\s+((?:{PERIPH})_\w+)\s+(.*?)\s*(?:/\*.*)?$")
    found = [m.groups() for m in map(name.match, CMSIS.read_text(encoding="utf-8", errors="replace").splitlines()) if m]
    (out / "bits.h").write_text("".join(f"#define {a} {v}\n" for a, v in found if v))
    cc = [os.environ.get("CC", "cc"), "-O2", "-std=gnu11", "-Wall", f"-I{out}", f"-I{HERE}",
          *(f"-D{x}" for x in bme_defs(out.parent))]
    for exe, sources in (("vboard", ("vboard.c", "soc.c", "cpu.c")), ("aes_vectors", ("aes_vectors.c", "cpu.c"))):
        subprocess.run([*cc, "-o", str(out / exe), *(str(HERE / s) for s in sources), "-lm"], check=True)


def rehearse(exe: Path, elf: Path, extra: list[str]) -> int:
    """Плата в реальному часі на псевдопорту. Кнопки — рядками в цей термінал: nrst · por 5 · temp -20 · pot 0.4."""
    import pty
    import select
    import tty

    master, slave = pty.openpty()
    tty.setraw(slave)
    b = Board(exe, elf, *extra)
    print(f"порт: {os.ttyname(slave)}   (образ {elf.name}; RST — рядок «nrst» сюди; кінець — Ctrl-C)", flush=True)
    start = time.monotonic()
    try:
        while not b.halted:
            ready, _, _ = select.select([master, sys.stdin], [], [], 0.02)
            if master in ready:
                b.write(os.read(master, 200))
            if sys.stdin in ready and (line := sys.stdin.readline().strip()):
                b.rx += b.cmd(line)
            if (behind := time.monotonic() - start - b.t) > 0:
                b.run(behind)
            if b.rx:
                os.write(master, b.rx)
                b.rx = b""
    except KeyboardInterrupt:
        pass
    print(b.close()[-600:])
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description=(__doc__ or "").splitlines()[0])
    p.add_argument("--build", type=Path, required=True, help="тека збірки CMake з образами soldier_lora_e5*.elf")
    p.add_argument("--only", choices=sorted(SCENES), action="append", help="лише ці сцени")
    p.add_argument("--pty", metavar="ОБРАЗ", help="репетиція: плата з цим образом на псевдопорту")
    args, extra = p.parse_known_args()
    out = args.build / "virtual_board"
    compile_board(out)
    if args.pty:
        return rehearse(out / "vboard", args.build / f"{args.pty}.elf", extra)
    if extra:
        p.error(f"невідомо: {extra}")
    failed = 0
    with cf.ProcessPoolExecutor() as pool:         # процеси, не потоки: сцени перехоплюють stdout bench-скрипта
        jobs = {n: pool.submit(f, out, args.build) for n, f in SCENES.items() if not args.only or n in args.only}
        for n, job in jobs.items():
            try:
                bad = job.result()
            except Exception as e:                  # сцена впала — це теж вирок, а не тиша
                bad = [f"сцена не добігла: {type(e).__name__}: {e}"]
            failed += bool(bad)
            print(("❌" if bad else "✅"), f"{n}: {(SCENES[n].__doc__ or '').splitlines()[0]}")
            for line in bad:
                print("     ·", line)
    print("вирок:", f"сцен із претензіями — {failed}" if failed else "усі сцени пройшли; кремнію це не атестує")
    return 1 if failed else 0


if __name__ == "__main__":
    sys.dont_write_bytecode = True
    sys.exit(main())
