#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""build_frame.py — рама датчика на дереві (HW.54): одна пласка пластина ребром до стовбура, DXF для лазера й самоперевірка.

⚖️ 2026-12-23, docs/protocols/hardware/pilot_frame_sheet.md §3 — замість смуги з кутником: Ti-стрижень лягає в паз пластини, вужчий за нього (як у призму), і його притискає накладка; датчик
стоїть на тій самій пластині у своїх скобах. Усе — нержавійка й титан. Паз починається за h_c = 10 мм від живої кори.

Тим самим листом і різом — те, що доти різали й свердлили б руками зі сталевої смуги: прапорець стенда й рамка проби TOMST на холод
(ktr_home_stand_sheet.md §3, кроки 0 і 5); рам дві, друга — запасна: перетягнутий гвинт гне щоки паза назавжди. Окремий файл — дві
пластинки під щупи (аркуш рами §4, крок 8), лист 1.5 мм: у вересні під щупом TOMST стоять обидві, а хід його — 8.9 мм.

    build_frame.py                              # fab/hw54_tree_frame_4mm.dxf, fab/hw54_probe_plates.dxf, frame.svg
    build_frame.py --check                      # кути діапазонів, підсаджені вади, файли в дереві ≡ коду
    build_frame.py --set reach=58 axis_h=7.0    # виміряне → де стають скоби й на скільки щуп збоку від стрижня

Осі: x — від поверхні живої кори назовні, y — угору вздовж стовбура (0 — вісь стрижня), z — від лиця пластини, уздовж кола.
Розміри датчика й місце скоб — рядки build_plate.py. ⚠️ Чого скрипт НЕ бачить: теплового члена (формула `130`, аркуш рами §3),
тримання стрижня в деревині, форми кожуха, мертвої кори поза заявленою висотою; трьох запасних отворів, під кожух і кабель, не
судить — на дереві вони порожні (аркуш рами §2).
"""

from __future__ import annotations

import argparse
import itertools
import math
import sys

import build_plate as b

DXF, SVG = b.HERE / "fab" / "hw54_tree_frame_4mm.dxf", b.HERE / "frame.svg"
PLATES = b.HERE / "fab" / "hw54_probe_plates.dxf"
T = 4.0                                                         # лист: 4 мм нержавійки ріжуть і там, де 6 — під питанням
H_C, D, PRELOAD = 10.0, 50.0, 4.5                               # зазор до кори й плече — аркуш рами §2; натяг — 3 мм від початку доріжки + 1.5
ROD, GROOVE = 6.0, 5.0                                          # стрижень і паз під нього
ROD_Z = math.sqrt((ROD / 2) ** 2 - (GROOVE / 2) ** 2)           # вісь стрижня над лицем пластини
STRAP = (13.0, 32.0, 2)                                         # накладка: уздовж стрижня, упоперек, шарів
STRAP_X, STRAP_Y = H_C + 6.5, 9.5                               # середина накладки; гвинти М4 обабіч стрижня
ROD_OUT, GROOVE_END, PRONG = 25.0, 27.0, 20.0                                                  # виліт стрижня; кінець прямої частини паза; край щік
# Стрижень у пазу — клин: притиск розпирає щоки. Скінченні елементи read-only рецензента (2026-12-23) для паза до x = 30 і щік
# до ±20: 1.25 кН разом — 170–190 МПа проти 205 плинності AISI 304. Тому притиск — не більше 1 кН: по 0.4 Н·м на гвинт М4.
CLAMP_N, FEM_N, FEM_MPA, YIELD_MPA = 1000.0, 1250.0, 190.0, 205.0
NEAR, PITCH = -b.BR_X[0], b.BR_X[0] - b.BR_X[1]                 # скоби від носа — ті самі, що на стенді
SLOT_X, SLOT_Y, SLOT_W = (63.5, 97.0), 13.75, 7.0               # пази скоб: уздовж ходу — натяг, завширшки — крок 25…30
GAITER = 18.0
STRIP_LOW, STRIP_SIDE, DEAD_BARK = 25.0, 25.0, 35.0             # смуга знятої кори: нижче стрижня, обабіч; найтовща мертва кора
THIN_STEM = 100.0                                               # радіус найтоншого стовбура: далі щуп стоїть рівніше
OUTLINE = [(10.0, -PRONG), (34.0, -PRONG), (106.0, 12.0), (106.0, 76.0), (56.0, 76.0), (56.0, 34.0), (34.0, PRONG), (10.0, PRONG),
           (10.0, GROOVE / 2), (GROOVE_END, GROOVE / 2), (GROOVE_END, -GROOVE / 2), (10.0, -GROOVE / 2)]
SOFT = {(106.0, 12.0): 8.0, (106.0, 76.0): 8.0, (56.0, 76.0): 8.0}      # зовнішні кути, на рівні очей дитини: радіус
COVER, CABLE = [(64.0, 20.0), (99.0, 22.0)], (46.0, 6.0)
RANGES = {k: b.UNKNOWN[k] for k in ("axis_h", "pitch", "screw_top", "body_l", "reach", "nose_cap")}
NOMINAL = {k: v[1] for k, v in RANGES.items()}
SHARP = tuple(SOFT)                                             # їх суддя шукає, навіть коли SOFT порожній
SENSOR_KG, SCREWS_KG = 0.060, 0.025                             # Welltek: 59 г; гвинти — оцінка
FLAG = (b.R + b.FLAG_LOW + b.FLAG_UP, b.FLAG_CUT)                # прапорець стенда, лежма: отвір — за FLAG_UP від лівого краю
COLD, STUD = (150.0, 30.0), (25.0, 15.0, 6.5)                   # рамка TOMST на холод і її отвір під шпильку М6
PROBE = (40.0, 15.0)                                            # пластинка під щуп
GAP = 8.0                                                       # між деталями на аркуші
KIT = {"рама": 2, "накладка": 4, "прапорець": 1, "рамка TOMST": 1}        # скільки чого мусить лежати на аркуші


def hole(x: float, y: float, d: float = 5.0) -> list:
    return [(x - d / 2, y, 1), (x + d / 2, y, 1)]


def outline() -> list:
    """Зовнішній контур: дно паза — півколом, кути SOFT — дугою, дотичною до обох сторін."""
    out = []
    for before, (x, y), after in zip(OUTLINE[-1:] + OUTLINE[:-1], OUTLINE, OUTLINE[1:] + OUTLINE[:1], strict=True):
        if (x, y) not in SOFT:
            out.append((x, y, -1 if (x, y) == (GROOVE_END, GROOVE / 2) else 0))
            continue
        turn, reach = bend((x, y), before, after)
        out += [(x + (q[0] - x) * reach / math.dist(q, (x, y)), y + (q[1] - y) * reach / math.dist(q, (x, y)), r)
                for q, r in ((before, math.tan(turn / 4)), (after, 0))]
    return out


def bend(corner: tuple, before: tuple, after: tuple) -> tuple[float, float]:
    """На скільки повертає контур у куті й за скільки від нього починається дуга."""
    (x, y), (xa, ya), (xb, yb) = corner, before, after
    turn = math.pi - math.acos(((xa - x) * (xb - x) + (ya - y) * (yb - y)) / math.dist(corner, before) / math.dist(corner, after))
    return turn, SOFT[corner] * math.tan(turn / 2)


def shaved() -> float:
    """Площа, яку зняли дуги: r²·(tg(t/2) − t/2) на кожен кут — рахунок окремо від контуру, який судять."""
    near = {q: (a, c) for a, q, c in zip(OUTLINE[-1:] + OUTLINE[:-1], OUTLINE, OUTLINE[1:] + OUTLINE[:1], strict=True)}
    return sum(r * r * (math.tan(t / 2) - t / 2) for q, r in SOFT.items() for t in [bend(q, *near[q])[0]])


def plate() -> list:
    cuts = [hole(STRAP_X, side * STRAP_Y) for side in (-1, 1)]
    cuts += [b.slot(*SLOT_X, D + side * SLOT_Y, D + side * SLOT_Y, SLOT_W) for side in (-1, 1)]
    return [outline(), *cuts, *(hole(*h) for h in (*COVER, CABLE))]


def strap() -> list:
    return [b.rect(0, STRAP[1], 0, STRAP[0]), *(hole(STRAP[1] / 2 + side * STRAP_Y, STRAP[0] / 2, 4.5) for side in (-1, 1))]


def flag() -> list:
    return [b.rect(0, FLAG[0], 0, FLAG[1], b.FLAG_R), hole(b.FLAG_UP, FLAG[1] / 2, b.FLAG_HOLE)]


def cold() -> list:
    return [b.rect(0, COLD[0], 0, COLD[1], b.FLAG_R), hole(*STUD)]


def sheet() -> list:
    x0, x1, y0, y1 = boxes()["рама"]
    out = []
    for i in range(KIT["рама"]):
        dx = i * (x1 - x0 + GAP)
        out += [("рама", b.move(plate(), dx - x0, -y0))] + [("накладка", b.move(strap(), dx, 60 + k * (STRAP[0] + 6))) for k in range(STRAP[2])]
    low = y1 - y0 + GAP
    return [*out, ("рамка TOMST", b.move(cold(), 0, low)), ("прапорець", b.move(flag(), COLD[0] + GAP, low))]


def probes() -> list:
    """Дві однакові пластинки: одна — підкладка на кору, друга, позначена, — на неї."""
    return [("пластинка", b.move([b.rect(0, PROBE[0], 0, PROBE[1], b.FLAG_R)], 0, i * (PROBE[1] + GAP))) for i in range(2)]


def boxes() -> dict:
    xs, ys = zip(*OUTLINE, strict=True)
    return {"рама": (min(xs), max(xs), min(ys), max(ys)), "накладка": (0.0, STRAP[1], 0.0, STRAP[0]), "прапорець": (0.0, FLAG[0], 0.0, FLAG[1]), "рамка TOMST": (0.0, COLD[0], 0.0, COLD[1])}


def outlines(parts: list | None = None) -> list:
    """Прорізи кожної рами аркуша, у її власних осях: рам дві, і складатись мусить кожна сама, а не пазами сусідки."""
    return [[tuple(zip(*b.points(c), strict=True)) for c in part[1:]] for part in b.own(parts or sheet(), boxes())[0]["рама"]]


def faults(parts: list) -> list:
    """Судить усі деталі аркуша: лік, габарит, контур, паз і прорізи пластини, гвинти М4 крізь накладки. Порожній список — складаються."""
    mine, bad = b.own(parts, boxes())
    if bad := bad + b.short(mine, KIT):
        return list(dict.fromkeys(bad))
    for p in mine["рама"]:
        have = {(round(x, 6), round(y, 6)) for x, y, _ in p[0]}
        if not {q for q in OUTLINE if q not in SOFT} <= have or len(p[0]) != len(OUTLINE) + len(SOFT):
            bad.append("рама: контур не той, який судять")
        if have & set(SHARP) or set(SOFT) != set(SHARP) or min(SOFT.values()) < 8.0:
            bad.append("рама: зовнішній кут лишився гострим або заокруглений менше за 8 мм")
        wide, middle = b.notch(p[0], STRAP_X, 0.0, 1)
        if abs(wide - GROOVE) > 0.05 or abs(middle) > 0.05:
            bad.append("рама: паз під стрижень не той завширшки чи не на осі")
    corners = (4 - math.pi) * b.FLAG_R**2
    bad += b.skewed(mine, {"рама": b.area([(x, y, 0) for x, y in OUTLINE]) - math.pi * GROOVE**2 / 8 - shaved(), "накладка": STRAP[0] * STRAP[1],      # мінус півколо паза
                           "прапорець": FLAG[0] * FLAG[1] - corners, "рамка TOMST": COLD[0] * COLD[1] - corners})
    if any(not b.passes(s, STRAP[1] / 2 + side * STRAP_Y, STRAP[0] / 2, 4.0) for s in mine["накладка"] for side in (-1, 1)):
        bad.append("накладка: гвинт М4 не проходить")
    if any(not b.passes(p, b.FLAG_UP, FLAG[1] / 2, 4.0) or len(p) != 2 or b.least(p) > 4.6 for p in mine["прапорець"]):
        bad.append("прапорець: гвинт не проходить там, де його чекає стенд, або отвір не один чи ширший за 4.6")
    if any(size(p) != (b.R + b.FLAG_LOW + b.FLAG_UP, b.FLAG_CUT) for p in mine["прапорець"]):
        bad.append("прапорець: не той розмір, який судить стенд, — щуп індикатора стоїть на його нижньому краї")
    # Числа — з аркуша стенда (§3, крок 5), не з COLD: шпилька за 25 мм від краю, щуп TOMST — за ≈ 49–51 від неї, під ним пруток.
    for p in mine["рамка TOMST"]:
        if not b.passes(p, 25.0, 15.0, 6.0) or len(p) != 2 or b.least(p) > 7.0:
            bad.append("рамка TOMST: шпилька М6 не проходить за 25 мм від краю, або отвір не один чи гайка в нього провалиться")
        if size(p) != (150.0, 30.0):
            bad.append("рамка TOMST: не 150 × 30, як велить аркуш, — щуп може не дістати до смуги")
    return list(dict.fromkeys(bad + [f"{name}: проріз вужчий за товщину листа" for name, part in parts if min(b.least(part), GROOVE if name == "рама" else T) < T - 0.05]))


def size(part: list) -> tuple[float, float]:
    xs, ys = zip(*b.points(part[0]), strict=True)
    return round(max(xs) - min(xs), 1), round(max(ys) - min(ys), 1)


def probe_faults(parts: list) -> list:
    """Судить файл пластинок: рівно дві, кожна 40 × 15 і лягає у віконце кори 30 × 50, без отворів, одна одної не торкаються."""
    bad = [] if len(parts) == 2 else [f"пластинок {len(parts)}, а треба дві: підкладка й позначена"]
    for _, p in parts:
        if len(p) != 1 or size(p) != (40.0, 15.0) or abs(b.area(p[0]) - 600.0) > 4.0:
            bad.append("пластинка: не 40 × 15 або з отвором")
    if len(parts) > 1 and crowded(parts) < 6 - 1e-6:
        bad.append("пластинки накладаються або стоять ближче 6 мм")
    return list(dict.fromkeys(bad))


def crowded(parts: list) -> float:
    """Найменша відстань між зовнішніми контурами різних деталей: накладки лежать у куті рами, тож габарити тут нічого не кажуть."""
    rims = [b.points(p[0], 2.0) for _, p in parts]
    return min(math.dist(p, q) for one, two in itertools.combinations(rims, 2) for p in one for q in two)


def place(u: dict) -> dict:
    """Датчик на натягу: кінчик на корі, шток утоплено на PRELOAD; скоби — просто на пластині."""
    nose = u["reach"] - PRELOAD
    near = min(NEAR, u["body_l"] - max(4.0, b.REAR_CAP) - b.TAB / 2 - PITCH)       # короткий корпус — скоби ближче до носа
    return {"nose": nose, "near": near, "front": nose + near, "rear": nose + near + PITCH, "side": u["axis_h"] - ROD_Z}


def inside(x: float, y: float) -> bool:
    """Точка в зовнішньому контурі (парність перетинів)."""
    odd = False
    for (x0, y0), (x1, y1) in zip(OUTLINE, OUTLINE[1:] + OUTLINE[:1], strict=True):
        if (y0 > y) != (y1 > y) and x < (x1 - x0) * (y - y0) / (y1 - y0) + x0:
            odd = not odd
    return odd


def load() -> tuple[float, float, float]:
    """(маса, кг · скрут навколо стрижня, Н·м · згин стрижня вагою, Н·м) — без кожуха."""
    lay = 0.5
    cells = [(x, y) for i in range(int(110 / lay)) for j in range(int(100 / lay)) if inside(x := i * lay, y := -20 + j * lay)]
    plate_kg = 8.0e-6 * T * (len(cells) * lay * lay - sum(b.area(c) for c in plate()[1:]))
    centre = sum(x for x, _ in cells) / len(cells)
    s = place(NOMINAL)
    masses = [(plate_kg, centre, -T / 2), (SENSOR_KG, s["nose"] + NOMINAL["body_l"] / 2, NOMINAL["axis_h"]),
              (8.0e-6 * T * STRAP[0] * STRAP[1] * STRAP[2], STRAP_X, ROD_Z + ROD / 2 + T), (SCREWS_KG, (s["front"] + s["rear"]) / 2, 2.0)]
    return sum(m for m, _, _ in masses), sum(m * 9.81e-3 * (z - ROD_Z) for m, _, z in masses), sum(m * 9.81e-3 * x for m, x, _ in masses)


def judge(u: dict, cuts: list | None = None) -> list:
    s, bad = place(u), []
    cuts = cuts or outlines()[0]
    # Гвинти накладки — там, де їх ставить сама накладка, а не там, де їх чекає пластина.
    row = [sum(x for x, _, _ in c) / 2 - STRAP[1] / 2 for c in strap()[1:]]
    screws = [("накладка", STRAP_X, y, 4.0) for y in row]
    screws += [("скоба", x, D + side * u["pitch"] / 2, 4.0) for x in (s["front"], s["rear"]) for side in (-1, 1)]
    bad += b.misses(screws, cuts)
    if s["near"] < max(4.0, u["nose_cap"]) + b.TAB / 2:
        bad.append("скоби не вміщаються на корпусі датчика")
    if s["front"] - 4 < SLOT_X[0] - SLOT_W / 2 or s["rear"] + 4 > SLOT_X[1] + SLOT_W / 2:
        bad.append("паз не лишає ±2 мм на натяг")
    if not 0.5 < ROD_Z < ROD / 2 - 0.5 or ROD_Z - ROD / 2 < -T:
        bad.append("стрижень у пазу не сидить: провалюється або лежить згори")
    if not all(inside(x, y) for x in (H_C + 1, STRAP_X + STRAP[0] / 2) for y in (-GROOVE / 2 - 1, GROOVE / 2 + 1)) or inside(STRAP_X, 0):
        bad.append("під накладкою немає паза під стрижень")
    if not STRAP_X + STRAP[0] / 2 + 1.5 <= ROD_OUT <= GROOVE_END - 1:
        bad.append("кінець стрижня не в пазу за накладкою")
    if math.degrees(math.atan2(s["side"], THIN_STEM)) > 6.0:
        bad.append(f"щуп збоку від стрижня на {s['side']:.1f} мм — на тонкому стовбурі понад 6° до кори")
    if any(inside(x, D + dy) for x in range(2, int(s["nose"]) + 1) for dy in (-GAITER / 2, 0, GAITER / 2)) and u["axis_h"] - GAITER / 2 < 1.0:
        bad.append("гофр треться об пластину")
    for x, y in [(x, D + dy) for x in (s["front"] - b.TAB / 2, s["rear"] + b.TAB / 2) for dy in (-20, 20)]:
        if not inside(x, y):
            bad.append(f"скобі немає на чому лежати: ({x:.0f}, {y:.0f})")
    if min(x for x, _ in OUTLINE) < H_C:
        bad.append("пластина ближче 10 мм до кори")
    low = min(y for x, y in OUTLINE if x < DEAD_BARK)
    if low < -STRIP_LOW + 5.0 - 1e-9:
        bad.append("пластина торкається мертвої кори знизу смуги")
    if max(T + 4.0 + ROD_Z, ROD / 2 + STRAP[2] * T + 5.0) > STRIP_SIDE - 5.0:
        bad.append("затиск торкається мертвої кори збоку смуги")
    return bad


def svg() -> str:
    s, k = place(NOMINAL), 6.0
    x0, x1, y0, y1 = -45.0, 128.0, -40.0, 90.0
    out = [f'<svg xmlns="http://www.w3.org/2000/svg" viewBox="{x0 * k} {-y1 * k} {(x1 - x0) * k} {(y1 - y0) * k}" font-family="sans-serif" font-size="18">',
           f'<rect x="{x0 * k}" y="{-y1 * k}" width="{(x1 - x0) * k}" height="{(y1 - y0) * k}" fill="#fff"/>',
           f'<rect x="{x0 * k}" y="{-y1 * k}" width="{-x0 * k}" height="{(y1 - y0) * k}" fill="#c9a26b"/>']
    path = " ".join("M" + " L".join(f"{x * k:.1f},{-y * k:.1f}" for x, y in b.points(c)) + "Z" for c in plate())
    out.append(f'<path d="{path}" fill="#d9dce1" stroke="#333" stroke-width="2" fill-rule="evenodd"/>')

    def box(x, y, w, h, colour, text=""):
        out.append(f'<rect x="{x * k:.1f}" y="{-(y + h) * k:.1f}" width="{w * k:.1f}" height="{h * k:.1f}" fill="{colour}" fill-opacity=".55" stroke="{colour}" stroke-width="2"><title>{text}</title></rect>')

    box(-40, -ROD / 2, 40 + ROD_OUT, ROD, "#6c757d", "Ti-стрижень")
    box(STRAP_X - STRAP[0] / 2, -STRAP[1] / 2, STRAP[0], STRAP[1], "#577590", "накладка")
    box(0, D - 2.5, s["nose"], 5, "#2a9d8f", "шток")
    box(2, D - GAITER / 2, s["nose"] - 2, GAITER, "#a8dadc", "гофр")
    box(s["nose"], D - 9, NOMINAL["body_l"], 18, "#2a9d8f", "корпус датчика")
    for x in (s["front"], s["rear"]):
        box(x - 4.5, D - 19, 9, 38, "#2a9d8f", "скоба")
    for x, y, text in ((-43, 82, "жива кора і деревина"), (-43, 6, "Ti Ø6"), (8, -24, "стрижень у пазу, зверху накладка"), (4, 64, "шток у гофрі"), (64, 80, "датчик у своїх скобах"),
                       (56, -10, "пластина 4 мм, ребром до стовбура")):
        out.append(f'<text x="{x * k}" y="{-y * k}" fill="#111">{text}</text>')
    return "\n".join([*out, "</svg>", ""])


def recipe(u: dict) -> None:
    s = place(u)
    kg, twist, droop = load()
    print(f"  стрижень: 40 у деревині + {ROD_OUT:.0f} над корою = {40 + ROD_OUT:.0f} мм; скоби — {s['front']:.0f} і {s['rear']:.0f} мм від кори, від носа датчика {s['near']:.0f} і {s['near'] + PITCH:.0f}")
    tilt = math.degrees(math.atan2(s["side"], 150.0))
    print(f"  щуп збоку від стрижня уздовж кола — {s['side']:.1f} мм: на стовбурі Ø30 см {tilt:.1f}° до кори, хід завищено на {100 * (1 / math.cos(math.radians(tilt)) - 1):.2f} %")
    print(f"  затиск — М4 під ключ 7 мм, по {CLAMP_N / 2 * 0.2 * 4e-3:.1f} Н·м на гвинт, не сильніше; по дві звичайні гайки; під накладку М4×{b.bolt(T + ROD_Z + ROD / 2 + STRAP[2] * T + 1 + 2 * 3.2 + 1.5)}, під скоби М4×{b.bolt(T + u['screw_top'] - b.M4_HEAD + 2 + 2 * 3.2 + 1.5)}")
    print(f"  маса без кожуха {kg:.2f} кг; навколо стрижня {twist:+.3f} Н·м, вниз {droop:.2f} Н·м")


def check() -> int:
    results = []

    def ok(name, good, extra=""):
        results.append(good)
        print(("  ✓ " if good else "  ✗ ") + name + (f" — {extra}" if extra else ""))

    def flaw(name, word, judged, **const):
        ok(f"вада: {name}", b.spoiled(globals(), word, judged, **const))

    every = [dict(zip(RANGES, c, strict=True)) for c in itertools.product(*((v[0], v[2]) for v in RANGES.values()))]
    parts = sheet()
    cuts, spare = outlines(parts)
    bad = [(u, j) for frame in (cuts, spare) for u in [NOMINAL, *every] if (j := judge(u, frame))]
    ok(f"кожна з двох рам складається на всіх {len(every)} кутах діапазонів", not bad, f"{len(bad)} не склалось, перший: {bad[0]}" if bad else "")
    feet = sorted({(s[k] + side * b.TAB / 2, D + dy) for u in every for s in [place(u)] for k, side in (("front", -1), ("rear", 1)) for dy in (-20, 20)})
    off = [q for q in feet if not sum(h > q[0] for h in b.crossings(outline(), q[1])) % 2]
    ok("заокруглені кути не забрали металу з-під скоб", not off, f"поза пластиною: {off[:2]}" if off else "")
    wrong = faults(parts)
    ok("аркуш: " + ", ".join(f"{k} × {n}" for k, n in KIT.items()) + f" — габарит, площа, паз під стрижень, гвинти й шпилька крізь свої отвори, кути рами заокруглено, проріз не вужчий за {T:.0f} мм", not wrong, "; ".join(wrong))
    near = crowded(parts)
    ok("деталі на аркуші не ближче 6 мм одна від одної", near >= 6 - 1e-6, f"{near:.1f}")
    thin = min(b.web(p) for _, p in parts)
    ok("перемички між прорізами й до краю ≥ товщини листа", thin >= T - 0.05, f"найтонша {thin:.1f}")
    kg, twist, droop = load()
    ok("врівноважена навколо стрижня: |скрут| ≤ 0.02 Н·м", abs(twist) <= 0.02, f"{twist:+.3f} Н·м; маса {kg:.2f} кг, вниз {droop:.2f} Н·м")
    bend = CLAMP_N * 2 * STRAP_Y / 4 / (STRAP[2] * STRAP[0] * T * T / 6)
    cheek = FEM_MPA * CLAMP_N / FEM_N
    ok("накладка й щоки паза під притиском ≤ 0.75 плинності", max(bend, cheek) <= 0.75 * YIELD_MPA and GROOVE_END + GROOVE / 2 <= 30 and PRONG >= 20,
       f"накладка {bend:.0f}, щоки {cheek:.0f} МПа з {YIELD_MPA:.0f}; розрахунок щік чинний лише для паза до 30 і щік від ±20")
    ok("отвори кожуха й кабелю — поза скобами й гофром", all(y + 2.5 < D - 20.5 for _, y in (*COVER, CABLE)))
    wrong = probe_faults(probes())
    ok("пластинки під щупи: дві однакові, 40 × 15, без отворів, окремо одна від одної", not wrong, "; ".join(wrong))
    for path, drawn in ((DXF, parts), (PLATES, probes())):
        wrong = b.unlike(path.read_text(encoding="utf-8") if path.exists() else "", drawn)
        ok(f"{path.relative_to(b.HERE)}, прочитаний назад: R12, шар CUT, ті самі замкнені контури, у міліметрах, дуги в той самий бік", not wrong, "; ".join(wrong))
    if not all(results):
        print("\n  вад не підсаджую: спершу полагодити те, що вже червоне")
        return 1

    def bent(kind, change):
        return b.named(kind, faults([(name, change(p) if name == kind else p) for name, p in parts]))

    flaw("пазів скоб немає", "скоба: гвинт", lambda: judge(NOMINAL, cuts[:2] + cuts[4:]))
    flaw("пазів скоб немає лише в запасній рамі", "скоба: гвинт", lambda: judge(NOMINAL, outlines([*parts[:3], ("рама", [*parts[3][1][:3], *parts[3][1][5:]]), *parts[4:]])[1]))
    flaw("скоба з кроком 36 мм", "скоба: гвинт", lambda: judge(NOMINAL | {"pitch": 36.0}))
    flaw("виліт штока 70 мм", "натяг", lambda: judge(NOMINAL | {"reach": 70.0}))
    flaw("корпус датчика 40 мм", "скоби не вміщаються", lambda: judge(NOMINAL | {"body_l": 40.0}))
    for what, shape, word in (("пластину зсунуто до кори", [(x - 4, y) for x, y in OUTLINE], "ближче 10"), ("пластину вкорочено", [(min(x, 80.0), y) for x, y in OUTLINE], "немає на чому"),
                              ("низ пластини на −30", [(x, min(y, -30.0) if y == -PRONG else y) for x, y in OUTLINE], "знизу смуги"), ("паза під стрижень немає", OUTLINE[:8], "немає паза")):
        flaw(what, word, lambda: judge(NOMINAL), OUTLINE=shape)
    flaw("пластина під гофром, вісь датчика низька", "гофр", lambda: judge(NOMINAL | {"axis_h": 9.0}), OUTLINE=[(36.0 if x == 56.0 else x, y) for x, y in OUTLINE])
    flaw("отвори накладки не навпроти отворів пластини", "накладка: гвинт", lambda: judge(NOMINAL, cuts), STRAP_Y=12.0)
    flaw("паз ширший за стрижень", "не сидить", lambda: judge(NOMINAL), GROOVE=6.5, ROD_Z=0.0)
    for kind in KIT:
        flaw(f"на аркуші на одну деталь менше: {kind}", f"на аркуші {kind}", lambda kind=kind: faults(b.less(parts, kind)))
    flaw("накладку вкорочено на 5 мм", "накладка: габарит", lambda: bent("накладка", lambda p: [[(min(x, 27.0), y, r) for x, y, r in p[0]], *p[1:]]))
    flaw("отвори накладки Ø3", "М4 не проходить", lambda: bent("накладка", lambda p: [p[0], *(hole((c[0][0] + c[1][0]) / 2, c[0][1], 3.0) for c in p[1:])]))
    flaw("отвір під кабель Ø3 у листі 4 мм", "вужчий за товщину", lambda: bent("рама", lambda p: [*p[:-1], hole((p[-1][0][0] + p[-1][1][0]) / 2, p[-1][0][1], 3.0)]))
    flaw("паз у контурі 6 мм, а рахували 5", "паз під стрижень", lambda: bent("рама", lambda p: [[(x, PRONG + math.copysign(3.0, y - PRONG) if abs(y - PRONG) == GROOVE / 2 else y, r) for x, y, r in p[0]], *p[1:]]))
    flaw("кінець паза вигнуто назустріч стрижню", "рама: площа", lambda: bent("рама", lambda p: [[(x, y, -r) for x, y, r in p[0]], *p[1:]]))
    flaw("зовнішні кути лишились гострими", "лишився гострим", lambda: faults(sheet()), SOFT={})
    flaw("кути зрізано навскіс, а не дугою", "рама: площа", lambda: bent("рама", lambda p: [[(x, y, 0 if r > 0 else r) for x, y, r in p[0]], *p[1:]]))
    flaw("отвір прапорця Ø3", "прапорець: гвинт", lambda: bent("прапорець", lambda p: [p[0], hole((p[1][0][0] + p[1][1][0]) / 2, p[1][0][1], 3.0)]))
    flaw("отвір рамки TOMST за 15 мм від краю, а не 25", "рамка TOMST: шпилька", lambda: bent("рамка TOMST", lambda p: [p[0], *b.move(p[1:], -10, 0)]))
    flaw("отвір рамки TOMST Ø14 — гайка провалюється", "рамка TOMST: шпилька", lambda: bent("рамка TOMST", lambda p: [p[0], hole(25.0, (p[1][0][1]), 14.0)]))
    flaw("у рамці TOMST зайвий отвір", "рамка TOMST: шпилька", lambda: bent("рамка TOMST", lambda p: [*p, hole(75.0, p[1][0][1], 12.0)]))
    flaw("рамка TOMST 95 мм завдовжки", "не 150 × 30", lambda: faults(sheet()), COLD=(95.0, 30.0))
    flaw("прапорець 40 мм завдовжки", "не той розмір", lambda: faults(sheet()), FLAG=(40.0, FLAG[1]))
    flaw("прапорець 20 мм завширшки", "не той розмір", lambda: faults(sheet()), FLAG=(FLAG[0], 20.0))
    flaw("один кут рами — радіусом 0.1", "менше за 8 мм", lambda: faults(sheet()), SOFT=SOFT | {(106.0, 76.0): 0.1})
    flaw("отвір прапорця Ø9 — шайба провалюється", "прапорець: гвинт", lambda: bent("прапорець", lambda p: [p[0], hole((p[1][0][0] + p[1][1][0]) / 2, p[1][0][1], 9.0)]))
    flaw("пластинка одна", "пластинок 1", lambda: probe_faults(probes()[:1]))
    flaw("пластинки накладаються", "накладаються", lambda: probe_faults(probes()), GAP=-5.0)
    flaw("пластинка 40 × 5", "не 40 × 15", lambda: probe_faults(probes()), PROBE=(40.0, 5.0))
    flaw("запис DXF: дуги навиворіт", "файл: точка чи дуга", lambda: b.unlike(b.garbled(parts, lambda x, y, r: (x, y, -r)), parts))
    for path, text in ((DXF, b.dxf(sheet())), (PLATES, b.dxf(probes())), (SVG, svg())):
        ok(f"{path.relative_to(b.HERE)} ≡ коду", path.exists() and path.read_text(encoding="utf-8") == text)
    return 0 if all(results) else 1


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--check", action="store_true", help="самоперевірка; ненульовий код — раму не різати")
    p.add_argument("--set", nargs="+", default=[], metavar="РОЗМІР=ММ", help=f"виміряне: {', '.join(RANGES)}")
    a = p.parse_args()
    if a.check:
        return check()
    if a.set:
        u = NOMINAL | {k: float(v) for k, v in (s.split("=") for s in a.set) if k in RANGES or p.error(f"невідомий розмір: {k}")}
        if trouble := judge(u):
            print("✗ на цій рамі не складається:\n  " + "\n  ".join(trouble), file=sys.stderr)
            return 1
        recipe(u)
        return 0
    DXF.write_text(b.dxf(sheet()), encoding="utf-8")
    PLATES.write_text(b.dxf(probes()), encoding="utf-8")
    SVG.write_text(svg(), encoding="utf-8")
    print(f"✓ {DXF.relative_to(b.HERE)} · {PLATES.relative_to(b.HERE)} · {SVG.relative_to(b.HERE)}")
    recipe(NOMINAL)
    return 0


if __name__ == "__main__":
    sys.exit(main())
