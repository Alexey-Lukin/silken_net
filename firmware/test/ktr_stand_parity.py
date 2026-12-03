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
  5. фікстура консолі завершується з кодом 0 (під ASan — без звіту).

Стеля: труба не UART — таймінги вікна (5 с · 60 с · 10 хв), скид і сміття на лінії судить стенд
(аркуш docs/protocols/hardware/ktr_home_stand_sheet.md). Скид тут — банер після кожних чотирьох
команд. Потребує Python ≥ 3.10 і POSIX (`select` на трубі).

    ktr_stand_parity.py <test_logger_journal> <07_ktr_stand.py>
"""
import argparse
import csv
import importlib.util
import io
import os
import select
import subprocess
import sys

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


def fail(msg: str) -> int:
    print(f"❌ ktr_stand parity: {msg}")
    return 1


def drive(stand, binary: str, mode: str, count: int):
    ser, sink, rows = PipeSerial(binary, mode), io.StringIO(), []
    args = argparse.Namespace(interval=0.01, minutes=None, count=count)   # не 0: на збої цикл крутився б без паузи
    try:
        rc = stand.run(ser, csv.writer(sink), sink, args, rows)
    finally:
        child = ser.close()
    return rc, rows, sink.getvalue(), ser.tap.decode("ascii"), child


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
    finally:
        sys.stdout = stdout

    # 0 — фікстура (код консолі образу) завершилась чисто: під ASan падіння після потрібних рядків теж червоне
    if child != 0 or child_ns != 0:
        return fail(f"фікстура консолі вийшла з кодом {child} (з датчиком) і {child_ns} (без датчика), чекав 0 і 0")

    # 1 — цикл дійшов до кінця й набрав саме ДОБРІ рядки
    if rc != 0:
        return fail(f"run повернув {rc}, чекав 0; вивід скрипта: {quiet.getvalue()[-400:]!r}")
    if sum(map(stand.good, rows)) != GOOD_ROWS:
        return fail(f"добрих рядків {sum(map(stand.good, rows))}, чекав рівно {GOOD_ROWS} — `--count` лічить не ті рядки")

    # 2 — рядки дорівнюють відданому швом measure, вікно росте на банері
    # W: секунди годинника, показ, код, сума збудження, сума повзунка, °C×100 — вхід рядка `#M`
    written = [ln[4:].split(",") for ln in tap.splitlines() if ln.startswith("# W,")]
    sheet_rows = list(csv.reader(io.StringIO(sheet)))
    if len(sheet_rows) != len(rows) or len(rows) > len(written):
        return fail(f"CSV: рядків {len(sheet_rows)}, у памʼяті {len(rows)}, шов measure віддав {len(written)}")
    col = {name: i for i, name in enumerate(stand.FIELDS)}
    order = ("board_s", "reading", "rc", "exc_sum", "wiper_sum", "t_centi")   # порядок полів рядка W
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
    print(f"✅ ktr_stand parity: {len(rows)} рядків `#M` із консолі прошивки дійшли в CSV ({windows} вікна, "
          f"збій датчика, образ без датчика → код 2)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
