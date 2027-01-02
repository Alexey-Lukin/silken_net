#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""build_plate.py — плита домашнього стенда KTR (HW.54): DXF для лазера, вид складання і самоперевірка.

Стенд і процедура — docs/protocols/hardware/ktr_home_stand_sheet.md §2 (⚖️ 2026-12-23: сталева плита 6 мм з лазера, опори валу
для головки й індикатора, скоби датчика з комплекту). Тут — лише геометрія, що звідти випливає.

Задум: розбіжності між кресленнями різних продавців поглинають пази, ковзання й підкладки, тож виміряне міняє складання, а не
файл. Кожен неміряний розмір — рядок UNKNOWN із діапазоном і джерелом; `--check` перебирає всі кути діапазонів на ТІЙ САМІЙ
плиті, звіряє кожен гвинт із контурами, які ріжуть, судить кожну деталь аркуша — лік, габарит, площу, вирізи, пази — і читає DXF назад:
чи в ньому ті самі контури. Діапазони — з чужих креслень, не з нашої деталі: прогнати `--set` із виміряним (перелік — README).

    build_plate.py                        # fab/*.dxf, assembly.svg
    build_plate.py --check                # кути діапазонів, підсаджені вади, файли в дереві ≡ коду
    build_plate.py --set axis_h=7.0 bare=50.5 head=2.0      # рецепт складання за виміряним: підкладки, місця опор, прапорець

Осі: x — уздовж штока, 0 — ніс корпусу датчика, «+» — до головки; y — угору (плита стоїть на ребрі); z — від плити до людини.

Прапорець ріжуть не з цього аркуша, а з нержавійки рами (build_frame.py); його розмір і отвір — тут, бо судить їх цей стенд.

⚠️ Чого скрипт НЕ бачить: тіла — коробки з каталогів; різьба наконечника датчика (чи вистачить її на прапорець 4 мм із
шайбами); гайки за плитою; справжня товщина листа (вирізи — під 6 мм, не товщий за 6.4); перекіс від зазорів — його
виставляють штангенциркулем від кромок плити.

TOMST на плиту не ставлять: його звіряють без стенда (⚖️ 2026-12-25, аркуш §3, крок 5), тож рецепт і малюнок про нього мовчать.
Фаза `tomst` нижче лишається, бо пази під його опору вже в DXF, який має цех.
"""

from __future__ import annotations

import argparse
import contextlib
import io
import itertools
import math
import sys
from pathlib import Path

HERE = Path(__file__).parent
DXF, SVG = HERE / "fab" / "hw54_ktr_plate_6mm.dxf", HERE / "assembly.svg"

T = 6.0                    # товщина листа
W = 6.0                    # ширина всіх прорізів: ≥ T, щоб отвір різав будь-який лазер; М5 і М4 сидять вільно, під них шайби
CLEAR = 1.0                # найменший просвіт між чужими тілами
STEEL = 12.06e-3           # мкм/К на мм: Parker, «Steel, Mild» — tools/in_silico/lib/constants.py, ALPHA_STEEL_MILD_1K

# Опори валу SK: таблиці Her Shin і Motion-and-Drives, SK3…SK10 — той самий корпус; допуск h ±0.02
SK = {d: {"h": 20.0, "F": 32.8, "P": 18.0} for d in (6, 8)}
AXIS = 20.0                                                     # вісь усіх трьох тіл над плитою — висота опор SK6 і SK8
SK_W, SK_L, SK_G, SK_B = 42.0, 14.0, 6.0, 32.0
BOLT_TOP = SK_G + 1.0 + 5.0                                     # шайба й головка М5 над основою опори

# Індикатор 1МИГЦ IP65 — креслення виробника (microtech.ua, digital-indicator-ip65); 24 + 57 + 20.3 + 21.8 = 123.1 сходиться
IND = {"stem": 20.3, "plunger": 21.8, "body": 57.0, "width": 48.0, "back": 7.7, "thick": 27.0, "cap": 24.0, "travel": 13.0}
PRELOAD = 0.6                                                   # натяг індикатора (аркуш стенда §2, п. 5)
IND_LIMIT = IND["travel"] - PRELOAD - 0.4                       # глибше не тиснути: за 0.4 мм індикатор сідає на упор

# Мікрометрична головка 0–25 з гайкою — наша, 2026-12-23: стебло Ø9.5 × 9.5 штангенциркулем founder-а; решта — з його фото за
# поділкою самої головки: гладкого від плеча ≈ 4.9, далі різьба; барабан ≈ Ø13; гайка ≈ Ø12. Опора SK (14 мм) такого стебла не
# тримає, тож головка стоїть у щоці з того самого листа, на власній гайці: віджимає її від датчика, і тримає саме гайка.
HEAD = {"stem": 9.5, "len": 9.5, "smooth": 4.9, "thimble": 13.0, "drum": 45.0, "spindle": 5.0, "nut": 12.0}
HOLE = 9.7                                                      # отвір щоки: плече головки лише ≈ Ø10.4, ширшого не можна

# KTR-10 — наш, 2026-12-23: переріз 18.0 × 18.0 і низ скоби → верх корпусу 19.4–19.7 — штангенциркуль founder-а; кришки, ширина
# скоби, хвіст — з його фото. Шток НЕ посередині корпусу, а ближче до скоб. Кабельний прилив — посібник продавця (≈ 25.5 від носа).
# Хід механічний 13, електричний 10 десь усередині нього: щоб пройти доріжку цілком, треба 1.5 + 10 = 11.5 мм від упору.
BODY, TOP, TAIL, TAIL_D, TAB, BOSS, STROKE = 18.0, 19.6, 13.0, 10.5, 10.0, (25.5, 5.3), 11.5
REAR_CAP = 6.5

# TOMST: Ø корпусу — паспорт; решта — з векторного малюнка виробника (tomst.com/media) у масштабі цього Ø; lid — від осі щупа до кришки
TOMST = {"d": 25.0, "below": 12.3, "above": 101.0, "rear": 23.7, "span": 8.9, "flag": 0.0, "lid": 9.1}
TOMST_LIMIT = TOMST["span"] - 0.4                               # далі від першого дотику не тиснути: де в приладі упор, не написано ніде
NUT = 6.0                                                       # гайка М6 між корпусом TOMST і опорою
# Другий прапорець стоїть перед диском щупа, за диском — пластинка BACK_H заввишки, стягнуті двома М3 × 12. На тому ж малюнку диск
# Ø8.6 × 1.6, за ним пружина ≈ Ø5.4, стрижень ≈ Ø1.4: проріз — під пружину. Позаду прапорця: диск 1.6 + пластинка 4 + гайка 2.4.
BACK, BACK_H = 8.0, 16.0

UNKNOWN = {  # імʼя: (низ, номінал, верх, звідки)
    "axis_h": (6.7, 7.0, 7.3, "вісь штока над площиною скоб: founder 2027-01-02, глибиноміром від столу, двома місцями — 10.75…11 мінус пів Ø8 і 11.95…12.2 мінус пів Ø10"),
    "pitch": (24.5, 25.5, 27.0, "крок отворів скоби: founder — «десь 25», за фото 25.5–26.5"),
    "screw_top": (8.0, 8.3, 9.5, "верх головки гвинта скоби над її площиною: скоба 6.05 (founder 2027-01-02, глибиноміром; за фото було ≈ 6.9) + головка М4 × 35, напівкругла ISO 7380 2.2 за стандартом, на гвинті не міряно"),
    "body_l": (49.5, 50.0, 53.5, "довжина корпусу датчика: founder 50; за фото 49–53.5, посібник продавця 53"),
    "reach": (54.5, 58.0, 58.5, "ніс корпусу → кінчик у повному висуві, наконечник із пакетика: 108 (founder) − корпус; гвинт стенда рахує сам скрипт, --set bare=… head=…"),
    "flag_back": (4.0, 7.5, 18.0, "кінчик → грань прапорця: під наконечником ≈ 7.4 за фото; гвинт стенда — --set bare=… head=…; далі 18 — подовжувач щупа М2.5"),
    "nose_cap": (6.5, 7.5, 8.0, "пластикова кришка носа: з фото"),
    "spindle_out": (27.2, 27.6, 28.0, "виліт шпинделя за стебло на позначці 0: founder 2027-01-02, глибиноміром; за фото було 27.0"),
    "head_travel": (13.0, 25.0, 25.0, "хід головки: куплено 0–25; на 13 теж стає"),
    "tomst_pitch": (48.0, 49.0, 51.0, "TOMST: щуп → гвинт; не міряти — на плиту він не стає"),
    "tomst_probe": (18.0, 19.9, 21.0, "TOMST: корпус → кінчик щупа; не міряти — на плиту він не стає"),
}
NOMINAL = {k: v[1] for k, v in UNKNOWN.items()}

# --- компонування ([вибір] машини) ---
PLATE = (-62.0, 116.0, -86.0, 78.0)
BR_X = (-17.0, -39.0)                                           # осі двох скоб
BR_Y = (12.0, 15.5)                                             # паз під гвинт скоби
R = 35.0                                                        # плече прапорця: 9 корпусу + 24 індикатора + 2
IND_X = (2.0, 24.0)                                             # куди стає середина опори індикатора
REAR_X = (72.0, 85.0)                                           # куди стає задня грань щоки головки
CHEEK_W, CHEEK_H, CHEEK_Y = 68.0, 38.0, 22.0                    # щока; її два кутники — ззаду, на CHEEK_Y обабіч осі
ELBOW = (40.0, 20.0, 3.0)                                       # кутник: полиця, ширина, товщина — не більші
TOM_X, TOM_Y = 47.0, (47.0, 52.0)
FOOT_X, FOOT_H, FOOT_Z, LAP, NOTCH = (-52.0, 102.0), 24.0, (-40.0, 70.0), 12.0, T + 0.8
ANGLE = (13.4, 22.0)                                            # паз під гвинт кутника: від площини, до якої він притиснутий
PAD_L, PAD_W, PAD_IN, PADS = 42.0, 18.0, 9.0, 6                 # підкладка з відкритими пазами, одна на всі місця
KIT = {"плита": 1, "нога": 2, "підкладка": 6, "щока": 1}        # скільки чого мусить лежати на аркуші
ARC = (0.0, 16.0)                                               # перевірка грані (аркуш §3, крок 0): низ прапорця до людини, градуси
FLAG_LOW = 6.0                                                  # прапорець нижче дотику щупа
FLAG_T, FLAG_UP, FLAG_W = 4.0, 8.0, 21.0                       # ширина — не менша; вужчий гнеться понад 1 мкм під 1.5 Н
FLAG_MAX = 32.0                                                 # ширший за потрібний — лише досі
# Прапорець ріже лазер із листа рами, AISI 304. Отвір не вужчий за лист, тож ширший за різьбу, якої ще не міряли, а торець штока —
# лише ≈ Ø5 (з фото 2027-01-02): тримають його дві збільшені шайби М3 (DIN 9021), з обох боків. THREAD — найтонша різьба, на яку це
# рахуємо; SEAT — менше з двох, що тисне на шайбу: торець штока чи головка гвинта (4.5 — найменша для М2.5, ISO 4762).
FLAG_CUT, FLAG_HOLE, FLAG_R = 30.0, 4.5, 2.0
WASHER, THREAD, SEAT = {"d": 9.0, "hole": 3.2, "t": 0.8}, 2.5, 4.5
STAINLESS = 17.28e-3                                            # мкм/К на мм: Parker, Type 302 — ALPHA_SS302_1K там само; 304 у таблиці немає
M4_HEAD = 2.2                                                   # найнижча головка М4, напівкругла ISO 7380: під неї рахують довжину


class NoFit(ValueError):
    pass


def stack(height: float) -> tuple[int, int]:
    """Підкладки 6 мм і шайби 1 мм, найближче до потрібної висоти: (підкладок, шайб)."""
    n, w = min(itertools.product(range(3), range(6)), key=lambda s: (round(abs(s[0] * T + s[1] - height), 3), sum(s)))
    if abs(n * T + w - height) > 0.5 + 1e-9:
        raise NoFit(f"підкладки: {height:.1f} мм не набирається")
    return n, w


def place(tip: float, back: float, stroke: float, u: dict, ahead: float = 0.0) -> dict | None:
    """Де стають індикатор і головка, коли кінчик у повному висуві — на x = tip. None — не дістають."""
    flag, push_at = tip - back, tip + ahead
    face = flag - IND["plunger"] + PRELOAD
    ind_x = min(max(face - SK_L / 2 - 3.0, IND_X[0]), IND_X[1])
    if not 0.5 <= face - ind_x - SK_L / 2 <= IND["stem"] - SK_L - 0.5:
        return None
    # Торець стебла: головка мусить відійти на 1 мм від кінчика і втиснути його щонайменше на stroke.
    front_lo, front_hi = push_at + u["spindle_out"] - u["head_travel"] + 1.0, push_at + u["spindle_out"] - stroke
    front_lo, front = max(front_lo, REAR_X[0] - HEAD["len"]), min(front_hi, REAR_X[1] - HEAD["len"])
    if front_lo > front + 1e-9:
        return None
    # Якнайдалі: тоді хід головки кінчається раніше, ніж індикатор сідає на упор.
    deepest = push_at + u["spindle_out"] - front
    return {"tip": tip, "flag": flag, "face": face, "ind_x": ind_x, "rear": front + HEAD["len"], "front": front, "push_at": push_at, "deepest": deepest}


def solve(u: dict, raise_pads: int | None = None) -> dict:
    """Куди стають опори й скільки під них підкладати. NoFit — на цій плиті не складається."""
    axis = AXIS
    if HEAD["smooth"] > T or HEAD["len"] - T < 2.5:
        raise NoFit("гайка головки не притисне щоку")
    if not BR_Y[0] <= u["pitch"] / 2 <= BR_Y[1]:
        raise NoFit("крок отворів скоби не влазить у паз")
    if not TOM_Y[0] <= u["tomst_pitch"] <= TOM_Y[1]:
        raise NoFit("гвинт TOMST не влазить у паз")
    ktr = stack(axis - u["axis_h"])
    base = ktr[0] * T + ktr[1]
    # Задня площина індикатора мусить пройти над головками гвинтів скоб; найменший набір, що це дає.
    need = base + u["screw_top"] + CLEAR + IND["back"] - SK[8]["h"]
    ind = next(((n, w) for n in range(3) for w in range(5) if n * T + w * 1.0 >= need), None) if raise_pads is None else (raise_pads, 0)
    if ind is None:
        raise NoFit("індикатор не піднімається над скобами")
    ind_z = SK[8]["h"] + ind[0] * T + ind[1] * 1.0
    # Корпус датчика ковзає в скобах: обидві — на алюмінії й не ближче 4 мм від торця.
    lo = max(4.0, u["nose_cap"]) + TAB / 2 + BR_X[0]
    hi = u["body_l"] - max(4.0, REAR_CAP) - TAB / 2 + BR_X[1]
    if lo > hi:
        raise NoFit("скоби не вміщаються на корпусі")
    common = {"axis": axis, "ktr": ktr, "base": base, "ind": ind, "ind_z": ind_z, "dz": ind_z - axis}
    # Прапорець під наконечником висуває кінчик на свою товщину. Місце датчика — те, де головка не садить індикатор на упор.
    tries = [(max(0.0, at["deepest"] - IND_LIMIT), abs(nose), nose, at) for i in range(21)
             if (at := place((nose := lo + (hi - lo) * i / 20) + u["reach"], u["flag_back"], STROKE, u, ahead=FLAG_T))]
    if not tries:
        raise NoFit("датчик: головка або індикатор не дістають")
    _, _, nose, at = min(tries, key=lambda c: (round(c[0], 3), c[1]))
    # TOMST ковзає по різьбовій шпильці. Спершу — так, щоб індикатора не рухати (аркуш §3, крок 5); прапорець — на торці щупа.
    far = TOM_X - SK_L / 2 - NUT - TOMST["d"] / 2
    still = at["flag"] + TOMST["flag"] - u["tomst_probe"] - TOMST["d"] / 2
    for body in sorted([c for c in (still,) if far - 20 <= c <= far] + [far - i * 0.5 for i in range(41)], key=lambda c: abs(c - still)):
        if tom := place(body + TOMST["d"] / 2 + u["tomst_probe"], TOMST["flag"], TOMST_LIMIT, u, ahead=FLAG_T):
            break
    else:
        raise NoFit("TOMST: головка або індикатор не дістають")
    return {"ktr_phase": common | at | {"nose": nose}, "tomst_phase": common | tom | {"body": body}}


def bodies(u: dict, both: dict, phase: str, push: float = 0.0) -> list:
    """Тіла стенда коробками: (група, назва, x0, x1, y0, y1, z0, z1). Одна група — одне складання, усередині не судиться."""
    s, out = both[phase + "_phase"], []

    def box(group, name, x0, x1, y0, y1, z0, z1):
        out.append((group, name, x0, x1, y0, y1, z0, z1))

    def rod(group, name, x0, x1, y, z, d):
        box(group, name, x0, x1, y - d / 2, y + d / 2, z - d / 2, z + d / 2)

    def support(group, bore, x, y, lift):
        k = SK[bore]
        box(group, "основа опори", x - SK_L / 2, x + SK_L / 2, y - SK_W / 2, y + SK_W / 2, 0, lift + SK_G)
        box(group, "стійка опори", x - SK_L / 2, x + SK_L / 2, y - k["P"] / 2, y + k["P"] / 2, lift, lift + k["F"])
        for side in (-1, 1):
            box(group, "гвинт опори", x - 5, x + 5, y + side * SK_B / 2 - 5, y + side * SK_B / 2 + 5, 0, lift + BOLT_TOP)

    axis, lift = s["axis"], s["ind"][0] * T + s["ind"][1]
    rear = s["rear"]
    box("головка", "щока", rear - T, rear, -CHEEK_W / 2, CHEEK_W / 2, 0, CHEEK_H)
    for y in (-CHEEK_Y, CHEEK_Y):
        box("головка", "кутник щоки", rear, rear + ELBOW[0], y - ELBOW[1] / 2, y + ELBOW[1] / 2, 0, ELBOW[2])
        box("головка", "кутник щоки", rear, rear + ELBOW[2], y - ELBOW[1] / 2, y + ELBOW[1] / 2, 0, ELBOW[0])
        box("головка", "гвинти кутника", rear - T - 6, rear + ELBOW[2] + 6, y - 5, y + 5, ANGLE[0] - 5, ANGLE[1] + 5)
        box("головка", "гвинти кутника", rear + ANGLE[0] - 5, rear + ANGLE[1] + 5, y - 5, y + 5, 0, ELBOW[2] + 6)
    rod("головка", "гайка", s["front"] - 2.0, rear - T, 0, axis, HEAD["nut"])
    rod("головка", "шпиндель", s["push_at"] - push, s["front"], 0, axis, HEAD["spindle"])
    rod("головка", "барабан", rear, rear + 15 + HEAD["drum"], 0, axis, HEAD["thimble"])

    y, z, x = -R, s["ind_z"], s["ind_x"]
    support("індикатор", 8, x, y, lift)
    box("індикатор", "підкладки", x - PAD_W / 2, x + PAD_W / 2, y - PAD_L / 2, y + PAD_L / 2, 0, s["ind"][0] * T)
    rod("індикатор", "стебло", s["face"] - IND["stem"], s["face"], y, z, 8.0)
    rod("індикатор", "щуп", s["face"], s["flag"] - push, y, z, 6.0)
    x1, r = s["face"] - IND["stem"], IND["body"] / 2
    for i in range(12):                                          # коло корпусу з лисками — смужками
        a, b = x1 - IND["body"] * (i + 1) / 12, x1 - IND["body"] * i / 12
        near = min(abs(a - x1 + r), abs(b - x1 + r)) if (a - x1 + r) * (b - x1 + r) > 0 else 0.0
        half = min(IND["width"] / 2, math.sqrt(r * r - near * near))
        box("індикатор", "корпус", a, b, y - half, y + half, z - IND["back"], z + IND["thick"] - IND["back"])
    rod("індикатор", "ковпачок", x1 - IND["body"] - IND["cap"], x1 - IND["body"], y, z, 10.0)

    half_w = flag_width(s) / 2
    box("прапорець", "прапорець", s["flag"] - push, s["flag"] - push + FLAG_T, -R - FLAG_LOW, FLAG_UP, axis - half_w, axis + half_w)
    for name, fx in (("ліва нога", FOOT_X[0]), ("права нога", FOOT_X[1])):
        box(name, name, fx - T / 2, fx + T / 2, PLATE[2], PLATE[2] + FOOT_H, 0, FOOT_Z[1])

    if phase == "ktr":
        n = s["nose"]
        box("датчик", "корпус", n - u["body_l"], n, -BODY / 2, BODY / 2, s["base"], s["base"] + TOP)
        box("датчик", "кабельний прилив", n - BOSS[0], n, -BODY / 2, BODY / 2, axis, s["base"] + TOP + BOSS[1])
        rod("датчик", "хвіст", n - u["body_l"] - TAIL - push, n - u["body_l"], 0, axis, TAIL_D)
        rod("датчик", "шток", n, s["push_at"] - push, 0, axis, 10.0)
        for bx in BR_X:
            box("датчик", "підкладки", bx - PAD_W / 2, bx + PAD_W / 2, -PAD_L / 2, PAD_L / 2, 0, s["ktr"][0] * T)
            for side in (-1, 1):
                edge = sorted((side * BODY / 2, side * 20.5))
                box("датчик", "скоба й гвинт", bx - TAB / 2, bx + TAB / 2, *edge, s["base"], s["base"] + u["screw_top"])
    else:
        c, r25 = s["body"], TOMST["d"] / 2
        box("датчик", "корпус TOMST", c - r25 - 1.5, c + r25 + 1.5, -TOMST["below"], TOMST["above"], axis - r25, axis + r25)
        rod("датчик", "задня частина TOMST", c - r25 - TOMST["rear"], c - r25, 1.0, axis, 15.5)
        rod("датчик", "щуп TOMST", c + r25, s["tip"] - push, 0, axis, 9.0)
        support("датчик", 6, TOM_X, u["tomst_pitch"], axis - SK[6]["h"])
    return out


def flag_width(s: dict) -> float:
    return max(FLAG_W, 2 * (abs(s["dz"]) + 2.0))


def face(u: dict, s: dict, phase: str, width: float = 0.0, play: float = 0.0) -> tuple[float, float]:
    """Запас на дузі перевірки грані: щуп індикатора — до краю прапорця, прапорець — до плити; play — люфт прапорця на гвинті."""
    axis, half, low, edge, wall = s["base"] + u["axis_h"] if phase == "ktr" else AXIS, (width or flag_width(s)) / 2, R + FLAG_LOW, [], []
    for a in map(math.radians, ARC):
        side, down = (s["ind_z"] - axis) * math.cos(a) - R * math.sin(a), R * math.cos(a) + (s["ind_z"] - axis) * math.sin(a)
        edge += [half - abs(side), low - down]
        wall.append(axis - half * math.cos(a) - max(FLAG_UP * math.sin(a), -low * math.sin(a)))
    return min(edge) - play, min(wall) - play


def screwed(bare: float, head: float) -> dict:
    """Гвинт стенда замість наконечника: bare — ніс → голий кінець штока, head — висота головки. Прапорець — між двома шайбами."""
    return {"reach": bare + 2 * WASHER["t"] + head, "flag_back": WASHER["t"] + head}


def stack_faults() -> list:
    """Стос на голому кінці штока, складений тут заново: шайба 0.8, прапорець 4, шайба 0.8, головка 2, — чи туди скрипт ставить прапорець і шпиндель."""
    s = solve(NOMINAL | screwed(50.5, 2.0))["ktr_phase"]
    end = s["nose"] + 50.5
    return [] if abs(s["flag"] - end - 0.8) < 1e-9 and abs(s["push_at"] - end - 7.6) < 1e-9 else ["стос на штоку: прапорець чи шпиндель не там, де їх тримають шайби й гвинт"]


def flag_faults(us: list) -> list:
    """Прапорець, який ріжуть: чи тримають його шайби і чи вистачає ширини, хоч би куди він зсунувся на гвинті."""
    play = (FLAG_HOLE - THREAD) / 2
    grip = (WASHER["d"] - WASHER["hole"] + THREAD) / 2 - FLAG_HOLE / 2 - play    # шайба зсунута в один бік, прапорець — у другий
    bad = [] if grip >= 0.5 else [f"шайба накриває край отвору прапорця лише на {grip:.2f} мм"]
    if (ring := (SEAT - WASHER["hole"]) / 2 - (WASHER["hole"] - THREAD) / 2) < 0.25:
        bad.append(f"торець штока чи головка гвинта лягає на шайбу лише кільцем {ring:.2f} мм")
    for u in us:
        for room, what in zip(face(u, solve(u)["ktr_phase"], "ktr", FLAG_CUT, play), ("щуп сходить із прапорця", "прапорець торкається плити"), strict=True):
            if room < CLEAR:
                bad.append(f"вирізаний прапорець із люфтом ±{play:.1f}: {what}, запас {room:.2f}")
    return list(dict.fromkeys(bad))


# Ці торкаються за задумом; усе інше, що дістає прапорець, — зіткнення.
TOUCH = {frozenset(p) for p in (("прапорець", "шток"), ("прапорець", "щуп"), ("прапорець", "щуп TOMST"), ("прапорець", "шпиндель"),
                                ("шток", "шпиндель"), ("щуп TOMST", "шпиндель"))}


def clashes(boxes: list) -> list:
    bad = [f"{b[0]}/{b[1]} ↔ плита: {b[6]:.1f} мм" for b in boxes if b[6] < 0 and b[2] < PLATE[1] and b[3] > PLATE[0] and b[4] < PLATE[3] and b[5] > PLATE[2]]
    for a, b in itertools.combinations(boxes, 2):
        if a[0] == b[0] or frozenset((a[1], b[1])) in TOUCH:
            continue
        gap = max(max(b[i] - a[i + 1], a[i] - b[i + 1]) for i in (2, 4, 6))
        if gap < CLEAR - 1e-6:
            bad.append(f"{a[0]}/{a[1]} ↔ {b[0]}/{b[1]}: {gap:.1f} мм")
    return bad


def screws(u: dict, s: dict, phase: str) -> list:
    """Де гвинти проходять плиту: (що, x, y, Ø)."""
    out = [("кутник щоки", s["rear"] + a, side * CHEEK_Y, 5.0) for side in (-1, 1) for a in ANGLE]   # отвір кутника — де завгодно в ANGLE
    out += [("опора індикатора", s["ind_x"], -R + side * SK_B / 2, 5.0) for side in (-1, 1)]
    if phase == "ktr":
        return out + [("скоба датчика", bx, side * u["pitch"] / 2, 4.0) for bx in BR_X for side in (-1, 1)]
    return out + [("опора TOMST", TOM_X, u["tomst_pitch"] + side * SK_B / 2, 5.0) for side in (-1, 1)]


def misses(holes: list, cuts: list) -> list:
    """Гвинти, що не проходять крізь жоден із контурів, які ріжуть. `cuts` — точки контурів."""
    def through(x, y, d):
        return any(min(c[0]) < x < max(c[0]) and min(c[1]) < y < max(c[1]) and min(map(math.dist, itertools.repeat((x, y)), zip(*c, strict=True))) >= d / 2
                   for c in cuts)
    return [f"{name}: гвинт ({x:.1f}, {y:.1f}) не в прорізі" for name, x, y, d in holes if not through(x, y, d)]


def outlines() -> list:
    """Прорізи плити — з аркуша, у її власних осях."""
    return [tuple(zip(*points(c), strict=True)) for part in own(sheet(), boxes())[0]["плита"] for c in part[1:]]


def judge(u: dict, cuts: list | None = None, **kw) -> list:
    """Порожній список — складається й ходить на весь хід в обох фазах, і кожен гвинт потрапляє у свій проріз."""
    try:
        both = solve(u, **kw)
    except NoFit as e:
        return [str(e)]
    cuts, bad = cuts or outlines(), []
    for phase, full in (("ktr", STROKE), ("tomst", TOMST_LIMIT)):
        s = both[phase + "_phase"]
        bad += [f"{phase}: {m}" for m in misses(screws(u, s, phase), cuts)]
        bad += [f"{phase} хід {push:.1f}: {c}" for push in (0.0, full) for c in clashes(bodies(u, both, phase, push))]
        for room, what in zip(face(u, s, phase), ("щуп сходить із прапорця", "прапорець торкається плити"), strict=True):
            if room < CLEAR:
                bad.append(f"{phase}: на дузі перевірки грані {what}")
        if s["ktr"][0] * 2 + s["ind"][0] > KIT["підкладка"]:
            bad.append("підкладок на аркуші не вистачає")
    if u["tomst_probe"] - TOMST_LIMIT - BACK < CLEAR:
        bad.append("tomst: пластинка за диском щупа зачіпає корпус — взяти 2 мм завтовшки і М3 × 10")
    if TOMST["lid"] - BACK_H / 2 < CLEAR:
        bad.append("tomst: пластинка за диском щупа дістає кришки корпусу")
    if s["deepest"] > TOMST["span"] - 0.4 + 1e-6:
        bad.append(f"tomst: головка на позначці 0 втискає {s['deepest']:.1f} мм — до самого краю шкали")
    return bad


# --- контури: замкнені ламані [(x, y, bulge)], bulge = tg(кут дуги / 4), як у DXF ---
def rect(x0, x1, y0, y1, r=0.0):
    if not r:
        return [(x0, y0, 0), (x1, y0, 0), (x1, y1, 0), (x0, y1, 0)]
    b = math.tan(math.pi / 8)
    return [(x0 + r, y0, 0), (x1 - r, y0, b), (x1, y0 + r, 0), (x1, y1 - r, b),
            (x1 - r, y1, 0), (x0 + r, y1, b), (x0, y1 - r, 0), (x0, y0 + r, b)]


def slot(xa, xb, ya, yb, w=W):
    """Паз: середина гвинта ходить від (xa, ya) до (xb, yb) уздовж однієї осі."""
    h = w / 2
    if ya == yb:
        return [(xa, ya - h, 0), (xb, ya - h, 1), (xb, ya + h, 0), (xa, ya + h, 1)]
    return [(xa + h, ya, 0), (xa + h, yb, 1), (xa - h, yb, 0), (xa - h, ya, 1)]


def plate() -> list:
    x0, x1, y0, y1 = PLATE
    n = NOTCH / 2
    outer = [(x0, y0, 0)]
    for fx in FOOT_X:
        outer += [(fx - n, y0, 0), (fx - n, y0 + LAP, 0), (fx + n, y0 + LAP, 0), (fx + n, y0, 0)]
    outer += [(x1, y0, 0), *rect(x0, x1, y0, y1, 6.0)[3:7][:4], (x0, y1 - 6.0, 0)]
    outer = [p for i, p in enumerate(outer) if i == 0 or p[:2] != outer[i - 1][:2]]
    cuts = [slot(bx, bx, *sorted((side * BR_Y[0], side * BR_Y[1]))) for bx in BR_X for side in (-1, 1)]
    cuts += [slot(*IND_X, -R + side * SK_B / 2, -R + side * SK_B / 2) for side in (-1, 1)]
    cuts += [slot(REAR_X[0] + ANGLE[0], REAR_X[1] + ANGLE[1], side * CHEEK_Y, side * CHEEK_Y) for side in (-1, 1)]
    cuts += [slot(TOM_X, TOM_X, TOM_Y[0] + side * SK_B / 2, TOM_Y[1] + side * SK_B / 2) for side in (-1, 1)]
    inner = ((FOOT_X[0] + T / 2, 1), (FOOT_X[1] - T / 2, -1))   # кутник — на внутрішньому боці кожної ноги
    cuts += [slot(*sorted((x + way * ANGLE[0], x + way * ANGLE[1])), PLATE[2] + FOOT_H / 2, PLATE[2] + FOOT_H / 2) for x, way in inner]
    return [outer, *cuts]


def foot() -> list:
    z0, z1, n = *FOOT_Z, NOTCH / 2
    mid = -T / 2                                                 # плита лежить у z −6…0
    top = FOOT_H - LAP
    return [[(z0, 0, 0), (z1, 0, 0), (z1, FOOT_H, 0), (mid + n, FOOT_H, 0), (mid + n, top, 0), (mid - n, top, 0),
             (mid - n, FOOT_H, 0), (z0, FOOT_H, 0)], slot(*ANGLE, FOOT_H / 2, FOOT_H / 2)]


def cheek() -> list:
    """Щока головки, x — уздовж плити, y — від плити: отвір під стебло й два пази під гвинти кутників."""
    return [rect(-CHEEK_W / 2, CHEEK_W / 2, 0, CHEEK_H), [(-HOLE / 2, AXIS, 1), (HOLE / 2, AXIS, 1)], *(slot(y, y, *ANGLE) for y in (-CHEEK_Y, CHEEK_Y))]


def cheek_faults(part: list) -> list:
    """Судить контури, які ріжуть: стебло входить у щоку, вісь — на AXIS, кутники — на ±CHEEK_Y; пази плити навпроти судить judge()."""
    outer, holes = points(part[0]), [tuple(zip(*points(c), strict=True)) for c in part[1:]]
    bad = [] if min(y for _, y in outer) == 0 else ["щока: не стоїть на плиті"]
    round_ = [c for c in holes if abs(max(c[0]) - min(c[0]) - max(c[1]) + min(c[1])) < 0.05]
    size = max(round_[0][0]) - min(round_[0][0]) if len(round_) == 1 else 0.0
    if not HEAD["stem"] + 0.1 <= size <= HEAD["stem"] + 0.5:
        bad.append("щока: отвір не під стебло головки")
    elif math.dist(((max(round_[0][0]) + min(round_[0][0])) / 2, (max(round_[0][1]) + min(round_[0][1])) / 2), (0.0, AXIS)) > 0.05:
        bad.append("щока: отвір не на осі")
    bolts = [("щока", side * CHEEK_Y, z, 5.0) for side in (-1, 1) for z in ANGLE]
    return bad + misses(bolts, [c for c in holes if c not in round_])


def pad() -> list:
    a, b, h = PAD_L / 2, PAD_W / 2, W / 2
    c = PAD_IN + h                                               # дно відкритого паза — півколо
    return [[(-a, -b, 0), (a, -b, 0), (a, -h, 0), (c, -h, -1), (c, h, 0), (a, h, 0), (a, b, 0), (-a, b, 0),
             (-a, h, 0), (-c, h, -1), (-c, -h, 0), (-a, -h, 0)]]


def move(part: list, dx: float, dy: float) -> list:
    return [[(x + dx, y + dy, b) for x, y, b in c] for c in part]


def sheet() -> list:
    """Усі деталі на одному аркуші: [(назва, контури)]."""
    x = PLATE[1] - PLATE[0] + 10
    parts = [("плита", move(plate(), -PLATE[0], -PLATE[2]))]
    parts += [("нога", move(foot(), x - FOOT_Z[0], i * (FOOT_H + 10))) for i in range(2)]
    parts += [("підкладка", move(pad(), x + PAD_L / 2 + (i % 2) * (PAD_L + 10), 2 * (FOOT_H + 10) + PAD_W / 2 + (i // 2) * (PAD_W + 10)))
              for i in range(PADS)]
    parts.append(("щока", move(cheek(), x + CHEEK_W / 2, 2 * (FOOT_H + 10) + math.ceil(PADS / 2) * (PAD_W + 10))))
    return parts


def boxes() -> dict:
    """Габарити, з якими стенд складають: (x0, x1, y0, y1) у власних осях деталі."""
    return {"плита": PLATE, "нога": (*FOOT_Z, 0.0, FOOT_H), "підкладка": (-PAD_L / 2, PAD_L / 2, -PAD_W / 2, PAD_W / 2),
            "щока": (-CHEEK_W / 2, CHEEK_W / 2, 0.0, CHEEK_H)}


def own(parts: list, frames: dict) -> tuple[dict, list]:
    """Деталі аркуша у власних осях і зауваги до габариту. Судять їх, а не функції, з яких аркуш складено."""
    out, bad = {name: [] for name in frames}, []
    for name, part in parts:
        (xs, ys), (x0, x1, y0, y1) = zip(*points(part[0]), strict=True), frames[name]
        if max(abs(max(xs) - min(xs) - x1 + x0), abs(max(ys) - min(ys) - y1 + y0)) > 0.05:
            bad.append(f"{name}: габарит не той, з яким складають")
        out[name].append(move(part, x0 - min(xs), y0 - min(ys)))
    return out, bad


def short(mine: dict, kit: dict) -> list:
    """Лік: чого на аркуші бракує чи забагато."""
    return [f"на аркуші {name}: {len(mine[name])}, а треба {n}" for name, n in kit.items() if len(mine[name]) != n]


def skewed(mine: dict, sizes: dict) -> list:
    """Площа зовнішнього контуру проти формули: кута, вирізу чи дуги, перекошених у межах габариту, решта перевірок не бачить."""
    return [f"{name}: площа контуру {area(p[0]):.0f} мм², а мала б {size:.0f} — перекошено кут, виріз чи дугу"
            for name, size in sizes.items() for p in mine[name] if abs(area(p[0]) - size) > 1]


def crossings(contour: list, at: float, along: int = 0) -> list:
    """Де пряма y = at (along = 0) чи x = at (along = 1) перетинає контур; між 0-м і 1-м перетином — метал, між 1-м і 2-м — виріз."""
    p, k = points(contour), 1 - along
    return sorted(a[along] + (b[along] - a[along]) * (at - a[k]) / (b[k] - a[k]) for a, b in zip(p, p[1:] + p[:1], strict=True) if (a[k] > at) != (b[k] > at))


def notch(contour: list, at: float, near: float, along: int = 0) -> tuple[float, float]:
    """Виріз довкола точки near на прямій at: (ширина, середина); метал там — нуль завширшки."""
    hits = crossings(contour, at, along)
    return next(((b - a, (a + b) / 2) for a, b in zip(hits[1:-1:2], hits[2::2], strict=True) if a < near < b), (0.0, near))


def passes(part: list, x: float, y: float, d: float) -> bool:
    """Гвинт Ø d проходить деталь у (x, y): у прорізі, закритому чи відкритому з краю, і не ближче d/2 до металу."""
    p = [points(c) for c in part]
    (xs, ys), odd = zip(*p[0], strict=True), sum(sum(h > x for h in crossings(c, y)) for c in part) % 2
    return not odd and min(xs) < x < max(xs) and min(ys) < y < max(ys) and min(math.dist((x, y), q) for c in p for q in c) >= d / 2


def faults(parts: list) -> list:
    """Судить усі деталі аркуша: лік, габарит, ноги з кутниками, підкладки, щоку. Вада названа своєю деталлю; порожній список — складаються."""
    mine, bad = own(parts, boxes())
    if bad := bad + short(mine, KIT):
        return list(dict.fromkeys(bad))
    low, mid, level = PLATE[2], -T / 2, FOOT_H / 2                          # кутник — на внутрішньому боці ноги, на середині її висоти
    seats = [("плита", p, notch(p[0], low + 1, fx), fx, [(fx + way * (T / 2 + a), low + level) for a in ANGLE])
             for p in mine["плита"] for fx, way in zip(FOOT_X, (1, -1), strict=True)]
    seats += [("нога", f, notch(f[0], FOOT_H - 1, mid), mid, [(a, level) for a in ANGLE]) for f in mine["нога"]]
    loose = [name for name, _, (wide, centre), at, _ in seats if not T + 0.5 <= wide <= T + 1.2 or abs(centre - at) >= 0.1]
    bad += [f"{name}: виріз не під лист" for name in loose]
    bad += [f"{name}: гвинт кутника ноги не проходить" for name, part, _, _, bolts in seats if not all(passes(part, x, y, 5.0) for x, y in bolts)]
    for p, f, fx in itertools.product(mine["плита"], mine["нога"], FOOT_X):
        deep, left = crossings(p[0], fx, 1)[0] - low, crossings(f[0], mid, 1)[-1]          # виріз плити сідає на те, що лишилось від ноги
        if not loose and abs(deep - left) > 0.05:
            bad.append(f"плита й нога: вирізи {deep:.1f} і {FOOT_H - left:.1f} мм завглибшки разом — не висота ноги {FOOT_H:.0f}, стенд хитається")
    bolts = [(side * x, d) for side in (-1, 1) for x, d in ((UNKNOWN["pitch"][0] / 2, 4.0), (UNKNOWN["pitch"][2] / 2, 4.0), (SK_B / 2, 5.0))]
    for p in mine["підкладка"]:
        if not all(passes(p, x, 0.0, d) for x, d in bolts):
            bad.append("підкладка: гвинт не входить у паз")
    if PAD_L < SK_W or PAD_W < SK_L:
        bad.append("підкладка: менша за основу опори")
    bad += [f"{name}: проріз вужчий за товщину листа" for name, part in parts if least(part) < T - 0.05]
    bad += skewed(mine, {"плита": (PLATE[1] - PLATE[0]) * (PLATE[3] - PLATE[2]) - 2 * NOTCH * LAP - 2 * (1 - math.pi / 4) * 6**2,      # два кути R6
                         "нога": (FOOT_Z[1] - FOOT_Z[0]) * FOOT_H - NOTCH * LAP, "щока": CHEEK_W * CHEEK_H,
                         "підкладка": PAD_L * PAD_W - 2 * W * (PAD_L / 2 - PAD_IN - W / 2) - math.pi * (W / 2) ** 2})
    return list(dict.fromkeys(bad + [m for c in mine["щока"] for m in cheek_faults(c)]))


def less(parts: list, kind: str) -> list:
    """Аркуш без однієї деталі цього виду — для підсадженої вади."""
    at = next((i for i, (name, _) in enumerate(parts) if name == kind), len(parts))
    return parts[:at] + parts[at + 1:]


def named(kind: str, wrong: list) -> list:
    """Вада, названа чужою деталлю, веде шукати не там — для підсадженої вади її однаково що немає."""
    return wrong if all(kind in j.split(":")[0] for j in wrong) else []


def least(part: list) -> float:
    """Найменший отвір чи паз деталі впоперек."""
    return min((max(v) - min(v) for c in part[1:] for v in zip(*points(c), strict=True)), default=math.inf)


def spoiled(scope: dict, word: str, judged, **const) -> bool:
    """Підсадити ваду в константи модуля, спитати суддю, повернути як було: чи назвав він саме її."""
    keep = {k: scope[k] for k in const}
    scope.update(const)
    try:
        return any(word in j for j in judged())
    finally:
        scope.update(keep)


def points(contour: list, step: float = 0.5) -> list:
    out = []
    for (x0, y0, b), (x1, y1, _) in zip(contour, contour[1:] + contour[:1], strict=True):
        chord = math.dist((x0, y0), (x1, y1))
        n = max(1, int(chord * (1.6 if b else 1.0) / step))
        for i in range(n):
            t = i / n
            if not b:
                out.append((x0 + (x1 - x0) * t, y0 + (y1 - y0) * t))
                continue
            ang = 4 * math.atan(b)
            rad = chord / (2 * math.sin(abs(ang) / 2))
            d = rad * math.cos(abs(ang) / 2) * math.copysign(1, b)
            cx, cy = (x0 + x1) / 2 - (y1 - y0) / chord * d, (y0 + y1) / 2 + (x1 - x0) / chord * d
            a = math.atan2(y0 - cy, x0 - cx) + ang * t
            out.append((cx + rad * math.cos(a), cy + rad * math.sin(a)))
    return out


def area(contour: list) -> float:
    p = points(contour, 0.1)
    return abs(sum(a[0] * b[1] - b[0] * a[1] for a, b in zip(p, p[1:] + p[:1], strict=True)) / 2)


def web(part: list) -> float:
    """Найтонша перемичка між контурами однієї деталі."""
    p = [points(c) for c in part]
    return min((math.dist(a, b) for i, j in itertools.combinations(range(len(p)), 2) for a in p[i] for b in p[j]), default=math.inf)


def dxf(parts: list) -> str:
    """R12: лише замкнені POLYLINE на шарі CUT; 1 одиниця = 1 мм (R12 одиниць не несе — назвати цехові словами)."""
    out = ["0", "SECTION", "2", "HEADER", "9", "$ACADVER", "1", "AC1009", "0", "ENDSEC", "0", "SECTION", "2", "ENTITIES"]
    for _, part in parts:
        for contour in part:
            out += ["0", "POLYLINE", "8", "CUT", "66", "1", "70", "1", "10", "0.0", "20", "0.0", "30", "0.0"]
            for x, y, b in contour:
                out += ["0", "VERTEX", "8", "CUT", "10", f"{x:.4f}", "20", f"{y:.4f}", "30", "0.0", *(["42", f"{b:.8f}"] if b else [])]
            out += ["0", "SEQEND", "8", "CUT"]
    return "\n".join([*out, "0", "ENDSEC", "0", "EOF", ""])


def unlike(text: str, parts: list) -> list:
    """Читає DXF назад за правилами формату, а не через dxf(): R12, шар CUT, ті самі контури, замкнені, у міліметрах, дуги в той самий бік."""
    rows, kind, found, bad = text.splitlines(), "", [], []
    pairs = list(zip(rows[::2], rows[1::2], strict=True))
    if ("1", "AC1009") not in pairs or {value for code, value in pairs if code == "8"} != {"CUT"}:
        bad.append("файл: не R12 або шар не CUT, а цехові названо саме їх")
    for code, value in pairs:
        if code == "0":
            kind = value
            if kind == "POLYLINE":
                found.append([0, []])
            elif kind == "VERTEX":
                found[-1][1].append([0.0, 0.0, 0.0])
            elif kind not in ("SECTION", "ENDSEC", "SEQEND", "EOF"):
                bad.append(f"файл: {kind} замість ламаної")
        elif kind == "POLYLINE" and code == "70":
            found[-1][0] = int(value) % 2
        elif kind == "VERTEX" and code in ("10", "20", "42"):
            found[-1][1][-1][("10", "20", "42").index(code)] = float(value)
    want = [c for _, part in parts for c in part]
    if [len(p) for _, p in found] != [len(c) for c in want]:
        return [*bad, f"файл: контурів {len(found)}, судили {len(want)}, або в котрогось інше число точок"]
    if not all(closed for closed, _ in found):
        bad.append("файл: контур не замкнений")
    if any(abs(a - b) > 1e-3 for (_, p), c in zip(found, want, strict=True) for q, v in zip(p, c, strict=True) for a, b in zip(q, v, strict=True)):
        bad.append("файл: точка чи дуга не та, яку судили")
    if math.dist(points([(1, 0, math.tan(math.pi / 8)), (0, 1, 0)])[2], (math.sqrt(0.5), math.sqrt(0.5))) > 1e-6:
        bad.append("суддя: «+» дуги для нього — не проти годинникової, як у DXF")
    return bad


def garbled(parts: list, change) -> str:
    """DXF, у якому кожну вершину записано через change(x, y, bulge), — для підсадженої вади."""
    return dxf([(name, [[change(*v) for v in c] for c in part]) for name, part in parts])


def svg(u: dict) -> str:
    """Вид спереду: плита й тіла на своїх місцях."""
    s, k = solve(u), 4.0
    x0, x1, y0, y1 = -100.0, 188.0, -98.0, 108.0
    colour = {"датчик": "#2a9d8f", "головка": "#577590", "індикатор": "#e9b10a", "прапорець": "#d1495b"}
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x0 * k} {-y1 * k} {(x1 - x0) * k} {(y1 - y0) * k}" font-family="sans-serif" font-size="15">',
           f'<rect x="{x0 * k}" y="{-y1 * k}" width="{(x1 - x0) * k}" height="{(y1 - y0) * k}" fill="#fff"/>']
    path = " ".join("M" + " L".join(f"{x * k:.1f},{-y * k:.1f}" for x, y in points(c)) + "Z" for c in plate())
    out.append(f'<path d="{path}" fill="#d9dce1" stroke="#333" stroke-width="1.5" fill-rule="evenodd"/>')
    for group, name, a, b, c, d, _, _ in sorted(bodies(u, s, "ktr"), key=lambda q: q[7]):
        if group in colour:
            out.append(f'<rect x="{a * k:.1f}" y="{-d * k:.1f}" width="{(b - a) * k:.1f}" height="{(d - c) * k:.1f}" fill="{colour[group]}" fill-opacity=".45" '
                       f'stroke="{colour[group]}" stroke-width="1.5"><title>{name}</title></rect>')
    for x, y, text in ((-98, 27, "датчик KTR-10 у своїх скобах"), (88, 38, "головка в щоці, на своїй гайці"), (-98, -68, "індикатор у SK8, екраном до людини"),
                       (30, -52, "прапорець на штоку"), (-60, -95, "ноги — у вирізах")):
        out.append(f'<text x="{x * k}" y="{-y * k}" fill="#111">{text}</text>')
    return "\n".join([*out, "</svg>", ""])


def bolt(length: float) -> int:
    """Найближча стандартна довжина, що лишає під гайкою хоча б два витки."""
    return next(n for n in (16, 20, 25, 30, 35, 40, 45, 50) if n >= length)


def recipe(u: dict) -> None:
    s = solve(u)["ktr_phase"]
    reach, lift = R + FLAG_LOW + FLAG_UP, s["ind"][0] * T + s["ind"][1]
    bend = 1000 * 1.5 * R**3 / (3 * 193e3 * FLAG_CUT * FLAG_T**3 / 12)          # 193 ГПа — довідкове для AISI 304
    print(f"  під кожну скобу датчика: підкладок {s['ktr'][0]}, шайб 1 мм {s['ktr'][1]}; вісь штока {s['base'] + u['axis_h']:.1f} мм над плитою, у головки {AXIS:.0f}; "
          f"гвинти М4×{bolt(T + s['base'] + u['screw_top'] - M4_HEAD + 1 + 3.2 + 1.5)}")
    print(f"  під опору індикатора SK8: підкладок {s['ind'][0]}, шайб 1 мм {s['ind'][1]}; гвинти М5×{bolt(T + lift + SK_G + 2 + 4.7 + 1.5)}")
    print(f"  від лівої кромки плити: середина опори індикатора {s['ind_x'] - PLATE[0]:.1f}, задня грань щоки {s['rear'] - PLATE[0]:.1f}, ніс датчика — {s['nose'] - PLATE[0]:.1f}")
    if u["flag_back"] > 4.0 + WASHER["t"]:
        print("  ⚠️ це місця під малий наконечник, а на стенді прапорець тримає гвинт із двома шайбами. Дати --set bare=… head=… — від носа корпусу до голого кінця штока і висоту головки гвинта: "
              "щока стане ≈ на 2 мм лівіше, а без цього головка тисне не туди")
    if s["deepest"] > IND_LIMIT + 1e-6:
        print(f"  ⚠️ головка здатна втиснути {s['deepest']:.1f} мм, а індикатор сідає на упор на {IND_LIMIT + 0.4:.1f}: далі 12 мм від першого дотику не крутити")
    print(f"  прапорець датчика: з лазера, {FLAG_CUT:.0f} × {reach:.0f} × {FLAG_T:.0f} мм (тут досить {flag_width(s):.0f}), отвір Ø{FLAG_HOLE} — за {FLAG_UP:.0f} мм від верху; під гвинт, тонший за М4, — "
          f"по збільшеній шайбі М3 (Ø{WASHER['d']:.0f}) з обох боків, без них торець штока тримає прапорець лише за край отвору; щуп — на {R:.0f} мм нижче осі й {s['dz']:.0f} мм до людини; згин під 1.5 Н — {bend:.2f} мкм")
    print(f"  крок 0, грань: низ прапорця — до людини на {(R + FLAG_LOW) * math.sin(math.radians(ARC[1])):.0f} мм ({ARC[1]:.0f}°), тоді повернути риску під щуп; ⛔ не до плити: щуп зійде з краю")
    near, far = (s["rear"] - x for x in BR_X)
    print(f"  крок 4, морозилка: L — {near:.0f} мм до передньої скоби і {far:.0f} до задньої (сталь: {STEEL * near:.2f} і {STEEL * far:.2f} мкм/К); "
          f"a — {HEAD['len'] + u['spindle_out']:.1f} мм мінус відлік барабана; прапорець із шайбами в петлі — {STAINLESS * FLAG_T + STEEL * 2 * WASHER['t']:.2f} мкм/К")


def corners() -> list:
    return [dict(zip(UNKNOWN, c, strict=True)) for c in itertools.product(*((v[0], v[2]) for v in UNKNOWN.values()))]


def limits(name: str, cuts: list) -> str:
    """Доки розмір сам (решта номінальні) не ламає складання: крок 0.5 мм, не далі 20 мм від діапазону."""
    out = []
    for start, step in ((UNKNOWN[name][0], -0.5), (UNKNOWN[name][2], 0.5)):
        x = start
        while abs(x - start) < 20 and x + step > 0 and not judge(NOMINAL | {name: x + step}, cuts):
            x += step
        out.append(x)
    return f"{out[0]}…{out[1]}"


def told() -> list:
    """Чого рецепт не сказав із того, на що спираються аркуш стенда (§3, крок 4) і людина біля дриля, — і зайва деталь, яку він просить."""
    with contextlib.redirect_stdout(io.StringIO()) as out:
        recipe(NOMINAL)
    silent = [f"рецепт мовчить: {w}" for w in ("L — 102 мм до передньої скоби і 124 до задньої", "прапорець із шайбами в петлі — 0.09", "отвір Ø4.5", "з обох боків") if w not in out.getvalue()]
    return silent + ["рецепт знову просить деталь для TOMST"] * ("TOMST" in out.getvalue())


def check() -> int:
    results = []

    def ok(name, good, extra=""):
        results.append(good)
        print(("  ✓ " if good else "  ✗ ") + name + (f" — {extra}" if extra else ""))

    def flaw(name, word, judged, **const):
        ok(f"вада: {name}", spoiled(globals(), word, judged, **const))

    every, cuts, parts = corners(), outlines(), sheet()
    bad = [(u, j) for u in [NOMINAL, *every] if (j := judge(u, cuts))]
    ok(f"та сама плита складається на всіх {len(every)} кутах діапазонів, обидві фази, увесь хід, кожен гвинт — у своєму прорізі", not bad, f"{len(bad)} не склалось, перший: {bad[0]}" if bad else "")
    # На стенді прапорець тримає гвинт, а не наконечник: кінчик відходить назад на 7.5 і вперед на головку. [::4] — без кутів TOMST, вони останні.
    bad = [(u, j) for u in every[::4] if u["flag_back"] == UNKNOWN["flag_back"][0] for k in (1.5, 4.0)
           if (j := judge(u | screwed(u["reach"] - NOMINAL["flag_back"], k), cuts))]
    ok("…і з гвинтом на двох шайбах замість наконечника, головка 1.5–4 мм", not bad, f"{len(bad)} не склалось, перший: {bad[0]}" if bad else "")
    ok(f"…і з прапорцем {FLAG_MAX:.0f} мм завширшки", not spoiled(globals(), "", lambda: [j for u in (NOMINAL, *every[::4]) for j in judge(u, cuts)], FLAG_W=FLAG_MAX))
    wrong = stack_faults()
    ok("bare і head складаються в той самий стос, що на штоку: шайба, прапорець, шайба, головка", not wrong, "; ".join(wrong))
    wrong = flag_faults([NOMINAL, *every[::4]])
    ok(f"прапорець із лазера, {FLAG_CUT:.0f} мм, отвір Ø{FLAG_HOLE}: з гвинтом від М{THREAD} і люфтом щуп із нього не сходить, плити не торкається, шайби тримають", not wrong, "; ".join(wrong))
    wrong = faults(parts)
    ok("аркуш: " + ", ".join(f"{k} × {n}" for k, n in KIT.items()) + f" — габарит, площа, вирізи, пази й отвори кожної на місці, проріз не вужчий за {T:.0f} мм", not wrong, "; ".join(wrong))
    thin = min(web(p) for _, p in parts)
    ok(f"перемички між прорізами й до краю ≥ {T:.0f} мм", thin >= T - 0.05, f"найтонша {thin:.2f}")
    span = [(min(x for x, _ in q), max(x for x, _ in q), min(y for _, y in q), max(y for _, y in q)) for _, p in parts for q in [points(p[0])]]
    apart = min(max(b[0] - a[1], a[0] - b[1], b[2] - a[3], a[2] - b[3]) for a, b in itertools.combinations(span, 2))
    ok("деталі на аркуші не ближче 8 мм одна від одної", apart >= 8, f"{apart:.1f}")
    ok("хід індикатора вміщує натяг і хід датчика", IND["travel"] >= STROKE + PRELOAD)
    kg = T * 7.85e-6 * (area(plate()[0]) - sum(area(c) for c in plate()[1:]))
    com = (kg * -T / 2 + 0.35 * 32) / (kg + 0.35)               # 0.35 кг — індикатор, головка, опори, щедро; їхній центр не далі 32 мм
    ok("не перекидається на людину: центр ваги між кінцями ніг", FOOT_Z[0] + 10 < com < FOOT_Z[1] - 10, f"плита {kg:.2f} кг, z = {com:.0f} мм")
    s = solve(NOMINAL)["ktr_phase"]
    drum = s["rear"] + 15 + HEAD["drum"]
    push = kg * 9.81 * (FOOT_X[1] - (PLATE[0] + PLATE[1]) / 2) / (drum - FOOT_X[1])
    ok("не перекидається вбік: натиск на кінець барабана ≥ 8 Н, рахуючи саму плиту", push >= 8, f"{push:.0f} Н")
    deep = [solve(u)["ktr_phase"]["deepest"] for u in [NOMINAL, *every]]
    ok(f"головка на позначці 0 не доводить індикатор до упору (≤ {IND_LIMIT:.1f} мм) і дає ≥ {STROKE}", min(deep) >= STROKE - 1e-6 and max(deep) <= IND_LIMIT + 1e-6, f"{min(deep):.1f}…{max(deep):.1f}")
    ok("прапорець під наконечником: глибину головки рахують від висунутого ним кінчика, в обох фазах",
       all(abs(q["push_at"] - q["tip"] - FLAG_T) < 1e-9 for q in solve(NOMINAL).values()))
    ok("рецепт називає обидві довжини L, внесок прапорця і його отвір, а деталей для TOMST не просить", not told(), "; ".join(told()))
    wrong = unlike(DXF.read_text(encoding="utf-8") if DXF.exists() else "", parts)
    ok(f"{DXF.relative_to(HERE)}, прочитаний назад: R12, шар CUT, ті самі замкнені контури, у міліметрах, дуги в той самий бік", not wrong, "; ".join(wrong))

    if not all(results):
        print("\n  вад не підсаджую: спершу полагодити те, що вже червоне")
        return 1

    # Вади, на яких самоперевірка мусить червоніти, і саме цим словом: інакше «складається» нічого не каже.
    def bent(kind, change):
        return named(kind, faults([(name, change(p) if name == kind else p) for name, p in parts]))

    flaw("індикатор лише на одній підкладці — зачіпає гвинти скоб", "скоба й гвинт", lambda: judge(NOMINAL, raise_pads=1))
    flaw("плече 30 мм — індикатор у корпусі датчика", "датчик/корпус", lambda: judge(NOMINAL), R=30.0)
    flaw("висока нога — зачіпає індикатор", "нога", lambda: judge(NOMINAL), FOOT_H=40.0)
    flaw("скоба з кроком 34 мм не стає", "крок отворів", lambda: judge(NOMINAL | {"pitch": 34.0}))
    flaw("голий кінець штока за 40 мм від носа — головка не дістає", "не дістають", lambda: judge(NOMINAL | {"reach": 42.0, "flag_back": 2.0}))
    flaw("стебло 8 мм — гайка не притисне щоку", "гайка головки", lambda: judge(NOMINAL), HEAD=HEAD | {"len": 8.0})
    flaw("гвинт TOMST на 55 мм від щупа не влазить у паз", "гвинт TOMST", lambda: judge(NOMINAL | {"tomst_pitch": 55.0}))
    flaw("барабан Ø44 — у плиті", "плита", lambda: judge(NOMINAL), HEAD=HEAD | {"thimble": 44.0})
    for what, broken in (("пазів індикатора немає", cuts[:4] + cuts[6:]), ("пази щоки зсунуто на 25 мм", cuts[:6] + [([x - 25 for x in c[0]], c[1]) for c in cuts[6:8]] + cuts[8:]),
                         ("пази скоб завширшки 3.5 мм", [tuple(zip(*points(slot(bx, bx, *sorted((side * BR_Y[0], side * BR_Y[1])), w=3.5)), strict=True)) for bx in BR_X for side in (-1, 1)] + cuts[4:])):
        flaw(what, "не в прорізі", lambda broken=broken: judge(NOMINAL, broken))
    flaw("прапорець повертають на ±8°, а не 0…16° до людини", "сходить із прапорця", lambda: judge(NOMINAL), ARC=(-8.0, 8.0))
    flaw("прапорець 36 мм завширшки", "торкається плити", lambda: judge(NOMINAL), FLAG_W=36.0)
    flaw("М3 × 16 за диском TOMST замість × 12", "зачіпає корпус", lambda: judge(NOMINAL), BACK=12.0)
    flaw("пластинка за диском 20 мм заввишки", "дістає кришки", lambda: judge(NOMINAL), BACK_H=20.0)
    flaw("TOMST ведуть на всю шкалу", "до самого краю шкали", lambda: judge(NOMINAL), TOMST_LIMIT=TOMST["span"])
    flaw("рецепт просить деталь для TOMST", "для TOMST", told, recipe=lambda u: print("прапорець TOMST"))
    flaw("задня скоба на 5 мм ближче, а аркуш рахує за старою L", "L — 102 мм", told, BR_X=(BR_X[0], BR_X[1] + 5))
    flaw("прапорця в петлі немає", "в петлі", told, STAINLESS=0.0)
    flaw("рецепт мовчить про шайби", "з обох боків", told, recipe=lambda u: print("отвір Ø4.5"))
    flaw("прапорець вирізано 24 мм завширшки, за рецептом", "щуп сходить", lambda: flag_faults(every[::4]), FLAG_CUT=24.0)
    flaw("прапорець вирізано 36 мм завширшки", "торкається плити", lambda: flag_faults(every[::4]), FLAG_CUT=36.0)
    flaw("під прапорцем звичайні шайби М3, Ø7", "шайба накриває", lambda: flag_faults([NOMINAL]), WASHER=WASHER | {"d": 7.0})
    flaw("торець штока Ø4 замість ≈ 5", "лише кільцем", lambda: flag_faults([NOMINAL]), SEAT=4.0)
    flaw("гвинт рахують без шайб", "стос на штоку", stack_faults, screwed=lambda bare, head: {"reach": bare + head, "flag_back": head})
    for kind in KIT:
        flaw(f"на аркуші на одну деталь менше: {kind}", f"на аркуші {kind}", lambda kind=kind: faults(less(parts, kind)))
    flaw("ногу вкорочено на 30 мм", "нога: габарит", lambda: bent("нога", lambda p: [[(max(x, min(v[0] for v in p[0]) + 30), y, b) for x, y, b in p[0]], *p[1:]]))
    flaw("вирізи під ноги 3.4 мм завширшки", "виріз не під лист", lambda: faults(sheet()), NOTCH=3.4)
    flaw("вирізи під ноги 6 мм завглибшки", "стенд хитається", lambda: faults(sheet()), LAP=6.0)
    flaw("виріз лише в плиті 9 мм завглибшки", "9.0 і 12.0 мм", lambda: bent("плита", lambda p: [[(x, 9.0 if y == LAP else y, b) for x, y, b in p[0]], *p[1:]]))
    flaw("лівий виріз плити зсунуто на 5 мм", "плита: виріз", lambda: bent("плита", lambda p: [[(x + 5 * (6 < x < 14), y, b) for x, y, b in p[0]], *p[1:]]))
    flaw("виріз плити вужчає до дна на 2 мм", "плита: площа", lambda: bent("плита", lambda p: [[(x + 2 * (i == 2), y, b) for i, (x, y, b) in enumerate(p[0])], *p[1:]]))
    flaw("кут ноги піднято на 2 мм", "нога: площа", lambda: bent("нога", lambda p: [[(x, y + 2 * (i == 0), b) for i, (x, y, b) in enumerate(p[0])], *p[1:]]))
    flaw("пазів під кутники ніг у плиті немає", "плита: гвинт кутника", lambda: bent("плита", lambda p: p[:-2]))
    flaw("паз ноги зсунуто на 20 мм", "нога: гвинт кутника", lambda: bent("нога", lambda p: [p[0], *move(p[1:], 20, 0)]))
    flaw("пази підкладки 3 мм завширшки", "підкладка: гвинт", lambda: faults(sheet()), W=3.0)
    flaw("пази підкладки на 5 мм коротші", "підкладка: гвинт", lambda: faults(sheet()), PAD_IN=14.0)
    flaw("підкладка 12 мм завширшки", "основу опори", lambda: faults(sheet()), PAD_W=12.0)
    flaw("паз кутника 5 мм у листі 6 мм", "вужчий за товщину", lambda: bent("нога", lambda p: [p[0], [(x, y + (p[1][0][1] + p[1][2][1] - 2 * y) / 12, b) for x, y, b in p[1]]]))
    flaw("отвір щоки Ø9", "не під стебло", lambda: faults(sheet()), HOLE=9.0)
    flaw("щоку зсунуто на 3 мм по висоті", "не на осі", lambda: cheek_faults(move(cheek(), 0, 3)))
    flaw("пазів щоки немає", "щока: гвинт", lambda: bent("щока", lambda p: p[:2]))
    for what, change in (("дуги навиворіт", lambda x, y, b: (x, y, -b)), ("дуг немає", lambda x, y, b: (x, y, 0)), ("дюйми замість міліметрів", lambda x, y, b: (x / 25.4, y / 25.4, b))):
        flaw(f"запис DXF: {what}", "файл: точка чи дуга", lambda change=change: unlike(garbled(parts, change), parts))
    for what, word, was, now in (("контури не замкнені", "не замкнений", "\n70\n1\n", "\n70\n0\n"), ("коло замість ламаної", "замість ламаної", "SEQEND", "CIRCLE"),
                                 ("версія не R12", "не R12", "AC1009", "AC1032"), ("шар 0 замість CUT", "шар не CUT", "\n8\nCUT\n", "\n8\n0\n")):
        flaw(f"запис DXF: {what}", word, lambda was=was, now=now: unlike(dxf(parts).replace(was, now), parts))
    flaw("запис DXF: останньої деталі немає", "контурів", lambda: unlike(dxf(parts[:-1]), parts))
    flaw("суддя читає дуги навиворіт", "суддя:", lambda: unlike(dxf(parts), parts), points=lambda c, step=0.5, real=points: real([(x, y, -b) for x, y, b in c], step))
    for path, text in ((DXF, dxf(sheet())), (SVG, svg(NOMINAL))):
        ok(f"{path.relative_to(HERE)} ≡ коду", path.exists() and path.read_text(encoding="utf-8") == text)

    print("\n  розмір, якого не міряли: діапазон, на якому пройдено всі кути → доки САМ не ламає складання (решта номінальні; разом межі не додаються)")
    for name, (lo, _, hi, why) in UNKNOWN.items():
        print(f"    {name:12} {lo:>5}…{hi:<5} → {limits(name, cuts):14} {why}")
    return 0 if all(results) else 1


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--check", action="store_true", help="самоперевірка; ненульовий код — плиту не різати")
    p.add_argument("--set", nargs="+", default=[], metavar="РОЗМІР=ММ", help="виміряне → рецепт складання")
    a = p.parse_args()
    if a.check:
        return check()
    if a.set:
        try:
            given = {k: float(v) for k, v in (s.split("=") for s in a.set)}
        except ValueError:
            p.error("форма: розмір=число")
        if ("bare" in given) != ("head" in given) or ("bare" in given and {"reach", "flag_back"} & set(given)):
            p.error("bare і head — лише разом і замість reach та flag_back: їх скрипт порахує сам")
        u = NOMINAL | (screwed(given.pop("bare"), given.pop("head")) if "bare" in given else {}) | given
        if extra := set(u) - set(UNKNOWN):
            p.error(f"невідомий розмір: {', '.join(sorted(extra))}; є bare, head, {', '.join(UNKNOWN)}")
        if trouble := judge(u) + flag_faults([u]):
            print("✗ на цій плиті не складається:\n  " + "\n  ".join(trouble), file=sys.stderr)
            return 1
        recipe(u)
        return 0
    DXF.parent.mkdir(exist_ok=True)
    DXF.write_text(dxf(sheet()), encoding="utf-8")
    SVG.write_text(svg(NOMINAL), encoding="utf-8")
    print(f"✓ {DXF.relative_to(HERE)} · {SVG.relative_to(HERE)}")
    recipe(NOMINAL)
    return 0


if __name__ == "__main__":
    sys.exit(main())
