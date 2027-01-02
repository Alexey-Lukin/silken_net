#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""07_ktr_stand.py — [bench:ktr-home] домашній стенд датчика пілота П3 (FW.70 · HW.54).

Шле консолі логера `M` раз на --interval секунд і пише кожен рядок `#M,…` у CSV поруч із
часом Mac і номером ВІКНА консолі. Плата без ключів після вікна (≤ 10 хв) скидається й
відкриває нове з банером `#S,…` — звідси колонка `segment`, і роздільність рахується ВСЕРЕДИНІ
вікон (⚖️, аркуш §1 А). АЦП калібрується перед кожним `M`, як на дереві перед кожним виміром
(Logger_Measure у soldier/main.c), тож крок нуля від калібрування лежить у цій σ. Нове вікно
чекає першого байта лише 5 с — тож на банер скрипт шле `M` одразу. Процедура, підключення й
прохід — docs/protocols/hardware/ktr_home_stand_sheet.md.

    07_ktr_stand.py --plan
    caffeinate -i python3 firmware/scripts/bench/07_ktr_stand.py --port /dev/cu.usbserial-XXX --interval 10 --minutes 60 --out noise.csv
    … --interval 2 --count 5 --out step_0.5_туди.csv         # caffeinate -i: на батареї Mac інакше засинає за кілька хвилин
    … --interval 2 --count 45 --compare tree_set_2.csv --out visit_<дата>.csv     # візит: чи дроти ті самі, що в день монтажу

Підсумок у кінці (і на Ctrl-C): рядки, рядки з кодом ≠ 0, вікна, середнє показу й σ ВСЕРЕДИНІ
вікон після віднімання тренду кожного (присуд founder-а 2026-11-26, аркуш §1 А) — у відліках, поруч 2σ у мкм за масштабом
продавця; офіційний масштаб дає прохід під індикатором (аркуш §3 крок 3: головка штовхає шток, зсув міряє індикатор 1МИГЦ).
✅ — лише коли рядки є і всі з кодом 0: час, що минув, сам нічого не доводить. Чи пройшов датчик, каже аркуш, не галочка.

Код виходу: 0 — рядки є (✅ чи ⚠️) · 1 — аргументи, файл чи порт, прогін не почався · 2 — образ не знає `M` чи старіший за скрипт · 3 — рядків бракує
чи порівняти нема чим · 4 — дроти не ті самі · 5 — порт зник чи CSV не записався посеред прогону: підсумок — за тим, що
прийшло · 130 — Ctrl-C.

--compare (без --port — двох готових файлів) судить дроти, не стовбур: збудження й розмах вибірок проти файла дня монтажу, крок показу за прогін,
скид плати, календар і температуру; код 4 — не ті самі. Чи ворушив хтось кабель, скрипт не знає. Стелі: зайвий опір у «землі»
датчика малює ріст, а збудження піднімає мало: до ≈ 40 Ом (≈ 0.2 мм за штока посередині, доріжка 1 кОм) межа мовчить, і видно їх
лише кроком. Обірваний зовсім плата називає сама (код −4), контакт, що мигає, — теж (код −5), а мокрий обрив, до десятків кОм, може не показати нічого.

Залежність: pyserial — RUNBOOK §0, рядок «Python» (Python 3.9 теж — пряму рахує сам скрипт)
Суха репетиція циклу проти консолі образу: `make -C firmware/test ktr_stand`
(firmware/test/ktr_stand_parity.py) — без плати й без pyserial; самотест порівняння — --selftest, у тій самій цілі.
"""

from __future__ import annotations

import argparse
import contextlib
import csv
import io
import math
import statistics
import subprocess
import sys
import tempfile
import time
from pathlib import Path

FIELDS = ("host_unix", "segment", "board_s", "reading", "rc", "exc_sum", "wiper_sum", "t_centi", "exc_lo", "exc_hi", "wiper_lo", "wiper_hi")
SILENCE_S = 20.0   # стільки без жодного `#M` — підказати RST (плата з ключами закриває консоль)
SELLER_UM = 10_000 / 65_520   # мкм на відлік: 10 мм ходу на всю доріжку — слова продавця, не вимір
CAL0 = 946684800              # 2000-01-01: звідси йде календар плати після втрати живлення
# --compare, `[вибір]` машини 2026-12-24, на дереві не звірено. Збудження — R / (R + 330 + ключ): тепло дає до ≈ 0.9 % (оцінка на
# 40 К, звірити з m_cold.csv, коробка §6), −2 % — це ≈ 28 зайвих Ом у дроті «D0», показу вони не зсувають. Вгору межа вужча: росте
# збудження від опору в «землі», а він повзе в показ, як ріст: +1 % — ≈ 40 Ом. Крок: та сама межа, що в проби «натиснув —
# відпустив» аркуша рами (≈ 20 мкм); шум на межі проходу стенда дає 3σ різниці ≈ 70, 1 Ом у «землі» — 30–60. Гнеться й рама: 7 мкм
# на 1 Н уздовж штока (аркуш рами §3), а вниз за кабель біля датчика — 70–95 відліків на кожні 100 г (та сама формула, плече більше),
# тож напевно «дріт» — лише понад 1000.
EXC_TOL, EXC_RISE, STEP_MAX = 0.02, 0.01, 130
OPEN, FLICKER = -4, -5             # firmware/common/pot_dendro.h — POT_ERR_OPEN: обірвано дріт · POT_ERR_FLICKER: контакт мигає
# Розмах вибірок в одному вимірі, відліки АЦП. SPREAD_MAX — межа, з якою зібрано прошивку (дзеркало POT_DENDRO_SPREAD_MAX): після
# години шуму міняти її там і тут. Правило, за яким її виводять, — `[вибір]` машини, записаний ДО першої години, і від неї воно не
# залежить: учетверо більше за розмах спокійного датчика, не нижче 64 і не вище 512. На залізі не звірено.
SPREAD_MAX = 512
RULE_TIMES, RULE_MIN, RULE_MAX = 4, 64, 512
SPREAD_ROWS = 330                  # з меншого числа рядків межі не виводити: година — ≈ 355, п'ять хвилин щосекунди — до 300

PLAN = """\
— план домашнього стенда KTR (аркуш docs/protocols/hardware/ktr_home_stand_sheet.md) —
1. Плата mini БЕЗ ключів, образ логера soldier_lora_e5 (RUNBOOK 2.1 з цим таргетом — не самотест і не збірка з циклом запису),
   антена чи 50 Ом на SMA — до живлення, живлення USB-C; FT232BL навхрест: його RX → TX2, TX → RX2 (J1-13/14), GND → GND, VCC вільний;
   у Mac — FT232BL першим, USB-C плати за ним; виймати навпаки (RUNBOOK §6, «День плати mini»).
2. Датчик: коричневий → резистор 330 Ом → D0 (PA0, J1-17), і другим дротом коричневий → A4 (PB4, J1-21) прямо;
   чорний (повзунок, НЕ земля) → A3 (PB3, J1-20); синій → GND.
3. Фіксатор: головка, корпус датчика й стебло індикатора в одній оправі, шток горизонтально, прапорець звисає донизу;
   стебло — легко, «натиснути й відпустити» (аркуш §2, блок «Фіксатор на три тіла», п. 3);
   натяг індикатора 0.4–0.6 мм — на упорі повного висуву; індикатор — біля стенда ≥ 3 год (аркуш §3 крок 0).
4. Нуль ланцюга: --interval 1 --minutes 5 --out zero.csv, тоді RST — код 0, показ біжить за штоком на всьому ході (аркуш §3 крок 1).
5. Година шуму:   caffeinate -i python3 firmware/scripts/bench/07_ktr_stand.py --port <порт> --interval 10 --minutes 60 --out noise.csv
   (кришки Mac не закривати; показ індикатора — на початку й наприкінці)
   Проба обриву — раз; якщо після години кроку нуль її не було, то тут, доки ніщо не зрушено. Дроти чіпати лише без USB,
   по одному, попередній — назад: чорний датчика — open_A3.csv; дріт на A4, у порожній ряд макетки, — open_A4.csv; синій датчика —
   open_GND.csv; коричневий датчика — open_top.csv; усі на місці — back.csv. Щоразу --interval 1 --count 20; в усіх open_…
   кожен рядок — код −4, у back — 0 (аркуш §3, «Проба обриву»)
6. Прохід під індикатором, на кожній точці: --interval 2 --count 5 --out step_<точка>_<туди|назад>.csv
   (сходинки — stair_<n>_<туди|назад>.csv, замикання — close.csv: імена — аркуш §3 крок 3)
   (показ індикатора — у журнал сеансу поруч з іменем CSV; перевірки петлі — аркуш §3 крок 3 (г))
7. Морозилка — при прийманні коробки логера (pilot_logger_box_sheet §6, крок 4), без індикатора, плита — у закритому пакеті;
   тричі: --interval 2 --count 20 --out m_room.csv · m_night.csv · m_cold.csv
8. Візит до дерева, коли раму вже поміряно (`08_logger_readout.py --plan`, п. 3): --interval 2 --count 45 --compare tree_set_2.csv
   --out visit_<дата>.csv і кнопка на шнурі. Перші 10 с не чіпати, тоді по 20 с легко ворушити кабель біля датчика, біля затиску й
   біля коробки. Усі рядки з ✅ — дроти ті самі; ⚠️ — що робити, каже сам рядок. tree_set_2.csv — файл другого виїзду, знятий,
   коли скоби вже затягнуто (аркуш рами §4, крок 8): берегти весь сезон.
"""


def parse_m(line: str) -> dict | None:
    """«#M,<секунди>,<показ|NA>,<код>,<збудження>,<повзунок>,<°C×100|NA>,<краї вибірок: збудження, повзунок>» → поля; інакше None."""
    p = line.strip().split(",")
    if len(p) != 11 or p[0] != "#M":
        return None
    try:
        return {
            "board_s": int(p[1]),
            "reading": None if p[2] == "NA" else int(p[2]),
            "rc": int(p[3]),
            "exc_sum": int(p[4]),
            "wiper_sum": int(p[5]),
            "t_centi": None if p[6] == "NA" else int(p[6]),
            **{k: int(p[7 + n]) for n, k in enumerate(FIELDS[-4:])},
        }
    except ValueError:
        return None


def good(r: dict) -> bool:
    return r["rc"] == 0 and r["reading"] is not None


def spreads(rows: list[dict]) -> list[int]:
    """Розмах вибірок кожного виміру, відліки АЦП: збудження чи повзунок, хто більший."""
    return [max(r["exc_hi"] - r["exc_lo"], r["wiper_hi"] - r["wiper_lo"]) for r in rows]


def spread_limit(calm: float) -> int:
    """Межа розмаху за розмахом спокійного датчика."""
    return round(min(RULE_MAX, max(RULE_MIN, RULE_TIMES * calm)))


def detrended_sigma(rows: list[dict]) -> float | None:
    """σ показу всередині вікон: у кожному вікні (≥ 3 добрих рядки) віднімається власна пряма
    показ ↔ час Mac, залишки зводяться разом (ступенів свободи — рядки мінус 2 на вікно)."""
    ss, dof = 0.0, 0
    for seg in sorted({r["segment"] for r in rows}):
        pts = [(r["host_unix"], r["reading"]) for r in rows if r["segment"] == seg and good(r)]
        if len(pts) < 3:
            continue
        mx = statistics.fmean(p[0] for p in pts)
        my = statistics.fmean(p[1] for p in pts)
        sxx = sum((x - mx) ** 2 for x, _ in pts)
        if sxx == 0:
            continue
        slope = sum((x - mx) * (y - my) for x, y in pts) / sxx   # пряма найменших квадратів
        ss += sum((y - my - slope * (x - mx)) ** 2 for x, y in pts)
        dof += len(pts) - 2
    return math.sqrt(ss / dof) if dof > 0 else None


def summary(rows: list[dict]) -> str:
    vals = [r["reading"] for r in rows if good(r)]
    temps = [r["t_centi"] for r in rows if r["t_centi"] is not None]
    out = [f"рядків {len(rows)}, із кодом ≠ 0: {len(rows) - len(vals)}, вікон {len({r['segment'] for r in rows})}"]
    if cut := sum(r["rc"] == OPEN for r in rows):
        out.append(f"обрив дроту датчика (код −4) — рядків {cut}")
    if flick := sum(r["rc"] == FLICKER for r in rows):
        out.append(f"контакт мигав, або шток саме рухали (код −5) — рядків {flick}, розмах вибірок у них — до "
                   f"{max(spreads([r for r in rows if r['rc'] == FLICKER]))}")
    if vals:
        out.append(f"середнє показу {statistics.fmean(vals):.1f}")
    s = detrended_sigma(rows)
    if s is not None:
        out.append(f"σ всередині вікон після тренду {s:.2f} відліків, 2σ ≈ {2 * s * SELLER_UM:.1f} мкм за масштабом продавця "
                   "(межа А — 5, судить масштаб кроку 3)")
    fine = [r for r in rows if good(r)]
    if fine:
        most = max(spreads(fine))
        out.append(f"розмах вибірок в одному вимірі — до {most} відліків АЦП (код −5 — понад {SPREAD_MAX})"
                   + (f", межа для останньої прошивки — {spread_limit(most)}" if len(fine) >= SPREAD_ROWS else ""))
    if temps:
        out.append(f"температура {min(temps) / 100:.2f}…{max(temps) / 100:.2f} °C")
    return "; ".join(out)


def load(path: str) -> list[dict]:
    """CSV цього скрипта → рядки, як у памʼяті. Скрипт пише рядок цілим, тож файл без кінця рядка обрізано: останній — повз рахунок."""
    text = Path(path).read_text()
    if not text.endswith("\n"):
        text = text[:text.rfind("\n") + 1]
        print(f"— {path}: останній рядок недописано, його не враховано")
    return [{k: None if r[k] == "NA" else float(r[k]) if k == "host_unix" else int(r[k]) for k in FIELDS} for r in csv.DictReader(text.splitlines())]


def compare(ref: list[dict], now: list[dict]) -> tuple[list[str], int]:
    """Прогін на візиті проти файла дня монтажу → (рядки, код: 0 — дроти ті самі · 3 — порівняти нема чим · 4 — ні)."""
    base, fine = [r["exc_sum"] for r in ref if good(r)], [r for r in now if good(r)]
    cut = sum(r["rc"] == OPEN for r in now)
    if cut:
        return [f"⚠️  обрив дроту датчика (код −4) — рядків {cut} із {len(now)}: чорний, коричневий, синій чи дріт на «A3» або «A4» — оглянути пайку й "
                "кабель, повторити; решту не судити"], 4
    flick = sum(r["rc"] == FLICKER for r in now)
    wink = [f"⚠️  контакт датчика мигає (код −5) — рядків {flick} із {len(now)}: дріт там, де ворушив (або шток саме зрушили — "
            "повторити, не торкаючись його); оглянути пайку й кабель, годину записати"] if flick else []
    if wink and (not base or len(fine) < 2):
        return wink, 4
    if not base or len(fine) < 2:
        return ["❌ порівняти нема чим: у файлі дня монтажу чи в цьому прогоні бракує рядків із кодом 0"], 3
    usual = statistics.median(base)
    worst = max((r["exc_sum"] for r in fine), key=lambda e: max((e - usual) / EXC_RISE, (usual - e) / EXC_TOL))
    # зайва «земля» як частка доріжки: резистор і ключ зверху ті самі, тож R/(R + верх) дає її без їхніх номіналів
    top = 256 * 4095
    extra = worst / (top - worst) * (top - usual) / usual - 1 if worst < top else math.inf
    crept = extra * (65_520 - statistics.median(r["reading"] for r in fine)) * SELLER_UM if extra < 1 else None      # None — обрив
    step = max(abs(fine[n]["reading"] - fine[n - 1]["reading"]) for n in range(1, len(fine)))
    windows, cold = len({r["segment"] for r in now}), sum(r["t_centi"] is None for r in now)
    zeroed = min(r["board_s"] for r in now) < CAL0 + 3600      # від нуля минуло менш як годину: живлення зникало щойно
    checks = (
        (-EXC_TOL * usual <= worst - usual <= EXC_RISE * usual,
         f"збудження проти дня монтажу: {(worst / usual - 1) * 100:+.1f} % (межа −{EXC_TOL * 100:.0f}…+{EXC_RISE * 100:.0f} %)",
         "обрив у «землі» датчика (синій дріт, GND) чи в «A4»: показ — не стовбур; оглянути пайку й кабель, повторити" if crept is None else
         f"опір у «землі» датчика (синій дріт, GND): показ через нього більший на ≈ {crept:.0f} мкм за масштабом продавця, і це не "
         "стовбур; оглянути пайку й кабель, повторити, число записати" if worst > usual else
         "контакт у дроті «D0» чи «A4»: оглянути пайку й кабель, повторити"),
        # медіана, а не найбільший: у файлі дня монтажу датчик ще сунуть, і один рухомий рядок зробив би перевірку сліпою
        ((most := max(spreads(fine))) <= (edge := spread_limit(statistics.median(spreads([r for r in ref if good(r)])))),
         f"розмах вибірок в одному вимірі: {most} відліків АЦП (межа {edge} — за днем монтажу)",
         "контакт мигає коротко, код ще 0, а показ уже зсунуто: дріт там, де ворушив; оглянути пайку й кабель, повторити"),
        (step <= STEP_MAX, f"найбільший крок показу за прогін: {step} відліків (межа {STEP_MAX})",
         "понад 1000 — дріт там, де ворушив; менше — повторити, другою рукою тримаючи кабель біля корпусу датчика: стрибок лишився — "
         "дріт, зник — гнулась рама; показ не вернувся — зачеплено раму. Годину записати"),
        (len(fine) == len(now), f"рядків із кодом ≠ 0: {len(now) - len(fine)}", "коди — таблиця в ktr_home_stand_sheet §3, крок 1"),
        (windows == 1, f"вікон консолі за прогін: {windows}",
         "плата стартувала знову: кнопку натиснуто двічі — повторити; ні — відходить живлення чи жила кнопки там, де ворушив"),
        (not zeroed, f"календар плати: {'щойно почався з нуля' if zeroed else 'іде'}",
         "живлення зникало: щойно міняли елемент — так і має бути; ні — контакт тримача, «+» чи «−»: знайти, годину записати, і ще один "
         "capture не раніше ніж за 45 хв"),
        (not cold or all(r["t_centi"] is None for r in ref), f"рядків без температури: {cold}",
         "у день монтажу вона була: дріт датчика температури — оглянути, повторити"))
    lines = [f"✅ {said}" if ok else f"⚠️  {said} — {do}" for ok, said, do in checks]
    if wink:                                     # решту, крім збудження й живлення, мигання могло зіпсувати
        return wink + lines[:1] + [x for x in lines[4:6] if x.startswith("⚠️")], 4
    return lines, 0 if all(ok for ok, _, _ in checks) else 4


def outcome(rc: int, rows: list[dict]) -> tuple[str, int]:
    """(позначка, код виходу). Німа плата теж «дочекалась» кінця часу — без доброго рядка це не успіх."""
    if rc == 0 and not any(map(good, rows)):
        rc = 3
    return ("✅" if rc == 0 and all(map(good, rows)) else "⚠️ "), rc


def run(ser, writer, fh, args, rows: list[dict]) -> int:
    start = time.time()
    stop_at = start + args.minutes * 60.0 if args.minutes is not None else None
    count_deadline = start + max(60.0, 3.0 * args.interval * args.count) if args.count else None
    segment, next_send, last_m, warned, buf, stray = 0, 0.0, start, False, b"", False
    while True:
        now = time.time()
        if args.count is not None and sum(good(r) for r in rows) >= args.count:
            return 0
        if stop_at is not None and now >= stop_at:
            return 0
        if count_deadline is not None and now >= count_deadline:
            print(f"❌ за {count_deadline - start:.0f} с не набралось {args.count} рядків із кодом 0")
            return 3
        if now >= next_send:
            ser.write(b"M\n")
            next_send = now + args.interval
        if not warned and now - last_m > max(SILENCE_S, 2.5 * args.interval):
            print("⚠️  плата мовчить — натисни RST, на дереві — кнопку на сервісному шнурі (плата з ключами чи з циклом "
                  "запису після вікна консоль закриває); двічі не допомогло, "
                  "а перед цим стирали сторінки через SWD — зніми живлення повністю. ⛔ На дереві живлення НЕ знімати: "
                  "воно скидає календар логера")
            warned = True
        buf += ser.read(256)
        while b"\n" in buf:
            raw, buf = buf.split(b"\n", 1)
            line = raw.decode("ascii", "replace").strip()
            if "#S," in line:            # перед банером буває сміття від скиду
                segment += 1             # нове вікно: новий старт
                next_send = 0.0          # перший байт — протягом 5 с
                print(f"— вікно {segment}: {line[line.find('#S,'):]}")
                continue
            if line == "?" and not stray:
                stray = True             # один «?» — збійний байт на лінії; другий поспіль без `#M` — прошивка
                continue
            if line.startswith("ERR,M") or line == "?":
                print(f"❌ плата відповіла «{line}» на M — образ без датчика чи старіший за команду M: "
                      "проший soldier_lora_e5 із цього дерева")
                return 2
            if line.startswith("#M,") and line.count(",") == 6 and not rows:      # згодом — то шнур загубив коми
                print(f"❌ плата відповіла «{line}» — без країв вибірок: образ старіший за цей скрипт, проший soldier_lora_e5 із цього дерева")
                return 2
            m = parse_m(line)
            if m is None:
                continue
            last_m, warned, stray = time.time(), False, False
            m["host_unix"], m["segment"] = last_m, segment
            rows.append(m)
            writer.writerow([f"{last_m:.3f}" if k == "host_unix" else ("NA" if m[k] is None else m[k])
                             for k in FIELDS])
            fh.flush()
            print(line)


def selftest() -> int:
    """--compare: межі збудження, розмаху й кроку з обох боків, контакт, що мигає, правило межі розмаху, збійний рядок, скид, календар, температура, порожній і обрізаний файл, CSV туди й назад."""
    def rows(*pairs: tuple) -> list[dict]:
        return [{"host_unix": n + 0.5, "segment": 1, "board_s": CAL0 + 86400 + n, "reading": v, "rc": -2 if v is None else 0, "exc_sum": e,
                 "wiper_sum": 1, "t_centi": 512, "exc_lo": 3000, "exc_hi": 3012, "wiper_lo": 900, "wiper_hi": 910} for n, (v, e) in enumerate(pairs)]

    ref = rows((30000, 780000), (9000, 780100), (30000, 779900), (None, 0))    # у день монтажу датчик ще сунуть: показ скаче
    calm = [(31000 + n % 3, 781000 - 200 * (n % 2)) for n in range(15)]
    for more, code, says in (([], 0, "✅ збудження проти дня монтажу: +0.1 %"), ([], 0, "✅ найбільший крок показу за прогін: 2 відліків"),
                             ([(31000, 764400)], 0, "-2.0 %"), ([(31000, 764399)], 4, "«D0»"), ([(31000, 787800)], 0, "+1.0 %"),
                             ([(31000, 787801)], 4, "опір у «землі»"), ([(31000, 787801), (31000, 770000)], 4, "опір у «землі»"),
                             ([(31132, 781000)], 0, " 130 відліків"), ([(31133, 781000)], 4, "⚠️  найбільший крок"),
                             ([(None, 0)], 4, "⚠️  рядків із кодом ≠ 0: 1")):
        out, got = compare(ref, rows(*calm, *more))
        assert got == code and any(says in x for x in out) and sum("⚠️" in x for x in out) == (code == 4), (more, code, says, out)
    torn = rows(*calm, (None, 0))
    torn[-1]["rc"] = -4                            # і один рядок з обривом — уже вирок: дріт відходить, коли його ворушать
    for now in (torn, torn[-1:]):
        out, got = compare(ref, now)
        assert got == 4 and len(out) == 1 and f"рядків 1 із {len(now)}" in out[0] and "обрив дроту датчика (код −4) — рядків 1" in summary(now), out
    assert compare(rows((None, 0)), rows(*calm))[1] == compare(ref, rows((31000, 781000)))[1] == 3
    # мигання: розмах дня монтажу 12 → межа 64; один рядок понад неї — вирок, хоч показ і збудження ті самі; код −5 — теж, хоч добрих рядків немає
    for lo, hi, code in (("wiper_lo", 910 - 64, 0), ("wiper_lo", 910 - 65, 4), ("exc_hi", 3000 + 64, 0), ("exc_hi", 3000 + 65, 4)):
        now = rows(*calm)
        now[7][lo] = hi
        out, got = compare(ref, now)
        assert got == code and sum("⚠️" in x for x in out) == (code == 4) and any("розмах вибірок" in x for x in out), (lo, hi, out)
    moved = [dict(r, wiper_hi=900 + 400) if n == 0 else r for n, r in enumerate(ref)]       # у день монтажу один рядок знято на ходу
    assert compare(moved, [dict(r, wiper_hi=900 + 300) if n == 7 else r for n, r in enumerate(rows(*calm))])[1] == 4
    wink = rows(*calm, (None, 90000))              # сума рядка, що мигнув, збудження не судить, а саме збудження друкується: морозу не повторити
    wink[-1].update(rc=FLICKER, wiper_hi=4095)
    for now, more in ((wink, ["✅ збудження проти дня монтажу: +0.1 %"]), (wink[-1:], []),
                      ([dict(r, board_s=CAL0 + 5 + n) for n, r in enumerate(wink)], ["✅ збудження", "⚠️  календар плати: щойно"])):
        out, got = compare(ref, now)
        assert got == 4 and len(out) == 1 + len(more) and "мигає (код −5) — рядків 1" in out[0], out
        assert all(out[1 + n].startswith(said) for n, said in enumerate(more)), out
        assert "(код −5) — рядків 1, розмах вибірок у них — до 3195" in summary(now), summary(now)
    for most, limit in ((3, 64), (16, 64), (17, 68), (127, 508), (128, 512), (400, 512)):      # правило межі: підлога, учетверо, стеля
        assert spread_limit(most) == limit, (most, spread_limit(most))
    hour = rows(*[(30000 + n % 3, 780000) for n in range(SPREAD_ROWS)], (None, 780000))
    hour[-1].update(rc=FLICKER, exc_lo=0)          # рядок, що мигнув, межі не розширює; а з неповної години її не виводимо
    assert f"до 12 відліків АЦП (код −5 — понад {SPREAD_MAX}), межа для останньої прошивки — 64" in summary(hour), summary(hour)
    assert "для останньої прошивки" not in summary(hour[1:]), summary(hour[1:])
    assert "прошивки — 400" in summary([dict(r, wiper_hi=1000) for r in hour[:-1]])      # правило не залежить від уже поставленої межі
    # модель: доріжка 1 кОм, 330 Ом і ключ 30 Ом; шток на чверті ходу: 47 Ом у «землі» зсувають показ на 337 мкм з 10 мм, зайве у «D0» — ні на що
    def stand(ground: float, wire: float) -> list[dict]:
        whole = 1000 + ground
        return rows(*[(round(65_520 * (250 + ground) / whole), round(256 * 4095 * whole / (whole + 360 + wire)))] * 5)
    for ground, wire, code, says in ((47, 0, 4, "≈ 337 мкм"), (30, 0, 0, "+0.8 %"), (0, 30, 4, "«D0»")):
        out, got = compare(stand(0, 0), stand(ground, wire))
        assert got == code and any(says in x for x in out), (ground, wire, says, out)
    for exc in (256 * 4095, 256 * 4095 - 20):      # «земля» майже обірвана, а проба плати мовчить: показ на стелі, а мкм рахувати нема з чого
        out, got = compare(ref, rows(*[(65_520, exc)] * 5))
        assert got == 4 and "обрив у «землі»" in out[0] and "мкм" not in out[0], out
    # від ворушіння відпало живлення, кнопка чи термометр: показ і збудження при цьому ті самі
    def late(**change) -> list[dict]:
        return [dict(r, **change) if n > 6 else r for n, r in enumerate(rows(*calm))]
    for now, bad in ((late(segment=2), ["вікон консолі за прогін: 2"]), (late(t_centi=None), ["рядків без температури: 8"]),
                     (late(segment=2, board_s=CAL0 + 5), ["вікон консолі за прогін: 2", "календар плати: щойно почався з нуля"]),
                     ([dict(r, board_s=CAL0 + 3599 + n) for n, r in enumerate(rows(*calm))], ["календар плати: щойно"]),
                     ([dict(r, board_s=CAL0 + 3600 + n) for n, r in enumerate(rows(*calm))], [])):
        out, got = compare(ref, now)
        seen = [x for x in out if "⚠️" in x]
        assert got == (4 if bad else 0) and len(seen) == len(bad) == sum(any(b in x for x in seen) for b in bad), (bad, out)
    assert compare([dict(r, t_centi=None) for r in ref], late(t_centi=None))[1] == 0      # температури не було й у день монтажу
    with tempfile.TemporaryDirectory() as tmp:
        file = Path(tmp) / "x.csv"
        with open(file, "w", newline="") as fh:
            csv.writer(fh).writerows([FIELDS, *(["NA" if r[k] is None else r[k] for k in FIELDS] for r in ref)])
        assert load(str(file)) == ref, load(str(file))
        whole = file.read_bytes()
        for cut in (2, 4, 9):                          # без кінця рядка · без кінця числа · без трьох полів
            file.write_bytes(whole[:-cut])
            said = io.StringIO()
            with contextlib.redirect_stdout(said):
                got = load(str(file))
            assert got == ref[:-1] and "недописано" in said.getvalue(), (cut, got)
    for wrong in ("--inteval", "--interval=2с"):        # описка в ключі чи не число — «аргументи», а не «образ не знає `M`»
        got = subprocess.run([sys.executable, "-B", __file__, wrong], capture_output=True, text=True)
        assert got.returncode == 1 and got.stderr.startswith("❌ "), (wrong, got)
    print("✅ selftest: порівняння візиту з днем монтажу — межі збудження, розмаху й кроку, контакт, що мигає, збійний рядок, скид плати, календар, температура, "
          "порожній і обрізаний файл, CSV туди й назад, описка в ключі")
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.error = lambda said: sys.exit(f"❌ {said} — усі ключі: --help")       # код 1; сам argparse вийшов би з 2, а це «образ не знає `M`»
    p.add_argument("--port")
    p.add_argument("--baud", type=int, default=115200)
    p.add_argument("--interval", type=float, default=10.0, help="секунд між `M`")
    p.add_argument("--minutes", type=float, help="тривалість прогону")
    p.add_argument("--count", type=int, help="або: стільки рядків `#M` із кодом 0, і стоп")
    p.add_argument("--out", default="ktr_stand.csv")
    p.add_argument("--force", action="store_true", help="перезаписати наявний CSV")
    p.add_argument("--compare", metavar="CSV", help="файл дня монтажу: порівняти з ним цей прогін, а без --port — готовий --out")
    p.add_argument("--plan", action="store_true")
    p.add_argument("--selftest", action="store_true")
    args = p.parse_args()

    if args.selftest:
        return selftest()
    if args.plan or not (args.port or args.compare):
        print(PLAN)
        return 0
    try:                                  # файл дня монтажу читаємо ДО плати: інакше про нього дізнались би вже після прогону
        ref = load(args.compare) if args.compare else None
        ready = load(args.out) if not args.port else None
    except (OSError, KeyError, TypeError, ValueError) as e:
        print(f"❌ --compare: не прочитано CSV цього скрипта — {type(e).__name__}: {e}")
        return 1
    if ready is not None:
        lines, rc = compare(ref, ready)
        print("\n".join(lines))
        return rc
    if args.minutes is None and args.count is None:
        print("❌ потрібен --minutes або --count")
        return 1
    if Path(args.out).exists() and not args.force:
        print(f"❌ {args.out} уже є — інше --out або --force")
        return 1

    try:
        import serial  # type: ignore
    except ImportError:
        print(f"❌ у {sys.executable} немає pyserial — RUNBOOK §0, рядок «Python»; або --plan")
        return 1

    rows: list[dict] = []
    rc = None                                  # прогін не почався
    try:                                       # exclusive — замок: поруч міг лишитись термінал
        with serial.Serial(args.port, args.baud, timeout=0.2, exclusive=True) as ser, open(args.out, "w", newline="") as fh:
            rc, writer = 0, csv.writer(fh)
            writer.writerow(FIELDS)
            try:
                rc = run(ser, writer, fh, args, rows)
            except KeyboardInterrupt:
                print("\n— перервано (Ctrl-C)")
                rc = 130
    except OSError as e:                       # SerialException — його підклас; повний диск відмовляє ще й на закритті файла
        if rc is None:                         # імʼя файла несе лише відмова open(), решта — порт
            print(f"❌ {e}" + ("" if e.filename else " — закрий термінал, що тримає порт, звір імʼя (`ls /dev/cu.*`) й кабель"))
            return 1
        print(f"\n❌ прогін обірвано: {e} — підсумок за тим, що прийшло; у файлі — що встигло лягти")
        rc = 5
    mark, rc = outcome(rc, rows)
    if ref is None:
        print(f"{mark} {args.out}: {summary(rows)}")
        return rc
    lines, worse = compare(ref, rows)       # на візиті — лише дроти: σ і межа стенда тут збивали б
    print(f"— {args.out}: рядків {len(rows)}", *lines, sep="\n")
    return rc or worse


if __name__ == "__main__":
    sys.exit(main())
