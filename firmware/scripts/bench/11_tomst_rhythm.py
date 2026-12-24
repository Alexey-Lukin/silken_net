#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""11_tomst_rhythm.py — ритм датчика пілота проти TOMST: вирок датчику за ратифікованими межами (HW.54).

Правило — ⚖️ founder 2026-12-23, docs/01_03 §4 ⊕ «П3 — коли датчик пілота програв TOMST»: травень–серпень 2027, чотири вікна,
ρ «від доби до доби» і «усередині доби». Межі правити там, не тут. Скрипт написано ДО даних — щоб правило не добирали під них.

    08_logger_readout.py map install.txt readout_*.txt --out pilot.csv
    11_tomst_rhythm.py --logger pilot.csv --tomst data_92230000_*.csv --um-per-reading 0.153 --daily pilot_daily.csv
    11_tomst_rhythm.py --selftest                        # `make -C firmware/test tomst_rhythm`

--um-per-reading — мкм РОСТУ СТОВБУРА на одиницю показу `reading`, ЗІ ЗНАКОМ, зі стенда KTR (docs/protocols/hardware/
ktr_home_stand_sheet.md): якщо стовбур росте, а показ падає, масштаб відʼємний. Без нього друкуються самі ρ, вироку немає.
Код виходу: 0 пройшов · 1 файли не ті · 2 не обчислено · 3 вирішує founder · 4 провал · 5 ще рано. На кварці додати
--mounted <дата монтажу>: тоді судиться й рядок «годинник» критерію логера. Кварц це чи LSI, каже стовпчик `clock` CSV режиму
`map` (плата називає джерело сама, в рядку `#S`); для CSV без нього — --clock lse. Епоха без UTC після монтажу
рахується як LSI: кварцу для UTC досить одного якоря, тож або він став, або якоря немає, і «пройшов» за рештою було б хибним.

Разом із вироком — «числа без вироку»: скільки стовбур виріс за кожним приладом і де вони розійшлись найбільше. Присуд їх не
судить; рахунок записано до даних, щоб і його не добирали. Хід — за добовими максимумами (найтовстіший стовбур доби, без
денного зсихання), від другої доби після --mounted (без неї — від початку вікна) до кінця вікна; старт і кінець — медіана пʼяти діб. --daily —
та сама крива рядком на добу, для графіка. ⚠️ Сходинку від підтягування пружини чи дотику вони рахують ростом: день із
найбільшим кроком розходження названо, звірити з журналом візитів.

Файл TOMST (Lolly, `data_<серійний>_….csv`), рядок: номер;дата час;пояс;T1;-200;-200;показ;206;помилка; — роздільник дати
крапка чи скісна, рік спереду чи ззаду, десятковий знак крапка чи кома, хвіст «;», «;0.0» чи нічого, CRLF чи LF. Час — UTC:
стовпчик «пояс» (чверті години) на нього не впливає. Форму знято 2026-12-24 з відкритих файлів двох репозиторіїв (SCBI-
ForestGEO/AutoDendrometers, 2022–2026; ibot-geoecology/myClim) — з НАШОГО приладу ще ні: перше зчитування звірити з цим.

⚠️ ОДИНИЦЯ ПОКАЗУ. Lolly віддає або сирі відліки (1 279…34 000, нуль ходу = 1 279), або вже мікрометри (0…8 890), і файл про
це не каже. Скрипт судить за діапазоном: покази < 1 279 сирими не бувають, покази > 9 000 — мікрометрами; потрібно хоч 0.1 %
рядків, бо один збійний не аргумент. Усе між ними — відмова, доки не названо --tomst-unit. Помилка тут — множник 3.7 у межі
«40 мкм», і нічого її не покаже.

Порядок: (1) годинник логера зводять із TOMST потижнево за ТЕМПЕРАТУРОЮ обох — ніколи за самим ходом стовбура, бо це підняло б
ρ; (2) окремо звіряють ДОБУ: ходу температури всередині дня все одно, чи збито годинник на 24 години, тож зміни її середньої за
день приміряють на ±16 діб — не нуль, то ні датчика, ні годинника не судять; (3) обидва ряди — у півгодинні комірки; (4) правило.

`[вибір]` машини, не присуд: доба — за UTC+3; день іде в рахунок, коли обидва ряди мають ≥ 43 із 48 комірок; вікно — коли в
ньому ≥ 20 пар сусідніх днів; тиждень зведено, коли кореляція температур ≥ 0.8 і зсув не на краю ±11.5 год; добу звірено, коли
найкращий зсув — нуль і ρ ≥ 0.6. Вікна бракує — вирок лише за founder-ом. ⚠️ Одне місце мʼякше за букву присуду: дзеркальний ряд
(«від доби до доби» ≤ −0.6, або нижче 0.2 при «усередині доби» ≤ −0.5) — це знак масштабу чи переплутані кінці доріжки, тож він
«не обчислено», а не «провал».

Не вимір і рядок, де прилад сам каже «не поміряно»: 255 у показі (рядок не враховано) чи −200 у T1 (враховано без температури) —
tomst.com/support, «A value of 255 means there is no value». У мікрометрах це забирає й справжні 255, але лише їх.
Показ TOMST на упорі (0 чи верх ходу) — не вимір, у референс не йде: інакше справний датчик судили б за нерухомим штоком. Мітка
часу, під якою прилад дав два різні покази (так виглядає переведений годинник: ряд вертається на початок доби), — теж не вимір.

Стелі: провал каже «прилади розійшлись», а не хто винен; стрибок від підтягування пружини не вирізано — рангова ρ одну таку
добу терпить; годинник TOMST вважається правильним (його виставляє Lolly під час зчитування). Термометр логера стоїть біля рами,
а не в приладі TOMST: стале запізнення його хвилі від збитого годинника не відрізнити. Тому на кварці ритм рахується двічі, зі
зведенням і без, і різні вироки — founder-у; на LSI такої звірки немає, дивитись на зсуви тижнів у звіті. Неповні тижні монтажу й кінця вікна годинник не судить (до 6 діб з кожного боку).
"""

from __future__ import annotations

import argparse
import contextlib
import csv
import datetime as dt
import io
import itertools
import math
import random
import re
import sys
import tempfile
from pathlib import Path
from statistics import fmean as mean
from statistics import median

SEASON = ("2027-05-01", "2027-08-31")            # присуд: травень–серпень 2027, обидві дати включно
DAY_FAIL, DAY_PASS = 0.2, 0.6                    # «від доби до доби»
IN_FAIL, IN_PASS, IN_MIN = 0.5, 0.8, 0.5         # «усередині доби»; IN_MIN — «жоден місяць не нижче»
BREATH_UM = 40.0
CLOCK_PASS_H, CLOCK_FAIL_H = 1.0, 3.0            # рядок «годинник» критерію логера
RAW_MIN, RAW_MAX, SPAN_UM = 1279, 34000, 8890.0  # сирий діапазон і хід приладу — LollyHandbook, розділ про дендрометр
TOMST_TOP_UM = 8880.0                            # верх ходу: далі шток упирається
TRACK = (100, 65420)                             # показ на упорі доріжки — дзеркало TRACK_EDGE у 08_logger_readout.py
BIN, PER_DAY, TZ = 1800, 48, 3 * 3600
EDGE_DAYS = 5                                    # старт і кінець росту — медіана стількох діб
DAY_BINS, WINDOW_PAIRS, WEEK_CORR, MAX_LAG = 43, 20, 0.8, 23
MAX_DAYS, DAYS_CORR, MIRROR_IN = 16, 0.6, -0.5
ROW = re.compile(r"\d+;(\d{4}|\d\d)[./](\d\d)[./](\d\d\d\d|\d\d) (\d\d):(\d\d)(?::\d\d)?;-?\d+;"
                 r"([-\d.,]+);([-\d.,]+);([-\d.,]+);([-\d.,]+);\d+;(\d+)(?:;[\d.,]*)?")


class BadFile(ValueError):
    pass


# ── вхід ─────────────────────────────────────────────────────────────────────

def tomst_unit(readings: list[float]) -> str | None:
    """Одиниця одного файла за діапазоном показів; None — діапазон її не каже."""
    enough = max(3, len(readings) // 1000)
    low, high, over = (sum(1 for v in readings if f(v)) for f in (
        lambda v: v < RAW_MIN, lambda v: v > SPAN_UM + 110, lambda v: v > RAW_MAX))
    if over >= enough:
        raise BadFile(f"{over} показів понад {RAW_MAX} — поза ходом дендрометра: це термометр TOMST")
    if low >= enough and high >= enough:
        raise BadFile(f"{low} показів нижче {RAW_MIN} і {high} понад {SPAN_UM + 110:g} — ні сирі відліки, ні мікрометри")
    return "um" if low >= enough else "raw" if high >= enough else None


def parse_tomst(texts: list[str], unit: str | None = None) -> tuple[dict[int, tuple[float, float | None]], list[str]]:
    """Файли TOMST → {unix: (мкм, °C | None)} і застереження. Чужа форма — BadFile, а не мовчки менший ряд."""
    out: dict[int, tuple[float, float | None]] = {}
    twice: set[int] = set()
    old = flagged = blank = broken = 0
    units = set()
    for i, text in enumerate(texts, 1):
        rows, odd = [], []
        lines = [x.strip() for x in text.splitlines() if x.strip()]
        for line in lines:
            m = ROW.fullmatch(line)
            if not m or len(m.group(1)) == len(m.group(3)) or m.group(7) != "-200" or m.group(8) != "-200":
                odd.append(line)
                continue
            a, mo, b, h, mi = (int(x) for x in m.group(1, 2, 3, 4, 5))
            y, d = (a, b) if a > 31 else (b, a)
            try:
                t1, value = (float(x.replace(",", ".")) for x in m.group(6, 9))
                stamp = int(dt.datetime(y, mo, d, h, mi, tzinfo=dt.timezone.utc).timestamp())
            except ValueError:                    # «1.2.3» чи 30 лютого — той самий битий рядок
                odd.append(line)
                continue
            if y < 2015:                          # годинник приладу скинуто: час рядка — не час
                old += 1
            elif m.group(10) != "0":
                flagged += 1
            elif value == 255:
                blank += 1
            else:
                rows.append((stamp, value, None if t1 <= -200 else t1))
        if len(odd) > max(3, len(lines) // 1000):  # поодинокий збій прилад дає сам (1 на ≈ 35 тис. рядків у SCBI)
            raise BadFile(f"файл TOMST {i}: {len(odd)} із {len(lines)} рядків не тієї форми (у дендрометра T2 = T3 = -200): {odd[0][:60]}")
        broken += len(odd)
        if not rows:
            raise BadFile(f"файл TOMST {i}: жодного придатного рядка")
        mine = tomst_unit([v for _, v, _ in rows])
        if unit and mine and unit != mine:        # показів поза діапазоном названої одиниці — не поодинокі
            raise BadFile(f"файл TOMST {i}: діапазон каже «{mine}», а --tomst-unit — «{unit}»")
        if not (unit or mine):
            raise BadFile(f"файл TOMST {i}: покази {min(v for _, v, _ in rows):g}…{max(v for _, v, _ in rows):g} — діапазон не каже, "
                          "сирі це відліки чи мікрометри; глянь у налаштуваннях Lolly і назви --tomst-unit raw|um")
        units.add(unit or mine)
        for t, v, c in rows:
            um = v if (unit or mine) == "um" else (v - RAW_MIN) * SPAN_UM / (RAW_MAX - RAW_MIN)
            if t in out and abs(out[t][0] - um) > 1.0:      # мкм; менше — округлення двох експортів
                twice.add(t)
            out.setdefault(t, (um, c))
    for t in twice:
        del out[t]
    notes = [f"TOMST: одиниця показу — {' і '.join('сирі відліки' if u == 'raw' else 'мікрометри' for u in sorted(units))}"]
    notes += [f"TOMST: {n} {why} — не враховано" for n, why in
              ((old, "рядків із датою до 2015 (годинник приладу скинуто)"), (flagged, "рядків із прапорцем помилки"),
               (blank, "рядків без показу (255)"), (broken, "рядків битої форми"),
               (len(twice), "міток часу з двома різними показами (годинник переводили)")) if n]
    return out, notes


def parse_logger(text: str, scale: float) -> tuple[dict[int, tuple[float | None, float | None]], list[str]]:
    """CSV режиму `map` → {unix: (мкм росту | None, °C | None)}. Рядок без UTC — не вимір у часі; де дві епохи живлення
    накривають той самий час (порваний ряд), не відомо, котра права, — не враховано обидві."""
    rows = csv.DictReader(text.splitlines())
    if not {"utc_unix", "epoch", "reading", "temp_c"} <= set(rows.fieldnames or ()):
        raise BadFile("ряд логера: потрібен CSV режиму `map` скрипта 08_logger_readout.py")
    span: dict[str, list[int]] = {}
    points, lost, edge, forced = [], 0, 0, 0
    for r in rows:
        if r["utc_unix"] == "NA":
            lost += 1
            continue
        t = int(float(r["utc_unix"]))
        lo_hi = span.setdefault(r["epoch"], [t, t])
        lo_hi[0], lo_hi[1] = min(lo_hi[0], t), max(lo_hi[1], t)
        edge += r["reading"] != "NA" and not TRACK[0] <= int(r["reading"]) <= TRACK[1]
        forced += "@" in (r.get("map") or "")
        points.append((t, r["epoch"], None if r["reading"] == "NA" else int(r["reading"]) * scale,
                       None if r["temp_c"] == "NA" else float(r["temp_c"])))
    out, torn = {}, 0
    for t, epoch, um, deg in points:
        if any(e != epoch and lo <= t <= hi for e, (lo, hi) in span.items()):
            torn += 1
        else:
            out[t] = (um, deg)
    return out, [f"логер: {n} вимірів {why}" for n, why in
                 ((lost, "без UTC — не враховано"), (torn, "там, де дві епохи накривають той самий час, — не враховано (звіт `map`)"),
                  (edge, "на упорі доріжки — обрив проводу кінця доріжки чи шток поза ходом"),
                  (forced, "дістали UTC у межах LSI («@lsi», map --clock lsi) — кварц, імовірно, часом стояв")) if n]


def logger_clock(text: str, named: str | None, since: float | None) -> str:
    """Від чого йшов годинник логера від монтажу: `lse` · `lsi` · `both` — не весь ряд доведено від кварцу. Каже стовпчик
    `clock`; --clock — лише для CSV без нього, а названий інакше — BadFile."""
    rows = list(csv.DictReader(text.splitlines()))
    dated = [r for r in rows if r["utc_unix"] != "NA" and float(r["utc_unix"]) >= (since or 0.0)]
    said = {r["clock"] for r in dated if r.get("clock")}
    if named and said - {named}:
        raise BadFile(f"--clock {named}, а ряд логера каже {' і '.join(sorted(said))}: прибери --clock")
    said = said or {named or "lsi"}
    first = min((int(r["epoch"]) for r in dated), default=0)
    if any(r["utc_unix"] == "NA" and int(r["epoch"]) > first for r in rows):      # епоха без UTC — шапка
        said.add("lsi")
    return "both" if len(said) > 1 else said.pop()


# ── рахунок ──────────────────────────────────────────────────────────────────

def pearson(a: list[float], b: list[float]) -> float | None:
    """None — перший ряд сталий (нема з чим порівняти); 0 — сталий другий (мертвий датчик)."""
    ma, mb = mean(a), mean(b)
    sa, sb = sum((x - ma) ** 2 for x in a), sum((y - mb) ** 2 for y in b)
    if sa < 1e-12:
        return None
    return sum((x - ma) * (y - mb) for x, y in zip(a, b, strict=False)) / math.sqrt(sa * sb) if sb > 1e-12 else 0.0


def ranks(v: list[float]) -> list[float]:
    order, out, i = sorted(range(len(v)), key=v.__getitem__), [0.0] * len(v), 0
    while i < len(v):
        j = i
        while j + 1 < len(v) and v[order[j + 1]] == v[order[i]]:
            j += 1
        for k in range(i, j + 1):
            out[order[k]] = (i + j) / 2
        i = j + 1
    return out


def cells(points) -> dict[int, float]:
    acc: dict[int, list[float]] = {}
    for t, v in points:
        if v is not None:
            acc.setdefault((t + TZ) // BIN, []).append(v)
    return {k: mean(v) for k, v in acc.items()}


def week_lags(logger: dict, tomst: dict) -> dict[int, int | None]:
    """{номер тижня: зсув у комірках | None}. Додатний — годинник логера відстає."""
    a, b = cells((t, v[1]) for t, v in logger.items()), cells((t, v[1]) for t, v in tomst.items())
    out: dict[int, int | None] = {}
    for week in sorted({k // (7 * PER_DAY) for k in cells((t, 0.0) for t in logger)}):
        mine = [k for k in range(week * 7 * PER_DAY, (week + 1) * 7 * PER_DAY) if k in a]
        best = (-2.0, 0)
        for lag in range(-MAX_LAG, MAX_LAG + 1):
            pair = [(a[k], b[k + lag]) for k in mine if k + lag in b]
            if len(pair) >= 3 * PER_DAY:
                r = pearson([x for x, _ in pair], [y for _, y in pair])
                best = max(best, (-2.0 if r is None else r, lag))
        out[week] = best[1] if best[0] >= WEEK_CORR and abs(best[1]) < MAX_LAG else None
    return out


def shifted(logger: dict, lags: dict[int, int | None], field: int) -> list[tuple[int, float | None]]:
    out = []
    for t, v in logger.items():
        lag = lags.get((t + TZ) // BIN // (7 * PER_DAY))
        if lag is not None:
            out.append((t + lag * BIN, v[field]))
    return out


def wrong_days(logger: dict, tomst: dict, lags: dict[int, int | None]) -> dict[int, int | None]:
    """Тижні, де після зведення годин збито ще й ДОБУ: {тиждень: скільки діб | None — не доведено}."""
    def daily(points) -> dict[int, float]:
        acc: dict[int, list[float]] = {}
        for k, v in cells(points).items():
            acc.setdefault(k // PER_DAY, []).append(v)
        return {d: mean(v) for d, v in acc.items() if len(v) >= DAY_BINS}

    a, b = daily(shifted(logger, lags, 1)), daily((t, v[1]) for t, v in tomst.items())
    weeks, bad = [w for w, lag in lags.items() if lag is not None], {}
    for w in weeks:
        mine = [d for d in range((w - 2) * 7, (w + 3) * 7) if d in a and d + 1 in a]      # тиждень і по два сусідні
        best = (-2.0, 0)
        for s in range(-MAX_DAYS, MAX_DAYS + 1):
            pair = [(a[d + 1] - a[d], b[d + 1 + s] - b[d + s]) for d in mine if d + s in b and d + 1 + s in b]
            if len(pair) >= 14:
                r = pearson([x for x, _ in pair], [y for _, y in pair])
                best = max(best, (-2.0 if r is None else r, s))
        if best[0] < DAYS_CORR:
            bad[w] = None
        elif best[1]:
            bad[w] = best[1]
    return bad


def rhythm(logger: dict, tomst: dict, lags: dict[int, int | None], first: int, days: int) -> dict:
    """Статистики правила на вікні з `days` діб від комірки `first`."""
    fixed = shifted(logger, lags, 0)
    ref = [(t, v[0]) for t, v in tomst.items() if 0 < v[0] < TOMST_TOP_UM]
    r, x = cells(ref), cells(fixed)
    day: list[tuple | None] = []
    for d in range(days):
        both = [k for k in range(first + d * PER_DAY, first + (d + 1) * PER_DAY) if k in r and k in x]
        if len(both) < DAY_BINS:
            day.append(None)
            continue
        p, q = [r[k] for k in both], [x[k] for k in both]
        day.append((mean(p), mean(q), max(p) - min(p), max(q) - min(q), pearson(p, q)))
    n, windows, at = max(1, days // 30), [], 0
    for i in range(n):
        size = days // n + (i < days % n)
        part, at = day[at:at + size], at + size
        steps = [(b[0] - a[0], b[1] - a[1]) for a, b in itertools.pairwise(part) if a and b]
        inside = [d[4] for d in part if d and d[4] is not None]
        rho = pearson(ranks([s[0] for s in steps]), ranks([s[1] for s in steps])) if len(steps) >= WINDOW_PAIRS else None
        windows.append((rho, median(inside)) if rho is not None and inside else None)
    good = [d for d in day if d]
    return {"windows": windows, "days": len(good), "of": days,
            "breath": (median(d[2] for d in good), median(d[3] for d in good)) if good else None}


def verdict(s: dict) -> tuple[str, str]:
    """Ратифіковане правило: спершу «від доби до доби» нижче межі провалу, далі решта."""
    if not s["breath"] or None in s["windows"]:
        return "founder", "бракує вікна: даних замало, годинник не зведено або TOMST стояв"
    day, inside = median(w[0] for w in s["windows"]), [w[1] for w in s["windows"]]
    ref, own = s["breath"]
    if day <= -DAY_PASS or (day < DAY_FAIL and median(inside) <= MIRROR_IN):
        return "na", "ряди дзеркальні — перевірити знак --um-per-reading і проводи кінців доріжки, датчика не судити"
    if day < DAY_FAIL:
        return "fail", "«від доби до доби» нижче 0.2"
    if min(ref, own) < BREATH_UM:
        return "founder", "стовбур чи датчик «дихає» менш як на 40 мкм за добу"
    if median(inside) < IN_FAIL:
        return "fail", "«усередині доби» нижче 0.5"
    if day >= DAY_PASS and median(inside) >= IN_PASS and min(inside) >= IN_MIN:
        return "pass", "обидва ритми в межах"
    return "founder", "між межами"


def growth(logger: dict, tomst: dict, lags: dict[int, int | None], first: int, days: int) -> list[tuple]:
    """Добові максимуми й розмахи обох, від спільного старту: (доба, TOMST мкм, датчик мкм, розмах TOMST, розмах датчика).
    Тиждень без доведеного годинника беремо як є: пів доби на максимум доби майже не впливає, а викинутий тиждень — це діра."""
    r = cells((t, v[0]) for t, v in tomst.items() if 0 < v[0] < TOMST_TOP_UM)
    x = cells(shifted(logger, {w: v or 0 for w, v in lags.items()}, 0))
    rows = []
    for d in range(days):
        both = [k for k in range(first + d * PER_DAY, first + (d + 1) * PER_DAY) if k in r and k in x]
        if len(both) >= DAY_BINS:
            p, q = [r[k] for k in both], [x[k] for k in both]
            rows.append((first // PER_DAY + d, max(p), max(q), max(p) - min(p), max(q) - min(q)))
    if len(rows) < 2 * EDGE_DAYS:
        return []
    p0, q0 = (median(row[i] for row in rows[:EDGE_DAYS]) for i in (1, 2))
    return [(d, p - p0, q - q0, a, b) for d, p, q, a, b in rows]


def growth_lines(rows: list[tuple]) -> list[str]:
    """«Числа без вироку» словами."""
    def day(d: int) -> str:
        return f"{dt.date(1970, 1, 1) + dt.timedelta(days=d):%Y-%m-%d}"

    def gain(part: list[tuple], i: int) -> float:
        n = min(EDGE_DAYS, len(part) // 2)
        return median(r[i] for r in part[-n:]) - median(r[i] for r in part[:n])
    a, b = gain(rows, 1), gain(rows, 2)
    out = ["числа без вироку (присуд їх не судить):",
           f"  ріст {day(rows[0][0])} … {day(rows[-1][0])}: TOMST {a:+.0f} мкм, датчик {b:+.0f} мкм, різниця {b - a:+.0f} мкм"
           + (f" ({(b - a) / a:+.0%})" if a > 50 else "")]
    months = [(m, list(g)) for m, g in itertools.groupby(rows, lambda r: day(r[0])[:7])]
    out.append("  по місяцях, TOMST / датчик: " + " · ".join(f"{m} {gain(g, 1):+.0f} / {gain(g, 2):+.0f}" for m, g in months if len(g) >= 10))
    d, far = max(((r[0], r[2] - r[1]) for r in rows), key=lambda v: abs(v[1]))
    step = max(itertools.pairwise(rows), key=lambda v: abs((v[1][2] - v[1][1]) - (v[0][2] - v[0][1])))
    jump = (step[1][2] - step[1][1]) - (step[0][2] - step[0][1])
    out.append(f"  криві розійшлись найбільше {day(d)}: {far:+.0f} мкм; найбільший крок розходження за добу — {day(step[1][0])}: {jump:+.0f} мкм")
    return out


def clock_row(lags: dict[int, int | None], bad: dict[int, int | None], clock: str, mounted: float | None, until: float) -> list[str]:
    """Рядок «годинник» критерію логера: найгірший тиждень від монтажу до кінця вікна."""
    out = []
    runs = [(k, len(list(g))) for k, g in itertools.groupby("?" if v is None else f"{v / 2:+.1f}" for v in lags.values())]
    out.append("зсуви тижнів, год («?» — не зведено): " + " · ".join(k + (f" ×{n}" if n > 1 else "") for k, n in runs))
    days = sorted({v for v in bad.values() if v}, key=abs)
    if days:
        out.append(f"⚠️ годинник логера збито на цілі доби: {', '.join(f'{d:+d}' for d in days)} — перевірити якорі й епохи у звіті `map`")
    week = 7 * PER_DAY * BIN
    mine = {w: v for w, v in lags.items() if mounted is None or (w * week - TZ >= mounted and (w + 1) * week - TZ <= until)}
    known = [v for w, v in mine.items() if v is not None and w not in bad]
    if not known:
        return [*out, "годинник логера: жодного тижня не доведено — " + ("збито добу, рядок вище" if days else
                "ряди температури не сходяться або їх немає")]
    worst = max(known, key=abs) * BIN / 3600
    whole = len(known) == len(mine)
    word = ("вирішує founder: кварц став посеред ряду або є епоха без UTC" if clock == "both" else
            "на LSI не судимо" if clock != "lse" else "не суджено: потрібна --mounted" if mounted is None else
            "ПРОВАЛ" if abs(worst) > CLOCK_FAIL_H else "вирішує founder" if abs(worst) > CLOCK_PASS_H else
            "пройшов" if whole else "вирішує founder: є тижні, де зсуву не доведено")
    return [*out, f"годинник логера: найгірший тиждень {worst:+.1f} год (доведено тижнів {len(known)} із {len(mine)}) — {word}"]


def report(logger_text: str, tomst_texts: list[str], scale: float | None, clock: str | None, start: str, end: str,
           unit: str | None = None, mounted: str | None = None, today: str | None = None,
           daily: Path | None = None) -> tuple[list[str], str]:
    tomst, out = parse_tomst(tomst_texts, unit)
    logger, notes = parse_logger(logger_text, scale or 1.0)
    out += notes
    if not tomst or not logger:
        return [*out, "ДАТЧИК: не обчислено — порожній ряд"], "na"
    a, b = (dt.datetime.fromisoformat(d + "T00:00:00+03:00") for d in (start, end))
    first, days = (int(a.timestamp()) + TZ) // BIN, (b - a).days + 1
    if (start, end) != SEASON:
        out.append(f"⚠️ вікно {start} … {end} — НЕ з присуду ({SEASON[0]} … {SEASON[1]}): вирок нижче лише проба")
    lags = week_lags(logger, tomst)
    bad = wrong_days(logger, tomst, lags)
    since = dt.datetime.fromisoformat(mounted + "T00:00:00+03:00").timestamp() if mounted else None
    clock = logger_clock(logger_text, clock, since)
    out += clock_row(lags, bad, clock, since, b.timestamp() + 86400)
    lags = {w: None if w in bad else v for w, v in lags.items()}
    stop = sum(1 for t, v in tomst.items() if not 0 < v[0] < TOMST_TOP_UM and first <= (t + TZ) // BIN < first + days * PER_DAY)
    if stop:
        out.append(f"⚠️ TOMST на упорі у {stop} рядках вікна — там референс не міряв, у рахунок не йде")
    s = rhythm(logger, tomst, lags, first, days)
    for i, w in enumerate(s["windows"], 1):
        out.append(f"вікно {i}: " + (f"від доби до доби ρ {w[0]:+.2f} · усередині доби ρ {w[1]:+.2f}" if w else "не обчислено"))
    if s["breath"]:
        out.append(f"днів у рахунку {s['days']} із {s['of']}; добовий розмах: TOMST {s['breath'][0]:.0f} мкм"
                   + (f", датчик {s['breath'][1]:.0f} мкм" if scale else ", датчик — без масштабу"))
    if scale:
        start_cell = first if since is None else int((since + TZ) // BIN) + 2 * PER_DAY
        rows = growth(logger, tomst, lags, start_cell, (first + days * PER_DAY - start_cell) // PER_DAY)
        out += growth_lines(rows) if rows else ["числа без вироку: спільних діб замало"]
        if daily and rows:
            daily.write_text("day,tomst_um,sensor_um,tomst_breath_um,sensor_breath_um\n" + "".join(
                f"{dt.date(1970, 1, 1) + dt.timedelta(days=r[0])}," + ",".join(f"{v:.1f}" for v in r[1:]) + "\n" for r in rows),
                encoding="utf-8")
            out.append(f"  крива по добах — {daily}")
    if (today or dt.date.today().isoformat()) <= end:
        return [*out, f"ДАТЧИК: ще рано — судимо після {end}"], "interim"
    for name, series in (("логера", logger), ("TOMST", tomst)):
        if (max(series) + TZ) // BIN < first + (days - 1) * PER_DAY:
            out.append(f"⚠️ ряд {name} обривається {dt.datetime.fromtimestamp(max(series), dt.timezone.utc):%Y-%m-%d} — раніше за кінець вікна")
    if not scale:
        return [*out, "ДАТЧИК: не обчислено — немає --um-per-reading зі стенда (межа 40 мкм)"], "na"
    kind, why = verdict(s)
    if clock == "lse" and kind in ("pass", "fail"):
        plain = verdict(rhythm(logger, tomst, dict.fromkeys(lags, 0), first, days))[0]
        if plain != kind:
            kind, why = "founder", f"вирок тримається лише на зведенні годинника (без нього — {plain}), а кварц мав би йти сам"
    name = {"pass": "пройшов", "fail": "ПРОВАЛ (прилади розійшлись; хто винен — не каже)", "founder": "вирішує founder",
            "na": "не обчислено"}[kind]
    return [*out, f"ДАТЧИК: {name} — {why}"], kind


# ── самотест ─────────────────────────────────────────────────────────────────

def season(rng: random.Random, start: str, days: int) -> tuple[list[tuple[int, float]], list[tuple[int, float]]]:
    """Модельний стовбур і температура, крок 15 хв: добовий хід, погода, ріст."""
    t0 = int(dt.datetime.fromisoformat(start + "T00:00:00+03:00").timestamp())
    stem, temp, wet, warm = [], [], 0.0, 18.0
    for d in range(days):
        rain = rng.random() < 0.25
        wet = 0.6 * wet + (rng.uniform(40, 120) if rain else -rng.uniform(5, 25))
        warm, amp = 0.7 * warm + 0.3 * rng.uniform(12, 26), (2.0 if rain else 6.0) + rng.uniform(-1, 1)
        for q in range(96):
            h = q / 4
            wave = math.sin(2 * math.pi * (h - 9) / 24)
            t = t0 + d * 86400 + q * 900
            temp.append((t, warm + amp * wave + rng.gauss(0, 0.2)))
            stem.append((t, 900 + 6 * d + wet - (12 + 8 * amp) * math.sin(2 * math.pi * (h - 7) / 24)))
    return stem, temp


def as_tomst(stem, temp, comma=False, when="%Y.%m.%d %H:%M", eol="\r\n", base=0, raw=False, tail=";") -> str:
    rows = []
    for i, ((t, v), (_, c)) in enumerate(zip(stem, temp, strict=False)):
        um = min(SPAN_UM, max(0.0, v))
        deg = f"{round(c * 16) / 16:g}"
        rows.append(f"{i + base};{dt.datetime.fromtimestamp(t, dt.timezone.utc).strftime(when)};{(-20, 0, 4)[i % 3]};"
                    f"{deg.replace('.', ',') if comma else deg};-200;-200;"
                    f"{round(RAW_MIN + um * (RAW_MAX - RAW_MIN) / SPAN_UM) if raw else round(um)};206;0{tail}")
    return eol.join(rows) + eol


def as_logger(stem, temp, scale, noise, late_h=0.0, keep=lambda t: True) -> str:
    late = late_h if callable(late_h) else lambda t: late_h
    rng, rows = random.Random(5), ["utc_unix,utc_iso,board_s,epoch,map,reading,temp_c"]
    for (t, v), (_, c) in list(zip(stem, temp, strict=False))[::2]:
        if keep(t):
            rows.append(f"{int(t - late(t) * 3600)},x,0,1,linear,{round(30000 + (v - 2000 + rng.gauss(0, noise)) / scale)},"
                        f"{round(c * 2) / 2}")
    return "\n".join(rows)


def selftest() -> int:
    bad: list[str] = []

    def check(name: str, ok: bool, got: object = "") -> None:
        print(("  ok  " if ok else "  ✗   ") + name + ("" if ok else f" — {got}"))
        if not ok:
            bad.append(name)

    stem, temp = season(random.Random(7), "2027-04-24", 130)
    ref, k = as_tomst(stem, temp), 0.153
    def run(lg, tm=(ref,), sc=k, clock="lsi", today="2027-09-15", mounted="2027-04-24", **kw):
        return report(lg, list(tm), sc, clock, *SEASON, today=today, mounted=mounted, **kw)

    def clock_line(lines: list[str]) -> str:
        return next(x for x in lines if x.startswith("годинник логера"))
    sound = as_logger(stem, temp, k, 2.5)

    lines, v = run(sound)
    check("справний датчик — пройшов", v == "pass", lines)
    check("чотири вікна", sum(x.startswith("вікно ") for x in lines) == 4, lines)
    for kw in ({"comma": True}, {"when": "%Y/%m/%d %H:%M"}, {"when": "%d.%m.%Y %H:%M:%S"}, {"eol": "\n", "base": 1},
               {"tail": ""}, {"tail": ";0.0"}):
        check(f"форма файла {kw} — той самий звіт", run(sound, [as_tomst(stem, temp, **kw)])[0] == lines)
    half = len(ref.splitlines()) // 2
    cut = ["\n".join(ref.splitlines()[:half + 500]), "\n".join(ref.splitlines()[half:])]
    check("два зчитування з перекриттям — той самий звіт", run(sound, cut)[0] == lines)

    def grown(lines: list[str]) -> list[int]:
        """TOMST, датчик, різниця — з рядка росту."""
        return [int(x) for x in re.findall(r"([+-]\d+) мкм", next(x for x in lines if x.startswith("  ріст ")))]
    peak: dict[int, float] = {}                   # правда моделі — рахунком, якого скрипт не вживає: сирі 15-хв точки
    for t, um in stem:
        peak[(t + TZ) // 86400] = max(peak.get((t + TZ) // 86400, 0.0), um)
    tops = [um for _, um in sorted(peak.items())][2:]
    a, b, gap = grown(lines)
    truth = median(tops[-5:]) - median(tops[:5])
    check("ріст за обома приладами — той, що закладено в модель", abs(a - truth) <= 5 and abs(b - truth) <= 12 and gap == b - a, (truth, lines))
    check("ріст рахується від другої доби після монтажу", any("  ріст 2027-04-26 … 2027-08-31" in x for x in lines), lines)
    check("без дати монтажу — від початку вікна", any("  ріст 2027-05-01 … 2027-08-31" in x for x in run(sound, mounted=None)[0]))
    a, b, _ = grown(run(sound, sc=1.1 * k)[0])
    check("масштаб, хибний на 10 %, видно в рості, а ритм його не бачить", 0.08 < b / a - 1 < 0.13 and run(sound, sc=1.1 * k)[1] == "pass", (a, b))
    knock = int(dt.datetime(2027, 7, 10, 9, tzinfo=dt.timezone.utc).timestamp())
    lines, _ = run(as_logger([(t, v_ + 400 * (t >= knock)) for t, v_ in stem], temp, k, 2.5))
    check("сходинку названо днем і розміром", any("за добу — 2027-07-1" in x and re.search(r"\+(39|40)\d мкм$", x) for x in lines), lines)
    check("без масштабу росту не вигадуємо", not any(x.startswith("  ріст") for x in run(sound, sc=None)[0]))
    lines, v = run(sound)

    flat = [(t, 2000.0) for t, _ in stem]
    check("мертвий датчик — провал", run(as_logger(flat, temp, k, 2.5))[1] == "fail")
    may = int(dt.datetime(2027, 6, 1, tzinfo=dt.timezone.utc).timestamp())
    stuck = [(t, v if not may <= t < may + 30 * 86400 else 2100.0) for t, v in stem]
    lines, v = run(as_logger(stuck, temp, k, 2.5))
    check("мертвий місяць — не проходить", v in ("fail", "founder"), lines)
    slow = [(t, mean(y for _, y in stem[max(0, i - 48):i + 49])) for i, (t, _) in enumerate(stem)]
    swing = [(t, a + 45 * math.sin(2 * math.pi * ((t + TZ) % 86400 / 3600 - 1) / 24)) for t, a in slow]
    lines, v = run(as_logger(swing, temp, k, 2.5))
    check("чужий добовий хід при спільному рості — провал «усередині доби»", v == "fail" and "усередині" in lines[-1], lines)
    calm = [(t, 2000 + (a - 2000) * 0.2) for t, a in stem]
    lines, v = run(as_logger(calm, temp, k, 0.5))
    check("датчик дихає менш як 40 мкм — вирішує founder", v == "founder" and "40 мкм" in lines[-1], lines)
    lines, v = run(sound, sc=-k)
    check("масштаб із чужим знаком — не провал, а «перевірити знак»", v == "na" and "дзеркальні" in lines[-1], lines)
    lines, v = run(sound, sc=None)
    check("без масштабу — вироку немає", v == "na" and "um-per-reading" in lines[-1], lines)

    for late, word in ((0.5, "пройшов"), (-2.0, "вирішує founder"), (3.5, "ПРОВАЛ"), (5.0, "ПРОВАЛ")):
        late_csv = as_logger(stem, temp, k, 2.5, late)
        lines, v = run(late_csv, clock="lse")
        check(f"годинник зсунуто на {late} год — видно й суджено на кварці",
              f"{late:+.1f} год" in clock_line(lines) and clock_line(lines).endswith(word), lines)
        check(f"  ритму це не псує (зсув {late})", run(late_csv)[1] == "pass")
    check("кварц, а вирок стоїть лише на зведенні — вирішує founder", v == "founder" and "лише на зведенні" in lines[-1], lines)
    july = int(dt.datetime(2027, 7, 1, tzinfo=dt.timezone.utc).timestamp())
    lines, v = run(as_logger(stem, temp, k, 2.5, lambda t: -2.0 if t < july else 3.5))
    check("годинник стрибнув посеред сезону — кожен тиждень зведено своїм зсувом", v == "pass" and "+3.5" in lines[1]
          and "-2.0" in lines[1], lines)
    for hours in (24, -24, 18, 14 * 24):
        lines, v = run(as_logger(stem, temp, k, 2.5, hours), clock="lse")
        check(f"годинник збито на {hours} год — ні «пройшов», ні «провал» нікому", v == "founder" and "пройшов" not in clock_line(lines)
              and any("цілі доби" in x for x in lines), lines)
    check("на LSI годинник не судимо", "на LSI не судимо" in clock_line(run(sound)[0]))
    check("без дати монтажу годинник не судимо", "потрібна --mounted" in clock_line(run(sound, clock="lse", mounted=None)[0]))

    def sourced(quartz) -> str:                   # CSV зі стовпчиком `clock`, як його пише режим `map`
        head, *body = sound.splitlines()
        return "\n".join([head + ",clock", *(f"{x},{'lse' if quartz(int(x.split(',')[0])) else 'lsi'}" for x in body)])
    unsure = "кварц став посеред ряду або є епоха без UTC"
    for name, quartz, word in (("кварц — судимо без --clock", lambda t: True, "пройшов"), ("LSI — не судимо", lambda t: False, "на LSI не судимо"),
                               ("кварц став у липні — founder", lambda t: t < july, unsure),
                               ("LSI лише до монтажу — це кварц", lambda t: t > may, "пройшов")):
        got = clock_line(run(sourced(quartz), clock=None, mounted="2027-06-02" if "до монтажу" in name else "2027-04-24")[0])
        check(f"джерело годинника зі стовпчика CSV: {name}", got.endswith(word), got)
    # один візит після відмови кварцу: епоха на LSI має один якір, тож UTC в неї немає — «пройшов» тут не сказати
    def undated(epoch: int, clock: str = ",lsi", head: str = sourced(lambda t: True)) -> str:
        return head + "\n" + "\n".join(f"NA,NA,{946684800 + 1800 * n},{epoch},none-lsi,30000,20.0{clock}" for n in range(1, 99))
    for name, csv_text, word, named in (("епоха без UTC після датованої", undated(2), unsure, None),
                                        ("епоха без UTC ДО датованої — домашня", undated(0), "пройшов", None),
                                        ("те саме, а джерело назвав --clock", undated(2, "", sound), unsure, "lse")):
        got = clock_line(run(csv_text, clock=named)[0])
        check(f"джерело годинника: {name}", got.endswith(word), got)
    forced = run(sourced(lambda t: True).replace(",linear,", ",piecewise@lsi,"), clock=None)[0]
    check("UTC у межах LSI поверх кварцу — названо, а годинник суджено", any("@lsi" in x for x in forced)
          and clock_line(forced).endswith("пройшов"), forced)
    try:
        clash: object = run(sourced(lambda t: True), clock="lsi")[1]
    except BadFile as e:
        clash = str(e)
    check("--clock суперечить стовпчику CSV — відмова", "прибери --clock" in str(clash), clash)
    other = season(random.Random(99), "2027-04-24", 130)[1]
    alien = as_logger(stem, [(t, c if t < july else 18 + (o - 18) * math.sin(t)) for (t, c), (_, o) in zip(temp, other, strict=True)], k, 2.5)
    lines, v = run(alien, clock="lse")
    check("половину тижнів не зведено — годинник не «пройшов», датчика не суджено",
          v == "founder" and clock_line(lines).endswith("не доведено") and "?" in lines[1].split("): ")[1], lines)
    warm = [(t, c + 5 * math.sin(((t + TZ) // 86400) * 2.4)) for t, c in temp]
    lines, v = run(as_logger(stem, warm, k, 2.5), clock="lse")
    check("години сходяться, а середні за день — чужі: добу не доведено, вироку немає", v == "founder"
          and "пройшов" not in clock_line(lines), lines)
    even: dict[int, list[float]] = {}
    for t, c in temp:
        even.setdefault((t + TZ) // 86400, []).append(c)
    level = [(t, c - mean(even[(t + TZ) // 86400]) + 18) for t, c in temp]          # той самий хід дня, а днів не розрізнити
    lg, tm = parse_logger(as_logger(stem, level, k, 2.5), k)[0], parse_tomst([ref])[0]
    hours = week_lags(lg, tm)
    proven = [w for w, x in hours.items() if x is not None]
    check("годину зведено, а добу довести нема з чого — тижні не доведено", len(proven) >= 5
          and set(proven) <= {w for w, x in wrong_days(lg, tm, hours).items() if x is None}, (hours, wrong_days(lg, tm, hours)))
    flat_lags = dict.fromkeys(range(2990, 3000), 0)
    row = clock_row(flat_lags, {2995: 1}, "lse", 0.0, 9e12)
    check("тиждень зі збитою добою годиннику не зараховано", "доведено тижнів 9 із 10" in row[-1] and "не доведено" in row[-1], row)
    late_week = clock_row({2990: 0, 2991: 12}, {}, "lse", 0.0, 2991 * 7 * 86400 - TZ)
    check("тижні після кінця вікна годинник не судить", late_week[-1].endswith("пройшов"), late_week)
    april = as_logger(stem, temp, k, 2.5, lambda t: 5.0 if t < may - 20 * 86400 else 0.0)
    check("годинник до монтажу не судимо", [clock_line(run(april, clock="lse", mounted=m)[0]).split(" — ")[1]
          for m in ("2027-04-24", "2027-05-20")] == ["ПРОВАЛ", "пройшов"])
    lines, v = run(as_logger(stem, temp, k, 2.5, 11.5))
    check("зсув на краю пошуку — тиждень не зведено", v == "founder" and "«?» — не зведено): ?" in lines[1], lines)
    late5, first = parse_logger(as_logger(stem, temp, k, 2.5, 5.0), k)[0], int(may - 31 * 86400) // BIN
    raw = rhythm(late5, parse_tomst([ref])[0], dict.fromkeys(week_lags(late5, parse_tomst([ref])[0]), 0), first, 123)
    check("те саме відставання БЕЗ зведення завалило б «усередині доби» — зведення несуче",
          median(w[1] for w in raw["windows"]) < IN_PASS, raw["windows"])

    gap = as_logger(stem, temp, k, 2.5, keep=lambda t: not may <= t < may + 25 * 86400)
    lines, v = run(gap)
    check("25 діб без даних — вікно не обчислено, вирішує founder", v == "founder" and any("не обчислено" in x for x in lines), lines)
    early = as_logger(stem, temp, k, 2.5, keep=lambda t: t < may)
    check("сезон іще йде — ще рано", run(early, today="2027-06-02")[1] == "interim" and run(sound, today="2027-08-31")[1] == "interim")
    mid_aug = int(dt.datetime(2027, 8, 12, tzinfo=dt.timezone.utc).timestamp())
    lines, v = run(as_logger(stem, temp, k, 2.5, keep=lambda t: t < mid_aug))
    check("логер замовк у серпні, а сезон минув — не «ще рано», а founder із датою обриву",
          v == "founder" and any("логера обривається 2027-08-11" in x for x in lines), lines)
    zero = [(t, 0.0 if may <= t < may + 40 * 86400 else a) for t, a in stem]
    top = [(t, 8890.0 if may <= t < may + 40 * 86400 else a) for t, a in stem]
    for name, bent in (("нижньому", zero), ("верхньому", top)):
        lines, v = run(sound, [as_tomst(bent, temp)])
        check(f"TOMST на {name} упорі — застереження і без вироку датчику", v == "founder" and any("на упорі" in x for x in lines)
              and any(x.startswith("днів у рахунку 82 із 123") for x in lines), lines)
    cut_wire = "\n".join(x if i < 3000 else re.sub(r",\d+,([-\d.]+)$", r",65520,\1", x) for i, x in enumerate(sound.splitlines()))
    check("датчик на упорі доріжки — причину названо", any("на упорі доріжки" in x for x in run(cut_wire)[0]))
    torn = sound + "\n" + "\n".join(re.sub(r"^(\d+),x,0,1,", lambda m: f"{int(m.group(1)) + 33300},x,0,2,", x) for x in sound.splitlines()[2000:4000])
    lines, v = run(torn)
    check("дві епохи накривають той самий час — не враховано жодної, названо", v == "founder" and any("дві епохи" in x for x in lines), lines)

    def refuses(name: str, text: str, word: str, **kw) -> None:
        try:
            got: object = run(sound, [text], **kw)[1]
        except BadFile as e:
            got = str(e)
        check(name, word in str(got), got)

    mid = [(t, a + 2000) for t, a in stem]
    lines, v = run(sound, [as_tomst(mid, temp, raw=True)])
    def size(x):
        return int(re.search(r"розмах: TOMST (\d+) мкм", "\n".join(x)).group(1))
    check("сирі відліки — той самий розмах, що й мікрометри, одиницю названо", v == "pass" and "сирі відліки" in lines[0]
          and abs(size(lines) - size(run(sound, [as_tomst(mid, temp)], unit="um")[0])) <= 1, lines)
    refuses("покази в спільному діапазоні — відмова, доки не названо одиниці", as_tomst(mid, temp), "--tomst-unit")
    check("та сама форма з названою одиницею — рахується", run(sound, [as_tomst(mid, temp)], unit="um")[1] == "pass")
    refuses("названа одиниця суперечить діапазону — відмова", ref, "діапазон каже", unit="raw")
    refuses("термометр TOMST (показ 65336) — відмова", ref.replace(ref.splitlines()[9].split(";")[6] + ";206", "65336;206"), "термометр")
    refuses("логер TMS замість дендрометра — відмова", ref.replace(";-200;-200;", ";18.5;17.25;"), "не тієї форми")
    dot = ref.splitlines()[9].split(";")
    odd_rows = [";".join([*dot[:6], "1.2.3", *dot[7:]]), ref.splitlines()[9].replace(dot[1], "2027.02.30 10:00")]
    lines, v = run(sound, ["\r\n".join([*ref.splitlines(), *odd_rows])])
    check("показ «1.2.3» і 30 лютого — биті рядки, не падіння", v == "pass" and any("2 рядків битої форми" in x for x in lines), lines)
    for name, text, tm in (("12000 серед мікрометрів", ref, stem), ("0 серед сирих відліків", as_tomst(mid, temp, raw=True), mid)):
        glitch = text.replace(text.splitlines()[700].split(";", 1)[1], ";".join(
            [*text.splitlines()[700].split(";")[1:6], "0" if tm is mid else "12000", "206", "0", ""]))
        lines, v = run(sound, [glitch])
        check(f"один збійний показ ({name}) одиниці не міняє", glitch != text and v == "pass", lines)
    lines, v = run(sound, [ref + "хвіст\n" + ref.splitlines()[5].replace(";-200;-200;", ";106.8;-200;") + "\n"])
    check("два биті рядки — названо, файла не відкинуто", v == "pass" and any("2 рядків битої форми" in x for x in lines), lines)
    refuses("кожен сотий рядок битий — відмова", ref + "хвіст\n" * 130, "не тієї форми")
    # «не поміряно»: 255 у показі й −200 у T1 — кожен 33-й рядок; доти 255 давало провал справному датчику, а сирий файл — відмову
    def holes(text: str, field: int, value: str) -> str:
        rows_ = [x.split(";") for x in text.splitlines()]
        for r in rows_[::33]:
            r[field] = value
        return "\n".join(";".join(r) for r in rows_) + "\n"
    n = len(ref.splitlines()[::33])
    for name, text in (("мікрометри", ref), ("сирі", as_tomst(mid, temp, raw=True))):
        lines, v = run(sound, [holes(text, 6, "255")])
        check(f"255 у показі ({name}) — не вимір і названо", v == "pass" and any(f"{n} рядків без показу (255)" in x for x in lines), lines)
    lines, v = run(sound, [holes(ref, 3, "-200")])
    check("−200 у T1 — рядок без температури, а не мороз", v == "pass" and "+0.0 год" in clock_line(lines), lines)
    back = as_tomst([(t, a + 300) for t, a in stem[4000:4096]], temp[4000:4096])
    lines, v = run(sound, [ref + back])
    check("переведений годинник: 96 міток із двома показами — не в рахунку і названо",
          v == "pass" and any("96 міток" in x for x in lines)
          and len(parse_tomst([ref + back])[0]) == len(stem) - 96, lines)
    jump = "0;1999.01.01 00:15;4;20;-200;-200;5;206;0;\n"
    lines, v = run(sound, [jump + ref])
    check("рядки зі скинутим годинником не в рахунку", v == "pass" and "до 2015" in lines[1], lines)
    # межі присуду — по обидва боки кожної: модельні сезони до самих меж не доходять
    def edge(day, inside, breath=(100.0, 100.0)):
        return verdict({"windows": [(day, i) for i in inside], "breath": breath})[0]
    for want, got, what in (
            ("pass", edge(0.6, [0.8] * 4), "0.6 і 0.8"), ("founder", edge(0.59, [0.8] * 4), "доба 0.59"),
            ("founder", edge(0.2, [0.9] * 4), "доба 0.20"), ("fail", edge(0.19, [0.9] * 4), "доба 0.19"),
            ("founder", edge(0.9, [0.79] * 4), "усередині 0.79"), ("founder", edge(0.9, [0.5] * 4), "усередині 0.50"),
            ("fail", edge(0.9, [0.49] * 4), "усередині 0.49"), ("founder", edge(0.9, [0.9, 0.9, 0.9, 0.49]), "один місяць 0.49"),
            ("pass", edge(0.9, [0.9] * 4, (40.0, 40.0)), "дихання 40"), ("founder", edge(0.9, [0.9] * 4, (39.0, 99.0)), "стовбур 39"),
            ("founder", edge(0.9, [0.4] * 4, (99.0, 39.0)), "датчик 39"), ("fail", edge(0.1, [0.4] * 4, (39.0, 39.0)), "доба 0.1 за 39 мкм"),
            ("na", edge(-0.6, [0.9] * 4), "доба −0.6"), ("fail", edge(-0.59, [0.9] * 4), "доба −0.59"),
            ("na", edge(-0.4, [-0.9] * 4), "обидва ритми відʼємні"), ("fail", edge(0.5, [-0.9] * 4), "ріст той самий, доба навпаки"),
            ("founder", verdict({"windows": [(0.1, 0.9), (0.1, 0.9), (0.9, 0.9), (0.9, 0.9)], "breath": (99.0, 99.0)})[0], "вікна 0.1 0.1 0.9 0.9"),
            ("founder", edge(0.9, [0.4, 0.4, 0.9, 0.9]), "усередині 0.4 0.4 0.9 0.9"),
            ("fail", edge(0.9, [0.4, 0.4, 0.4, 0.9]), "усередині 0.4 0.4 0.4 0.9"),
            ("pass", verdict({"windows": [(0.1, 0.9), (0.7, 0.9), (0.7, 0.9), (0.9, 0.6)], "breath": (99.0, 99.0)})[0], "вікна 0.1 0.7 0.7 0.9")):
        check(f"межа: {what} → {want}", got == want, got)
    one = parse_tomst(["1;2027.05.01 00:00;0;20;-200;-200;34000;206;0;\n2;2027.05.01 00:15;0;20;-200;-200;1279;206;0;\n"
                       "3;2027.05.01 00:30;0;20;-200;-200;7;206;1;\n"], "raw")
    check("сирі 34000 і 1279 — це 8890 і 0 мкм; рядок із прапорцем помилки не в рахунку",
          [round(v[0]) for v in one[0].values()] == [8890, 0] and "прапорцем" in one[1][1], one)
    # сталий зразок: ті самі ряди пораховано оригінальним rule_v2.py (numpy, scipy), на якому founder ратифікував правило
    one, two = (season(random.Random(n), "2027-05-01", 123)[0][::2] for n in (11, 12))
    mix = {t: (0.55 * v + 0.45 * two[(i - 6) % len(two)][1], None) for i, (t, v) in enumerate(one)}
    got = rhythm(mix, {t: (v, 0.0) for t, v in one}, dict.fromkeys(range(9999), 0), (one[0][0] + TZ) // BIN, 123)
    want = [0.749, 0.934, 0.693, 0.939, 0.752, 0.938, 0.812, 0.936]
    check("збіг із ратифікованим rule_v2.py на сталому зразку", all(abs(x - y) < 6e-4 for x, y in
          zip(itertools.chain(*got["windows"]), want, strict=True)) and [round(x, 1) for x in got["breath"]] == [119.3, 108.3], got)
    dawn = int(dt.datetime(2027, 4, 30, 21, tzinfo=dt.timezone.utc).timestamp())       # північ 1 травня за UTC+3
    check("доба починається опівночі UTC+3", [k % 48 for k in cells([(dawn, 1.0)])] == [0])
    grid = {dawn + i * 1800: (100.0 + i % 7, 20.0) for i in range(96)}
    days = [rhythm({t: v for t, v in grid.items() if t < dawn + (48 + n) * 1800}, grid, dict.fromkeys(range(9999), 0),
                   (dawn + 10800) // 1800, 2)["days"] for n in (42, 43)]
    check("день із 42 комірок не в рахунку, із 43 — у рахунку", days == [1, 2], days)
    with tempfile.TemporaryDirectory() as tmp:
        box = Path(tmp)
        (box / "l.csv").write_text(sound)
        (box / "dead.csv").write_text(as_logger(flat, temp, k, 2.5))
        (box / "data_92230001_0.csv").write_text(ref)
        (box / "data_92230002_0.csv").write_text(ref)
        both = [str(box / "data_92230001_0.csv"), str(box / "data_92230002_0.csv")]

        def code(logger: str, *more: str, tomst=both[:1]) -> int:
            with contextlib.redirect_stdout(io.StringIO()):
                return main(["--logger", str(box / logger), "--tomst", *tomst, "--today", "2027-09-15", *more])
        codes = [code("l.csv", "--um-per-reading", "0.153"), code("l.csv", "--um-per-reading", "0.153", tomst=both), code("l.csv"),
                 code("l.csv", "--um-per-reading", "0.153", "--end", "2027-09-14"), code("dead.csv", "--um-per-reading", "0.153"),
                 code("l.csv", "--um-per-reading", "0.153", "--today", "2027-07-01")]
        code("l.csv", "--um-per-reading", "0.153", "--daily", str(box / "daily.csv"))
        table = (box / "daily.csv").read_text().splitlines()
        check("крива по добах: рядок на добу, обидва прилади", table[0].startswith("day,tomst_um,sensor_um") and len(table) == 124
              and table[1].startswith("2027-05-01,"), table[:3])
        check("коди виходу: пройшов 0 · два прилади TOMST 1 · без масштабу 2 · бракує даних 3 · провал 4 · ще рано 5",
              codes == [0, 1, 2, 3, 4, 5], codes)
    print(f"{'✗ ' + str(len(bad)) + ' не пройшло' if bad else 'самотест: усе пройшло'}")
    return 1 if bad else 0


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--logger", help="CSV режиму `map` скрипта 08_logger_readout.py")
    p.add_argument("--tomst", nargs="+", help="усі файли data_*.csv ОДНОГО приладу TOMST")
    p.add_argument("--um-per-reading", type=float, help="мкм росту на одиницю показу, зі знаком (стенд KTR)")
    p.add_argument("--tomst-unit", choices=("raw", "um"), help="одиниця показу, якщо діапазон файла її не каже (Lolly: «Show micrometres»)")
    p.add_argument("--clock", choices=("lsi", "lse"), help="джерело RTC образу логера — лише для CSV без стовпчика `clock`")
    p.add_argument("--start", default=SEASON[0], help="перша доба вікна (типово — з присуду)")
    p.add_argument("--end", default=SEASON[1], help="остання доба вікна (типово — з присуду)")
    p.add_argument("--mounted", help="день монтажу, РРРР-ММ-ДД: від нього судиться годинник на кварці й рахується ріст")
    p.add_argument("--daily", type=Path, help="куди записати криву росту обох приладів по добах (CSV для графіка)")
    p.add_argument("--today", help=argparse.SUPPRESS)                # лише для самотесту кодів виходу
    p.add_argument("--selftest", action="store_true")
    a = p.parse_args(argv)
    if a.selftest:
        return selftest()
    if not a.logger or not a.tomst:
        print("❌ потрібні --logger і --tomst (або --selftest)")
        return 1
    serials = {m.group(1) for f in a.tomst if (m := re.search(r"data_(\d+)_", Path(f).name))}
    if len(serials) > 1:
        print(f"❌ файли різних приладів TOMST: {', '.join(sorted(serials))} — потрібен один")
        return 1
    try:
        lines, kind = report(Path(a.logger).read_text(encoding="utf-8"),
                             [Path(f).read_text(encoding="utf-8", errors="replace") for f in a.tomst],
                             a.um_per_reading, a.clock, a.start, a.end, a.tomst_unit, a.mounted, a.today, a.daily)
    except BadFile as e:
        print(f"❌ {e}")
        return 1
    print("\n".join(lines))
    return {"pass": 0, "founder": 3, "fail": 4, "interim": 5}.get(kind, 2)


if __name__ == "__main__":
    sys.exit(main())
