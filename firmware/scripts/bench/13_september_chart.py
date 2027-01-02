#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""13_september_chart.py — графік сторінки вересня: ріст за двома приладами, їхня різниця, приїзди й тиша (HW.54).

Що малювати, сказано на самій сторінці — docs/protocols/hardware/pilot_september_page.md, дужки [ГРАФІК …]; правити там. Скрипт
написано ДО даних — щоб ні масштабу, ні меж осей не добирали під те, що вийшло. Чисел він не рахує: криву дає 11_tomst_rhythm.py.

    11_tomst_rhythm.py … --trips trips.csv --daily pilot_daily.csv
    13_september_chart.py --daily pilot_daily.csv --trips trips.csv --slip-mm 0,4 --out pilot_chart.svg
    13_september_chart.py --selftest                     # `make -C firmware/test september_chart`

--trips — той самий файл, що для 11, і четверте слово в ньому обовʼязкове: `план` чи `поломка`.
--slip-mm — № 31 сторінки: на скільки могла непомітно сповзти рама (0 — теж вимір). Не міряв — ключа не давати: графік скаже «НЕ МІРЯВ».
--slid-mm — замість нього, коли сповзання видно: на скільки рама сповзла (той самий рядок 31 таблиці).
Код виходу: 0 намальовано · 1 файли чи ключі не ті.

`[вибір]` машини, не присуд, і до даних:
  · вісь днів — завжди 1 травня – 31 серпня, хоч би якого дня почався ряд: порожній початок мусить бути видно;
  · міліметр у нижній частині такий самий завдовжки, як у верхній: різниця поруч із ростом не здається ні більшою, ні меншою;
  · лінія рветься лише в того приладу, чия доба неповна, — другий міряв далі, і його ріст видно; різниця — лише де повна спільна доба.
    Нічого не зʼєднано й не вгадано; доба сама-одна між двома порожніми — точкою, бо лінії з неї нема;
  · неповна доба саморобного сіра, TOMST — заштрихована, разом — одне на одному. Слова «мовчав» самого немає: прилад міг писати на
    упорі. Збитий на добу годинник, доби до монтажу й після останнього зчитування названо окремо — це не тиша;
  · поділку, чий підпис наліз би на сусідній, пропущено; нуль і краї — в останню чергу.
"""

from __future__ import annotations

import argparse
import contextlib
import csv
import datetime as dt
import importlib
import io
import itertools
import math
import re
import sys
import tempfile
import xml.etree.ElementTree as ET
from pathlib import Path
from typing import NamedTuple

tomst = importlib.import_module("11_tomst_rhythm")   # вікно, доба за UTC+3, розбір приїздів — правила там
BadFile = tomst.BadFile

FIRST, LAST = (dt.date.fromisoformat(d) for d in tomst.SEASON)
DAYS = (LAST - FIRST).days + 1
W, H = 1800, 1000                                    # десяті міліметра: ширина тексту A4, третина сторінки
LEFT, RIGHT, TOP, FOOT, BETWEEN = 110, 1540, 90, 178, 90
BLACK, ORANGE, GREY = "#000000", "#e07b00", "#d9d9d9"
MONTHS = ("травня", "червня", "липня", "серпня")
GAPS = {"sensor": "s", "tomst": "t", "tomst+sensor": "st", "clock": "c", "tomst+clock": "tc", "together": "o", "few": "o"}
SHADE = (("s", GREY), ("t", "url(#hatch)"))


class Day(NamedTuple):
    """Доба кривої, мм. `apart` — лише коли доба повна в обох разом: різницю рахують за спільними годинами."""
    day: int
    tomst: float | None
    ours: float | None
    apart: float | None


def comma(v: float, digits: int = 1, sign: bool = False) -> str:
    return f"{v:{'+' if sign and round(v, digits) else ''}.{digits}f}".replace(".", ",").replace("-", "−")


def read_daily(text: str) -> tuple[list[Day], dict[int, str]]:
    """Крива 11-го → доби, де є хоч один рівень, і {день: чого бракує}."""
    table = csv.DictReader(text.splitlines())
    if missing := {"day", "tomst_um", "sensor_um", "gap"} - set(table.fieldnames or ()):
        raise BadFile(f"у кривій немає стовпчика {', '.join(sorted(missing))} — прогнати 11_tomst_rhythm.py --daily ще раз")
    rows, gaps = [], {}
    for n, row in enumerate(table, 2):
        try:
            day = (dt.date.fromisoformat(row["day"]) - FIRST).days
            p, q = (float(row[k]) / 1000 if row[k] else None for k in ("tomst_um", "sensor_um"))
            if row["gap"]:
                gaps[day] = GAPS[row["gap"]]
            elif None in (p, q):
                raise ValueError
        except (KeyError, TypeError, ValueError):
            raise BadFile(f"крива, рядок {n}: не прочитано — «{','.join(str(v) for v in row.values())}»") from None
        rows.append(Day(day, p, q, None if row["gap"] else q - p))
    if any(not 0 <= r.day < DAYS for r in rows):
        raise BadFile(f"у кривій є дні поза {tomst.SEASON[0]} … {tomst.SEASON[1]} — це проба з іншим вікном, не для сторінки")
    if all(r.apart is None for r in rows):
        raise BadFile("у кривій жодної доби, де міряли обидва")
    return sorted(rows), gaps


def read_kinds(text: str) -> list[tuple[float, bool]]:
    """Приїзди → [(мить, чи поломка)]. Без четвертого слова риска збрехала б, тож відмова."""
    out = []
    for n, line in enumerate(text.splitlines(), 1):
        if not (went := tomst.read_trips(line)):
            continue
        word = (re.split(r"[,;\t]", line) + [""] * 4)[3].strip().lower()
        if not word.startswith(("план", "полом")):
            raise BadFile(f"файл приїздів, рядок {n} «{line}»: четвертим словом треба «план» чи «поломка»")
        out.append((went[0][0], word.startswith("полом")))
    return sorted(set(out))


def ticks(low: float, high: float) -> list[float]:
    """Поділки, кратні 1, 2 чи 5, — до шести на відрізок."""
    step = next(s for p in range(-2, 6) for s in (10.0**p, 2 * 10.0**p, 5 * 10.0**p) if (high - low) / s <= 6)
    return [k * step for k in range(math.ceil(low / step - 1e-9), math.floor(high / step + 1e-9) + 1)]


def apart_enough(marks: list[float], mm: float) -> list[float]:
    """Поділки, чиї підписи не налазять один на один: спершу нуль, тоді краї, тоді решта."""
    kept: list[float] = []
    for v in sorted(marks, key=lambda v: (abs(v) > 1e-9, v not in (marks[0], marks[-1]), abs(v))):
        if all(abs(v - u) * mm >= 32 for u in kept):
            kept.append(v)
    return sorted(kept)


def runs(rows: list[tuple[int, float]]) -> list[list[tuple[int, float]]]:
    """Відрізки сусідніх діб: між ними лінія рветься."""
    return [[(d, v) for _, (d, v) in g] for _, g in itertools.groupby(enumerate(rows), lambda p: p[1][0] - p[0])]


def in_words(day: int) -> str:
    when = FIRST + dt.timedelta(days=day)
    return f"{when.day} {MONTHS[when.month - 5]}"


def plain(v: float) -> str:
    """Число таким, яким його дали: 0,12, а не 0,1."""
    return (comma(v, 3).rstrip("0").rstrip(",")) or "0"


def draw(rows: list[Day], gaps: dict[int, str], trips: list[tuple[float, bool]] | None, slip: float | None = None, slid: float | None = None) -> str:
    ref, ours, apart = ([(r.day, r[i]) for r in rows if r[i] is not None] for i in (1, 2, 3))
    room = slip or 0.0
    up, low = ((min(0.0, *v), max(0.0, *v)) for v in ([v for _, v in (*ref, *ours)], [-room, room, *(v for _, v in apart)]))
    whole = max(up[1] - up[0] + low[1] - low[0], 0.05)               # рівний нуль усюди — теж картинка, а не ділення на нуль
    mm = (H - TOP - FOOT - BETWEEN) / whole                            # одна довжина міліметра на обидві частини
    zero_up, zero_low = TOP + up[1] * mm, H - FOOT + low[0] * mm
    day_w = (RIGHT - LEFT) / DAYS

    def x(day: float) -> float:
        return LEFT + day * day_w

    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {W} {H}" width="180mm" height="100mm" font-family="Helvetica, Arial, sans-serif" font-size="30">',
           "<title>Зміна радіуса сосни за двома дендрометрами, 1 травня – 31 серпня 2027</title>",
           '<defs><pattern id="hatch" width="14" height="14" patternUnits="userSpaceOnUse" patternTransform="rotate(45)">'
           '<line x1="0" y1="0" x2="0" y2="14" stroke="#808080" stroke-width="4"/></pattern></defs>',
           f'<rect width="{W}" height="{H}" fill="#ffffff"/>']

    def text(px: float, py: float, said: str, more: str = "") -> None:
        out.append(f'<text x="{px:.1f}" y="{py:.1f}"{more}>{said}</text>')

    parts = ((TOP, TOP + (up[1] - up[0]) * mm), (H - FOOT - (low[1] - low[0]) * mm, H - FOOT))
    for who, fill in SHADE:                                            # спершу неповні доби, тоді все інше; штрихи видно й на сірому
        for run in runs([(d, 0.0) for d, short in sorted(gaps.items()) if who in short]):
            for a, b in parts:
                out.append(f'<rect class="gap-{who}" x="{x(run[0][0]):.1f}" y="{a:.1f}" width="{len(run) * day_w:.1f}" height="{b - a:.1f}" fill="{fill}"/>')
    if slip:
        out += [f'<line class="slip" x1="{LEFT}" y1="{zero_low + s * slip * mm:.1f}" x2="{RIGHT}" y2="{zero_low + s * slip * mm:.1f}" stroke="#000000" stroke-width="3" stroke-dasharray="14 10"/>'
                for s in (-1, 1)]                                     # не сірим: сіре тут — неповна доба, і на сірому тлі її не було б видно
    for (lo, hi), zero, signed in ((up, zero_up, False), (low, zero_low, True)):
        marks = ticks(lo, hi)
        digits = next(n for n in (0, 1, 2) if n == 2 or all(abs(v * 10**n - round(v * 10**n)) < 1e-9 for v in marks))
        for v in apart_enough(marks, mm):                              # і нуль тонкий та сірий: у розриві чорний удавав би виміряну різницю
            y = zero - v * mm
            out.append(f'<line class="grid" x1="{LEFT}" y1="{y:.1f}" x2="{RIGHT}" y2="{y:.1f}" stroke="{"#808080" if abs(v) < 1e-9 else "#c8c8c8"}" stroke-width="{2 if abs(v) < 1e-9 else 1}"/>')
            text(LEFT - 14, y + 10, comma(v, digits, signed), ' class="tick" text-anchor="end"')
    for i, month in enumerate(MONTHS):
        at = x((dt.date(FIRST.year, 5 + i, 1) - FIRST).days)
        for a, b in parts:
            out.append(f'<line x1="{at:.1f}" y1="{a:.1f}" x2="{at:.1f}" y2="{b:.1f}" stroke="#c8c8c8" stroke-width="1"/>')
        text(at, H - FOOT + 38, f"1 {month}")
    text(RIGHT, H - FOOT + 38, "31 серпня", ' text-anchor="end"')

    for name, colour, series, zero in (("TOMST", BLACK, ref, zero_up), ("саморобний", ORANGE, ours, zero_up), ("різниця", BLACK, apart, zero_low)):
        for run in runs(series):
            dots = [(x(d + 0.5), zero - v * mm) for d, v in run]
            if len(dots) == 1:
                out.append(f'<circle class="{name}" cx="{dots[0][0]:.1f}" cy="{dots[0][1]:.1f}" r="5" fill="{colour}"/>')
            else:
                out.append(f'<polyline class="{name}" points="{" ".join(f"{a:.1f},{b:.1f}" for a, b in dots)}" fill="none" stroke="{colour}" stroke-width="5" stroke-linejoin="round"/>')
    ends = [zero_up - series[-1][1] * mm + 10 for series in (ref, ours)]      # підписи збоку: кольору на чорно-білому друку не видно
    if abs(ends[0] - ends[1]) < 34:
        middle, side = sum(ends) / 2, 17 if ends[0] <= ends[1] else -17
        ends = [middle - side, middle + side]
    for name, colour, y in zip(("TOMST", "саморобний"), (BLACK, ORANGE), ends, strict=True):
        text(RIGHT + 16, y, name, f' fill="{colour}" font-weight="bold"')

    drawn = [0, 0]
    for came, broke in sorted(trips or (), key=lambda v: v[1]):         # поломки — поверх: планова риска того ж дня їх не сховає
        at = x((came + tomst.TZ) / 86400 - (FIRST - dt.date(1970, 1, 1)).days)
        if LEFT <= at <= RIGHT:
            drawn[broke] += 1
            out.append(f'<path class="{"broke" if broke else "plan"}" d="M{at - 12:.1f} {TOP - 30} h24 l-12 24 z" fill="{BLACK if broke else "#ffffff"}" stroke="#000000" stroke-width="3"/>')

    text(LEFT, 36, f"Зміна радіуса від {in_words(apart[0][0])}, мм", ' font-weight="bold"')
    band = (f"рама сповзла на {plain(slid)}, виміряно на дереві" if slid is not None else "на скільки могла сповзти рама — НЕ МІРЯВ" if slip is None
            else f"пунктир — рама могла непомітно сповзти на ±{plain(slip)}" if slip else "сповзання рами не помічено, ±0")
    text(LEFT, H - FOOT - (low[1] - low[0]) * mm - 24, f'<tspan font-weight="bold">Саморобний мінус TOMST, мм</tspan>; {band}')

    y, at = H - 92, LEFT
    small = ' font-size="27"'
    if trips is None:
        text(at, y, "приїзди НЕ ЗАПИСАНО", small)
        at += 330
    else:
        for n, fill, said in ((drawn[0], "#ffffff", "за планом"), (drawn[1], BLACK, "через поломку")):
            out.append(f'<path d="M{at} {y - 22} h24 l-12 24 z" fill="{fill}" stroke="#000000" stroke-width="3"/>')
            text(at + 34, y, said := f"приїзди {said}: {n}", small)
            at += 34 + len(said) * 14 + 28
    for (who, fill), name in zip(SHADE, ("саморобний", "TOMST"), strict=True):
        out.append(f'<rect x="{at:.1f}" y="{y - 23}" width="34" height="26" fill="{fill}" stroke="#000000" stroke-width="1"/>')
        text(at + 44, y, said := f"{name}, неповних діб: {sum(who in short for short in gaps.values())}", small)
        at += 44 + len(said) * 14 + 28
    before, after = rows[0].day, DAYS - 1 - rows[-1].day
    notes = [f"неповна доба — менш як {tomst.DAY_BINS} півгодини з {tomst.PER_DAY}: мовчав, стояв на упорі чи не зчитано"] if any(set("st") & set(g) for g in gaps.values()) else []
    notes += [f"годинник саморобного збито, діб: {n} — чи писав він тоді, не доведено"] if (n := sum("c" in g for g in gaps.values())) else []
    notes += [f"писали обидва, та не разом, діб: {n}"] if (n := sum("o" in g for g in gaps.values())) else []
    notes += [f"крива — від {in_words(before)}, другої доби після монтажу, доти діб: {before}"] if before else []
    notes += [f"далі {in_words(rows[-1].day)} ще не зчитано, діб: {after}"] if after else []
    lines = [""]
    for note in notes:                                                  # не вміщається в рядок — у наступний
        lines[-1:] = [f"{lines[-1]}; {note}".lstrip("; ")] if len(lines[-1]) + len(note) < 122 else [lines[-1], note]
    for i, line in enumerate(lines):
        text(LEFT, H - 58 + 28 * i, line, ' class="note" font-size="24"')
    return "\n".join([*out, "</svg>"]) + "\n"


def selftest() -> int:
    bad: list[str] = []

    def check(name: str, ok: bool, got: object = "") -> None:
        print(f"  {'ok' if ok else '✗'}  {name}" + ("" if ok else f" — {got}"))
        if not ok:
            bad.append(name)

    def daily(level, blank: dict[int, str]) -> str:
        out = [tomst.DAILY]                                             # шапка — з 11: розійдуться назви стовпчиків — почервоніє тут
        for d in range(DAYS):
            p, q = (f"{v:.1f}" for v in level(d))
            why = blank.get(d, "")
            out.append(",".join((str(FIRST + dt.timedelta(days=d)), "" if "tomst" in why else p, "" if {"sensor", "clock"} & set(why.split("+")) else q, "", "", why)))
        return "\n".join(out) + "\n"

    def shot(level=lambda d: (10.0 * d, 12.0 * d), blank=None, trips="2027-05-01,00:00,01:00,план\n", slip=0.3, slid=None, cut=slice(None)):
        head, *rows = daily(level, blank or {}).splitlines()
        svg = draw(*read_daily("\n".join([head, *rows[cut]])), None if trips is None else read_kinds(trips), slip, slid)
        return svg, ET.fromstring(svg)

    def named(tree, kind: str) -> list:
        return [e for e in tree.iter() if e.get("class") == kind]

    def points(tree, kind: str) -> list[list[tuple[float, float]]]:
        return [[tuple(map(float, p.split(","))) for p in e.get("points").split()] for e in named(tree, kind) if e.get("points")]

    day_w = (RIGHT - LEFT) / DAYS
    svg, tree = shot()
    (ours,), (ref,), (gone,) = (points(tree, k) for k in ("саморобний", "TOMST", "різниця"))
    check("повний сезон — три суцільні лінії, точка на добу", [len(v) for v in (ours, ref, gone)] == [DAYS] * 3, [len(v) for v in (ours, ref, gone)])
    check("TOMST чорний, саморобний помаранчевий — як на сторінці", [named(tree, k)[0].get("stroke") for k in ("TOMST", "саморобний")] == ["#000000", "#e07b00"])
    rise, drop = ref[0][1] - ref[-1][1], gone[0][1] - gone[-1][1]
    check("міліметр унизу такий самий, як угорі: 1.22 мм росту і 0.244 різниці — рівно вп'ятеро", abs(rise / drop - 5) < 0.01, (rise, drop))
    check("саморобний, що показав більше, вищий за TOMST, і різниця — над нулем", ours[-1][1] < ref[-1][1] and gone[-1][1] < gone[0][1])
    check("доба стоїть посередині свого дня", abs(ref[0][0] - (LEFT + day_w / 2)) < 0.1 and abs(ref[-1][0] - (RIGHT - day_w / 2)) < 0.1, (ref[0], ref[-1]))
    check("усе всередині полів", all(LEFT <= a <= RIGHT and TOP <= b <= H - FOOT for line in (ours, ref, gone) for a, b in line))

    blank = {10: "sensor", 11: "sensor", 12: "tomst+sensor", 30: "tomst", 50: "clock", 52: "together", 60: "tomst+clock"}
    svg, tree = shot(blank=blank)
    where = {who: sorted({(round((float(g.get("x")) - LEFT) / day_w), round(float(g.get("width")) / day_w)) for g in named(tree, f"gap-{who}")}) for who in "st"}
    check("неповні доби саморобного — сірі, TOMST — штриховані, спільна — і так, і так", where == {"s": [(10, 3)], "t": [(12, 1), (30, 1), (60, 1)]}
          and len(named(tree, "gap-s")) == 2, where)
    order = [e.get("class") for e in tree.iter() if (e.get("class") or "").startswith("gap")]
    check("штрихи лягають поверх сірого, а не під нього", order == sorted(order), order)
    lens = {k: [len(v) for v in points(tree, k)] for k in ("TOMST", "саморобний", "різниця")}
    check("лінія рветься лише там, де не міряв саме цей прилад; різниця — де немає спільної доби", lens == {
          "TOMST": [12, 17, 29, DAYS - 61], "саморобний": [10, 37, 9, DAYS - 61], "різниця": [10, 17, 19, 7, DAYS - 61]}, lens)
    check("доба-самотина між двома порожніми — точкою", len([e for e in named(tree, "різниця") if e.tag.endswith("circle")]) == 1)
    check("лічба під графіком: по приладах, а годинник і «не разом» — окремо", all(said in svg for said in (
          "саморобний, неповних діб: 3<", "TOMST, неповних діб: 3<", "годинник саморобного збито, діб: 2", "писали обидва, та не разом, діб: 1")))
    check("неповних діб не було — нуль написано, а приміток немає", "саморобний, неповних діб: 0<" in shot()[0] and [e.text for e in named(shot()[1], "note")] == [None]
          and "мовчав" not in shot()[0])
    svg, tree = shot(blank=dict.fromkeys(range(75, DAYS), "sensor"))
    check("логер помер у липні — ріст TOMST видно до кінця серпня", [len(v) for v in points(tree, "TOMST")] == [DAYS] and [len(v) for v in points(tree, "саморобний")] == [75])
    svg, tree = shot(cut=slice(14, None))
    check("пізній монтаж: вісь та сама, «від» — справжній день, а порожній початок названо", abs(points(tree, "TOMST")[0][0][0] - (LEFT + 14.5 * day_w)) < 0.1
          and "Зміна радіуса від 15 травня, мм" in svg and "крива — від 15 травня, другої доби після монтажу, доти діб: 14" in svg, re.findall("Зміна радіуса від [^<]*", svg))
    check("сезон не дочитано — названо, скільки діб попереду", "далі 9 липня ще не зчитано, діб: 53" in shot(cut=slice(0, 70))[0])

    svg, tree = shot(trips="2027-05-08,11:20,12:45,план\n2027-06-01;09:00;09:40;Поломка, акумулятор\n2027-09-05,10:00,11:00,план\n")
    marks = named(tree, "plan"), named(tree, "broke")
    check("приїзд за планом — порожня риска, через поломку — зафарбована, після вікна — жодної", [len(m) for m in marks] == [1, 1]
          and "приїзди за планом: 1<" in svg and "приїзди через поломку: 1<" in svg
          and [m[0].get("fill") for m in marks] == ["#ffffff", BLACK], [len(m) for m in marks])
    spot = float(re.match(r"M([\d.]+)", marks[0][0].get("d")).group(1)) + 12
    check("риска — у свою мить", abs(spot - (LEFT + (7 + (11 + 20 / 60) / 24) * day_w)) < 0.2, spot)
    check("без файла приїздів — «НЕ ЗАПИСАНО», а не «не було»", "приїзди НЕ ЗАПИСАНО" in shot(trips=None)[0])
    same = [e.get("class") for e in shot(trips="2027-06-01,08:00,08:30,поломка\n2027-06-01,15:00,15:30,план\n")[1].iter() if e.get("class") in ("plan", "broke")]
    check("поломку й план одного дня — поломка поверх", same == ["plan", "broke"], same)
    svg, tree = shot(slip=0.12)
    line, edges = points(tree, "різниця")[0], [float(e.get("y1")) for e in named(tree, "slip")]
    check("сповзання — пунктир на ±0,12 довкола нуля різниці, і написано 0,12, а не 0,1", len(edges) == 2 and "сповзти на ±0,12<" in svg
          and all(abs(abs(e - line[0][1]) / ((line[0][1] - line[-1][1]) / 0.244) - 0.12) < 0.002 for e in edges), (edges, line[0], line[-1]))
    check("сірим намальовано лише неповні доби", {e.get("class") for e in shot(blank=blank, slip=0.4)[1].iter() if e.get("fill") == GREY} == {"gap-s", None}
          and not [e for e in shot(slip=0.4)[1].iter() if e.get("fill") == GREY and e.get("class")])
    check("сповзання 0 — вимір, а не «НЕ МІРЯВ»; видиме сповзання — без «непомітно»", "±0<" in shot(slip=0.0)[0] and "рама сповзла на 0,5" in shot(slip=None, slid=0.5)[0]
          and not any(said in shot(slip=v, slid=w)[0] for v, w in ((0.0, None), (None, 0.5)) for said in ("НЕ МІРЯВ", "непомітно сповзти")))
    zero = [e for e in shot()[1].iter() if e.get("class") == "grid" and e.get("stroke-width") == "2"]
    check("нуль — тонкий і сірий: у розриві він не вдає виміряної різниці", len(zero) == 2 and all(e.get("stroke") == "#808080" for e in zero))
    check("сповзання не міряно — так і сказано, смуги немає", "НЕ МІРЯВ" in shot(slip=None)[0] and not named(shot(slip=None)[1], "slip"))
    for name, level in (("стовбур усох", lambda d: (-5.0 * d, -4.0 * d)), ("нуль усюди", lambda d: (0.0, 0.0)), ("7 мм росту", lambda d: (57.0 * d, 30.0 * d))):
        lines = [p for k in ("TOMST", "саморобний", "різниця") for v in points(shot(level, slip=None)[1], k) for p in v]
        check(f"{name} — усе в полях", all(TOP - 0.1 <= b <= H - FOOT + 0.1 for _, b in lines))
    for name, level, kw in (("0.05 мм росту при ±0,4", lambda d: (0.4 * d, 0.5 * d), {"slip": 0.4}), ("2.4 мм росту, різниця 0.05", lambda d: (20.0 * d, 20.4 * d), {"slip": None})):
        spots = sorted(float(e.get("y")) for e in named(shot(level, **kw)[1], "tick"))
        check(f"підписи осей не злипаються: {name}", len(spots) >= 3 and all(b - a >= 28 for a, b in itertools.pairwise(spots)), spots)
    check("поділок до семи й на малому, й на великому", all(2 <= len(ticks(a, b)) <= 7 for a, b in ((0, 0.07), (0, 1.22), (-0.3, 0.9), (0, 7), (-41, 3))))

    def refuses(name: str, call) -> None:
        try:
            call()
        except BadFile as e:
            return check(name, True, e)
        check(name, False, "прийнято")
    refuses("крива старого зразка, без причини порожньої доби", lambda: read_daily("day,tomst_um,sensor_um\n2027-05-01,1,2\n"))
    refuses("невідома причина", lambda: read_daily("day,tomst_um,sensor_um,gap\n2027-05-01,,,щось\n"))
    refuses("дні поза вікном присуду", lambda: read_daily("day,tomst_um,sensor_um,gap\n2027-09-01,1,2,\n"))
    refuses("жодної спільної доби", lambda: read_daily("day,tomst_um,sensor_um,gap\n2027-05-01,,,sensor\n"))
    refuses("приїзд без слова «план» чи «поломка»", lambda: read_kinds("2027-05-08,11:20,12:45\n"))

    with tempfile.TemporaryDirectory() as tmp:
        box = Path(tmp)
        (box / "d.csv").write_text(daily(lambda d: (10.0 * d, 12.0 * d), {}), encoding="utf-8")
        (box / "t.csv").write_text("2027-05-08,11:20,12:45,план\n", encoding="utf-8-sig")
        with contextlib.redirect_stdout(io.StringIO()):
            def run(trips: str, *more: str, out: str = "o.svg") -> int:
                return main(["--daily", str(box / "d.csv"), "--trips", str(box / trips), "--slip-mm", "0,4", *more, "--out", str(box / out)])
            codes = [run("t.csv"), run("nema.csv")]
            left = (box / "o.svg").exists()
            codes += [run("t.csv", "--slid-mm", "0,5"), run("t.csv", out="d.csv"), run("t.csv")]
        check("відмова старого графіка не лишає, а чужого файла не чіпає", not left and (box / "d.csv").read_text(encoding="utf-8").startswith("day,"))
        check("коди: намальовано 0, файла немає 1, обидва ключі сповзання 1, чужий файл 1; десяткова кома — число", codes == [0, 1, 1, 1, 0] and "±0,4" in (box / "o.svg").read_text(encoding="utf-8"), codes)
    print(f"{'✗ ' + str(len(bad)) + ' не пройшло' if bad else 'самотест: усе пройшло'}")
    return 1 if bad else 0


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.error = lambda said: sys.exit(f"❌ {said} — усі ключі: --help")
    p.add_argument("--daily", type=Path, help="крива 11_tomst_rhythm.py --daily")
    p.add_argument("--trips", type=Path, help="файл приїздів: 2027-05-08,11:20,12:45,план — день, приїхав, поїхав, план чи поломка")
    p.add_argument("--slip-mm", type=tomst.number, help="№ 31 сторінки: на скільки могла сповзти рама, мм")
    p.add_argument("--slid-mm", type=tomst.number, help="замість --slip-mm, коли сповзання видно: на скільки рама сповзла, мм")
    p.add_argument("--out", type=Path, help="куди записати SVG")
    p.add_argument("--selftest", action="store_true")
    a = p.parse_args(argv)
    if a.selftest:
        return selftest()
    if not a.daily or not a.out:
        print("❌ потрібні --daily і --out (або --selftest)")
        return 1
    try:
        if a.out.exists():                        # старий графік не мусить пережити прогін, що нового не дав
            if not a.out.read_text(encoding="utf-8", errors="replace").startswith("<svg"):
                raise BadFile(f"--out {a.out}: там уже лежить інший файл, не графік — назвати інше імʼя")
            a.out.unlink()
        for name, v in (("--slip-mm", a.slip_mm), ("--slid-mm", a.slid_mm)):
            if v is not None and not 0 <= v < 20:
                raise BadFile(f"{name} {v:g}: треба міліметри, від нуля; не міряв — ключа не давати")
        if None not in (a.slip_mm, a.slid_mm):
            raise BadFile("--slip-mm чи --slid-mm — одне з двох: рядок 31 сторінки каже котре")
        rows, gaps = read_daily(a.daily.read_text(encoding="utf-8"))
        trips = read_kinds(a.trips.read_text(encoding="utf-8-sig")) if a.trips else None
        a.out.write_text(draw(rows, gaps, trips, a.slip_mm, a.slid_mm), encoding="utf-8")
    except (BadFile, OSError) as e:
        print(f"❌ {e}")
        return 1
    print(f"графік — {a.out}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
