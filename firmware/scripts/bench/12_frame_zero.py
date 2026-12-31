#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""12_frame_zero.py — нуль рами: на скільки мікрометрів рама пілота рухається сама, без дерева, на кожен градус повітря (HW.54).

Щуп стоїть на титановій мішені, що не росте й не сохне; вузол живе надворі під дахом і пише сам. Що рахувати й де межі — аркуш
рами, docs/protocols/hardware/pilot_frame_sheet.md §4, крок 0; міняти їх там. Останній рядок звіту — готове для клітинки № 44
сторінки вересня (docs/protocols/hardware/pilot_september_page.md).

    08_logger_readout.py map install.txt … outdoor.txt --out zero.csv
    12_frame_zero.py --logger zero.csv --um-per-reading 0.153 --from 2027-03-21T18:00 --sun 2027-04-03,09:00,13:00
    12_frame_zero.py --selftest                          # `make -C firmware/test frame_zero`

--from — коли рами востаннє торкнулись (поворот на сонце — у --sun); полагодив трубку, дашок чи кабель — рахувати наново від тієї миті.
--sun — день і години, коли дашок стояв на сонці: від миті, як раму повернули, до миті, як повернули назад; кілька днів — кілька
разів. Години всюди — як на годиннику в кімнаті: літній час скрипт знає сам.
--um-per-reading — те саме число, що для 11_tomst_rhythm.py, зі знаком: мкм росту стовбура на відлік.
Код виходу: 0 добре · 1 файли чи ключі не ті · 2 НЕ МІРЯВ, чого бракує — у звіті · 3 вирішує founder · 4 більше за 0.3.

Як рахує. «Показ увечері мінус показ уранці» не годиться: рама ще й повзе, і сповзання за ніч стало б мікрометрами на градус.
Тому беруться дві доби довкола ночі, і найменші квадрати ділять показ на сповзання (парабола), тепло (яким повітря було кілька
годин тому: рама запізнюється) і сходинку там, де могли торкнутись руки, — після сонячних годин і після зниклого живлення. Що в
поділ не вклалось, іде в похибку ночі: раму зрушили, а --from чи --sun цього не каже, — ніч поруч випадає, а не бреше.

`[вибір]` машини, не присуд: ніч — від полудня до полудня за UTC+3, «день» — найтепліше перед найхолоднішим, за годинами в тіні;
ніч у рахунку, коли придатні 64 з 96 півгодин, а похибка її числа — до 0.1; запізнення одне на всі ночі, від −1 до 6 годин, і
вибирають його лише такі ночі; не тінь — ще й година до сонця та дві після; розкид — найдальша від середнього ніч; «до 0.3» судить
середнє модулів, а ніч понад межу звіт називає; хід на сонці — за другою половиною тих годин: доти рама ще гріється.

Стелі:
  · мертвий датчик дав би ідеальний нуль. Живого видно з файла: у струбцині, на упорі й на рамі шток стояв у різних місцях; ніде не
    рушив — звіт числа в клітинку не дає. А шток, що застряг уже на рамі, виглядає як нерухома рама — знявши останній файл, доки рама
    ще стоїть, натиснути на щуп: показ мусить піти;
  · тертя штока ховає початок кожного повороту: рама гнеться на 7 мкм від 1 Н (аркуш §3), тож 60 г подвоєного тертя, з ваг, — це
    ≈ 4 мкм, а вся межа 0.3 за ніч, на 12 °C холоднішу, — 3.6;
  · зсув рами, про який не сказано: від ≈ 12 мкм ночі поруч випадають самі, а дрібнішого не видно — за 5–9 мкм така ніч хибить і на 0.5;
  · пластина й шток вистигають не разом, і того ходу одне запізнення на всіх не бачить: у моделі за сталих 20 і 35 хв число менше за
    розмах ночі на градус на 0.02–0.05, за 20 і 60 — на 0.07–0.13;
  · дві доби сусідніх ночей спільні наполовину, тож «±» ночей поспіль — зазвичай три чверті справжнього розкиду, а буває й половина;
  · волога деревини, що ходить у такт із теплом, лягає в те саме число;
  · на сонці гріється й термометр. Тих годин у рахунку ночей немає, а «хід понад тепло» лічено від нього. Краще з 9 до 13: коли сонце
    застане найтепліші години, «дня» для ночі після не видно, і вона випаде. Котрий із двох поворотів зрушив раму, теж не видно, тож
    хід — від і до; а дві сходинки назустріч одна одну ховають;
  · годинник на LSI між зчитуваннями хибить на ≈ 1 % часу до найближчого, тож сонячні години певні, коли файл знято того ж дня.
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
import random
import re
import subprocess
import sys
import tempfile
from collections.abc import Callable
from pathlib import Path
from statistics import fmean as mean
from statistics import median
from typing import NamedTuple
from zoneinfo import ZoneInfo

tomst = importlib.import_module("11_tomst_rhythm")   # розбір CSV логера: епохи, NA, упор доріжки, масштаб — правила там
solve = importlib.import_module("10_dendro_cal").solve

COLDER, GOOD, DAY_MAX = 10.0, 0.30, 10.0             # °C · мкм на градус · мкм за добу — аркуш рами
KYIV = ZoneInfo("Europe/Kyiv")
DAY = tomst.PER_DAY                                    # комірка — пів години
ENOUGH, HISS = 2 * DAY * 2 // 3, GOOD / 3            # комірок із двох діб · мкм на градус
LAGS = (0, 2, -2, 4, 6, 8, 10, 12)                   # комірок; відʼємне — рама випереджає термометр
BEFORE, AFTER = 2, 4                                 # комірок довкола сонячних годин, що теж не тінь: вистигання, хід LSI
BRIDGE = 6                                           # комірок: коротшу дірку в температурі закрито прямою
STIR = 100.0                                         # мкм: стільки проходить лише живий шток, і лише від рук


# ── вхід ─────────────────────────────────────────────────────────────────────

def moment(text: str) -> float:
    """Години — як на годиннику в кімнаті: нуль рами міряють і до, і після переходу на літній час. Назвали пояс — береться він."""
    try:
        got = dt.datetime.fromisoformat(text)
    except ValueError:
        raise tomst.BadFile(f"«{text}»: треба день і годину, 2027-03-21T18:00") from None
    return (got if got.tzinfo else got.replace(tzinfo=KYIV)).timestamp()


def slot(t: float) -> int:
    return int(t + tomst.TZ) // tomst.BIN


def sunny(text: str) -> tuple[int, int]:
    """«2027-04-03,09:00,13:00» → перша й остання комірка на сонці."""
    day, *hours = (x.strip() for x in text.split(","))
    came, left = (moment(f"{day}T{x:0>5}") for x in hours) if len(hours) == 2 else (0.0, 0.0)
    if left <= came:
        raise tomst.BadFile(f"--sun «{text}»: треба день, від і до — 2027-04-03,09:00,13:00")
    return slot(came), slot(left - 1)


def bridge(air: dict[int, float]) -> dict[int, float]:
    """Одна `NA` в температурі забирала б вісім показів, по одному на кожне запізнення; повітря за таку дірку ходить рівно."""
    out = dict(air)
    for a, b in itertools.pairwise(sorted(air)):
        if b - a <= BRIDGE:
            out |= {k: air[a] + (air[b] - air[a]) * (k - a) / (b - a) for k in range(a + 1, b)}
    return out


# ── рахунок ──────────────────────────────────────────────────────────────────

def nights(air: dict[int, float]) -> list[tuple[int, float, float]]:
    """[(північ, день °C, ніч °C)]. air — без сонячних годин: термометр тоді грівся разом із рамою."""
    out = []
    for noon in range(min(air, default=0) // DAY * DAY + DAY // 2, max(air, default=0) + 1, DAY):
        own = [k for k in range(noon, noon + DAY) if k in air]
        if own:
            low = min(own, key=air.__getitem__)
            out.append((noon + DAY // 2, max(air[k] for k in own if k <= low), air[low]))
    return out


def around(r: dict[int, float], air: dict[int, float], mid: int, sun: set[int], lags: tuple[int, ...]) -> list[int]:
    """Придатні комірки двох діб довкола mid. Повітря є на КОЖНОМУ запізненні: інакше виграло б те, де комірок менше. Сонячних
    немає — ані самих, ані тих, що беруть звідти повітря на котромусь із lags: на сонці висів і термометр."""
    return [k for k in range(mid - DAY, mid + DAY) if k in r and k not in sun and all(k - lag in air for lag in LAGS)
            and sun.isdisjoint(k - lag for lag in lags)]


class Split(NamedTuple):
    slope: float                                     # мкм на градус
    noise: float                                     # похибка slope: від шуму показу й від того, чого цей поділ не знає
    miss: float                                      # сума квадратів лишку
    line: Callable[[int], float]                     # комірка → показ без лишку
    steps: dict[int, float]                          # перша комірка після шва → сходинка, мкм


def dot(a, b) -> float:
    return sum(x * y for x, y in zip(a, b, strict=True))


def split(r: dict[int, float], air: dict[int, float], own: list[int], seams: list[int], lag: int) -> Split:
    """Показ на комірках own = рівень + сповзання (парабола) + сходинка на кожному шві + slope × повітря lag комірок тому."""
    cuts = sorted({next(k for k in own if k >= s) for s in seams if own[0] < s <= own[-1]})     # шви без виміру між ними — один

    def cold(k: int) -> list[float]:
        u = (k - own[0]) / len(own)
        return [1.0, u, u * u, *(float(k >= c) for c in cuts)]
    base, heat = [cold(k) for k in own], [air[k - lag] for k in own]
    like = solve(base, heat)
    pure = [h - dot(like, x) for h, x in zip(heat, base, strict=True)]      # тепло, якого не сплутати ні зі сповзанням, ні зі сходинкою
    weight = dot(pure, pure)                                                # °C²; майже нуль — температура стояла
    slope = dot(pure, (r[k] for k in own)) / weight if weight > 1 else 0.0
    c = solve(base, [r[k] - slope * h for k, h in zip(own, heat, strict=True)])

    def line(k: int) -> float:
        return dot(c, cold(k)) + slope * air[k - lag]
    left = [r[k] - line(k) for k in own]
    miss = dot(left, left)
    # шум скаче довкола нуля, а після дотику лишок стоїть з одного боку: тоді сусідні півгодини кажуть одне й те саме, і похибка більша
    same = max(0.0, dot(left[1:], left[:-1]) / miss) if miss else 0.0
    noise = math.sqrt(miss / (len(own) - len(c) - 1) / weight * (1 + same) / (1 - same)) if weight > 1 else math.inf
    return Split(slope, noise, miss, line, dict(zip(cuts, c[3:], strict=True)))


def calm(r: dict[int, float]) -> dict[int, float]:
    """Середнє пʼяти сусідніх показів: розмах самих показів за добу — здебільшого шум."""
    return {k: mean(r[j] for j in range(k - 2, k + 3) if j in r) for k in r}


# ── звіт ─────────────────────────────────────────────────────────────────────

def signed(v: float, digits: int) -> str:
    return f"{round(v, digits) + 0.0:+.{digits}f}"            # «+ 0.0» — щоб нуль не мав мінуса


def blind(since: str, rows: dict, r: dict[int, float], air: dict[int, float], stuck: bool) -> str:
    """Чому міряти нема чим; порожньо — показ і температура є."""
    if not rows:
        return f"від {since} у файлі немає виміру з часом: або --from не той, або бракує ще одного зчитування (08 capture, тоді `map`)"
    if not r:
        return "показу немає: " + ("увесь — на упорі доріжки, шток поза ходом чи мокрий обрив дроту" if stuck else "датчик чи дріт")
    if not air:
        return "температури немає: термометр біля рами мовчить"
    if len(air) >= DAY and max(air.values()) - min(air.values()) < 1:
        return f"температура весь час {air[max(air)]:.1f} °C: термометр мертвий або вузол удома"
    return ""


def still(text: str, scale: float, start: float) -> bool:
    """За весь файл, і вдома, показ не пройшов і STIR: мертвий датчик це чи нерухома рама, файл не розрізнить. Удома вільний шток стоїть
    на упорі, і це теж його місце; а упор уже на рамі — шток поза ходом чи мокрий обрив."""
    at = [int(x["reading"]) for x in csv.DictReader(text.splitlines()) if x["reading"] != "NA" and (
        tomst.TRACK[0] <= int(x["reading"]) <= tomst.TRACK[1] or (x["utc_unix"] != "NA" and float(x["utc_unix"]) < start))]
    return (max(at) - min(at)) * abs(scale) < STIR


def verdict(slopes: list[float], walk: float) -> tuple[str, str]:
    """Межі аркуша. slopes — ночі, мкм на градус; walk — найбільший хід за добу, мкм. Судить надруковане: 0.30 — ще добре."""
    said = {}
    if round(walk, 1) > DAY_MAX:
        said["founder"] = f"вирішує founder, до другого виїзду — понад {DAY_MAX:g} мкм за добу"
    if slopes and round(mean(map(abs, slopes)), 2) > GOOD:            # модулі: ніч у другий бік рами кращою не робить
        said["over"] = (f"більше за {GOOD:g} мкм на градус" + (", хоч і в різні боки" if min(slopes) < 0 < max(slopes) else "")
                        + " — перевірити трубку, дашок, кабель, по одному; після кожного — нові ночі й новий --from")
    if said:
        return next(iter(said)), "; ".join(said.values())
    if len(slopes) == 1:
        return "na", f"розкиду НЕ МІРЯВ — ніч одна; потрібна ще хоч одна, на {COLDER:g} °C холодніша за день"
    return ("good", f"добре — до {GOOD:g} мкм на градус") if slopes else ("na", "")


def answer(slopes: list[float]) -> str:
    """Клітинка № 44: «0,12 ± 0,04»."""
    if not slopes:
        return "№ 44: НЕ МІРЯВ"
    avg = mean(slopes)
    wide = f"{max(abs(k - avg) for k in slopes):.2f}" if len(slopes) > 1 else "НЕ МІРЯВ (одна ніч)"
    return "№ 44: " + f"{round(avg, 2) + 0.0:.2f} ± {wide}".replace(".", ",").replace("-", "−")


def report(text: str, scale: float, since: str, suns: list[str]) -> tuple[list[str], str]:
    tomst.check_scale(scale)
    start, hours = moment(since), [sunny(x) for x in suns]
    rows, out, stops = tomst.parse_logger(text, scale, (start, math.inf))
    r = tomst.cells((t, v[0]) for t, v in rows.items() if t >= start and t not in stops)
    # годинник на LSI хибить на години, тож за --from ще можуть стояти домашні покази: їх видно за стрибком у першу добу
    if moved := [b for a, b in itertools.pairwise(sorted(r)) if b < slot(start) + DAY and abs(r[b] - r[a]) > STIR]:
        first = moved[-1]
        start, r = float(first * tomst.BIN - tomst.TZ), {k: v for k, v in r.items() if k >= first}
        out.append(f"раму ще рухали о {dt.datetime.fromtimestamp(start, KYIV):%H:%M %Y-%m-%d}, показ стрибнув: рахую відтоді")
    rows = {t: v for t, v in rows.items() if t >= start}
    air = bridge(tomst.cells((t, v[1]) for t, v in rows.items()))
    if why := blind(since, rows, r, air, not stops.isdisjoint(rows)):
        return [*out, f"РАМА: НЕ МІРЯВ — {why}", answer([])], "na"
    born: dict[str, int] = {}                        # перша комірка кожної епохи живлення
    for x in csv.DictReader(text.splitlines()):
        if x["utc_unix"] != "NA" and float(x["utc_unix"]) >= start:
            born.setdefault(x["epoch"], slot(float(x["utc_unix"])))
    power, sun = sorted(born.values())[1:], {k for lo, hi in hours for k in range(lo - BEFORE, hi + AFTER + 1)}
    seams = [*power, *(hi + 1 for _, hi in hours)]
    if power:
        out.append(f"живлення зникало, разів — {len(power)}: стрибок показу там лічу руками, а не теплом")

    every = nights({k: t for k, t in air.items() if k not in sun})
    cold = [(mid, day, low) for mid, day, low in every if day - low >= COLDER]
    common = {mid: own for mid, *_ in cold if len(own := around(r, air, mid, sun, LAGS)) >= DAY}      # запізнення порівнюють на тих самих комірках
    tries = {g: {mid: split(r, air, own, seams, g) for mid, own in common.items()} for g in LAGS}
    heard = {mid for way in tries.values() for mid, p in way.items() if p.noise <= HISS}      # зіпсована ніч має найбільший лишок і вибрала б сама
    lag = min(LAGS, key=lambda g: sum(tries[g][mid].miss for mid in heard))
    fit = {mid: around(r, air, mid, sun, (lag,)) for mid, *_ in cold}                          # а рахують на всіх, придатних за вибраного
    parts = {mid: split(r, air, own, seams, lag) for mid, own in fit.items() if len(own) >= ENOUGH}
    slopes = {mid: p.slope for mid, p in parts.items() if p.noise <= HISS}
    if cold:
        out.append(f"ночі, на {COLDER:g} °C і більше холодніші за день («+» — коли тепліє, показ іде так, ніби стовбур росте"
                   + ("; день — лише за годинами в тіні" if hours else "") + "):")
    for mid, day, low in cold:
        out.append(f"  ніч на {tomst.iso(mid // DAY)}: день {day:.1f} °C, ніч {low:.1f} °C — " + (
            f"{signed(slopes[mid], 2)} мкм на градус, похибка ±{parts[mid].noise:.2f}" if mid in slopes else "не пораховано: "
            + (f"похибка була б ±{parts[mid].noise:.2f} — показ шумить, рами торкались або рухає її не лише тепло" if mid in parts else
               f"придатних півгодин {len(fit[mid])} із {2 * DAY}, треба {ENOUGH}")))
    if len(slopes) > 1:
        avg = mean(slopes.values())
        wide = max(abs(k - avg) for k in slopes.values())
        late = (f"рама випереджає термометр на {-lag / 2:g} год" if lag < 0 else f"запізнення за повітрям {lag / 2:g} год" + (
            " — край пошуку: справжнє може бути й більшим, а число тоді замале" if lag == max(LAGS) else ""))
        out.append(f"середнє {signed(avg, 2)} мкм на градус, найдальша ніч — за {wide:.2f} від нього, ночей {len(slopes)}"
                   + (" (ночі поспіль ділять половину показів: справжня різниця між ними більша, зазвичай на третину)" if any(
                       mid + DAY in slopes for mid in slopes) else "") + (f"; {late}" if wide < abs(avg) else ""))

    quiet, days = calm(r), {}
    for k, v in quiet.items():
        days.setdefault(k // DAY, []).append(v)
    walks = {d: max(v) - min(v) for d, v in days.items()}
    if shade := {d: w for d, w in walks.items() if d not in {lo // DAY for lo, _ in hours}}:
        most = max(shade, key=shade.__getitem__)
        out.append(f"за добу рама проходить щонайбільше {shade[most]:.1f} мкм ({tomst.iso(most)}"
                   + (", того дня зникало живлення — чи не руки?" if most in {k // DAY for k in power} else "") + f"), звичайно {median(shade.values()):.1f}")
    for name, (lo, hi) in zip(suns, hours, strict=True):
        near, lit = around(r, air, (lo + hi) // 2, sun, (lag,)), [k for k in range(lo, hi + 1) if k in r and k - lag in air]
        part = split(r, air, near, seams, lag) if lit and len(near) >= ENOUGH else None       # стільки є лише з обох боків сонця
        if not part or math.isinf(part.noise):
            out.append(f"на сонці {name}: не пораховано — " + ("температура стояла" if part else
                       f"придатних півгодин довкола {len(near)} із {2 * DAY}, на самому сонці {len(lit)}"))
            continue
        left = part.steps[next(k for k in near if k > hi)]
        went = mean(r[k] - part.line(k) for k in lit[len(lit) // 2:])      # друга половина сонячних годин: доти рама ще гріється
        ends = sorted((went, went - left))                    # від місця до сонця — чи від місця після, якщо зрушив її вже перший поворот
        out.append(f"на сонці {name}: рама відходить на {'…'.join(dict.fromkeys(signed(v, 1) for v in ends))} мкм понад тепло, яке показав термометр, а після стоїть на "
                   f"{signed(left, 1)} мкм від того, де була; за ту добу, разом із руками, — {walks[lit[0] // DAY]:.1f} мкм")
        out.append(f"  термометр теж був на сонці: кожен градус його перегріву ховає ще {signed(part.slope, 2)} мкм ходу")
        if tomst.logger_clock(text, None, start)[0] != "lse":
            out.append("  ⚠️ годинник логера йде від LSI: ці години певні, лише коли файл знято того ж дня")
    if not hours:
        out.append("на сонці не міряно")

    kind, said = verdict(list(slopes.values()), max(walks.values(), default=0.0))
    if not slopes:                                   # чого бракує — і тоді, коли вирішує founder
        mid, day, low = max(every, key=lambda n: n[1] - n[2], default=(0, 0.0, 0.0))
        said += (said and "; а нуля ") + "НЕ МІРЯВ — " + (
            "холодні ночі є, та жодної не пораховано, причини вище" if cold else "у файлі ще жодної ночі" if not every else
            f"жодної ночі, на {COLDER:g} °C холоднішої за день: найбільша різниця {day - low:.1f} °C, ніч на {tomst.iso(mid // DAY)}")
    if kind == "good":
        odd = [tomst.iso(mid // DAY) for mid, k in slopes.items() if round(abs(k), 2) > GOOD]
        said += (f"; та ніч на {', '.join(odd)} — понад межу: шум це чи рама, скаже ще одна холодна ніч" if odd else "") + (
            f"; у рахунку {len(slopes)} з {len(cold)} холодних ночей, чому не решта — вище" if len(slopes) < len(cold) else "") + (
            "; звір із вагами: кожні 15 г подвоєного тертя штока ховають ≈ 1 мкм добового ходу")
    cell = answer(list(slopes.values()))
    if still(text, scale, start):
        said = (f"НЕ МІРЯВ — живий датчик чи мертвий, файл не каже: показ у ньому не пройшов і {STIR:g} мкм. Ще на кругляку натиснути на щуп: "
                "не піде — мертвий; піде — " + (f"у клітинку {cell.removeprefix('№ 44: ')}; " if slopes else "") + said)
        kind, cell = "na", answer([])
    return [*out, f"РАМА: {said}", cell], kind


# ── самотест ─────────────────────────────────────────────────────────────────

HEAD = "utc_unix,utc_iso,board_s,epoch,map,reading,temp_c,clock"
STEP = 600                                           # крок моделі, с


def weather(rng: random.Random, days: int) -> list[float]:
    """Повітря: сонце гріє крізь хмари, вночі студить небо, повітряні маси міняються щодня. Синусоїди тут немає."""
    out, air, mass, clear = [], 6.0, 6.0, 1.0
    for i in range(days * 86400 // STEP):
        h = i * STEP % 86400 / 3600
        if not h:
            mass, clear = mass + rng.uniform(-2, 3), 1.0 if rng.random() < 0.7 else 0.3
        air += (2.9 * clear * max(0.0, math.sin(math.pi * (h - 5.8) / 13.2)) - 0.2 - 0.65 * clear + (mass - air) / 14) * STEP / 3600
        out.append(air + rng.gauss(0, 0.15))
    return out


def rig(air: list[float], parts, lit=lambda i: False) -> list[float]:
    """Рама з деталей (мм · ppm на градус · стала часу, хв · на скільки °C гріє сонце): кожна гріється сама, показ — сума видовжень, мкм."""
    out = [0.0] * len(air)
    for mm, ppm, tau, glow in parts:
        own = air[0]
        for i, a in enumerate(air):
            own += (a + glow * lit(i) - own) * (1 - math.exp(-STEP / 60 / tau))
            out[i] += mm * ppm / 1000 * (own - air[0])
    return out


def selftest() -> int:
    bad: list[str] = []

    def check(name: str, ok: bool, got: object = "") -> None:
        print(("  ok  " if ok else "  ✗   ") + name + ("" if ok else f" — {got}"))
        if not ok:
            bad.append(name)

    # ночі, де правду видно на папері: о 15:00 — 14 °C, о 03:00 — 2 °C, по пів градуса за пів години; показ — цілі відліки
    def warm(i: int, swing: int = 24) -> int:
        return min((i - 6) % DAY, (6 - i) % DAY, swing)

    def paper(bend=lambda i, v: v, per: int = 1, swing: int = 24, late: int = 0, days: int = 5, air=lambda i, c: c, epoch=lambda i: 0,
              lost=lambda i: False, clock: str = "lse", first: str = "2026-04-06", home: int = 9000) -> str:
        zero = slot(moment(first + "T00:00+03:00"))
        rows = [HEAD, f"{(zero - 9) * tomst.BIN - tomst.TZ},x,0,0,linear,{home},21.0,{clock}"]             # раму ще не зібрано
        rows += [f"{(zero + i) * tomst.BIN - tomst.TZ},x,0,{epoch(i)},linear,{bend(i, 30000 + per * warm(i - late, swing))},"
                 f"{air(i, 2 + warm(i, swing) / 2)},{clock}" for i in range(days * DAY) if not lost(i)]
        return "\n".join(rows)

    def ask(text: str, scale: float = 0.15, since: str = "2026-04-06T00:00+03:00", suns=()) -> tuple[list[str], str]:
        return report(text, scale, since, list(suns))

    def told(lines: list[str]) -> list[float]:
        return [float(x) for x in re.findall(r" °C — ([+-]\d+\.\d\d) мкм на градус", "\n".join(lines))]

    def cell(lines: list[str]) -> float:
        """Число клітинки № 44; його немає — 9."""
        return float((re.findall(r"^№ 44: (−?\d+,\d\d)", lines[-1]) or ["9"])[0].replace(",", ".").replace("−", "-"))

    def pick(lines: list[str], start: str) -> str:
        return next((x for x in lines if x.startswith(start)), "")
    four = [0.3] * 4

    lines, kind = ask(paper())
    check("рівно 0.30 — чотири ночі, добре, останній рядок готовий для клітинки", told(lines) == four and kind == "good"
          and lines[-1] == "№ 44: 0,30 ± 0,00", lines)
    check("  день, ніч і дата — ті, що в погоді", lines[1] == "  ніч на 2026-04-07: день 14.0 °C, ніч 2.0 °C — +0.30 мкм на градус, похибка ±0.00", lines)
    lines, kind = ask(paper(per=0))
    check("  рама стоїть зовсім, лишку нуль — 0,00, а не збій", kind == "good" and lines[-1] == "№ 44: 0,00 ± 0,00", lines)
    lines, kind = ask(paper(), 0.155)
    check("0.31 — уже більше", kind == "over" and lines[-1] == "№ 44: 0,31 ± 0,00", lines)
    lines, kind = ask(paper(), -0.15)
    check("масштаб із мінусом — число з мінусом, межа та сама", kind == "good" and lines[-1] == "№ 44: −0,30 ± 0,00", lines)
    check("ніч на 10.0 °C холодніша — в рахунку", told(ask(paper(swing=20))[0]) == four)
    lines, kind = ask(paper(swing=19))
    check("  на 9.5 — ні, і сказано, скільки бракує", kind == "na" and lines[-1] == "№ 44: НЕ МІРЯВ"
          and lines[-2] == "РАМА: НЕ МІРЯВ — жодної ночі, на 10 °C холоднішої за день: найбільша різниця 9.5 °C, ніч на 2026-04-07", lines)
    lines, kind = ask(paper(lambda i, v: v + 2 * i, swing=19))
    check("  те саме, а рама повзе на 14 мкм за добу — founder-у, і чого бракує — теж", kind == "founder"
          and "понад 10 мкм за добу; а нуля НЕ МІРЯВ — жодної ночі" in lines[-2] and lines[-1] == "№ 44: НЕ МІРЯВ", lines)
    lines, _ = ask(paper(air=lambda i, c: min(c, 10.0) if i < 102 else c + 4 * (i < 120)))
    check("  день — той, що ПЕРЕД ніччю, а не тепле завтра", "ніч на 2026-04-09" in lines[1], lines)
    lines, kind = ask(paper(days=1, lost=lambda i: i >= 20, air=lambda i, c: 7.0))
    check("  файл знято ще до полудня першої доби — ночі ще не було, а не «термометр мертвий»", kind == "na" and lines[-2] == "РАМА: НЕ МІРЯВ — у файлі ще жодної ночі", lines)
    lines, kind = ask(paper(days=2))
    check("одна ніч — число є, розкиду немає", kind == "na" and told(lines) == [0.3] and "ніч одна" in lines[-2]
          and lines[-1] == "№ 44: 0,30 ± НЕ МІРЯВ (одна ніч)", lines)
    check("  а 0.31 і за одну ніч — більше", ask(paper(days=2), 0.155)[1] == "over")
    lines, kind = ask(paper(days=2), since="2026-04-06T15:00+03:00")
    check("  ніч холодна, та довкола замало півгодин", kind == "na" and "придатних півгодин 52 із 96, треба 64" in lines[1] and "причини вище" in lines[-2], lines)
    lines, kind = ask(paper(lambda i, v: v + warm(i) * (102 <= i < 150)), 0.11)
    got = told(lines)
    check("ночі різні — середнє, розкид і назва тієї, що понад межу", kind == "good" and got == [0.22, 0.3, 0.37, 0.22]
          and "та ніч на 2026-04-09 — понад межу" in lines[-2] and lines[-1] == "№ 44: 0,27 ± 0,09", lines)

    lines, _ = ask(paper(lambda i, v: 30000 - (i - 30) // DAY % 2 * (24 - warm(i)), days=7))
    wide = float((re.findall(r"найдальша ніч — за (\S+) від", pick(lines, "середнє")) or ["9"])[0])
    check("  поспіль, через одну 0 і 0.30, — розкид виходить меншим за справжні 0.15, і про це сказано", wide < 0.12
          and "справжня різниця між ними більша, зазвичай на третину" in pick(lines, "середнє"), lines)

    # сповзання видає себе за тепло
    def naive(text: str) -> float:
        """«О 15:00 мінус о 03:00» першої ночі — те, чого скрипт не робить."""
        v = [int(x.split(",")[5]) for x in text.splitlines()[2:]]
        return (v[30] - v[54]) * 0.15 / 12
    slid = paper(lambda i, v: v + i, per=0)
    lines, kind = ask(slid)
    check("рама лише повзе, 7 мкм за добу: тепла нуль, а «вечір мінус ранок» дав би −0.30", told(lines) == [0.0] * 4 and kind == "good"
          and lines[-1] == "№ 44: 0,00 ± 0,00" and "-0." not in "".join(lines) and abs(naive(slid) + 0.3) < 1e-9, (lines, naive(slid)))
    check("  повзе й гріється — тепло те саме, хоч би й осідала дедалі повільніше", [told(ask(paper(x))[0]) for x in (
          lambda i, v: v + i, lambda i, v: v + (i - 120) ** 2)] == [four] * 2)
    lines, kind = ask(paper(lambda i, v: v - 2 * i))
    check("  14 мкм за добу — вирішує founder, а число нуля лишається", kind == "founder" and "понад 10 мкм" in lines[-2]
          and lines[-1] == "№ 44: 0,30 ± 0,00", lines)

    hiss = random.Random(3)
    lines, _ = ask(paper(lambda i, v: v + hiss.randint(-9, 9), per=0))
    check("  самий шум — запізнення не вигадано", not re.search("запізнення|випереджає", pick(lines, "середнє")), lines)

    # запізнення
    text = paper(late=6)
    lines, kind = ask(text)
    r, air = (tomst.cells((t, v[n]) for t, v in tomst.parse_logger(text, 0.15)[0].items()) for n in (0, 1))
    at_once = split(r, air, around(r, air, nights(air)[2][0], set(), LAGS), [], 0).slope
    check("рама запізнюється на 3 години — те саме число, а без запізнення вийшло б менше", told(lines) == four and at_once < 0.24
          and pick(lines, "середнє").endswith("за повітрям 3 год"), (lines, at_once))
    lines, _ = ask(paper(late=-2))
    check("  запізнюється термометр — теж, і це не край пошуку", told(lines) == four and pick(lines, "середнє").endswith("рама випереджає термометр на 1 год"), lines)
    lines, _ = ask(paper(late=14))
    check("  на 7 годин — далі, ніж скрипт шукає: число замале, і про це сказано", max(told(lines)) < 0.3 and "за повітрям 6 год — край пошуку" in pick(lines, "середнє"), lines)

    # живлення зникло посеред ночі на 9 квітня, о 01:00 на годину; хто міняв елемент, зрушив раму
    def torn(jump: int) -> str:
        return paper(lambda i, v: v + jump * (i >= 148), epoch=lambda i: int(i >= 148), lost=lambda i: 146 <= i < 148)
    lines, kind = ask(torn(300))
    check("розрив епохи посеред ночі, показ сів на 45 мкм далі — ночі ті самі, розрив названо", told(lines) == four and kind == "founder"
          and "живлення зникало, разів — 1" in lines[0] and pick(lines, "за добу").endswith("(2026-04-09, того дня зникало живлення — чи не руки?), звичайно 3.2"), lines)
    check("  без стрибка — добре", ask(torn(0))[1] == "good")
    lines, _ = ask(torn(0) + "\n" + "\n".join(x.replace(",x,0,1,", ",x,0,2,") for x in torn(0).splitlines()[-20:]))
    check("  дві епохи на той самий час — не враховано жодної, і сказано", "40 вимірів там, де дві епохи" in lines[0] and told(lines) == four, lines)

    # живий датчик чи мертвий: скільки пройшов шток, відколи логер пише
    for home in (65520, 30):
        lines, kind = ask(paper(home=home))
        check(f"удома шток стояв на упорі, {home} — датчик живий, рама як рама", told(lines) == four and kind == "good" and lines[-1] == "№ 44: 0,30 ± 0,00", lines)

    def alone(text: str) -> str:
        """Ряд без домашніх показів."""
        return "\n".join(x for i, x in enumerate(text.splitlines()) if i != 1)

    def dead(home: int, cut=lambda i: False) -> str:
        return paper(lambda i, v: 65520 if cut(i) else 30000 + hiss.randint(-20, 20), home=home)
    for name, text, word in (("датчик шумить на місці, і вдома показував те саме", dead(30400), "добре"), ("  те саме, а дріт на пʼять годин відпав", dead(30400, lambda i: 140 <= i < 150), "добре"),
                             ("  домашніх показів немає", alone(dead(0)), "добре"), ("  їх немає, а рама ходить на 0.30", alone(paper()), "добре"),
                             ("  є упор, та без часу", alone(paper()) + "\nNA,x,0,9,linear,65520,21.0,lse", "добре"),
                             ("  на 0.60", alone(paper(per=2)), "більше за 0.3")):
        lines, kind = ask(text)
        nought = cell(ask(text.replace(HEAD, HEAD + "\n0,x,0,0,linear,9000,21.0,lse"))[0])       # те саме з домашнім показом
        want = f"Ще на кругляку натиснути на щуп: не піде — мертвий; піде — у клітинку {nought:.2f} ± ".replace(".", ",").replace("-", "−")
        check(f"{name} — число є, та живий датчик чи мертвий, скаже лише натиск на щуп", kind == "na" and lines[-1] == "№ 44: НЕ МІРЯВ"
              and want in lines[-2] and f"; {word}" in lines[-2], (lines, want))
    lines, _ = ask(alone(paper(swing=19)))
    check("  ночей ще немає, датчик під сумнівом — сказано про обидва", "не піде — мертвий; піде — НЕ МІРЯВ — жодної ночі" in lines[-2], lines)

    # прилад не міряв
    for name, text, word in (("показу немає (NA)", paper(lambda i, v: "NA"), "датчик чи дріт"),
                             ("показ на упорі доріжки", paper(lambda i, v: 65520), "на упорі доріжки, шток поза ходом"),
                             ("температури немає", paper(air=lambda i, c: "NA"), "термометр біля рами мовчить"),
                             ("температура стоїть", paper(air=lambda i, c: 21.0), "температура весь час 21.0 °C"),
                             ("UTC немає", re.sub(r"(?m)^\d+,", "NA,", paper()), "немає виміру з часом")):
        lines, kind = ask(text)
        check(f"{name} — НЕ МІРЯВ, і сказано чому", kind == "na" and lines[-2].startswith("РАМА: НЕ МІРЯВ — ") and word in lines[-2]
              and lines[-1] == "№ 44: НЕ МІРЯВ", lines)
    lines, kind = ask(paper(lambda i, v: 65520 if 140 <= i < 150 else v))
    check("пʼять годин на упорі — не вимір, а ніч лишилась", told(lines) == four and "10 вимірів на упорі" in lines[0], lines)
    lines, kind = ask(paper(lambda i, v: 65520 if 120 <= i < 160 else v))
    check("  двадцять годин — ночі на 9 квітня немає, і видно чому", told(lines) == [0.3] * 3
          and "ніч на 2026-04-09: день 14.0 °C, ніч 2.0 °C — не пораховано: придатних півгодин 56 із 96" in "\n".join(lines), lines)
    check("  і «добре» каже, на скількох із холодних ночей стоїть, — а коли на всіх, мовчить", kind == "good" and "; у рахунку 3 з 4 холодних ночей, чому не решта — вище" in lines[-2]
          and "у рахунку" not in ask(paper())[0][-2], lines)
    check("кожна десята температура — NA: ночі ті самі", told(ask(paper(air=lambda i, c: "NA" if i % 10 == 7 else c))[0]) == four)
    lines, _ = ask(paper(air=lambda i, c: "NA" if 120 <= i < 160 else c))
    check("  двадцять годин NA — холодної ночі прямою не намальовано", told(lines) == [0.3] * 3 and "ніч на 2026-04-09" not in "".join(lines), lines)
    lines, _ = ask(paper(lambda i, v: v + 5000 * (i < 60), epoch=lambda i: int(i >= 30)), since="2026-04-07T06:00+03:00")
    check("що було до --from, не лічиться", told(lines) == [0.3] * 3 and "ніч на 2026-04-08" in lines[1] and "живлення" not in "".join(lines), lines)
    for way in (1, -1):
        lines, kind = ask(paper(lambda i, v, way=way: v + way * (5000 * (i < 2) + 3000 * (i < 5)), air=lambda i, c: 21.0 if i < 5 else c))
        check("  годинник на LSI збрехав, і за --from ще стоять домашні покази — рахую від стрибка", told(lines) == four and kind == "good"
              and lines[0] == "раму ще рухали о 02:30 2026-04-06, показ стрибнув: рахую відтоді", lines)
    lines, kind = ask(paper(lambda i, v: v + 5000 * (i < 130)))
    check("  а стрибок на третю добу — рама, і він за founder-ом; ночі, яких він не торкнувся, тримають своє число", kind == "founder"
          and told(lines) == [0.3] * 2 and lines[-1] == "№ 44: 0,30 ± 0,00", lines)
    check("  ночі не поспіль спільних показів не мають — і слів про них немає", "на третину" not in pick(lines, "середнє"), lines)

    # дотик, якого не названо, — від збитої півгодини до сходинки, яку аркуш рами ще дозволяє руці (130 відліків)
    for name, bend in (("збито одну півгодину", lambda i, at: 1000 * (i == at)), ("раму зрушено на 45 мкм", lambda i, at: 300 * (i >= at)),
                       ("раму зрушено на 15 мкм", lambda i, at: 100 * (i >= at))):
        off = {at: round(cell(ask(paper(lambda i, v, at=at, bend=bend: v + bend(i, at), days=6))[0]) - 0.3, 2) for at in range(74, 218, 3)}
        check(f"{name}, коли завгодно, — число хибить до 0.02", max(map(abs, off.values())) <= 0.02, off)
    lines, kind = ask(paper(lambda i, v: 65520 if i > 226 else 41000 if i == 226 else v, days=6))
    check("  раму знято раніше за файл: показ у руках, далі упор — ночі до того ті самі", told(lines) == [0.3] * 3 and kind == "founder", lines)

    # сонце 8 квітня, 9:00–13:00: рама йде вбік, доки світить; повернули її руками — лишилась не там
    def glow(hot: int, left: int, **kw) -> str:
        return paper(lambda i, v: v + hot * (114 <= i < 122) + left * (i >= 122), **kw)
    noon = ["2026-04-08,09:00,13:00"]

    def sunk(lines: list[str]) -> list[float]:
        """Хід на сонці, від і до, і де рама стала після, мкм."""
        low, high, stays = (re.findall(r"відходить на ([^ …]+)…?(\S*) мкм.* стоїть на (\S+) мкм", pick(lines, "на сонці")) or [(999, 999, 999)])[0]
        return [float(low), float(high or low), float(stays)]
    lines, kind = ask(glow(40, 0), suns=noon)
    check("на сонці — рівно +6 мкм, ночей це не псує", told(lines) == four and kind == "good" and pick(lines, "на сонці").endswith(
          "відходить на +6.0 мкм понад тепло, яке показав термометр, а після стоїть на +0.0 мкм від того, де була; за ту добу, разом із руками, — 8.4 мкм")
          and "щонайбільше 3.2 мкм" in pick(lines, "за добу"), lines)
    lines, _ = ask(glow(-40, 0), suns=noon)
    check("  у другий бік — теж", told(lines) == four and "відходить на -6.0 мкм" in pick(lines, "на сонці"), lines)
    lines, _ = ask(paper(lambda i, v: v + 40 * (118 <= i < 122)), suns=noon)
    check("  перші дві години вона ще гріється — хід лічено за другою половиною", sunk(lines) == [6, 6, 0], lines)
    lines, _ = ask(paper(lambda i, v: v + 40 * (112 <= i < 126)), suns=noon)
    check("  годинник відстав на годину, рама вистигала дві — ночі ті самі", told(lines) == four, lines)
    lines, _ = ask(paper(air=lambda i, c: 9.0 if 60 <= i < 190 else c), suns=noon)
    check("  термометр того дня завис — числа не вигадано", "не пораховано — температура стояла" in pick(lines, "на сонці"), lines)
    for text in (paper(lambda i, v: "NA" if 114 <= i < 122 else v), paper(air=lambda i, c: "NA" if 112 <= i < 125 else c)):
        lines, _ = ask(text, suns=noon)
        check("  на самому сонці показу чи температури немає — так і сказано", pick(lines, "на сонці").endswith("із 96, на самому сонці 0"), lines)
    for hot, came, left in ((40, 0, 20), (0, 0, 130), (0, 130, 0), (40, 60, 70), (40, 0, -130), (-40, 130, 0)):      # хід на сонці · сходинка від кожного повороту
        lines, _ = ask(paper(lambda i, v, a=hot, b=came, c=left: v + a * (114 <= i < 122) + b * (i >= 114) + c * (i >= 122)), suns=noon)
        low, high, stays = sunk(lines)
        check(f"  руки зрушили раму на {0.15 * came:+.1f} і {0.15 * left:+.1f} мкм — хід на сонці, {0.15 * hot:+.1f}, лежить у названих межах", told(lines) == four
              and low - 0.06 <= 0.15 * hot <= high + 0.06 and high - low <= abs(stays) + 0.11 and abs(stays - 0.15 * (came + left)) < 0.06, lines)
    lines, _ = ask(paper(lambda i, v: v + 60 * (i >= 134)), suns=noon)
    check("  увечері зняли файл і натиснули на щуп, він сів на 9 мкм — дві ночі поруч випали, решта ті самі", told(lines) == [0.3] * 2
          and lines[-1] == "№ 44: 0,30 ± 0,00", lines)
    lines, _ = ask(glow(40, 20))
    check("  сонця не названо — так і сказано, а ночі поруч уже не ті", "на сонці не міряно" in lines and told(lines) != four, lines)
    check("  12 мкм на сонці — теж за добу, вирішує founder", ask(glow(80, 0), suns=noon)[1] == "founder")
    lines, _ = ask(glow(40, 0, days=3), suns=[*noon, "2026-04-20,11:00,15:30"])
    check("  сонця поза файлом не вигадано", "не пораховано" in pick(lines, "на сонці 2026-04-20") and "не пораховано" in pick(lines, "на сонці 2026-04-08"), lines)
    # термометр висить на тому самому кругляку, тож на сонці гріється теж, на 10 °C: то не повітря — ні для ночі поруч, ні для «дня»
    def lit(i: int, c: float) -> float:
        return c + 10 * (114 <= i < 122)
    lines, kind = ask(glow(40, 0, late=6, air=lit), suns=noon)
    check("термометр на сонці, рама запізнюється на 3 години — ночі поруч тримають своє число", told(lines) == four and kind == "good", lines)
    hides = "  термометр теж був на сонці: кожен градус його перегріву ховає ще +0.30 мкм ходу"
    check("  сказано, скільки ходу ховає нагрітий термометр", hides in lines, lines)
    lines, _ = ask(paper(air=lit), suns=noon)
    check("  рама не рушила, а термометр перегрівся на 10 °C — «хід» лише від нього", "відходить на -3.0 мкм понад" in pick(lines, "на сонці") and hides in lines, lines)
    lines, kind = ask(paper(swing=19, air=lit), suns=noon)
    check("  ніч на 9.5 °C холодніша лишається нехолодною, хоч би що показав нагрітий термометр", kind == "na"
          and "найбільша різниця 9.5 °C" in lines[-2], lines)
    lines, kind = ask(paper(lost=lambda i: not 114 <= i < 122), since="2026-04-08T09:00", suns=noon)
    check("  у файлі самі сонячні години — ночі ще не було", kind == "na" and lines[-2] == "РАМА: НЕ МІРЯВ — у файлі ще жодної ночі", lines)
    lines, _ = ask(paper(air=lambda i, c: c + 10 * (114 <= i < 132)), suns=["2026-04-08,09:00,18:00"])
    check("  весь день на сонці — ніч перед ним лишається в рахунку, а після випадає: денного тепла з тіні не видно", "день — лише за годинами в тіні" in lines[0]
          and "ніч на 2026-04-08: день 14.0 °C, ніч 2.0 °C — +0.30 мкм" in "\n".join(lines) and "ніч на 2026-04-09" not in "".join(lines), lines)
    lines, _ = ask(paper(late=6, days=4), since="2026-04-06T19:00+03:00", suns=["2026-04-08,09:00,18:00"])
    check("  і запізнення вибирає сама, коли інших немає", told(lines) == [0.3], lines)
    check("сонячні години на LSI — із застереженням, на кварці — без", ["LSI" in "".join(ask(paper(clock=x), suns=noon)[0]) for x in ("lsi", "lse")] == [True, False])

    # літній час: 29 березня 2026 року годинники перевели на годину вперед
    check("години — за годинником у кімнаті, і до, і після переходу", [moment(x) for x in ("2026-03-28T11:00", "2026-03-29T11:00", "2026-03-28T11:00+03:00")]
          == [dt.datetime(2026, 3, d, h, tzinfo=dt.timezone.utc).timestamp() for d, h in ((28, 9), (29, 8), (28, 8))])
    zero = slot(moment("2026-03-28T00:00+03:00"))
    check("  сонячні — теж", [sunny(x) for x in ("2026-03-28,9:00,15:30", "2026-03-30, 09:00, 15:30")]
          == [(zero + 20, zero + 32), (zero + 2 * DAY + 18, zero + 2 * DAY + 30)])
    lines, _ = ask(glow(40, 0, first="2026-03-27"), since="2026-03-27T00:00", suns=["2026-03-29,09:00,13:00"])
    check("  ряд через перехід — ночі й сонце на місці", told(lines) == four and "+6.0 мкм" in pick(lines, "на сонці"), lines)

    # межі аркуша — по обидва боки кожної
    for want, got, what in (("good", verdict([0.3, -0.3], 10.0), "0.30 і 10.0 мкм"), ("good", verdict([0.304, 0.303], 10.04), "0.304 і 10.04 друкуються як межа"),
                            ("over", verdict([0.306, 0.306], 0.0), "0.306"), ("over", verdict([-0.31], 0.0), "−0.31"), ("over", verdict([0.5, -0.5], 5.0), "+0.5 і −0.5: середнє — нуль, а понад межу обидві"),
                            ("founder", verdict([0.1, 0.1], 10.1), "10.1 мкм"), ("founder", verdict([], 10.1), "10.1 мкм, а ночей немає")):
        check(f"межа: {what} → {want}", got[0] == want, got)
    check("  і сказано, що ночі ходять у різні боки, — лише коли це так", ["в різні боки" in verdict(k, 0.0)[1] for k in ([0.5, -0.5], [0.5, 0.4], [-0.5, -0.4])] == [True, False, False])
    both = verdict([0.5, 0.5], 12.0)
    check("  понад обидві — founder, і сказано про обидві", both[0] == "founder" and "понад 10 мкм за добу; більше за 0.3" in both[1], both)

    # метод — на рамі, зібраній із деталей: про найменші квадрати, параболу й спільне запізнення вона не знає
    plate, wood = (76, 17.3, 20, 6.0), (30, 2.0, 180, 0.0)
    makes = {"добра": (plate, (-76, 15.9, 35, 1.0), wood), "погана": (plate, (-76, 11.5, 35, 1.0), wood), "лінива": ((40, 11.0, 180, 0.0),)}

    def season(seed: int, make: str, sigma: float, creep: float = 0.0, sunday: int = -9, grip: float = 0.0):
        """→ (ряд логера, {доба: мкм на градус — розмах чистого ходу за ніч на розмах повітря}, хід на сонці). Повзучість — логарифм
        часу; grip — тертя: стільки мкм ходу рама гнеться, перш ніж шток рушить назад."""
        rng, days = random.Random(seed), 9
        air, zero = weather(rng, days), slot(moment("2026-04-06T00:00+03:00"))
        bare, move = rig(air, makes[make]), rig(air, makes[make], lambda i: 9 <= i * STEP / 3600 - 24 * sunday < 13)
        shine = [10.0 * (9 <= i * STEP / 3600 - 24 * sunday < 13) for i in range(len(air))]       # перегрів термометра — припущення
        own, held, rows = air[0], move[0], [HEAD, f"{(zero - 9) * tomst.BIN - tomst.TZ},x,0,0,linear,9000,21.0,lse"]
        for i, (a, x) in enumerate(zip(air, move, strict=True)):
            own += (a + shine[i] - own) * 0.6            # термометр запізнюється сам, а крок його — пів градуса
            held = min(max(held, x - grip / 2), x + grip / 2)
            if i % 3 == 0:
                um = held + creep * math.log10(1 + i * STEP / 3600) + rng.gauss(0, sigma)
                rows.append(f"{(zero + i // 3) * tomst.BIN - tomst.TZ},x,0,0,linear,{round(30000 + um / 0.153)},{round(2 * own) / 2},lse")
        true = {}
        for d in range(1, days):
            a, x = (v[(2 * d - 1) * 72:(2 * d + 1) * 72] for v in (air, bare))
            true[tomst.iso(zero // DAY + d)] = (max(x) - min(x)) / (max(a) - min(a))
        return "\n".join(rows), true, max(a - b for a, b in zip(move, bare, strict=True))

    def measured(*a, suns=(), **kw) -> tuple[list[str], str, dict[str, float], dict[str, float], float]:
        text, true, sunk = season(*a, **kw)
        lines, kind = ask(text, 0.153, "2026-04-06T12:00+03:00", suns)
        return lines, kind, {d: float(k) for d, k in re.findall(r"ніч на (\S+): .* — ([+-][\d.]+) мкм", "\n".join(lines))}, true, sunk
    lines, kind = measured(1, "добра", 5.0)[:2]
    check("показ шумить на 5 мкм — ночей не пораховано, і сказано чому", kind == "na" and "похибка була б ±0." in lines[1] and lines[-1] == "№ 44: НЕ МІРЯВ", lines)
    for make, sigma, creep, want, night, whole in (("добра", 1.0, 8.0, "good", 0.08, 0.04), ("погана", 1.0, 8.0, "over", 0.08, 0.04),
                                                   ("лінива", 1.0, 0.0, "over", 0.10, 0.06), ("добра", 2.5, 0.0, "good", 0.20, 0.08)):
        runs = [measured(seed, make, sigma, creep) for seed in range(12)]
        off = [[k - true[d] for d, k in got.items()] for _, _, got, true, _ in runs]
        check(f"рама з деталей, {make}, шум {sigma} мкм: вирок «{want}», ніч хибить до {night}, середнє — до {whole}", {x[1] for x in runs} == {want}
              and max(abs(x) for v in off for x in v) <= night and max(abs(mean(v)) for v in off) <= whole and min(map(len, off)) > 1,
              ([x[1] for x in runs], [f"{x:+.3f}" for v in off for x in v]))

    def knock(text: str, row: int, um: float) -> str:
        """Від рядка row показ стоїть на um далі: раму зрушено, а нікому не сказано."""
        rows = [x.split(",") for x in text.splitlines()]
        return "\n".join(",".join([*x[:5], str(int(x[5]) + round(um / 0.153)) if i >= row else x[5], *x[6:]]) for i, x in enumerate(rows))
    off, hid, row = [], [], random.Random(11)
    for seed, um in itertools.product(range(6), (15.0, 46.0)):
        text = season(seed, "погана", 1.0)[0]
        for _ in range(3):
            want, got = (cell(ask(x, 0.153, "2026-04-06T12:00+03:00")[0]) for x in (text, knock(text, row.randrange(60, 420), um)))
            off.append(abs(got - want))
            hid.append(got <= GOOD)
    check("  дотик на 15 чи 46 мкм — число поганої рами зсувається до 0.05, доброю вона не стає", max(off) <= 0.05 and not any(hid), (off, hid))
    off = []
    for seed in range(6):
        lines, _, got, true, went = measured(seed, "добра", 1.0, 8.0, 4, suns=["2026-04-10,09:00,13:00"])
        low, high = (v + 10 * float(re.findall(r"ховає ще (\S+) мкм", "\n".join(lines))[0]) for v in sunk(lines)[:2])
        off += [low - went, went - high, *(10 * abs(k - true[d]) for d, k in got.items())]
    check("  на сонці — хід моделі лежить у названих межах чи до 1.5 мкм від них, а ночі хибять до 0.15", max(off) <= 1.5, off)
    got = [measured(seed, "лінива", 1.0, 0.0, 4, suns=["2026-04-10,09:00,13:00"])[1] for seed in range(12)]
    check("  лінива рама з нагрітим термометром доброю не стає", set(got) == {"over"}, got)
    got = [mean(measured(seed, "погана", 1.0, grip=4.0)[2].values()) for seed in range(6)]
    check("  стеля: туге тертя, 4 мкм на поворот, робить із поганої рами добру", max(got) <= 0.3, got)

    with tempfile.TemporaryDirectory() as tmp:
        box = Path(tmp)
        for name, text in (("good", paper()), ("one", paper(days=2)), ("creep", paper(lambda i, v: v + 2 * i)), ("dump", "#S,1,0,1\n"), ("photo", "\xff\xd8\n")):
            (box / f"{name}.csv").write_text(text, encoding="latin-1")

        def code(name: str, *more: str, scale: str = "0.15", since: str = "2026-04-06T00:00+03:00") -> int:
            with contextlib.redirect_stdout(io.StringIO()) as said:
                got = main(["--logger", str(box / f"{name}.csv"), "--um-per-reading", scale, "--from", since, *more])
            return got if (got == 1) is said.getvalue().startswith("❌") else -1
        got = [code("good"), code("good", scale="6.5"), code("nema"), code("dump"), code("photo"), code("good", since="21.03.2027 18:00"),
               code("good", "--sun", "2026-04-08,15:30,11:00"), code("good", "--sun", "2026-04-08,11:00"), code("one"), code("creep"), code("good", scale="0.155")]
        check("коди виходу: добре 0 · масштаб, файл, форма, години не ті 1 · одна ніч 2 · founder 3 · більше 4", got == [0] + [1] * 7 + [2, 3, 4], got)
        with contextlib.redirect_stdout(io.StringIO()):
            check("  без ключів — теж 1", main([]) == 1)
        whole = ["--logger", str(box / "good.csv"), "--um-per-reading", "0.15", "--from", "2026-04-06T00:00+03:00"]
        ran = [subprocess.run([sys.executable, "-B", __file__, *(swap.get(x, x) for x in whole)], capture_output=True, text=True)
               for swap in ({}, {"0.15": "0,15"}, {"0.15": "сто"}, {"--from": "--form"})]
        check("  десяткова кома в масштабі — теж число, а не число чи описка в ключі — 1 і «❌», а не 2", [p.returncode for p in ran] == [0, 0, 1, 1]
              and ran[0].stdout == ran[1].stdout and all(p.stderr.startswith("❌ ") for p in ran[2:]), [(p.returncode, p.stderr[-200:]) for p in ran])
    print(f"{'✗ ' + str(len(bad)) + ' не пройшло' if bad else 'самотест: усе пройшло'}")
    return 1 if bad else 0


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.error = lambda said: sys.exit(f"❌ {said} — усі ключі: --help")       # код 1; сам argparse вийшов би з 2, а це «НЕ МІРЯВ»
    p.add_argument("--logger", type=Path, help="CSV режиму `map` скрипта 08_logger_readout.py, з усіх зчитувань від install.txt")
    p.add_argument("--um-per-reading", type=tomst.number, help="мкм росту на відлік, зі знаком (стенд KTR) — те саме число, що для 11_tomst_rhythm.py")
    p.add_argument("--from", dest="since", help="коли рами востаннє торкнулись, за годинником у кімнаті: 2027-03-21T18:00")
    p.add_argument("--sun", action="append", default=[], metavar="ДЕНЬ,ВІД,ДО", help="коли дашок стояв на сонці, від повороту до повороту: 2027-04-03,09:00,13:00")
    p.add_argument("--selftest", action="store_true")
    a = p.parse_args(argv)
    if a.selftest:
        return selftest()
    if not (a.logger and a.um_per_reading and a.since):
        print("❌ потрібні --logger, --um-per-reading і --from (або --selftest)")
        return 1
    try:
        lines, kind = report(a.logger.read_text(encoding="utf-8", errors="replace"), a.um_per_reading, a.since, a.sun)
    except (tomst.BadFile, OSError) as e:              # OSError — файла немає чи імʼя не те
        print(f"❌ {e}")
        return 1
    print("\n".join(lines))
    return {"good": 0, "founder": 3, "over": 4}.get(kind, 2)


if __name__ == "__main__":
    sys.exit(main())
