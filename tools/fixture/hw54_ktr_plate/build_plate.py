#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""build_plate.py — плита домашнього стенда KTR (HW.54): DXF для лазера, вид складання і самоперевірка.

Стенд і процедура — docs/protocols/hardware/ktr_home_stand_sheet.md §2 (⚖️ 2026-12-23: сталева плита 6 мм з лазера, опори валу
для головки й індикатора, скоби датчика з комплекту). Тут — лише геометрія, що звідти випливає.

Задум: розбіжності між кресленнями різних продавців поглинають пази, ковзання й підкладки, тож виміряне міняє складання, а не
файл. Кожен неміряний розмір — рядок UNKNOWN із діапазоном і джерелом; `--check` перебирає всі кути діапазонів на ТІЙ САМІЙ
плиті й звіряє кожен гвинт із контурами, які ріжуть. Діапазони — з чужих креслень, не з нашої деталі: перед замовленням
прогнати `--set` із виміряним (перелік — README).

    build_plate.py                        # fab/*.dxf, assembly.svg
    build_plate.py --check                # кути діапазонів, підсаджені вади, файли в дереві ≡ коду
    build_plate.py --set axis_h=7.5 pitch=25.5              # рецепт складання за виміряним: підкладки, місця опор, прапорець

Осі: x — уздовж штока, 0 — ніс корпусу датчика, «+» — до головки; y — угору (плита стоїть на ребрі); z — від плити до людини.

⚠️ Чого скрипт НЕ бачить: тіла — коробки з каталогів; різьба наконечника датчика (чи викручується він і чи вистачить її на
прапорець 4 мм); гайки за плитою; перекіс від зазорів — його виставляють штангенциркулем від кромок плити.
"""

from __future__ import annotations

import argparse
import itertools
import math
import sys
from pathlib import Path

HERE = Path(__file__).parent
DXF, SVG = HERE / "fab" / "hw54_ktr_plate_6mm.dxf", HERE / "assembly.svg"

T = 6.0                    # товщина листа
W = 6.0                    # ширина всіх прорізів: ≥ T, щоб отвір різав будь-який лазер; М5 і М4 сидять вільно, під них шайби
CLEAR = 1.0                # найменший просвіт між чужими тілами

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

# TOMST: Ø корпусу — паспорт; решта — з векторного малюнка виробника (tomst.com/media) у масштабі цього Ø
TOMST = {"d": 25.0, "below": 12.3, "above": 101.0, "rear": 23.7, "span": 8.9, "flag": 0.0}
NUT = 6.0                                                       # гайка М6 між корпусом TOMST і опорою

UNKNOWN = {  # імʼя: (низ, номінал, верх, звідки)
    "axis_h": (6.5, 7.5, 8.5, "вісь штока над площиною скоб: з фото торця 2026-12-23, камера ≈ 9 см, поправка на перспективу"),
    "pitch": (24.5, 25.5, 27.0, "крок отворів скоби: founder — «десь 25», за фото 25.5–26.5"),
    "screw_top": (10.0, 11.0, 11.5, "верх головки гвинта скоби над її площиною: скоба ≈ 6.9 за фото + головка М4"),
    "body_l": (49.5, 50.0, 53.5, "довжина корпусу датчика: founder 50; за фото 49–53.5, посібник продавця 53"),
    "reach": (54.5, 58.0, 58.5, "ніс корпусу → кінчик у повному висуві, наконечник із пакетика: 108 (founder) − корпус"),
    "flag_back": (4.0, 7.5, 18.0, "кінчик → грань прапорця: під наконечником ≈ 7.4 за фото; далі 18 — подовжувач щупа М2.5"),
    "nose_cap": (6.5, 7.5, 8.0, "пластикова кришка носа: з фото"),
    "spindle_out": (25.5, 27.0, 28.5, "виліт шпинделя за стебло на позначці 0: з фото 14.6 + відлік 12.4"),
    "head_travel": (13.0, 25.0, 25.0, "хід головки: куплено 0–25; на 13 теж стає"),
    "tomst_pitch": (48.0, 49.0, 51.0, "TOMST: щуп → гвинт; рама пілота — ≈ 49–50"),
    "tomst_probe": (18.0, 19.9, 21.0, "TOMST: корпус → кінчик щупа"),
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
FLAG_LOW = 6.0                                                  # прапорець нижче дотику щупа
FLAG_T, FLAG_UP, FLAG_W = 4.0, 8.0, 20.0                       # ширина — не менша; вужчий гнеться понад 1 мкм під 1.5 Н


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
        if tom := place(body + TOMST["d"] / 2 + u["tomst_probe"], TOMST["flag"], TOMST["span"], u, ahead=FLAG_T):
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
    return [tuple(zip(*points(c), strict=True)) for c in plate()[1:]]


def judge(u: dict, cuts: list | None = None, **kw) -> list:
    """Порожній список — складається й ходить на весь хід в обох фазах, і кожен гвинт потрапляє у свій проріз."""
    try:
        both = solve(u, **kw)
    except NoFit as e:
        return [str(e)]
    cuts, bad = cuts or outlines(), []
    for phase, full in (("ktr", STROKE), ("tomst", TOMST["span"])):
        s = both[phase + "_phase"]
        bad += [f"{phase}: {m}" for m in misses(screws(u, s, phase), cuts)]
        bad += [f"{phase} хід {push:.1f}: {c}" for push in (0.0, full) for c in clashes(bodies(u, both, phase, push))]
        if s["dz"] + 1.0 > flag_width(s) / 2 or FLAG_LOW < 3.0:
            bad.append(f"{phase}: щуп не лягає на прапорець")
        if s["ktr"][0] * 2 + s["ind"][0] > PADS:
            bad.append("підкладок на аркуші не вистачає")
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
    """Судить контури, які ріжуть: стебло входить у щоку, вісь — на AXIS, кутники — навпроти пазів плити."""
    outer, holes = points(part[0]), [tuple(zip(*points(c), strict=True)) for c in part[1:]]
    bad = [] if min(y for _, y in outer) == 0 else ["щока не стоїть на плиті"]
    round_ = [c for c in holes if abs(max(c[0]) - min(c[0]) - max(c[1]) + min(c[1])) < 0.05]
    size = max(round_[0][0]) - min(round_[0][0]) if len(round_) == 1 else 0.0
    if not HEAD["stem"] + 0.1 <= size <= HEAD["stem"] + 0.5:
        bad.append("отвір щоки не під стебло головки")
    elif math.dist(((max(round_[0][0]) + min(round_[0][0])) / 2, (max(round_[0][1]) + min(round_[0][1])) / 2), (0.0, AXIS)) > 0.05:
        bad.append("отвір щоки не на осі")
    bolts = [("щока", y, z, 5.0) for y in sorted({sum(c[1]) / len(c[1]) for c in outlines()[6:8]}) for z in ANGLE]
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


def svg(u: dict) -> str:
    """Вид спереду: плита й тіла на своїх місцях; TOMST — пунктиром, бо стає замість датчика."""
    s, k = solve(u), 4.0
    x0, x1, y0, y1 = -100.0, 188.0, -98.0, 108.0
    colour = {"датчик": "#2a9d8f", "головка": "#577590", "індикатор": "#e9b10a", "прапорець": "#d1495b"}
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x0 * k} {-y1 * k} {(x1 - x0) * k} {(y1 - y0) * k}" font-family="sans-serif" font-size="15">',
           f'<rect x="{x0 * k}" y="{-y1 * k}" width="{(x1 - x0) * k}" height="{(y1 - y0) * k}" fill="#fff"/>']
    path = " ".join("M" + " L".join(f"{x * k:.1f},{-y * k:.1f}" for x, y in points(c)) + "Z" for c in plate())
    out.append(f'<path d="{path}" fill="#d9dce1" stroke="#333" stroke-width="1.5" fill-rule="evenodd"/>')
    for phase, dash in (("ktr", ""), ("tomst", ' stroke-dasharray="7 5"')):
        for group, name, a, b, c, d, _, _ in sorted(bodies(u, s, phase), key=lambda q: q[7]):
            if (phase == "tomst" and group != "датчик") or group not in colour:
                continue
            fill = "none" if dash else colour[group]
            out.append(f'<rect x="{a * k:.1f}" y="{-d * k:.1f}" width="{(b - a) * k:.1f}" height="{(d - c) * k:.1f}" fill="{fill}" fill-opacity=".45" '
                       f'stroke="{colour[group]}" stroke-width="1.5"{dash}><title>{name}</title></rect>')
    for x, y, text in ((-98, 27, "датчик KTR-10 у своїх скобах"), (88, 38, "головка в щоці, на своїй гайці"), (-98, -68, "індикатор у SK8, екраном до людини"),
                       (30, -52, "прапорець на штоку"), (62, 82, "TOMST — крок 5, замість датчика: на гвинті в SK6"), (-60, -95, "ноги — у вирізах")):
        out.append(f'<text x="{x * k}" y="{-y * k}" fill="#111">{text}</text>')
    return "\n".join([*out, "</svg>", ""])


def bolt(length: float) -> int:
    """Найближча стандартна довжина, що лишає під гайкою хоча б два витки."""
    return next(n for n in (16, 20, 25, 30, 35, 40, 45, 50) if n >= length)


def recipe(u: dict) -> None:
    both = solve(u)
    s, tom = both["ktr_phase"], both["tomst_phase"]
    reach, width, lift = R + FLAG_LOW + FLAG_UP, flag_width(s), s["ind"][0] * T + s["ind"][1]
    bend = 1000 * 1.5 * R**3 / (3 * 206e3 * width * FLAG_T**3 / 12)
    print(f"  під кожну скобу датчика: підкладок {s['ktr'][0]}, шайб 1 мм {s['ktr'][1]}; вісь штока {s['base'] + u['axis_h']:.1f} мм над плитою, у головки {AXIS:.0f}; "
          f"гвинти М4×{bolt(T + s['base'] + u['screw_top'] - 4 + 1 + 3.2 + 1.5)}")
    print(f"  під опору індикатора SK8: підкладок {s['ind'][0]}, шайб 1 мм {s['ind'][1]}; гвинти М5×{bolt(T + lift + SK_G + 2 + 4.7 + 1.5)}, опора TOMST — М5×{bolt(T + SK_G + 2 + 4.7 + 1.5)}")
    print(f"  від лівої кромки плити: середина опори індикатора {s['ind_x'] - PLATE[0]:.1f}, задня грань щоки {s['rear'] - PLATE[0]:.1f}, ніс датчика — {s['nose'] - PLATE[0]:.1f}")
    if s["deepest"] > IND_LIMIT + 1e-6:
        print(f"  ⚠️ головка здатна втиснути {s['deepest']:.1f} мм, а індикатор сідає на упор на {IND_LIMIT + 0.4:.1f}: далі 12 мм від першого дотику не крутити")
    keep = "не рухати" if abs(tom["ind_x"] - s["ind_x"]) < 0.05 else f"пересунути на {tom['ind_x'] - PLATE[0]:.1f}"
    print(f"  крок 5, TOMST на шпильці М6 (не на власному шурупі): вісь корпусу — {tom['body'] - PLATE[0]:.1f} від лівої кромки; "
          f"індикатор {keep}, задня грань щоки {tom['rear'] - PLATE[0]:.1f}")
    print(f"  прапорець: {width:.0f} × {reach:.0f} × {FLAG_T:.0f} мм, отвір під наконечник за {FLAG_UP:.0f} мм від верху посередині; "
          f"щуп — на {R:.0f} мм нижче осі й {s['dz']:.0f} мм до людини; згин під 1.5 Н — {bend:.2f} мкм")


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


def check() -> int:
    global R, FOOT_H, HOLE, HEAD
    results = []

    def ok(name, good, extra=""):
        results.append(good)
        print(("  ✓ " if good else "  ✗ ") + name + (f" — {extra}" if extra else ""))

    every, cuts = corners(), outlines()
    bad = [(u, j) for u in [NOMINAL, *every] if (j := judge(u, cuts))]
    ok(f"та сама плита складається на всіх {len(every)} кутах діапазонів, обидві фази, увесь хід, кожен гвинт — у своєму прорізі", not bad, f"{len(bad)} не склалось, перший: {bad[0]}" if bad else "")
    parts = sheet()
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
    ok("виріз ноги вільніший за лист на 0.5–1.2 мм", T + 0.5 <= NOTCH <= T + 1.2, f"{NOTCH - T:.1f}")

    # Вади, на яких самоперевірка мусить червоніти: інакше «складається» нічого не каже.
    ok("вада: індикатор лише на одній підкладці — зачіпає гвинти скоб", any("скоба й гвинт" in j for j in judge(NOMINAL, raise_pads=1)))
    keep = R, FOOT_H
    R = 30.0
    ok("вада: плече 30 мм — індикатор у корпусі датчика", any("датчик/корпус" in j for j in judge(NOMINAL)))
    R, FOOT_H = keep[0], 40.0
    ok("вада: висока нога — зачіпає індикатор", any("нога" in j for j in judge(NOMINAL)))
    R, FOOT_H = keep
    ok("вада: скоба з кроком 34 мм не стає", any("крок отворів" in j for j in judge(NOMINAL | {"pitch": 34.0})))
    ok("щока: стебло входить, вісь на висоті опор, кутники навпроти пазів плити", not cheek_faults(cheek()), "; ".join(cheek_faults(cheek())))
    HOLE = 9.0
    ok("вада: отвір щоки Ø9", any("не під стебло" in j for j in cheek_faults(cheek())))
    HOLE = 9.7
    ok("вада: щоку зсунуто на 3 мм по висоті", any("не стоїть" in j or "не на осі" in j for j in cheek_faults(move(cheek(), 0, 3))))
    ok("вада: пазів щоки немає", any("щока: гвинт" in j for j in cheek_faults(cheek()[:2])))
    HEAD = HEAD | {"len": 8.0}
    ok("вада: стебло 8 мм — гайка не притисне щоку", any("гайка головки" in j for j in judge(NOMINAL)))
    HEAD = HEAD | {"len": 9.5}
    ok("вада: гвинт TOMST на 55 мм від щупа не влазить у паз", any("гвинт TOMST" in j for j in judge(NOMINAL | {"tomst_pitch": 55.0})))
    HEAD = HEAD | {"thimble": 44.0}
    ok("вада: барабан Ø44 — у плиті", any("плита" in j for j in judge(NOMINAL)))
    HEAD = HEAD | {"thimble": 13.0}
    for what, broken in (("пазів індикатора немає", cuts[:4] + cuts[6:]), ("пази щоки зсунуто на 25 мм", cuts[:6] + [([x - 25 for x in c[0]], c[1]) for c in cuts[6:8]] + cuts[8:]),
                         ("пази скоб завширшки 3.5 мм", [tuple(zip(*points(slot(bx, bx, *sorted((side * BR_Y[0], side * BR_Y[1])), w=3.5)), strict=True)) for bx in BR_X for side in (-1, 1)] + cuts[4:])):
        ok(f"вада: {what}", any("не в прорізі" in j for j in judge(NOMINAL, broken)))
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
            u = NOMINAL | {k: float(v) for k, v in (s.split("=") for s in a.set)}
        except ValueError:
            p.error("форма: розмір=число")
        if extra := set(u) - set(UNKNOWN):
            p.error(f"невідомий розмір: {', '.join(sorted(extra))}; є {', '.join(UNKNOWN)}")
        if trouble := judge(u):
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
