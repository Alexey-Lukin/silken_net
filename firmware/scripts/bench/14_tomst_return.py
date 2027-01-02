#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""14_tomst_return.py — чи йде щуп TOMST назад: вирок пробі зворотного ходу з власного запису приладу (HW.54).

Процедура й межі — docs/protocols/hardware/ktr_home_stand_sheet.md §3, крок 5, «Проба зворотного ходу»; міняти їх там. Скрипт написано
ДО проби, щоб межі не добирали під числа. Барабан мікрометричної головки крутять за годинником, між записами приладу; прилад пише сам —
раз на 5 хвилин (режим Intensive) чи на 15 (Basic), рівно за годинником, — і до ранку його не торкаються: дотик адаптера струшує щуп.

    14_tomst_return.py --tomst data_92273190_*.csv --day 2027-01-20 \\
        --times 18:07,18:12,18:17,18:22,18:27,18:32,18:37,18:42,18:47,18:52,18:57,19:02,09:07 [--at 3:48,4:12]
    … --deep 09:32,09:37,09:42,09:47                     # те саме на 2 мм глибше, коли скрипт попросив
    14_tomst_return.py --selftest                        # `make -C firmware/test tomst_return`

--times — тринадцять хвилин із паперу, за годинником у кімнаті (Київ; літній час скрипт знає): дванадцять увечері, остання — вранці.
--at — рядок:поділка, де барабан справді став, коли проскочив: показ зводиться до місця, яке велить рядок.
Код виходу: 0 рух назад побачить · 1 файли чи ключі не ті · 2 не міряно, повторити · 3 на межі, вирішує founder · 4 не бачить.

Відлік рядка — останній запис до наступного оберту, щонайменше за 3 хвилини після свого. Ранковий рядок — контроль ночі: барабан знову
на тому самому нулі, тож різниця з рядком 7 — це тепло й сповзання установки разом, виміряні, а не вгадані. Доповзання судять двічі,
без неї й з нею; розійшлись — не розділити. `[вибір]` машини, не присуд: усі межі.

Чого проба не каже: число нижче 80 — втрата приладу РАЗОМ з установкою; мʼякої кори, морозу, вологи й бруду тут немає; прилад один; і
тертя, що росте за години спокою: тут щуп стоїть утиснутим хвилини, на дереві — пів доби.
"""

from __future__ import annotations

import argparse
import datetime as dt
import importlib
import itertools
import math
import sys
from pathlib import Path
from statistics import median
from zoneinfo import ZoneInfo

tomst = importlib.import_module("11_tomst_rhythm")   # форма файла Lolly й одиниця показу — правила там
KYIV = ZoneInfo("Europe/Kyiv")

# Куди стає барабан у кожному рядку паперу, мкм углиб від рядка 1: підхід, міліметр масштабу, тоді сотня вперед і назад. Двічі назад
# одним рухом, утретє — по 20, як дерево; там і лишається до ранку, а вранці — знову на нуль рядка 7.
ROWS = (0, 1000, 1100, 1000, 1100, 1000, 1100, 1080, 1060, 1040, 1020, 1000, 1100)
MARKS = (10, 10, 0, 10, 0, 10, 0, 2, 4, 6, 8, 10, 0)  # те саме поділками барабана; поділка — 10 мкм, на оберті їх 50
DEEP = (3100, 3000, 3100, 3000)
SETTLE = 180                                          # с від оберту до запису, якому вже віримо
SCALE, PUSH, PUSH_SOFT, BACK = (0.95, 1.05), (90.0, 110.0), (80.0, 120.0), 10.0
SPREAD, SEES, EDGE = 20.0, 80.0, 50.0                 # розкид відпускань · від скількох зі ста побачить · нижче якого не бачить
CREEP_OK, CREEP_BAD = 3.0, 6.0                        # год: доповзає до SEES швидше — судові не шкодить, повільніше за друге — шкодить
NIGHT_MIN, SLID = 5.75, 30.0                          # год: за коротшу ніч «не дійшов» нічого не каже · мкм: більший зсув ранкового нуля — теж


def moments(day: str, times: str, need: int, after: float = -math.inf) -> list[float]:
    """«18:07,18:12,…» → unix. Час іде лише вперед: менший за попередній — уже наступна доба."""
    got = [x.strip() for x in times.split(",") if x.strip()]
    if len(got) != need:
        raise tomst.BadFile(f"часів {len(got)}, а рядків на папері {need}")
    out: list[float] = []
    for x in got:
        try:
            at = dt.datetime.fromisoformat(f"{day}T{x:0>5}").replace(tzinfo=KYIV)
        except ValueError:
            raise tomst.BadFile(f"«{day} {x}»: треба день 2027-01-20 і час 18:07") from None
        while at.timestamp() <= max([after, *out]):
            at += dt.timedelta(days=1)
        out.append(at.timestamp())
    if (long := out[:12][-1] - out[0]) > 8 * 3600:
        raise tomst.BadFile(f"між першим і останнім вечірнім обертом {long / 3600:.0f} год: час, записаний не по порядку?")
    return out


def stops(text: str | None) -> dict[int, float]:
    """«3:48,4:12» → {рядок: мкм, на які барабан став далі НАЗОВНІ, ніж велить рядок}."""
    out = {}
    for x in (text or "").split(","):
        if not x.strip():
            continue
        row, _, mark = x.partition(":")
        if not (row.strip().isdigit() and mark.strip().isdigit() and 1 <= int(row) <= len(ROWS) and 0 <= int(mark) < 50):
            raise tomst.BadFile(f"--at «{x.strip()}»: треба рядок:поділка, 3:48")
        out[int(row)] = 10.0 * ((int(mark) - MARKS[int(row) - 1] + 25) % 50 - 25)
    return out


def taken(series: dict[int, tuple], turns: list[float]) -> list[float | None]:
    """Показ кожного рядка: останній запис до наступного оберту, не раніше ніж за SETTLE після свого; останній рядок має звичайну перерву."""
    pause = median(b - a for a, b in itertools.pairwise(turns))
    out: list[float | None] = []
    for a, b in zip(turns, [*turns[1:], turns[-1] + pause], strict=True):
        mine = [t for t in series if a + SETTLE <= t < b]
        out.append(series[max(mine)][0] if mine else None)
    return out


def creep(when: float | None) -> str:
    return "ні" if when is None or when >= CREEP_BAD else "так" if when <= CREEP_OK else "між"


def report(texts: list[str], day: str, times: str, at: str | None = None, deep: str | None = None, unit: str | None = None) -> tuple[list[str], int]:
    series, lines = tomst.parse_tomst(texts, unit)
    turns, off = moments(day, times, len(ROWS)), stops(at)
    dawn = turns.pop()
    got = taken(series, turns)
    got.append(next((series[t][0] for t in sorted(series) if dawn + SETTLE <= t < dawn + 1800), None))
    lines += [f"  {i:2}  {dt.datetime.fromtimestamp(t, KYIV):%H:%M}  {'—' if v is None else f'{v:.0f}':>6}" + (f"  (на поділці далі на {off[i]:+.0f} мкм)" if i in off else "")
              for i, (t, v) in enumerate(zip([*turns, dawn], got, strict=True), 1)]
    if None in got:
        blank = [str(i) for i, v in enumerate(got, 1) if v is None]
        return [*lines, f"НЕ МІРЯНО: рядки {', '.join(blank)} — немає запису за 3 хвилини й більше після оберту. Крутити у хвилину на 2 чи 7 (Basic — 02, 17, 32, 47); "
                        "крутили так — прилад пропустив запис, глянути у файлі"], 2
    r = {i: v + off.get(i, 0.0) for i, v in enumerate(got, 1)}
    scale, push, back = (r[2] - r[1]) / 1000, r[3] - r[2], (r[5] - r[3], r[7] - r[5])
    lines.append(f"масштаб на 1 мм: {scale:.3f}{'' if SCALE[0] <= scale <= SCALE[1] else ' — поза 0.95–1.05: зарахувати оберти наново'}")
    lines.append(f"поштовх на 100: {push:.0f} · повернення на те саме місце: {back[0]:+.0f} і {back[1]:+.0f}")
    if max(map(abs, back)) > BACK or not PUSH_SOFT[0] <= push <= PUSH_SOFT[1]:
        return [*lines, "НЕ МІРЯНО: установка зрушила, барабан став не там (поділку — ключем --at) або час на папері не той — скласти й пройти ще раз"], 2
    k = 1.0 if PUSH[0] <= push <= PUSH[1] else 100 / push                # рівні повернення, а сотня не сотня — місцевий масштаб доріжки
    free = [(r[3] - r[4]) * k, (r[5] - r[6]) * k, (r[7] - r[12]) * k]
    mid, wide = median(free), max(free) - min(free)
    lines.append(f"відпустив на 100 — пішов назад на {' · '.join(f'{x:.0f}' for x in free)} (третє — по 20); медіана {mid:.0f}, розкид {wide:.0f}" + ("" if k == 1 else f"; частка від поштовху {push:.0f}"))
    steps = [(ROWS[6] - ROWS[i - 1], (r[7] - r[i]) * k) for i in range(8, 13)]
    stood = max(b - gone for b, gone in steps)
    lines.append("по 20 мкм: " + " · ".join(f"{b}→{g:.0f}" for b, g in steps) + f"; відставав щонайбільше на {stood:.0f}")
    slid, hours = r[13] - r[7], (dawn - turns[-1]) / 3600
    night = [(t, (r[7] - series[t][0] - off.get(12, 0.0)) * k) for t in sorted(series) if turns[-1] + SETTLE <= t < dawn]
    when = [next(((t - turns[-1]) / 3600 for t, gone in night if gone + add * k >= SEES), None) for add in (0.0, slid)]
    said = ["не дійшов" if w is None else f"за {w:.1f} год" for w in when]
    lines.append(f"ніч, {hours:.1f} год: наприкінці {(r[13] - series[night[-1][0]][0] - off.get(12, 0.0)) * k:.0f} від ранкового нуля; сам нуль зрушив на {slid:+.0f}; до {SEES:.0f} — {said[0]}"
                 + ("" if said[0] == said[1] else f", із поправкою на нуль — {said[1]}"))
    below = None
    if deep:
        d = taken(series, moments(f"{dt.datetime.fromtimestamp(dawn, KYIV):%Y-%m-%d}", deep, len(DEEP), after=dawn))
        if None in d:
            lines.append("глибше: НЕ МІРЯНО, між обертами немає запису")
        else:
            below = min(d[0] - d[1], d[2] - d[3]) * k
            lines.append(f"на 2 мм глибше: масштаб {(d[0] - r[13]) / 2000:.3f} · повернення {d[2] - d[0]:+.0f} · назад {(d[0] - d[1]) * k:.0f} і {(d[2] - d[3]) * k:.0f}")
    text, code = verdict(mid, wide, free[2], stood, min(mid, free[2]) / max(k, 1.0), when, slid, hours)
    if code in (3, 4) and below is not None and below >= SEES > mid:
        text, code = f"НА МЕЖІ: мілко ховає, а глибше віддає {below:.0f} — подання founder-у: більший натяг на дереві", 3
    return [*lines, text, *(["Ще глибше: рядки 14–17 (картка «ще глибше»), тоді --deep"] * (code in (3, 4) and mid < SEES and not deep))], code


def verdict(mid: float, wide: float, slow: float, stood: float, raw: float, when: list[float | None], slid: float, hours: float) -> tuple[str, int]:
    """slow — третє відпускання, по 20 мкм; raw — гірше з медіани й третього без поправки на поштовх."""
    lost = 100 - SEES
    if mid >= SEES:
        why = [w for w, bad in ((f"спершу стоїть, відставав до {stood:.0f} мкм", stood > lost), ("по 20 мкм віддає менше, ніж одним рухом", slow < SEES),
                                ("відпускає нерівно", wide > SPREAD), ("добре лише з поправкою на поштовх", raw < SEES)) if bad]
        if why:
            return "НА МЕЖІ: " + "; ".join(why) + " — подання founder-у до 1 травня 2027, чи судити ним добу", 3
        dead = max(stood, 100 - mid, 5.0)
        return f"ПОБАЧИТЬ: мертва зона ≈ {dead:.0f} мкм — рядок «усередині доби» судити ним можна, коли стовбур ходить від {4 * dead:.0f} мкм за добу", 0
    if slow >= SEES:
        return "НА МЕЖІ: одним рухом не йде, а по 20 — йде; відпускання різні — подання founder-у", 3
    if abs(slid) > SLID:
        return f"НЕ МІРЯНО: за ніч установка зрушила на {slid:+.0f} мкм, доповзання не судити — скласти наново", 2
    if hours < NIGHT_MIN and None in when:
        return f"НЕ МІРЯНО: після рядка 12 лише {hours:.1f} год — «не дійшов» судять за шість, повторити на цілу ніч", 2
    a, b = map(creep, when)
    if a == b == "так":
        return f"НА МЕЖІ: одразу не йде, але доповзає за {max(w for w in when if w is not None):.1f} год — судові це не шкодить; вирішує founder", 3
    if a != b:
        return "НА МЕЖІ: чи доповзає, не розділити — ранковий нуль зрушив, і відповідь залежить від поправки; вирішує founder", 3
    if a == "між":
        return "НА МЕЖІ: доповзає за 3–6 годин, правила на це немає; вирішує founder", 3
    if mid >= EDGE:
        return "НА МЕЖІ: частину руху назад ховає — подання founder-у до 1 травня 2027, чи судити ним добу", 3
    return "НЕ БАЧИТЬ: рух назад щуп ховає і за ніч не доповзає вчасно. Founder-у — лише після другого складання іншого дня", 4


# ── самотест ─────────────────────────────────────────────────────────────────

def world(stuck: float, tau_h: float = math.inf, every: int = 5, record: int = 0, minute: int = 7, rest: float | None = None, slip: float = 0.0, gauge: float = 1.0,
          aim=lambda i: 0.0, rough=lambda i: 1.0, deep=None, cool: float = 0.0, slide: float = 0.0, night: float = 14.0, lost: int = 0, mute: bool = False) -> tuple[str, str, str]:
    """Щуп із сухим тертям: уперед — разом із барабаном, назад — лише коли той відійшов далі за `stuck`, і зупиняється за `rest` від нього;
    решту доповзає за `tau_h`. cool — на скільки °C холоднішає за ніч (2 мкм показу на градус), slide — мкм/год, на які розходиться установка."""
    start = dt.datetime(2027, 1, 20, 18, minute, tzinfo=KYIV).timestamp()
    turns = [start + i * every * 60 for i in range(12)]
    dawn = turns[-1] + round(night * 60 / every) * every * 60
    plan = {t: (d + aim(i), i) for i, (t, d) in enumerate(zip([*turns, dawn], ROWS, strict=True), 1)}
    if deep is not None:
        plan |= {dawn + (i + 2) * every * 60: (d, 20 + i) for i, d in enumerate(DEEP)}
    out, goal, now, stick = [], 0.0, None, stuck
    for t in range(int(start) - 7200, int(dawn) + 7200, 60):
        gone = max(0.0, t - turns[-1])
        if t in plan:
            want, i = plan[t]
            want += slip * sum(1 for x, (d, _) in plan.items() if x <= t and d >= 1090)
            goal, stick = want, deep[i // 22] if i >= 20 else stuck * rough(i)
        seat = goal - slide * gone / 3600                                 # барабан разом з усім, що сповзло
        if now is None:
            now = seat if t >= start else None
        elif seat >= now:
            now = seat
        else:
            if now - seat > stick:
                now = seat + (stick if rest is None else rest)
            now = seat + (now - seat) * math.exp(-1 / 60 / tau_h)
        if t % ((record or every) * 60) == 0 and t != lost_at(turns, lost, every):
            deg = 21.0 - cool * min(1.0, gone / 36000)
            out.append((t, 0.0 if now is None else 1500 + now * gauge + 2.0 * (deg - 21.0), deg))
    names = lambda lo, hi: ",".join(f"{dt.datetime.fromtimestamp(t, KYIV):%H:%M}" for t, (_, i) in sorted(plan.items()) if lo <= i < hi)     # noqa: E731
    return tomst.as_tomst([(t, v) for t, v, _ in out], [(t, c) for t, _, c in out]), names(0, 20), names(20, 30)


def lost_at(turns: list[float], row: int, every: int) -> float:
    return math.ceil((turns[row - 1] + SETTLE) / (every * 60)) * every * 60 if row else -1.0


def selftest() -> int:
    bad = []

    def see(what: str, code: int, word: str = "", times=None, at=None, **kw) -> None:
        text, clock, late = world(**kw)
        try:
            lines, got = report([text], "2027-01-20", times(clock) if times else clock, at, late or None)
        except tomst.BadFile as e:
            lines, got = [str(e)], 1
        fine = got == code and word in "\n".join(lines)
        bad.extend([] if fine else [what])
        print(f"  {'✓' if fine else '✗'} {what}" + ("" if fine else f": код {got}, чекали {code}, слово «{word}»\n      " + "\n      ".join(lines[-8:])))

    row = lambda **k: lambda i: k.get(f"r{i}", 0.0)                                                      # noqa: E731
    one = lambda **k: lambda i: k.get(f"r{i}", 1.0)                                                      # noqa: E731
    # по обидва боки кожної межі
    see("без тертя", 0, "від 20 мкм за добу", stuck=0)
    see("губить 15: назвати, за якої доби судить", 0, "від 60 мкм за добу", stuck=15)
    see("губить 19 — побачить", 0, stuck=19)
    see("губить 22 — на межі", 3, "частину руху", stuck=22)
    see("губить 48 — на межі", 3, "частину руху", stuck=48)
    see("губить 52 — не бачить", 4, "НЕ БАЧИТЬ", stuck=52)
    see("стоїть, як у статті", 4, "відставав щонайбільше на 100", stuck=150)
    see("залипає на 70, тоді стрибає майже все", 3, "спершу стоїть", stuck=70, rest=5)
    see("залипає на 45, тоді стрибає", 3, "спершу стоїть", stuck=45, rest=3)
    see("одне швидке відпускання гірше на 18", 0, "розкид 18", stuck=18, rough=one(r4=1.0, r6=0.0, r8=0.0, r9=0.0, r10=0.0, r11=0.0, r12=0.0))
    see("…а на 23 — нерівно", 3, "нерівно", stuck=23, rough=one(r4=1.0, r6=0.0, r8=0.0, r9=0.0, r10=0.0, r11=0.0, r12=0.0))
    see("одним рухом 95, по 20 — 75: судить і третє", 3, "по 20 мкм віддає менше", stuck=25, rough=one(r4=0.2, r6=0.2))
    see("одним рухом не йде, по 20 йде", 3, "відпускання різні", stuck=15, rough=one(r4=4.0, r6=4.0))
    see("судить середнє з трьох, а не найкраще", 3, "медіана 75", stuck=25, rough=one(r4=0.8))
    for sign in (1, -1):
        see(f"установка йде на {8 * sign:+} за поштовх", 0, stuck=0, slip=8 * sign)
        see(f"установка йде на {11 * sign:+} за поштовх", 2, "установка зрушила", stuck=0, slip=11 * sign)
    see("не вернувся лише другий раз", 2, "установка зрушила", stuck=0, aim=row(r7=12.0))
    see("не вернувся лише перший раз", 2, "установка зрушила", stuck=0, aim=row(r5=12.0, r7=12.0))
    for gauge, code, word in ((0.91, 0, "розкид 0\n"), (0.88, 0, "частка від поштовху 88"), (0.82, 0, "поза 0.95"), (0.78, 2, "НЕ МІРЯНО"),
                              (1.09, 0, "розкид 0\n"), (1.12, 0, "частка від поштовху 112"), (1.18, 0, "поза 0.95"), (1.23, 2, "НЕ МІРЯНО")):
        see(f"місцевий масштаб {gauge}", code, word, stuck=0, gauge=gauge)
    see("рядок 2 на 11 мкм глибше — поправка на поштовх гіршого щупа не рятує", 3, "лише з поправкою", stuck=28, aim=row(r2=11.0))
    # ніч
    see("губить 70, доповзає за 2.7 год", 3, "не шкодить", stuck=70, tau_h=2.1)
    see("…за 3.4 — правила немає", 3, "3–6 годин", stuck=70, tau_h=2.8)
    see("…за 5.7 — правила немає", 3, "3–6 годин", stuck=70, tau_h=4.5)
    see("…за 6.5 — не вчасно", 4, "НЕ БАЧИТЬ", stuck=70, tau_h=5.3)
    see("ніч 5.5 год: «не дійшов» ще не вирок", 2, "лише 5.5 год", stuck=70, night=5.5)
    see("ніч 6 год — вирок", 4, "ніч, 6.0 год", stuck=70, night=6.0)
    see("коротка ніч, а вже доповз", 3, "не шкодить", stuck=70, tau_h=1.0, night=2.5)
    see("за ніч холодніше на 6 °C — не доповзання", 3, "частину руху", stuck=35, cool=6)
    see("тепло перетворило б «ховає» на «доповз»", 3, "не розділити", stuck=27, cool=4, every=5, slide=0.5)
    see("доповзає за дві години, хоч і холоднішає", 3, "не шкодить", stuck=70, tau_h=1.3, cool=6)
    see("установка розійшлась на 25 мкм за ніч", 4, "зрушив на -25", stuck=70, slide=25 / 14)
    see("…на 35 — ночі не судити", 2, "доповзання не судити", stuck=70, slide=35 / 14)
    see("…а доброму щупові це не вада", 0, stuck=0, slide=35 / 14)
    see("крутили через раз — береться останній запис", 0, "медіана 91", stuck=40, tau_h=0.1, every=10, record=5)
    see("Basic, раз на 15 хвилин", 0, every=15, minute=2, stuck=10)
    see("глибше віддає", 3, "більший натяг", stuck=70, deep=(10, 15))
    see("глибше віддає лише раз", 4, "назад 95 і 60", stuck=70, deep=(5, 40))
    see("і глибше ховає", 4, "масштаб 1.000", stuck=70, deep=(70, 70))
    see("просить глибше сам", 4, "Ще глибше: рядки 14–17", stuck=70)
    # руки
    see("барабан ставлять ±4 мкм на око", 0, stuck=5, aim=lambda i: (4, -4, 3, -2, 4, 0, -3, 2, -4, 1, 3, -1, 2)[i - 1])
    off = row(r4=-20.0, r6=-20.0)
    see("рядки 4 і 6 на 12: без --at гірший щуп здається кращим", 3, "медіана 85", stuck=35, aim=off)
    see("…з --at — правда", 3, "медіана 65", stuck=35, aim=off, at="4:12,6:12")
    see("рядок 3 на 48 без --at", 2, "--at", stuck=10, aim=row(r3=20.0))
    see("…з --at", 0, stuck=10, aim=row(r3=20.0), at="3:48")
    see("рядок 12 на 12, з --at ніч та сама", 4, "наприкінці 30", stuck=70, aim=row(r12=-20.0), at="12:12")
    see("…і доповзає не швидше, ніж справді", 4, "за 6.", stuck=60, tau_h=6.0, aim=row(r12=-20.0), at="12:12")
    see("--at навиворіт", 1, "рядок:поділка", stuck=0, at="48")
    see("крутили за дві хвилини до запису", 2, "немає запису", stuck=0, minute=3)
    see("прилад пропустив запис рядка 5", 2, "рядки 5 —", stuck=0, lost=5)
    hour = lambda s, h: ",".join(f"{(int(x[:2]) + h) % 24:02}{x[2:]}" for x in s.split(","))         # noqa: E731
    see("час на папері — на годину пізніше", 2, "НЕ МІРЯНО", stuck=0, times=lambda s: hour(s, 1))
    see("час на папері — UTC, а не Київ", 2, "НЕ МІРЯНО", stuck=0, times=lambda s: hour(s, -2))
    see("пропущено рядок", 1, "часів 12", stuck=0, times=lambda s: s.rsplit(",", 1)[0])
    see("два часи переставлено", 1, "не по порядку", stuck=0, times=lambda s: ",".join([*s.split(",")[:3], s.split(",")[1], *s.split(",")[4:]]))
    see("на масштабі три оберти замість двох", 0, "поза 0.95", stuck=0, aim=lambda i: 500.0 * (1 < i < 14))
    see("зайвий оберт на поштовху", 2, "НЕ МІРЯНО", stuck=0, aim=row(r3=500.0))
    print(f"✗ {len(bad)} не так" if bad else "✓ 14_tomst_return: усе на місці")
    return 1 if bad else 0


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--tomst", nargs="+", metavar="CSV")
    p.add_argument("--day", metavar="2027-01-20")
    p.add_argument("--times", metavar="18:07,18:12,…,09:07")
    p.add_argument("--at", metavar="3:48,4:12")
    p.add_argument("--deep", metavar="09:32,09:37,09:42,09:47")
    p.add_argument("--tomst-unit", choices=("um", "raw"))
    p.add_argument("--selftest", action="store_true")
    a = p.parse_args()
    if a.selftest:
        return selftest()
    if not (a.tomst and a.day and a.times):
        p.error("треба --tomst, --day і --times (або --selftest)")
    try:
        lines, code = report([Path(f).read_text(encoding="utf-8-sig") for f in a.tomst], a.day, a.times, a.at, a.deep, a.tomst_unit)
    except (tomst.BadFile, OSError) as e:
        print(f"✗ {e}", file=sys.stderr)
        return 1
    print("\n".join(lines))
    return code


if __name__ == "__main__":
    sys.exit(main())
