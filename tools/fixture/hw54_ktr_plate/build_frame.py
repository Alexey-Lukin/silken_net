#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""build_frame.py — рама датчика на дереві (HW.54): одна пласка пластина ребром до стовбура, DXF для лазера й самоперевірка.

⚖️ 2026-12-23, docs/protocols/hardware/pilot_frame_sheet.md §3 — замість смуги з кутником: Ti-стрижень лягає в паз пластини, вужчий за нього (як у призму), і його притискає накладка; датчик
стоїть на тій самій пластині у своїх скобах. Усе — нержавійка й титан. Паз починається за h_c = 10 мм від живої кори.

    build_frame.py                              # fab/hw54_tree_frame_4mm.dxf, frame.svg
    build_frame.py --check                      # кути діапазонів, підсаджені вади, файли в дереві ≡ коду
    build_frame.py --set reach=53 axis_h=10.8   # виміряне → де стають скоби й на скільки щуп збоку від стрижня

Осі: x — від поверхні живої кори назовні, y — угору вздовж стовбура (0 — вісь стрижня), z — від лиця пластини, уздовж кола.
Розміри датчика й місце скоб — рядки build_plate.py. ⚠️ Чого скрипт НЕ бачить: теплового члена (формула `130`, аркуш рами §3),
тримання стрижня в деревині, форми кожуха, мертвої кори поза заявленою висотою.
"""

from __future__ import annotations

import argparse
import itertools
import math
import sys

import build_plate as b

DXF, SVG = b.HERE / "fab" / "hw54_tree_frame_4mm.dxf", b.HERE / "frame.svg"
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
SLOT_X, SLOT_Y, SLOT_W = (61.0, 97.0), 13.75, 7.0               # пази скоб: уздовж ходу — натяг, завширшки — крок 25…30
GAITER = 18.0
STRIP_LOW, STRIP_SIDE, DEAD_BARK = 25.0, 25.0, 35.0             # смуга знятої кори: нижче стрижня, обабіч; найтовща мертва кора
THIN_STEM = 100.0                                               # радіус найтоншого стовбура: далі щуп стоїть рівніше
OUTLINE = [(10.0, -PRONG), (34.0, -PRONG), (106.0, 12.0), (106.0, 76.0), (53.5, 76.0), (53.5, 34.0), (34.0, PRONG), (10.0, PRONG),
           (10.0, GROOVE / 2), (GROOVE_END, GROOVE / 2), (GROOVE_END, -GROOVE / 2), (10.0, -GROOVE / 2)]
COVER, CABLE = [(64.0, 20.0), (99.0, 22.0)], (46.0, 6.0)
RANGES = {k: b.UNKNOWN[k] for k in ("axis_h", "pitch", "screw_top", "body_l", "reach", "nose_cap")}
NOMINAL = {k: v[1] for k, v in RANGES.items()}
SENSOR_KG, SCREWS_KG = 0.060, 0.025                             # Welltek: 59 г; гвинти — оцінка


def hole(x: float, y: float, d: float = 5.0) -> list:
    return [(x - d / 2, y, 1), (x + d / 2, y, 1)]


def plate() -> list:
    cuts = [hole(STRAP_X, side * STRAP_Y) for side in (-1, 1)]
    cuts += [b.slot(*SLOT_X, D + side * SLOT_Y, D + side * SLOT_Y, SLOT_W) for side in (-1, 1)]
    return [[(x, y, -1 if (x, y) == (GROOVE_END, GROOVE / 2) else 0) for x, y in OUTLINE], *cuts, *(hole(*h) for h in (*COVER, CABLE))]


def strap() -> list:
    return [b.rect(0, STRAP[1], 0, STRAP[0]), *(hole(STRAP[1] / 2 + side * STRAP_Y, STRAP[0] / 2, 4.5) for side in (-1, 1))]


def sheet() -> list:
    x0, y0 = min(p[0] for p in OUTLINE), min(p[1] for p in OUTLINE)
    return [("рама", b.move(plate(), -x0, -y0))] + [("накладка", b.move(strap(), 0, 60 + i * (STRAP[0] + 6))) for i in range(STRAP[2])]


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
    cuts = cuts or [tuple(zip(*b.points(c), strict=True)) for c in plate()[1:]]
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
    print(f"  затиск — М4 під ключ 7 мм, по {CLAMP_N / 2 * 0.2 * 4e-3:.1f} Н·м на гвинт, не сильніше; по дві звичайні гайки; під накладку М4×{b.bolt(T + ROD_Z + ROD / 2 + STRAP[2] * T + 1 + 2 * 3.2 + 1.5)}, під скоби М4×{b.bolt(T + u['screw_top'] - 4 + 2 + 2 * 3.2 + 1.5)}")
    print(f"  маса без кожуха {kg:.2f} кг; навколо стрижня {twist:+.3f} Н·м, вниз {droop:.2f} Н·м")


def check() -> int:
    global OUTLINE, GROOVE, ROD_Z, STRAP_Y
    results = []

    def ok(name, good, extra=""):
        results.append(good)
        print(("  ✓ " if good else "  ✗ ") + name + (f" — {extra}" if extra else ""))

    def says(word, u=NOMINAL, cuts=None):
        return any(word in j for j in judge(u, cuts))

    every = [dict(zip(RANGES, c, strict=True)) for c in itertools.product(*((v[0], v[2]) for v in RANGES.values()))]
    bad = [(u, j) for u in [NOMINAL, *every] if (j := judge(u))]
    ok(f"та сама рама складається на всіх {len(every)} кутах діапазонів", not bad, f"{len(bad)} не склалось, перший: {bad[0]}" if bad else "")
    thin = min(b.web(p) for _, p in sheet())
    ok("перемички між прорізами й до краю ≥ товщини листа", thin >= T - 0.05, f"найтонша {thin:.1f}")
    ok("найменший проріз не менший за товщину листа", min(4.5, GROOVE, SLOT_W) >= T)
    kg, twist, droop = load()
    ok("врівноважена навколо стрижня: |скрут| ≤ 0.02 Н·м", abs(twist) <= 0.02, f"{twist:+.3f} Н·м; маса {kg:.2f} кг, вниз {droop:.2f} Н·м")
    bend = CLAMP_N * 2 * STRAP_Y / 4 / (STRAP[2] * STRAP[0] * T * T / 6)
    cheek = FEM_MPA * CLAMP_N / FEM_N
    ok("накладка й щоки паза під притиском ≤ 0.75 плинності", max(bend, cheek) <= 0.75 * YIELD_MPA and GROOVE_END + GROOVE / 2 <= 30 and PRONG >= 20,
       f"накладка {bend:.0f}, щоки {cheek:.0f} МПа з {YIELD_MPA:.0f}; розрахунок щік чинний лише для паза до 30 і щік від ±20")
    ok("отвори кожуха й кабелю — поза скобами й гофром", all(y + 2.5 < D - 20.5 for _, y in (*COVER, CABLE)))
    cuts = [tuple(zip(*b.points(c), strict=True)) for c in plate()[1:]]
    ok("вада: пазів скоб немає", says("скоба: гвинт", cuts=cuts[:2] + cuts[4:]))
    ok("вада: скоба з кроком 36 мм", says("скоба: гвинт", NOMINAL | {"pitch": 36.0}))
    ok("вада: виліт штока 70 мм", says("натяг", NOMINAL | {"reach": 70.0}))
    ok("вада: корпус датчика 40 мм", says("скоби не вміщаються", NOMINAL | {"body_l": 40.0}))
    keep = OUTLINE, GROOVE, ROD_Z, STRAP_Y
    for what, shape, word in (("пластину зсунуто до кори", [(x - 4, y) for x, y in keep[0]], "ближче 10"), ("пластину вкорочено", [(min(x, 80.0), y) for x, y in keep[0]], "немає на чому"),
                              ("низ пластини на −30", [(x, min(y, -30.0) if y == -PRONG else y) for x, y in keep[0]], "знизу смуги"), ("паза під стрижень немає", keep[0][:8], "немає паза"),
                              ("пластина під гофром, вісь датчика низька", [(36.0 if x == 53.5 else x, y) for x, y in keep[0]], "гофр")):
        OUTLINE = shape
        ok(f"вада: {what}", says(word, NOMINAL | ({"axis_h": 9.0} if word == "гофр" else {})))
    OUTLINE = keep[0]
    STRAP_Y = 12.0
    ok("вада: отвори накладки не навпроти отворів пластини", says("накладка: гвинт", cuts=cuts))
    STRAP_Y, GROOVE, ROD_Z = keep[3], 6.5, 0.0
    ok("вада: паз ширший за стрижень", says("не сидить"))
    GROOVE, ROD_Z = keep[1], keep[2]
    for path, text in ((DXF, b.dxf(sheet())), (SVG, svg())):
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
    SVG.write_text(svg(), encoding="utf-8")
    print(f"✓ {DXF.relative_to(b.HERE)} · {SVG.relative_to(b.HERE)}")
    recipe(NOMINAL)
    return 0


if __name__ == "__main__":
    sys.exit(main())
