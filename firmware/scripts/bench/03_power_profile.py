#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""03_power_profile.py — [bench] PPK2 power-профілі: floor сну / E_cycle / Vcap recharge.

Артефакти CSV → bench_artifacts/: E_cycle — вхід строку елемента для періоду WUT і ціни heartbeat
(00_07 FW.49), ΔE_cycle ер (FW.66) і FW.54 (300 нА floor —
NB: роздільність PPK2 ~100 нА → 300 нА підтверджувати JS220/SMU).
⚠️ Модифікатори калібрування PPK2 (`get_modifiers()`) беруться з приладу як є й на правдоподібність не
перевіряються (оголошена стеля): floor сну чи E_cycle, що розходиться з паспортом або кроком 3.1, спершу
звір із незалежним приладом (JS220/SMU — рядок вище), а вже тоді суди прошивку.
⚠️ 300 нА — клас Standby, не STOP2: відвантажена прошивка спить у STOP2, і паспорт (DS13105 Rev 12)
дає там 1.07 µA typ при 3 В і 25 °C — такий floor НЕ дефект прошивки (00_07 FW.54, RUNBOOK 3.1).

Старт плати — окремо. Скрипт вмикає її сам, ПІСЛЯ старту виміру, тож кидок заряду конденсаторів, бут і
вікно консолі логера (≈ 5 с; з відступом кварцу ≈ 11) лежать у вікні завжди. Усе, що почалось за перші
--settle секунд від увімкнення, — старт: у floor він не входить ні в середнє, ні в пік (пік після старту
показує скид чи пробудження посеред сну), у cycle — не цикл. CSV лишається повним.

E_cycle — енергія ОДНОГО циклу (повний SENSE→TX, RUNBOOK 3.2), а не вікна. Сплеск — суцільні семпли
зі струмом ≥ --wake-ua; кожен інтегрується окремо (V × ∫I dt), а сплеск, що торкається краю вікна,
неповний і не йде нікуди; E_cycle — середнє тих, що почались після старту.
⚠️ Цикл, що повторюється, дає лише армований WUT, а «повний SENSE→TX» — образ із TX
(передумови — рядок 3.2 RUNBOOK): без них повних циклів у вікні нуль за будь-якого --seconds. Поріг
задає оператор: вище за floor кроку 3.1 (на платі mini — замір «День плати mini» (4), RUNBOOK §6) і
нижче за струм активного ядра; тривалості сплесків друкуються, щоб розрізаний порогом цикл
(сплесків більше, ніж циклів у вікні) було видно.

Час семпла — його номер / 100 000 Гц (PPK2: «100k 4-byte samples per second», ppk2_api.py), тож
вісь часу правдива, лише доки бібліотека не губить семплів: скрипт бере PPK2_MP (фоновий потік;
README ppk2-api: «Regular version will struggle to get all samples») і звіряє, скільки семплів
прийшло за вікно, з поправкою на хвіст, який бібліотека не віддає (пачка 0.1 с). Недобір понад 5 %
— E_cycle не дається; floor тоді друкується з попередженням.

    03_power_profile.py --mode floor|cycle|recharge [--seconds N] [--settle S] [--out CSV [--force]] [--wake-ua µA]
    03_power_profile.py --mode cycle --wake-ua 1000 --simulate   # синтетика для пайплайна
    03_power_profile.py --self-check                             # розбиття на сплески й форма CSV

Код виходу: 0 = результат є (floor з недобором — теж 0, з попередженням) · 1 = нуль семплів (чи всі —
старт) або нуль повних циклів · 2 = аргументи (зокрема --seconds, не довші за --settle), --out уже є
(перезаписати — --force) чи не записався, ppk2-api чи PPK2 немає, порт зайнятий, recharge на залізі ·
3 = E_cycle не дається (недобір семплів).

Залежність: pip install ppk2-api  (https://pypi.org/project/ppk2-api/)
"""

from __future__ import annotations

import argparse
import contextlib
import csv
import io
import math
import resource
import sys
import tempfile
import time
from pathlib import Path
from unittest import mock

SAMPLE_HZ = 100_000  # PPK2: «100k 4-byte samples per second» (ppk2_api.py, буфер PPK_Fetch)
CHUNK_S = 0.1        # PPK2_MP віддає дані пачками buffer_chunk_seconds (дефолт 0.9.2), хвіст губиться
DROP_MAX = 0.05      # недобір семплів, за якого вісь часу (а з нею E) ще чесна
POWER_ON_DELAY_S = 0.2  # нулі до ввімкнення плати — щоб стартовий сплеск почався всередині вікна


def parse_args() -> argparse.Namespace:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--mode", choices=["floor", "cycle", "recharge"])
    p.add_argument("--seconds", type=int, default=60)
    p.add_argument("--settle", type=float, default=15.0,
                   help="секунд від увімкнення плати — її старт, не сон і не цикл (--simulate: 0)")
    p.add_argument("--voltage-mv", type=int, default=3300, help="source-meter напруга")
    p.add_argument("--wake-ua", type=float,
                   help="cycle: поріг сплеску, µA — вище за floor кроку 3.1, нижче за активне ядро")
    p.add_argument("--out", default=None, help="CSV (default: bench_<mode>_<ts>.csv)")
    p.add_argument("--force", action="store_true", help="перезаписати наявний --out")
    p.add_argument(
        "--simulate",
        action="store_true",
        help="синтетичний потік без заліза — перевірка CSV-пайплайна, ЧЕСНО позначено",
    )
    p.add_argument("--self-check", action="store_true")
    args = p.parse_args()
    if not args.self_check and args.mode is None:
        p.error("потрібен --mode (або --self-check)")
    if args.mode == "cycle" and not args.self_check and not (args.wake_ua and args.wake_ua > 0):
        p.error("--mode cycle: потрібен --wake-ua > 0 — поріг сплеску, µA (вище за floor кроку 3.1)")
    if args.simulate:
        args.settle = 0.0                          # синтетика старту не має
    elif args.mode in ("floor", "cycle") and args.seconds <= args.settle + POWER_ON_DELAY_S:
        p.error(f"--seconds {args.seconds} не довше за старт плати (--settle {args.settle:g}) — сну чи циклу у вікні немає")
    return args


def sample_simulated(mode: str, seconds: int):
    """Синтетика: floor ~300 нА + шум; cycle — пік TX; recharge — RC-крива."""
    dt = 0.01
    for i in range(int(seconds / dt)):
        t = i * dt
        if mode == "floor":
            ua = 0.3 + 0.05 * math.sin(t * 7.0)
        elif mode == "cycle":
            ua = 8000.0 if 0.2 < (t % 5.0) < 0.45 else 2.1  # TX-burst у циклі
        else:  # recharge: V наближається до 5.0 В експонентою (тут — струм заряду)
            ua = 15.0 * math.exp(-t / (seconds / 4.0))
        yield t, ua


def open_ppk2():
    """PPK2 на USB; немає його чи порт тримає інша програма — код 2, і CSV ще не відкрито."""
    try:
        from ppk2_api.ppk2_api import PPK2_MP  # type: ignore
    except ImportError:
        print("❌ ppk2-api не встановлено (pip install ppk2-api) — або --simulate")
        sys.exit(2)

    ports = PPK2_MP.list_devices()
    if not ports:
        print("❌ PPK2 не знайдено на USB")
        sys.exit(2)

    # list_devices: у PyPI 0.9.2 — голий порт, у master бібліотеки — (порт, серійник)
    port = ports[0][0] if isinstance(ports[0], tuple) else ports[0]
    try:
        return PPK2_MP(port)
    except OSError as e:  # SerialException — підклас OSError: порт тримає інша програма
        print(f"❌ порт PPK2 {port} не відкрився ({e}) — закрий nRF Connect Power Profiler чи інший скрипт")
        sys.exit(2)


def sample_ppk2(ppk2, args: argparse.Namespace, meta: dict):
    ppk2.get_modifiers()
    ppk2.use_source_meter()
    ppk2.set_source_voltage(args.voltage_mv)
    ppk2.start_measuring()  # спершу вимір, потім живлення — стартовий сплеск ляже у вікно цілком

    n = 0
    t0 = time.monotonic()
    powered = False
    try:
        while time.monotonic() - t0 < args.seconds:
            if not powered and time.monotonic() - t0 >= POWER_ON_DELAY_S:
                ppk2.toggle_DUT_power("ON")
                powered = True
            raw = ppk2.get_data()
            if raw != b"":
                got = ppk2.get_samples(raw)  # 0.9.2: (µA, цифрові канали); голий список — давніші версії
                for s in (got[0] if isinstance(got, tuple) else got):
                    yield n / SAMPLE_HZ, s
                    n += 1
            time.sleep(0.01)
    finally:
        meta["wall_s"] = time.monotonic() - t0
        ppk2.stop_measuring()
        ppk2.toggle_DUT_power("OFF")


STATS = {"n": 0, "t_last": 0.0, "sum": 0.0, "peak": 0.0, "start_n": 0, "start_sum": 0.0}


def write_csv(source, fh, tag: str, stats: dict, start_s: float = 0.0):
    """Семпли з source → CSV (кожен рядок несе джерело) і далі. stats: n і останній t — усього вікна; семпли до start_s — старт плати
    (кількість, сума), решта — sum · peak."""
    w = csv.writer(fh)
    w.writerow(["t_s", "current_uA", "source"])
    for t, ua in source:
        w.writerow([f"{t:.5f}", f"{ua:.3f}", tag])
        stats["n"] += 1
        stats["t_last"] = t
        if t < start_s:
            stats["start_n"] += 1
            stats["start_sum"] += ua
        else:
            stats["sum"] += ua
            stats["peak"] = max(stats["peak"], ua)
        yield t, ua


def split_bursts(samples, wake_ua: float) -> list[tuple[float, float, float]]:
    """(t_s, µA) по порядку → (заряд мкКл, тривалість с, початок с) кожного ПОВНОГО сплеску.

    Сплеск — суцільні семпли з I ≥ wake_ua; семпл вносить I × (t − t попереднього). Сплеск, що
    почався з першого семпла вікна або не скінчився до останнього, неповний і не віддається."""
    bursts: list[tuple[float, float, float]] = []
    q = None        # заряд відкритого сплеску; None — сплеску немає
    whole = False   # відкритий сплеск почався всередині вікна
    t_start = 0.0
    prev_t = None
    for t, ua in samples:
        dt = 0.0 if prev_t is None else t - prev_t
        if ua >= wake_ua:
            if q is None:
                q, whole, t_start = 0.0, prev_t is not None, t
            q += ua * dt
        elif q is not None:
            if whole:
                bursts.append((q, t - t_start, t_start))
            q = None
        prev_t = t
    return bursts


class FakePpk2:
    """PPK2 і плата на ньому у підставному часі: 1 кГц замість 100, щоб хвилина виміру тривала мить."""
    now, load = 0.0, staticmethod(lambda t: 0.0)

    def __init__(self, _port):
        self.on, self.seen = None, FakePpk2.now

    @staticmethod
    def list_devices():
        return ["port"]

    def toggle_DUT_power(self, state):
        self.on = FakePpk2.now if state == "ON" else None

    def get_data(self):
        a, self.seen = self.seen, FakePpk2.now
        return [a + k / SAMPLE_HZ for k in range(round((self.seen - a) * SAMPLE_HZ))] or b""

    def get_samples(self, ts):
        return [0.0 if self.on is None or t < self.on else self.load(t - self.on) for t in ts], []

    get_modifiers = use_source_meter = set_source_voltage = start_measuring = stop_measuring = lambda self, *_: None


def bench_day(load, *argv: str) -> tuple[int, str]:
    """main() на підставному PPK2; load(с від увімкнення) → мкА плати, None — PPK2 не видно."""
    def sleep(s):
        FakePpk2.now += s
    clock = mock.Mock(monotonic=lambda: FakePpk2.now, sleep=sleep, time=time.time)
    api = {"ppk2_api": mock.Mock(), "ppk2_api.ppk2_api": mock.Mock(PPK2_MP=FakePpk2)}
    with mock.patch.dict(sys.modules, api), mock.patch.dict(globals(), time=clock, SAMPLE_HZ=1000), \
            mock.patch.object(FakePpk2, "load", staticmethod(load)), mock.patch.object(sys, "argv", ["03", *argv]), \
            mock.patch.object(FakePpk2, "list_devices", lambda: ["port"] if load else []), \
            contextlib.redirect_stdout(io.StringIO()) as said, contextlib.redirect_stderr(said):
        try:
            return main(), said.getvalue()
        except SystemExit as e:
            return e.code, said.getvalue()


def self_check() -> int:
    b = split_bursts(sample_simulated("cycle", 12), 1000.0)
    assert len(b) == 3, b  # сплески о 0.2 · 5.2 · 10.2 с — усі всередині вікна
    for q, dur, _ in b:  # 8 мА × ≈ 0.25 с × 3.3 В ≈ 6.6 мДж
        assert 6.0 < 3.3 * q / 1000 < 7.0 and 0.2 < dur < 0.3, (q, dur)
    edge = [(0.0, 5e3), (0.01, 5e3), (0.02, 1.0), (0.03, 5e3), (0.04, 1.0), (0.05, 5e3)]
    got = split_bursts(edge, 1000.0)  # перший — з краю вікна, останній — не скінчився
    assert len(got) == 1 and abs(got[0][0] - 50.0) < 1e-6 and abs(got[0][1] - 0.01) < 1e-9, got
    assert split_bursts(sample_simulated("floor", 2), 1000.0) == []
    buf, stats = io.StringIO(), dict(STATS)
    for _ in write_csv(sample_simulated("cycle", 1), buf, "simulated", stats):
        pass
    rows = list(csv.reader(io.StringIO(buf.getvalue())))
    assert rows[0] == ["t_s", "current_uA", "source"] and len(rows) == stats["n"] + 1
    assert {len(r) for r in rows} == {3} and rows[1][2] == "simulated"
    def board(t: float, wut_s: float = 0.0) -> float:
        """Кидок заряду конденсаторів · скид · 5.3 с бута й вікна консолі · сон 67 мкА; wut_s — пробудження раз на стільки секунд."""
        woke = wut_s and t > 6 and t % wut_s < 0.5
        return 300e3 if t < 0.005 else 500.0 if t < 0.02 else 4000.0 if t < 5.3 else 20e3 if woke else 67.0

    null = ("--out", "/dev/null", "--force")
    rc, said = bench_day(board, *null, "--mode", "floor")
    assert rc == 0 and "mean=67.000 µA peak=67.0 µA" in said and "старт плати: у середньому" in said, (rc, said)
    rc, said = bench_day(board, *null, "--mode", "cycle", "--wake-ua", "1000")          # WUT не армовано: старт — не цикл
    assert rc == 1 and "жодного повного циклу" in said and "сплесків 2 — не цикл" in said, (rc, said)
    rc, said = bench_day(lambda t: board(t, 25.0), *null, "--mode", "cycle", "--wake-ua", "1000", "--seconds", "80")
    assert rc == 0 and "E_cycle ≈ 33.0" in said and "повних циклів 3" in said, (rc, said)      # 20 мА × 0.5 с × 3.3 В
    assert "E вікна ≈ 112.9" in said, said                                    # три цикли й сон 67 мкА за 64.8 с — без старту
    assert bench_day(board, *null, "--mode", "floor", "--seconds", "15")[0] == 2                       # самий старт — відмова до виміру
    # повтор під тим самим імʼям виміру не стирає, а без PPK2 — і з --force; порожнього файла не лишається
    with tempfile.TemporaryDirectory() as tmp:
        kept, fresh = Path(tmp) / "floor.csv", Path(tmp) / "new.csv"
        kept.write_text("учорашній вимір\n")
        rc, said = bench_day(board, "--mode", "floor", "--out", str(kept))
        assert rc == 2 and "--force" in said and kept.read_text() == "учорашній вимір\n", (rc, said)
        for more in ((str(fresh),), (str(kept), "--force")):                    # PPK2 не видно
            assert bench_day(None, "--mode", "floor", "--out", *more)[0] == 2
        assert kept.read_text() == "учорашній вимір\n" and not fresh.exists()
        assert bench_day(board, "--mode", "floor", "--out", str(kept), "--force")[0] == 0 and len(kept.read_text()) > 1e6
        # теки немає · диск повний: рядок і код 2, а не трейсбек із кодом «нуль семплів»
        soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
        for out, disk, why in ((Path(tmp) / "теки немає" / "x.csv", soft, "No such file"), (fresh, 10**5, "File too large")):
            resource.setrlimit(resource.RLIMIT_FSIZE, (disk, hard))
            try:
                rc, said = bench_day(board, "--mode", "floor", "--out", str(out))
            finally:
                resource.setrlimit(resource.RLIMIT_FSIZE, (soft, hard))
            assert rc == 2 and why in said, (rc, said)
    print("✅ self-check: сплески (повні · з країв · жодного · тривалість), старт плати окремо від сну й циклів, форма CSV, наявний файл цілий")
    return 0


RECHARGE_REFUSAL = """\
❌ --mode recharge на залізі не міряє криву перезаряду: у source-режимі PPK2 сам живить
   плату фіксованою напругою (--voltage-mv), тож EDLC не перезаряджається зовсім, а CSV
   несе лише струм. Потрібне джерело, що емулює EBFC (V_OC + послідовний R_int),
   і лог напруги VSTOR — або delta_t з кадрів, коли оживе RTC (00_07 FW.49).
   Синтетика для перевірки CSV-пайплайна: --simulate."""


def mj(v: float, q_uc: float) -> float:
    return v * q_uc / 1000  # В × мкКл = мкДж → мДж


def main() -> int:
    args = parse_args()
    if args.self_check:
        return self_check()
    if args.mode == "recharge" and not args.simulate:
        print(RECHARGE_REFUSAL)
        return 2
    out = args.out or f"bench_{args.mode}_{int(time.time())}.csv"
    if Path(out).exists() and not args.force:
        print(f"❌ {out} уже є — інше --out або --force")
        return 2
    meta: dict = {}
    source = sample_simulated(args.mode, args.seconds) if args.simulate else sample_ppk2(open_ppk2(), args, meta)
    stats, start_s = dict(STATS), args.settle and POWER_ON_DELAY_S + args.settle

    try:  # Ctrl-C поза кадром генератора інакше лишив би живим потік PPK2_MP і плату під живленням
        with open(out, "w", newline="") as fh:
            rows = write_csv(source, fh, "simulated" if args.simulate else "ppk2", stats, start_s)
            if args.mode == "cycle":
                bursts = split_bursts(rows, args.wake_ua)
            else:
                for _ in rows:
                    pass
    except OSError as e:  # теки немає · диск повний: хвилина виміру — ≈ 130 МБ
        print(f"❌ вимір не записано: {type(e).__name__}: {e}")
        return 2
    finally:
        source.close()

    n = stats["n"]
    if n == 0:
        print("❌ нуль семплів")
        return 1
    if n == stats["start_n"]:
        print(f"❌ самий старт плати: семплів після перших {start_s:g} с немає")
        return 1
    mean_ua = stats["sum"] / (n - stats["start_n"])
    print(f"✅ {out}: n={n} mean={mean_ua:.3f} µA peak={stats['peak']:.1f} µA "
          f"{'[SIMULATED — не bench-дані]' if args.simulate else f'— після старту плати (перші {start_s:g} с)'}")
    if stats["start_n"]:
        print(f"   старт плати: у середньому {stats['start_sum'] / stats['start_n']:.1f} µA за {start_s:g} с — у число вище не входить")
    if not args.simulate:
        expected = max(meta["wall_s"] - CHUNK_S, 0.0) * SAMPLE_HZ
        deficit = 1 - n / expected if expected else 1.0
        if deficit > DROP_MAX:
            print(f"⚠️  прийшло {n} семплів із ≈ {expected:.0f} за {meta['wall_s']:.1f} с (недобір {deficit:.0%}): "
                  "вісь часу стиснута, енергії занижені; середній струм — лише за умови рівномірних втрат")
            if args.mode == "cycle":
                print("❌ E_cycle не дається — повтор: PPK2 напряму в порт ноутбука (без хаба), закрити "
                      "важкі програми; CSV лишається сирим")
                return 3
    if args.mode != "cycle":
        return 0

    v = args.voltage_mv / 1000.0
    print(f"   E вікна ≈ {v * mean_ua * (stats['t_last'] - start_s) / 1000:.2f} мДж за {stats['t_last'] - start_s:.2f} с після старту — "
          "сон і сплески разом, не E_cycle")
    begun, cycles = ([b for b in bursts if (b[2] < start_s) is early] for early in (True, False))
    if begun:
        print(f"   старт плати ≈ {mj(v, sum(q for q, *_ in begun)):.3f} мДж за {sum(d for _, d, _ in begun) * 1000:.0f} мс понад порогом, "
              f"сплесків {len(begun)} — не цикл")
    if not cycles:
        print(f"❌ жодного повного циклу ≥ {args.wake_ua:g} µA після старту: цикл, що повторюється, дає лише "
              "армований WUT (передумови — рядок 3.2 RUNBOOK); є WUT — подовж --seconds, щоб вікно "
              "вмістило цикл цілком, або звір поріг із floor кроку 3.1")
        return 1
    e = [mj(v, q) for q, *_ in cycles]
    ms = [d * 1000 for _, d, _ in cycles]
    print(f"   E_cycle ≈ {sum(e) / len(e):.3f} мДж (повних циклів {len(e)}: мін {min(e):.3f} · макс {max(e):.3f}; "
          f"тривалість {min(ms):.0f}…{max(ms):.0f} мс; поріг {args.wake_ua:g} µA) — порівняти з 02_03 §9.4 і §9.6")
    return 0


if __name__ == "__main__":
    sys.exit(main())
