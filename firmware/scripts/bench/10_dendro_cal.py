#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""10_dendro_cal.py — [bench:dendro-cal] обробка сеансу калібрування TMAG3001A1 (HW.54).

Читає CSV сеансу й рахує те, що просить аркуш docs/protocols/hardware/dendrometer_sensor_calibration_sheet.md: зміщення
каналів, розбіжність чутливостей ε і різницю фаз Δφ на кожній температурі, обидві форми прямої, залишки й критерії А · Б · В
(§1; пороги — дзеркало аркуша й паспорта SLYS053C §5.7, присуд ставить не скрипт).

ПОЛОЖЕННЯ ШКАЛИ ТУТ НЕ ПОТРІБНЕ. Три шукані величини — це центр, відношення півосей і нахил еліпса By(Bx), тож фазу дає сам
датчик, а головку досить плавно крутити. Кожен прохід ріжеться по ТОМУ САМОМУ вікну власної фази — тоді на кожній температурі
входять ті самі блоки шкали, і розкид їхньої намагніченості з дрейфу випадає. Підгонка за положенням (аркуш §3 крок 5) вимагає
від столика повторюваності: `--selftest` друкує, скільки з правила Б з'їдає сама методика в обох способах.

    10_dendro_cal.py session.csv
    10_dendro_cal.py --selftest          # доказ методу на полі справжніх блоків; `make -C firmware/test dendro_cal`

CSV, рядок на читання: chip,stage,point,pass,kind,bx_mT,by_mT,t_C[,t_ref_C]
  stage — before | after (термоцикли, аркуш §3 крок 7) · point — УСТАВКА, °C (друга +25 — «25b») · pass — номер проходу
  kind  — scan (шкала рухається) | zero (шкалу відведено — вздовж ходу чи по нормалі — до жорсткого упора, від датчика до
          найближчого блока ≥ 80 мм: на 24 мм від неї ще ≈ 0.3 мТ, і кожен міліметр неточності це міняє — друкує --selftest)
  t_C   — ВЛАСНИЙ датчик температури чипа · t_ref_C — еталон
Читати в режимі XYX (MAG_CH_EN = 8h) чи YXY: пара береться псевдоодночасно, інакше рух додає фазу. Кожен прохід — 20 мм,
≥ 100 читань на період (рідший чи коротший буде відхилено), з ТОГО САМОГО місця (жорсткий упор чи та сама поділка
головки; записати): прохід, що почався на цілий період далі, скрипт від правильного не відрізнить.

Зміщення судиться за двома входами поруч: нульове поле (сам датчик) і центр еліпса (датчик разом зі сталим полем шкали —
`b_i` аркуша §1). Розійшлись вироки — це питання founder-у, а не вибір скрипта.

⚠️ Чого скрипт НЕ бачить: на кремнії не ганявся; дрібної нерівності напрямної (іній, пил) не знімає — вона йде в ε;
гістерезису датчика модель `--selftest` не знає; спільного повороту обох каналів (чип чи шкала зсунулись як ціле) еліпс не
показує — ε і Δφ ті самі, а положення їде на повну фазу (0.02 рад — 25 мкм); кривизну дрейфу фази судить половинною вагою.
"""

from __future__ import annotations

import argparse
import csv
import math
import random
import sys
from collections import defaultdict
from pathlib import Path

PERIOD_MM = 8.0            # шкала сеансу N38 20×4×2 (аркуш §2)
RANGE_MT = 75.0            # Range 1h, ±75 мТ
FRAME_UM_PER_K = 0.3       # дзеркало `114` FRAME_UM_PER_K
CHORD_MIN_K = 15.0         # аркуш §1 Б
LIN_EPS = 0.015            # SENSMS_DR_LIN X–Y, SLYS053C §5.7
LIN_OFFSET_MT = 0.0004 * RANGE_MT   # Boff_DR_LIN Range 1h, повношкальне прочитання (аркуш §0 п. 2) — 30 мкТл
SPLIT_C = 25.0
BINS = 48                  # на період
PERIODS = 2                # вікно: на двох періодах ту саму фазу видно двічі, тож плавну зміну зазору вздовж ходу можна відняти


class BadPass(ValueError):
    pass


def solve(rows: list, ys: list) -> list:
    """Найменші квадрати через нормальні рівняння (Гаус із вибором рядка) — без numpy, як решта стендових скриптів."""
    n = len(rows[0])
    a = [[sum(r[i] * r[j] for r in rows) for j in range(n)] + [sum(r[i] * y for r, y in zip(rows, ys, strict=True))] for i in range(n)]
    for c in range(n):
        p = max(range(c, n), key=lambda i: abs(a[i][c]))
        a[c], a[p] = a[p], a[c]
        for i in range(n):
            if i != c:
                f = a[i][c] / a[c][c]
                a[i] = [x - f * y for x, y in zip(a[i], a[c], strict=True)]
    return [a[i][n] / a[i][i] for i in range(n)]


def wrap(x: float) -> float:
    return math.atan2(math.sin(x), math.cos(x))


def fit_pass(bx: list, by: list, window: tuple | None = None, periods: int = PERIODS) -> tuple[dict, tuple]:
    """Еліпс одного проходу. `window` — (фаза початку, край вікна) ПЕРШОГО проходу чипа: вікно лежить посередині того
    проходу, а наступні чіпляються до його початку, тож ріжуться по тих самих блоках, хоч би рука й промахнулась."""
    if max(map(abs, bx + by)) >= 0.995 * RANGE_MT:
        raise BadPass("пік на межі діапазону — зупинка сеансу (аркуш §3 крок 4)")
    ox, oy = (max(bx) + min(bx)) / 2, (max(by) + min(by)) / 2
    ax, ay, d = (max(bx) - min(bx)) / 2, (max(by) - min(by)) / 2, 0.0
    mine = window
    for _ in range(6):
        th, prev = [], None
        for x, y in zip(bx, by, strict=True):
            v = (y - oy) / ay
            t = math.atan2(((x - ox) / ax - v * math.sin(d)) / math.cos(d), v)
            prev = t if prev is None else prev + wrap(t - prev)
            th.append(prev)
        px, py = bx, by
        if th[-1] < th[0]:                                   # прохід назад — той самий шлях з іншого кінця
            th, px, py = th[::-1], bx[::-1], by[::-1]
        width = 2 * math.pi * periods
        mine = window or (th[0], (th[0] + th[-1] - width) / 2)
        lo, shift = mine[1], 2 * math.pi * round((mine[0] - th[0]) / (2 * math.pi))
        cells = defaultdict(lambda: [0, 0.0, 0.0, 0.0])
        for t, x, y in zip(th, px, py, strict=True):
            k = math.floor((t + shift - lo) / width * BINS * periods)
            if 0 <= k < BINS * periods:
                c = cells[k]
                c[0] += 1
                c[1] += t + shift
                c[2] += x
                c[3] += y
        if len(cells) < BINS * periods:
            raise BadPass(f"вікно фази покрито на {len(cells)} із {BINS * periods} — прохід закороткий, почався не там або читань замало (треба ≥ 100 на період)")
        mean = [(c[1] / c[0], c[2] / c[0], c[3] / c[0]) for _, c in sorted(cells.items())]
        # обвідна (1 + g₁u + g₂u²) навколо середини вікна: нахил і плавний відхід шкали від датчика; амплітуди — у середині
        mid = lo + width / 2
        rows = [[1.0] + [f(n * t) for n in (1, 2, 3) for f in (math.sin, math.cos)]
                + [((t - mid) / width) ** q * f(t) for q in (1, 2) for f in (math.sin, math.cos)] for t, _, _ in mean]
        cx, cy = solve(rows, [m[1] for m in mean]), solve(rows, [m[2] for m in mean])
        ox, oy = cx[0], cy[0]
        ax, ay = math.hypot(cx[1], cx[2]), math.hypot(cy[1], cy[2])
        d = wrap(math.atan2(cx[2], cx[1]) - math.atan2(cy[2], cy[1]) + math.pi / 2)
    return {"bx": ox, "by": oy, "eps": ax / ay - 1, "dphi": d, "amp": min(ax, ay)}, mine


def temp(p: dict, key: str) -> float:
    """Показ нульового поля знято в іншу хвилину, ніж прохід, — у нього своя температура чипа."""
    return p["tz"] if key in ("zx", "zy") else p["t"]


def line(points: list, key: str) -> tuple[float, float]:
    """(нахил, значення при 25 °C) найкращої прямої."""
    c = solve([[1.0, temp(p, key) - SPLIT_C] for p in points], [p[key] for p in points])
    return c[1], c[0]


def through_25(points: list, key: str) -> tuple[float, float]:
    """Точки «25» — за УСТАВКОЮ: абсолютна похибка термометра чипа — до 5 °C, показом їх не впізнати."""
    at = [p for p in points if p["set"] == SPLIT_C]
    t0, v0 = (sum(f(p) for p in at) / len(at) for f in (lambda p: temp(p, key), lambda p: p[key]))
    k = sum((temp(p, key) - t0) * (p[key] - v0) for p in points) / sum((temp(p, key) - t0) ** 2 for p in points)
    return k, v0 + k * (SPLIT_C - t0)


def chord(points: list, key: str, fit: tuple) -> float:
    """Найбільша хорда залишку між точками з ΔT ≥ 15 K (аркуш §1 Б) за уставками, на кельвін."""
    res = [(p["set"], temp(p, key), p[key] - fit[1] - fit[0] * (temp(p, key) - SPLIT_C)) for p in points]
    return max((abs(a[2] - b[2]) / abs(a[1] - b[1]) for i, a in enumerate(res) for b in res[:i] if abs(a[0] - b[0]) >= CHORD_MIN_K),
               default=float("nan"))


UM_PER_RAD = PERIOD_MM / (2 * math.pi) * 1000


def um_per_k(dbx: float, dby: float, amp: float, deps: float, dphi: float) -> float:
    return UM_PER_RAD * (math.hypot(dbx, dby) / amp + 0.5 * math.hypot(deps, dphi))


def merged(points: list, sets: set) -> list:
    """Одна точка на уставку: 25 °C знято двічі «до» й раз «після», і подвійна вага сама зрушила б нахил."""
    groups = [[p for p in points if p["set"] == t] for t in sorted(sets)]
    return [{k: sum(p[k] for p in g) / len(g) for k in g[0] if all(k in p for p in g)} for g in groups]


def judge(before: list, after: list) -> dict:
    out = {}
    inputs = [("нульове поле", ("zx", "zy"))] if all("zx" in p for p in before + after) else []
    for source, (bx, by) in [*inputs, ("центр еліпса", ("bx", "by"))]:
        for name, form, width in (("найкраща", line, 1), ("через 25", through_25, 2)):
            keys = (bx, by, "eps", "dphi")
            fit = {k: form(before, k) for k in keys}
            worst = {k: max(abs(p[k] - fit[k][1] - fit[k][0] * (temp(p, k) - SPLIT_C)) for p in before) for k in keys}
            # Фазу прошивка не компенсує (аркуш §1: лише b та ε), тож її прямий дрейф судимо сирим і повною вагою: зсув фази d
            # одного каналу зсуває положення на d·cos²θ — десь на нуль, десь на все d. Стане компенсувати — член зняти (у В — лишити)
            phase, branches = UM_PER_RAD * abs(fit["dphi"][0]), {}
            for br, pts in (("холодна", [p for p in before if p["set"] <= SPLIT_C]), ("гаряча", [p for p in before if p["set"] >= SPLIT_C])):
                amp = max(pts, key=lambda p: p["set"])["amp"]       # теплий край гілки: поле NdFeB там найслабше
                branches[br] = phase + um_per_k(*(chord(pts, k, fit[k]) for k in (bx, by)), amp,
                                                *(chord(pts, k, fit[k]) for k in ("eps", "dphi")))
            extra = None
            if after:                                               # В — на ТИХ САМИХ уставках, інакше крива чипа читалась би як зрушення
                sets = {p["set"] for p in before} & {p["set"] for p in after}
                dk = [form(merged(after, sets), k)[0] - form(merged(before, sets), k)[0] for k in keys]
                extra = um_per_k(dk[0], dk[1], min(p["amp"] for p in before), dk[2], 0.0) + UM_PER_RAD * abs(dk[3])
            off = max(worst[bx], worst[by])
            out[source, name] = {"offset_mT": off, "eps": worst["eps"], "A": off <= width * LIN_OFFSET_MT and worst["eps"] <= width * LIN_EPS,
                                 "B": branches, "phase": phase, "V": extra, "B_ok": all(v + (extra or 0) <= FRAME_UM_PER_K for v in branches.values())}
    return out


def analyse(rows: list) -> dict:
    """rows — словники CSV. Проходи однієї точки усереднюються (туди й назад — разом)."""
    scans, zeros, refs, order = defaultdict(lambda: ([], [], [])), defaultdict(lambda: ([], [], [])), defaultdict(list), []
    for r in rows:
        key = r["chip"], r["stage"], r["point"]
        if key not in order:
            order.append(key)
        acc = zeros[key] if r["kind"] == "zero" else scans[(*key, r["pass"])]
        for a, col in zip(acc, ("bx_mT", "by_mT", "t_C"), strict=True):
            a.append(float(r[col]))
        if r.get("t_ref_C"):
            refs[key].append(float(r["t_C"]) - float(r["t_ref_C"]))
    chips, window = defaultdict(lambda: {"before": [], "after": []}), {}
    for key in order:
        chip, stage, point = key
        fits = []
        for k, (bx, by, ts) in scans.items():
            if k[:3] == key:
                try:
                    f, window[chip] = fit_pass(bx, by, window.get(chip))
                except BadPass as e:
                    raise BadPass(f"{chip} · {stage} · {point} · прохід {k[3]}: {e}") from None
                fits.append({**f, "t": sum(ts) / len(ts)})
        p = {k: sum(f[k] for f in fits) / len(fits) for k in fits[0]}
        p["set"] = float(point.rstrip("b"))
        if key in zeros:
            p["zx"], p["zy"], p["tz"] = (sum(a) / len(a) for a in zeros[key])
        if key in refs:
            p["ref"] = sum(refs[key]) / len(refs[key])
        chips[chip][stage].append(p)
    return {c: {"points": v, "verdict": judge(v["before"], v["after"])} for c, v in chips.items()}


def report(result: dict) -> None:
    for chip, r in result.items():
        print(f"— {chip} —\n   T, °C     b_x, мТ    b_y, мТ  0-поле x, y, мТ        ε, %   Δφ, мрад   A, мТ")
        for stage, pts in r["points"].items():
            for p in pts:
                zero = f"{p['zx']:8.4f} {p['zy']:8.4f}" if "zx" in p else "       —        —"
                print(f"  {p['t']:6.1f}  {p['bx']:9.4f}  {p['by']:9.4f}  {zero}  {100 * p['eps']:9.4f}  {1000 * p['dphi']:9.3f}  {p['amp']:7.2f}  {stage}")
        before, after = r["points"]["before"], r["points"]["after"]
        ref = [p["ref"] for p in before + after if "ref" in p]
        if ref and max(ref) - min(ref) > 1:
            print(f"  ⚠️ T_датчика − T_еталону ходить на {max(ref) - min(ref):.1f} °C (аркуш §3 крок 5)")
        old, new = ([p["amp"] for p in pts if p["set"] == SPLIT_C] for pts in (before, after))
        if old and new:
            print(f"  амплітуда при 25 °C після циклів / до: {sum(new) / len(new) * len(old) / sum(old):.4f} — нижча за 1 — ознака шкали"
                  " (аркуш §6), якщо зазор той самий: 50 мкм дають 4 %")
        for (source, form), v in r["verdict"].items():
            b = " · ".join(f"{k} {x:.3f}" for k, x in v["B"].items())
            tail = "" if v["V"] is None else f" + В {v['V']:.3f}"
            print(f"  {source}, пряма «{form}»: залишок зміщення {1000 * v['offset_mT']:.1f} мкТл, ε {100 * v['eps']:.3f} % → А {'так' if v['A'] else 'НІ'};"
                  f" Б {b} мкм/К, з них дрейф фази {v['phase']:.3f}{tail} (рама {FRAME_UM_PER_K}) → {'так' if v['B_ok'] else 'НІ'}")
        if not any(k[0] == "нульове поле" for k in r["verdict"]):
            print("  ⚠️ показів нульового поля бракує — лише центр еліпса, разом із полем шкали")
        elif len({(v["A"], v["B_ok"]) for (_, f), v in r["verdict"].items() if f == "найкраща"}) > 1:
            print("  ⚠️ вироки за нульовим полем і за центром РІЗНІ — питання founder-у")


# ── модель сеансу для --selftest: точне поле ряду спечених блоків, нічого спільного з підгонкою ─────────────────────────

BLOCKS, BLOCK, BR_T = 16, (4.0, 20.0, 2.0), 1.24    # N38 20×4×2 крізь 2 мм, полюси чергуються
GAP_MM, SPLIT_MM = 3.0, 0.099                       # Y — на проєктному зазорі, X — ближче (SLYS053C рис. 6-2)
NOISE_MT = 0.0175                                   # §5.7 NRMS X, Y при Conv_AVG 5h
STEP = 0.05                                         # мм, сітка таблиці


def block_field(x: float, z: float, y: float = 0.0) -> tuple[float, float]:
    """Поле одного блока, мТ: дві рівномірно заряджені грані; x — уздовж ряду, z — над верхньою гранню, y — вбік від осі ряду."""
    w, length, thick = BLOCK
    bx = bz = 0.0
    for depth, q in ((z, 1), (z + thick, -1)):
        for i, u in enumerate((x + w / 2, x - w / 2)):
            for j, v in enumerate((y + length / 2, y - length / 2)):
                r, sg = math.sqrt(u * u + v * v + depth * depth), q * (-1) ** (i + j)
                bx -= sg * math.log(r + v)
                bz += sg * math.atan2(u * v, depth * r)
    k = 1000 * BR_T / (4 * math.pi)
    return k * bx, k * bz


def abreast(y: float) -> tuple[float, float]:
    """Амплітуди X і Y чипа, що стоїть на `y` мм убік від осі рівної шкали: перша гармоніка на двох періодах посередині."""
    n, k, acc = 160, 2 * math.pi / PERIOD_MM, [[0.0, 0.0], [0.0, 0.0]]
    for i in range(n):
        s = (2 * i / n - 1) * PERIOD_MM
        for b in range(BLOCKS):
            x, sign = s - (b - (BLOCKS - 1) / 2) * BLOCK[0], 1 if b % 2 else -1
            for ch, v in enumerate((block_field(x, GAP_MM - SPLIT_MM, y)[0], block_field(x, GAP_MM, y)[1])):
                acc[ch][0] += sign * v * math.cos(k * s) * 2 / n
                acc[ch][1] += sign * v * math.sin(k * s) * 2 / n
    return math.hypot(*acc[0]), math.hypot(*acc[1])


class Scale:
    UNIT = None

    def __init__(self, rng, scatter: float = 0.01):
        if Scale.UNIT is None:
            grid = [(i - 1000) * STEP for i in range(2001)]
            Scale.UNIT = [(block_field(x, GAP_MM - SPLIT_MM)[0], block_field(x, GAP_MM)[1]) for x in grid]
        self.m = [(1 if n % 2 else -1) * (1 + rng.gauss(0, scatter)) for n in range(BLOCKS)]
        half = round(16 / STEP)
        self.table = []
        for i in range(-half, half + 1):
            cells = [Scale.UNIT[i - round((n - (BLOCKS - 1) / 2) * BLOCK[0] / STEP) + 1000] for n in range(BLOCKS)]
            self.table.append(tuple(sum(m * c[k] for m, c in zip(self.m, cells, strict=True)) for k in (0, 1)))
        self.half = half

    def at(self, s: float) -> tuple[float, float]:
        i, f = divmod(s / STEP + self.half, 1)
        a, b = self.table[int(i)], self.table[int(i) + 1]
        return a[0] + f * (b[0] - a[0]), a[1] + f * (b[1] - a[1])

    def stray(self, away: float, along: bool = False) -> tuple[float, float]:
        """Що лишається від шкали, відведеної на `away` мм: по нормалі або вздовж ходу (тоді `away` — до найближчого блока)."""
        dx, dz = (away + BLOCKS * BLOCK[0] / 2, 0.0) if along else (0.0, away)
        parts = [block_field(-dx - (n - (BLOCKS - 1) / 2) * BLOCK[0], GAP_MM + dz) for n in range(BLOCKS)]
        return tuple(sum(m * p[k] for m, p in zip(self.m, parts, strict=True)) for k in (0, 1))


# дрейф великий, але прямий; kp — фази каналу Y, рад/К: її прошивка не компенсує
LINEAR = {"kb": 0.005, "cb": 0.0, "ke": 1e-4, "ce": 0.0, "kp": 0.0, "ler": 0.0, "t_scale": 1.0, "t_shift": 0.0}


def reading(rng, field: tuple, chip: dict, t: float) -> tuple[float, float]:
    """Поле → показ: підсилення з ε(T), зміщення b(T), нелінійність (кубічна, `ler` — частка
    шкали, у каналів ПРОТИЛЕЖНОГО знаку — найгірший випадок) і шум."""
    dt, bend = t - SPLIT_C, lambda v, sign: v + sign * chip["ler"] * RANGE_MT * 2.6 * ((v / RANGE_MT) ** 3 - v / RANGE_MT)
    x = bend(field[0] * (1.01 + chip["ke"] * dt + chip["ce"] * dt * dt), 1) + 0.3 + chip["kb"] * dt + chip["cb"] * dt * dt
    y = bend(field[1], -1) - 0.2 - chip["kb"] * dt
    return x + rng.gauss(0, NOISE_MT), y + rng.gauss(0, NOISE_MT)


def hot(t: float) -> float:
    return 1 - 0.0011 * (t - SPLIT_C)               # поле NdFeB від температури


def hand_sweep(rng, scale: Scale, chip: dict, t: float, n=700, span=20.0, back=False, gap=None, boost=1.0) -> tuple[list, list]:
    """Рука крутить нерівно: швидкість гуляє ± 60 %, старт повторюється до 0.3 мм. `gap(s)` — відхід шкали, мм."""
    f, ph = rng.uniform(8, 20), rng.uniform(0, 6)
    v = [1 + 0.6 * math.sin(f * i / n + ph) for i in range(n)]
    s, total, out = -span / 2 + rng.gauss(0, 0.3), sum(v), ([], [])
    for step in v:
        s += span * step / total
        k = boost * hot(t) * math.exp(-2 * math.pi / PERIOD_MM * (gap(s) if gap else 0.0))
        bx, by = scale.at(s)
        if chip["kp"]:
            by = scale.at(s + chip["kp"] * (t - SPLIT_C) * UM_PER_RAD / 1000)[1]
        x, y = reading(rng, (k * bx, k * by), chip, t)
        out[0].append(x)
        out[1].append(y)
    return (out[0][::-1], out[1][::-1]) if back else out


def fit_by_position(rng, scale: Scale, boost: float, sigma_mm: float) -> dict:
    """Спосіб аркуша §3 крок 5: 36 зупинок на період за столиком із повторюваністю sigma_mm."""
    k, stops = 2 * math.pi / PERIOD_MM, [-8 + i * PERIOD_MM / 36 for i in range(73)]
    got = [reading(rng, tuple(boost * c for c in scale.at(x + rng.gauss(0, sigma_mm))), LINEAR, SPLIT_C) for x in stops]
    rows = [[1.0] + [f(n * k * x) for n in (1, 2, 3) for f in (math.sin, math.cos)] for x in stops]
    cx, cy = (solve(rows, [g[i] for g in got]) for i in (0, 1))
    return {"bx": cx[0], "by": cy[0], "eps": math.hypot(*cx[1:3]) / math.hypot(*cy[1:3]) - 1,
            "dphi": wrap(math.atan2(cx[2], cx[1]) - math.atan2(cy[2], cy[1]) + math.pi / 2)}


def false_step(a: dict, b: dict) -> float:
    """Скільки мкм показала б різниця двох проходів ОДНОГО незмінного чипа (без зміщення — його судить нульове поле)."""
    return um_per_k(0, 0, 1, b["eps"] - a["eps"], wrap(b["dphi"] - a["dphi"]))


def smooth(rng, um: float):
    """Шкала нахилилась і плавно відійшла: від проходу до проходу щоразу інакше."""
    a, b, c = (rng.uniform(-um, um) / 1000 for _ in range(3))
    return lambda s: a + b * s / 20 + c * (s / 20) ** 2


def rough(rng, um: float):
    """Дрібна нерівність уздовж ходу (іній, пил, задирка): хвиля 4–16 мм, щоразу інша."""
    wave, phase = rng.uniform(4, 16), rng.uniform(0, 6)
    return lambda s: um / 1000 * math.sin(2 * math.pi * s / wave + phase)


def synth(rng, chip: dict, after: dict | None = None, gap=None, away: float = 80.0, stop: float = 1.0, along: bool = False) -> list:
    """Сеанс одного чипа; шкалу щоразу відводять на `away` мм до упора з повторюваністю `stop` мм."""
    scale, rows = Scale(rng), []
    plan = [("before", p) for p in ("25", "-30", "-15", "0", "15", "25b", "40", "60")] + [("after", p) for p in ("-30", "25", "60")]
    for stage, point in plan:
        t, c = float(point.rstrip("b")), dict(chip, **(after or {}) if stage == "after" else {})
        shown = SPLIT_C + c["t_shift"] + c["t_scale"] * (t - SPLIT_C)
        base = {"chip": "c", "stage": stage, "point": point, "t_C": shown}
        for n, back in enumerate((False, True)):
            for x, y in zip(*hand_sweep(rng, scale, c, t, back=back, gap=gap and gap(rng)), strict=True):
                rows.append({**base, "pass": str(n), "kind": "scan", "bx_mT": x, "by_mT": y})
        left = tuple(hot(t) * v for v in scale.stray(away + rng.gauss(0, stop), along))
        for _ in range(300):
            x, y = reading(rng, left, c, t)
            rows.append({**base, "pass": "z", "kind": "zero", "bx_mT": x, "by_mT": y})
    return rows


def selftest() -> int:
    rng = random.Random(3001)
    budget, checks = FRAME_UM_PER_K * CHORD_MIN_K, []
    zero, centre = ("нульове поле", "найкраща"), ("центр еліпса", "найкраща")

    def verdict(chip: dict, **kw) -> dict:
        return analyse(synth(rng, chip, **kw))["c"]["verdict"]

    def total(v: dict) -> float:
        return max(v["B"].values()) + v["V"]

    ell, pos = [], {0.005: [], 0.010: []}
    for _ in range(40):
        scale = Scale(rng)
        a, window = fit_pass(*hand_sweep(rng, scale, LINEAR, SPLIT_C))
        ell.append(false_step(a, fit_pass(*hand_sweep(rng, scale, LINEAR, SPLIT_C, back=True, boost=1.06), window)[0]))
        for sig, acc in pos.items():
            acc.append(false_step(*(fit_by_position(rng, scale, q, sig) for q in (1.0, 1.06))))
    ell, pos = sorted(ell)[37], {k: sorted(v)[37] for k, v in pos.items()}
    print(f"правило Б на хорді {CHORD_MIN_K:.0f} K лишає {budget:.1f} мкм; хибний крок ε і Δφ між двома проходами (95 %):\n"
          f"  еліпс, рукою {ell:.2f} мкм · за положенням, повторюваність 5 мкм {pos[0.005]:.2f} · 10 мкм {pos[0.010]:.2f}")
    checks += [("еліпс з'їдає менше чверті правила Б", ell < budget / 4), ("за положенням при 10 мкм — більше, ніж еліпс", pos[0.010] > 2 * ell)]

    good = analyse(synth(rng, LINEAR))["c"]
    v = good["verdict"]
    checks += [("прямий дрейф компенсується: А і Б — так за обома входами", all(v[k]["A"] and v[k]["B_ok"] for k in (zero, centre))),
               ("нахил зміщення з нульового поля відновлено до 5 %", abs(line(good["points"]["before"], "zx")[0] - 0.005) < 2.5e-4)]
    slopes = []
    for _ in range(12):
        scale, pts, window = Scale(rng), [], None
        for t in (-30.0, 0.0, 25.0, 60.0):
            f, window = fit_pass(*hand_sweep(rng, scale, LINEAR, t), window)
            pts.append({**f, "t": t})
        slopes.append(1000 * line(pts, "bx")[0])
    print(f"  нахил зміщення, закладено 5.00 мкТл/К: з нульового поля {1000 * line(good['points']['before'], 'zx')[0]:.2f};"
          f" з центра еліпса на 12 шкалах {min(slopes):.2f}…{max(slopes):.2f}")

    even = Scale(rng, scatter=0.0)
    left = {d: [1000 * c for c in even.stray(d)] for d in (24, 25, 80, 81)}
    print("  поле самої шкали, відведеної по нормалі: " + " · ".join(
        f"{d} мм — {math.hypot(*left[d]):.0f} мкТл, ще міліметр міняє його на {math.dist(left[d], left[d + 1]):.0f}" for d in (24, 80)))
    near = [verdict(LINEAR, away=24.0)[zero] for _ in range(4)]
    far = [verdict(LINEAR)[zero] for _ in range(4)]
    print(f"  залишок зміщення справного чипа, упор ± 1 мм (межа А {1000 * LIN_OFFSET_MT:.0f} мкТл): шкалу відведено на 24 мм —"
          f" до {1000 * max(x['offset_mT'] for x in near):.0f}, на 80 мм — до {1000 * max(x['offset_mT'] for x in far):.0f}")
    checks.append(("на 80 мм справний чип проходить А, на 24 мм запасу немає", all(x["A"] for x in far) and max(x["offset_mT"] for x in near) > 2 * max(x["offset_mT"] for x in far)))

    floors = {name: sorted(total(verdict(dict(LINEAR, ler=ler), gap=gap)[zero]) for _ in range(6)) for name, ler, gap in (
        ("рівна напрямна", 0.0, None), ("нахил і відхід ± 50 мкм", 0.0, lambda g: smooth(g, 50)),
        ("те саме, нелінійність каналів типова (± 0.11 %)", 0.0011, lambda g: smooth(g, 50)),
        ("те саме, найбільша за паспортом (± 0.9 %)", 0.009, lambda g: smooth(g, 50)), ("дрібна нерівність 5 мкм", 0.0, lambda g: rough(g, 5)))}
    print(f"  Б + В чипа з ідеально прямим дрейфом, мкм/К, від і до на 6 сеансах (рама {FRAME_UM_PER_K}):")
    for name, x in floors.items():
        print(f"    {name}: {x[0]:.3f}…{x[-1]:.3f}")
    checks += [("плавний відхід шкали лінійному датчику не шкодить", floors["нахил і відхід ± 50 мкм"][-1] < FRAME_UM_PER_K / 4),
               ("дрібну нерівність методика НЕ знімає (вимога до оснастки)", floors["дрібна нерівність 5 мкм"][-1] > FRAME_UM_PER_K / 2)]

    checks.append(("крива зміщення понад рядок паспорта: А — НІ", not verdict(dict(LINEAR, cb=6e-5))[zero]["A"]))
    skew = verdict(dict(LINEAR, kp=2.6e-4))[zero]                  # 1.3° на 90 К, у межах паспортних ±2.3°
    print(f"  чип, у якого прямо пливе фаза одного каналу, 2.6e-4 рад/К: Б {max(skew['B'].values()):.3f} мкм/К (правда {2.6e-4 * UM_PER_RAD:.3f})")
    checks.append(("фаза одного каналу пливе прямо: її ніхто не компенсує, тож Б — НІ, хоч А — так", skew["A"] and not skew["B_ok"]))
    loose = verdict(LINEAR, after={"kb": 0.025})[zero]
    checks.append(("коефіцієнт зрушив після циклів: Б з членом В — НІ, А — так", loose["A"] and not loose["B_ok"]))
    drift = verdict(LINEAR, after={"kp": 2.6e-4})[zero]
    print(f"  той самий дрейф фази, але лише після циклів: Б {max(drift['B'].values()):.3f} + В {drift['V']:.3f} мкм/К")
    checks.append(("фаза одного каналу поплила після циклів: Б з членом В — НІ, А — так", drift["A"] and not drift["B_ok"]))

    def exact(eps, seen=lambda t: t, sets=(25, -30, -15, 0, 15, 25, 40, 60), kp=0.0) -> list:       # точки без шуму: відповідь відома
        return [{"set": float(t), "t": seen(t), "tz": seen(t), "bx": 0.0, "by": 0.0, "zx": 0.0, "zy": 0.0, "eps": eps(t), "dphi": kp * (t - 25),
                 "amp": 60.0} for t in sets]

    slow, fast = (judge(exact(lambda t: 0.0, kp=kp), [])[zero] for kp in (2.3e-4, -2.4e-4))
    checks.append(("фаза судиться повною вагою: 0.293 мкм/К — так, 0.306 — НІ", slow["B_ok"] and not fast["B_ok"]))
    slow, fast = (judge(exact(lambda t: 0.0), exact(lambda t: 0.0, sets=(-30, 25, 60), kp=kp))[zero] for kp in (2.3e-4, -2.4e-4))
    checks.append(("і у члені В, коли вона поплила після циклів", slow["B_ok"] and not fast["B_ok"]))
    curved = judge(exact(lambda t: 3e-6 * (t - 25) ** 2), exact(lambda t: 3e-6 * (t - 25) ** 2, sets=(-30, 25, 60)))[zero]
    checks.append(("кривий, але незмінний чип: В — нуль", curved["V"] < 1e-9))
    kink = {-15: 0.004, 0: -0.004}                                # злам рівно на хорді 15 K між уставками
    true, shy = (judge(exact(lambda t: kink.get(t, 0.0), seen), [])[zero]["B"]["холодна"] for seen in (lambda t: t, lambda t: 0.993 * t))
    warm = exact(lambda t: 0.0)
    for p in warm:
        p.update(tz=p["set"] + (5 if p["set"] < 0 else 0), amp=60.0 - 0.1 * p["set"])      # чип нагрівся, поки відводили шкалу
        p.update(zx=0.009 * (p["tz"] - 25) + {-15: 0.01, 0: -0.01}.get(p["set"], 0.0))
    cold = judge(warm, [])[zero]
    want = um_per_k(chord([p for p in warm if p["set"] <= 25], "zx", line(warm, "zx")), 0, 57.5, 0, 0)
    checks.append(("нульове поле судиться за своєю температурою, амплітуда — на теплому краю гілки",
                   cold["offset_mT"] < 0.012 and abs(cold["B"]["холодна"] / want - 1) < 1e-9))
    checks.append(("термометр, що стискає шкалу на 0.7 %, хорди 15 K не викидає", abs(shy / true - 1) < 0.02))
    liar = verdict(dict(LINEAR, t_scale=0.993, t_shift=3.5))[zero]
    checks.append(("термометр чипа бреше на 3.5 °C і 0.7 %: вирок той самий", liar["A"] and liar["B_ok"]))
    for label, kw in (("короткий прохід відхилено", {"span": 14.0}), ("кліпування відхилено", {"boost": 1.3})):
        try:
            fit_pass(*hand_sweep(rng, Scale(rng), LINEAR, SPLIT_C, **kw))
            checks.append((label, False))
        except BadPass:
            checks.append((label, True))
    # оснастка (аркуш dendro_cal_fixture_sheet): шкала відходить тим самим ходом, і плати стоять поруч на її ширині
    side = {d: [1000 * c for c in even.stray(d, along=True)] for d in (24, 25, 80, 81)}
    print("  поле самої шкали, відведеної ВЗДОВЖ ходу, до найближчого блока: " + " · ".join(
        f"{d} мм — {math.hypot(*side[d]):.0f} мкТл, ще міліметр — {math.dist(side[d], side[d + 1]):.1f}" for d in (24, 80)))
    along = [verdict(LINEAR, along=True)[zero] for _ in range(4)]
    print(f"  залишок зміщення справного чипа, 80 мм уздовж ходу: до {1000 * max(x['offset_mT'] for x in along):.0f} мкТл")
    checks.append(("на 80 мм уздовж ходу поле шкали менше, ніж по нормалі, і справний чип проходить А",
                   math.hypot(*side[80]) < math.hypot(*left[80]) and math.dist(side[80], side[81]) < math.dist(left[80], left[81]) and all(x["A"] for x in along)))
    mid, shift = abreast(0.0), {}
    print(f"  чипи поруч на шкалі завширшки {BLOCK[1]:.0f} мм, вбік від її осі (хибний крок — від бічного зсуву шкали на 0.1 мм):")
    for y in (4.6, 7.2):
        (ax, ay), (bx, by), here = abreast(y - 0.05), abreast(y + 0.05), abreast(y)
        shift[y] = min(here) / min(mid), um_per_k(0, 0, 1, bx / by - ax / ay, 0)
        print(f"    {y} мм: поле {100 * (shift[y][0] - 1):+.1f} %, крок {shift[y][1]:.2f} мкм")
    checks += [("три плати з кроком 4.6 мм бачать те саме поле до 0.5 %, а 0.1 мм убік з'їдає менш як десяту правила Б",
                0.995 < shift[4.6][0] < 0.999 and budget / 50 < shift[4.6][1] < budget / 10),
               ("крайня з п'яти (крок 3.6 мм) втрачає 4–6 % поля", 0.94 < shift[7.2][0] < 0.96),
               ("на 24 мм уздовж ходу справний чип А не проходить", any(not verdict(LINEAR, away=24.0, along=True)[zero]["A"] for _ in range(4)))]
    for name, ok in checks:
        print(("  ✓ " if ok else "  ✗ ") + name)
    return 0 if all(ok for _, ok in checks) else 1


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("session", nargs="?", type=Path, help="CSV сеансу")
    p.add_argument("--selftest", action="store_true", help="доказ методу на полі справжніх блоків, без заліза")
    a = p.parse_args()
    if a.selftest:
        return selftest()
    if not a.session:
        p.error("потрібен CSV сеансу або --selftest")
    with a.session.open(newline="") as f:
        try:
            report(analyse(list(csv.DictReader(f))))
        except BadPass as e:
            print(f"✗ {e}", file=sys.stderr)
            return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
