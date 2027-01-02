#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""11_tomst_rhythm.py — ритм датчика пілота проти TOMST: вирок датчику за ратифікованими межами (HW.54).

Правило — ⚖️ founder 2026-12-23, docs/01_03 §4 ⊕ «П3 — коли датчик пілота програв TOMST»: травень–серпень 2027, чотири вікна,
ρ «від доби до доби» і «усередині доби». Межі правити там, не тут. Скрипт написано ДО даних — щоб правило не добирали під них.
Дві речі понад той текст — ⚖️ founder 2027-01-02, там само ⊕ «П3 — місяць — це будь-які 30 діб…»:
  · «жоден місяць не нижче 0.5» міряють і будь-якими 30 добами поспіль, а не лише вікнами: датчик, що замовк на стику двох вікон,
    псує обидва наполовину, і вікна його не бачать. Це лише забирає «пройшов» (стає «вирішує founder»), провалу не додає;
  · сезон суду — за днем, коли датчик уперше став (SEASONS): після 9 травня перше вікно вже не набирає 20 пар діб, а 6–9 травня
    це вирішує одна втрачена доба, тож межа — 5 травня. Кінець завжди 31 серпня, пороги ті самі, а вікон стає три чи два. Після
    30 червня датчика цього літа не судимо. Ріст і крива сезону не чекають: вони йдуть від монтажу.

    08_logger_readout.py map install.txt readout_*.txt --out pilot.csv
    11_tomst_rhythm.py --logger pilot.csv --tomst data_92230000_*.csv --um-per-reading 0.153 --mounted 2027-04-18 \\
        --trips trips.csv --daily pilot_daily.csv
    11_tomst_rhythm.py --selftest                        # `make -C firmware/test tomst_rhythm`

--um-per-reading — мкм РОСТУ СТОВБУРА на одиницю показу `reading`, ЗІ ЗНАКОМ, зі стенда KTR (docs/protocols/hardware/
ktr_home_stand_sheet.md): якщо стовбур росте, а показ падає, масштаб відʼємний. Без нього друкуються самі ρ, вироку немає.
Код виходу: 0 пройшов · 1 файли чи ключі не ті · 2 не обчислено · 3 вирішує founder · 4 провал · 5 ще рано.
--mounted — ПЕРШИЙ день датчика на стовбурі (другий виїзд, а не отвори й TOMST; переставили його потім — день той самий):
2027-04-18 або той самий рядок, що для 08, — 2027-04-18T15:00+03:00. Від нього сезон суду й рядок «годинник» критерію логера
(на кварці), а домашні покази не йдуть ні в суд, ні в ріст, ні у зведення годин: кімнатна температура псувала б тиждень монтажу.
Тому краще з годиною. Скільки їх відкинуто й за які дні, каже звіт: названий пізніше день сховав би поганий травень.
Кварц це чи LSI, каже стовпчик `clock` CSV режиму `map` (плата називає джерело сама, в рядку `#S`); для CSV без нього — --clock lse.
Епоха без UTC після монтажу рахується як LSI: кварцу для UTC досить одного якоря, тож або він став, або якоря немає, і «пройшов»
за рештою було б хибним. Домашня — лише та, за якою датована епоха почалась не пізніше доби монтажу.

Разом із вироком — числа, яких присуд не судить; рахунок записано до даних, щоб і його не добирали. Куди вони йдуть —
docs/protocols/hardware/pilot_september_page.md. Кожне — рядок звіту:
  · «медіана вікон» — те, за чим судимо, з 95 %: перевибірка блоками по 5 сусідніх діб усередині кожного вікна, сід сталий;
  · «намальована хвиля» — «усередині доби» для середньої доби TOMST, повтореної щодня: стільки набирає хвиля, яка цього дня
    дерева не бачила, тож ρ датчика читати поруч із нею;
  · «запис TOMST» — частка вимірів (показ на упорі — не вимір) і найдовша перерва, від --mounted до кінця вікна;
  · «зміна радіуса» (разом із водою) і «незворотний приріст» (наростаючий максимум) — за найвищими показами діб, без денного
    зсихання, від 1 травня, а став датчик пізніше — від другої доби після --mounted; старт, кінець і межі місяців — медіана
    пʼяти діб, тож сума місяців — це сезон. Рівень доби — другий ізгори показ: один дотик чи збій рекорду сезону не ставить. Упор
    доріжки й години приїздів сюди не йдуть. Тиждень, де не зведено години, береться як є: пів доби рівня майже не міняє; але якщо
    десь збито цілу добу, у ріст ідуть лише зведені тижні. --daily — та сама крива, рядок на кожну добу; де доби в рахунку немає,
    стовпчик `gap` каже чому: у котрого з двох вона неповна (менш як 43 комірки з 48 — мовчав, стояв на упорі чи не зчитано), чи обидва
    писали, та не разом; «clock» — годинник збито на добу тут чи в сусідньому тижні, і чи писав саморобний, не доведено. Рівень приладу,
    чия доба повна, стоїть і там: інакше разом із нашою тишею з графіка зникав би виміряний ріст TOMST. Малює її 13_september_chart.py;
  · «сходинки на приїздах» — скільки з того дали руки, а не дерево: --trips, рядок на приїзд із бланка «2027-05-08,11:20,12:45» —
    день, приїхав, поїхав за телефоном (далі в рядку — що завгодно). «Разом» — ріст із ними мінус ріст без них: у перші й останні
    доби вікна сходинка входить лише частково, а вниз — у незворотний приріст зовсім ні. Без файла дотик рахується ростом;
    найбільший крок розходження названо парою діб, між якими він стався: найвищий показ доби буває вночі, до дотику.

Файл TOMST (Lolly, `data_<серійний>_….csv`), рядок: номер;дата час;пояс;T1;-200;-200;показ;206;помилка; — роздільник дати
крапка чи скісна, рік спереду чи ззаду, десятковий знак крапка чи кома, хвіст «;», «;0.0» чи нічого, CRLF чи LF. Час — UTC:
стовпчик «пояс» (чверті години) на нього не впливає. Форму знято 2026-12-24 з відкритих файлів двох репозиторіїв (SCBI-
ForestGEO/AutoDendrometers, 2022–2026; ibot-geoecology/myClim) і звірено 2026-12-28 з НАШИМ приладом: рік спереду, крапки, CRLF,
без хвоста; «пояс» змінився з 4 на 8, щойно годинник підвів наш телефон, а мітки часу йшли далі рівно. Lolly для Android пише новий
файл на кожне зчитування — подавати можна всі разом.

⚠️ ОДИНИЦЯ ПОКАЗУ. Lolly віддає або сирі відліки (1 279…34 000, нуль ходу = 1 279), або вже мікрометри (0…8 890), і файл про
це не каже. Скрипт судить за діапазоном: покази < 1 279 сирими не бувають, покази > 9 000 — мікрометрами; потрібно хоч 0.1 %
рядків, бо один збійний не аргумент. Усе між ними — відмова, доки не названо --tomst-unit. Помилка тут — множник 3.7 у межі
«40 мкм», і нічого її не покаже.

Порядок: (1) годинник логера зводять із TOMST потижнево за ТЕМПЕРАТУРОЮ обох — ніколи за самим ходом стовбура, бо це підняло б
ρ; (2) окремо звіряють ДОБУ: ходу температури всередині дня все одно, чи збито годинник на 24 години, тож зміни її середньої за
день приміряють на ±16 діб — не нуль, то ні датчика, ні годинника не судять; (3) обидва ряди — у півгодинні комірки; (4) правило.

`[вибір]` машини, не присуд: доба — за UTC+3; день іде в рахунок, коли обидва ряди мають ≥ 43 із 48 комірок; вікно — коли в
ньому ≥ 20 пар сусідніх днів; тиждень зведено, коли кореляція температур ≥ 0.8 і зсув не на краю ±11.5 год; добу звірено, коли
найкращий зсув — нуль і ρ ≥ 0.6. Термометр логера замовк (за тиждень менш як 3 доби температури, а показів більше) — звести нічим:
на кварці такий тиждень після --mounted бере зсув 0, і звіт це каже, — якщо жоден інший тиждень кварцу після --mounted не
розійшовся з TOMST понад 1 год чи на добу і `map` не писав «@lsi»; рядок «годинник» його однаково не доводить. Температура, що є,
але не сходиться, — не цей випадок. Вікна бракує — вирок лише за founder-ом. ⚠️ Мʼякше за букву присуду: дзеркальний ряд
(«від доби до доби» ≤ −0.6, або нижче 0.2 при «усередині доби» ≤ −0.5) — це знак масштабу чи переплутані кінці доріжки, тож він
«не обчислено», а не «провал» (⚖️ founder 2026-12-29 — лишити; самі пороги — вибір машини).

Не вимір і рядок, де прилад сам каже «не поміряно»: 255 у показі (рядок не враховано) чи −200 у T1 (враховано без температури) —
tomst.com/support, «A value of 255 means there is no value». У мікрометрах це забирає й справжні 255, але лише їх.
Показ TOMST на упорі (0 чи верх ходу) — не вимір, у референс не йде: інакше справний датчик судили б за нерухомим штоком. Мітка
часу, під якою прилад дав два різні покази (так виглядає переведений годинник: ряд вертається на початок доби), — теж не вимір.

Стелі: провал каже «прилади розійшлись», а не хто винен; стрибок від підтягування пружини не вирізано — рангова ρ одну таку
добу терпить; годинник TOMST вважається правильним (його виставляє Lolly під час зчитування). Термометр логера стоїть біля рами,
а не в приладі TOMST: стале запізнення його хвилі від збитого годинника не відрізнити. Тому тижні на кварці рахуються двічі, зі
зведенням і без, і різні вироки — founder-у; на LSI такої звірки немає, дивитись на зсуви тижнів у звіті. Неповні тижні монтажу й
кінця вікна годинник не судить (до 6 діб з кожного боку).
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
import subprocess
import sys
import tempfile
from pathlib import Path
from statistics import fmean as mean
from statistics import median

SEASON = ("2027-05-01", "2027-08-31")            # присуд: травень–серпень 2027, обидві дати включно
SEASONS = (("2027-05-05", "2027-05-01"), ("2027-05-31", "2027-06-01"), ("2027-06-30", "2027-07-01"))  # датчик став не пізніше → судимо від
DAY_FAIL, DAY_PASS = 0.2, 0.6                    # «від доби до доби»
IN_FAIL, IN_PASS, IN_MIN = 0.5, 0.8, 0.5         # «усередині доби»; IN_MIN — «жоден місяць не нижче»
BREATH_UM = 40.0
CLOCK_PASS_H, CLOCK_FAIL_H = 1.0, 3.0            # рядок «годинник» критерію логера
RAW_MIN, RAW_MAX, SPAN_UM = 1279, 34000, 8890.0  # сирий діапазон і хід приладу — LollyHandbook, розділ про дендрометр
TOMST_TOP_UM = 8880.0                            # верх ходу: далі шток упирається
TRACK = (100, 65420)                             # показ на упорі доріжки — дзеркало TRACK_EDGE у 08_logger_readout.py
SCALE_UM, SCALE_OFF = 10_000 / 65_520, 1.5       # мкм на відлік за продавцем (дзеркало SELLER_UM у 07_ktr_stand.py); далі за стільки разів — плутанина
BIN, PER_DAY, TZ = 1800, 48, 3 * 3600
EDGE_DAYS = 5                                    # старт, кінець і межі місяців росту — медіана стількох діб
BLOCK, DRAWS, SEED = 5, 1000, 2027               # 95 %: блок сусідніх діб, скільки перевибірок, сталий сід
NEAR, REACH, AROUND, CALM = 2, 12, 5, 3          # приїзд: комірок із кожного боку · не далі за · сусідніх днів обабіч · найменше тихих
DAY_BINS, WINDOW_PAIRS, WEEK_CORR, MAX_LAG = 43, 20, 0.8, 23
STRETCH = 30                                     # «жоден місяць не нижче» — і для стількох діб поспіль, від будь-якої доби
MAX_DAYS, DAYS_CORR, MIRROR_IN = 16, 0.6, -0.5
ROW = re.compile(r"\d+;(\d{4}|\d\d)[./](\d\d)[./](\d\d\d\d|\d\d) (\d\d):(\d\d)(?::\d\d)?;-?\d+;"
                 r"([-\d.,]+);([-\d.,]+);([-\d.,]+);([-\d.,]+);\d+;(\d+)(?:;[\d.,]*)?")


class BadFile(ValueError):
    pass


# ── вхід ─────────────────────────────────────────────────────────────────────

def check_scale(scale: float | None) -> None:
    """«Відліків на мкм» замість «мкм на відлік» — множник 43 у межі «40 мкм» і в рості: відмовити, а не рахувати."""
    def fits(v: float) -> bool:
        return SCALE_UM / SCALE_OFF <= abs(v) <= SCALE_UM * SCALE_OFF
    if scale is not None and not fits(scale):
        hint = f"схоже, це відліки на мкм — тоді --um-per-reading {1 / scale:.3f}" if scale and fits(1 / scale) else "звір зі стендом"
        raise BadFile(f"--um-per-reading {scale:g} не може бути: у нашого датчика ≈ {SCALE_UM:.3f} мкм на відлік (10 мм ходу на всю доріжку); {hint}")


def number(text: str) -> float:
    """Масштаб із командного рядка: кома — теж десятковий знак, на папері стоїть саме вона."""
    return float(text.replace(",", "."))


def moment(text: str) -> float:
    """«2027-04-18» — північ за UTC+3; «2027-04-18T15:00+03:00» — та сама мить, що в 08."""
    try:
        got = dt.datetime.fromisoformat(text if "T" in text else text + "T00:00:00+03:00")
    except ValueError:
        got = None
    if got is None or got.tzinfo is None:
        raise BadFile(f"--mounted {text}: треба день, коли став датчик, — 2027-04-18 або 2027-04-18T15:00+03:00, з поясом")
    return got.timestamp()


def read_trips(text: str) -> list[tuple[float, float]]:
    """Файл приїздів → [(приїхав, поїхав)], unix. Роздільник — кома, крапка з комою чи табуляція; рядок без цифр — шапка. Години —
    літній час, UTC+3: приїзди до 28 березня росту однаково не стосуються."""
    out = []
    for n, line in enumerate(text.splitlines(), 1):
        cell = [c.strip() for c in re.split(r"[,;\t]", line)]
        if not re.search(r"\d", line):
            continue
        try:
            came, left = (dt.datetime.fromisoformat(f"{cell[0]}T{c:0>5}:00+03:00").timestamp() for c in cell[1:3])
        except ValueError:                        # і тоді, коли бракує котроїсь години
            raise BadFile(f"файл приїздів, рядок {n} «{line}»: треба «2027-05-08,11:20,12:45» — день, приїхав, поїхав") from None
        if left <= came:
            raise BadFile(f"файл приїздів, рядок {n} «{line}»: поїхав не пізніше, ніж приїхав")
        out.append((came, left))
    return sorted(set(out))                       # двічі вписаний приїзд — один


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


def parse_logger(text: str, scale: float, tree: tuple[float, float] = (-math.inf, math.inf),
                 ) -> tuple[dict[int, tuple[float | None, float | None]], list[str], set[int]]:
    """CSV режиму `map` → {unix: (мкм росту | None, °C | None)}, застереження і мітки часу, де показ на упорі доріжки. Рядок без
    UTC — не вимір у часі; де дві епохи живлення накривають той самий час (порваний ряд), не відомо, котра права, — не враховано
    обидві. Упор лічиться лише в межах `tree`: удома й після зняття шток вільний і стоїть на упорі сам."""
    rows = csv.DictReader(text.splitlines())
    if not {"utc_unix", "epoch", "reading", "temp_c"} <= set(rows.fieldnames or ()):
        raise BadFile("ряд логера: потрібен CSV режиму `map` скрипта 08_logger_readout.py")
    span: dict[str, list[int]] = {}
    points, lost, stops, forced = [], 0, set(), 0
    for r in rows:
        if r["utc_unix"] == "NA":
            lost += 1
            continue
        t = int(float(r["utc_unix"]))
        lo_hi = span.setdefault(r["epoch"], [t, t])
        lo_hi[0], lo_hi[1] = min(lo_hi[0], t), max(lo_hi[1], t)
        if r["reading"] != "NA" and not TRACK[0] <= int(r["reading"]) <= TRACK[1]:
            stops.add(t)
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
                  (sum(tree[0] <= t < tree[1] for t in stops), "на упорі доріжки — шток поза ходом чи мокрий обрив землі датчика"),
                  (forced, "дістали UTC у межах LSI («@lsi», map --clock lsi) — кварц, імовірно, часом стояв")) if n], stops


def logger_clock(text: str, named: str | None, since: float | None) -> tuple[str, set[int]]:
    """Від чого йшов годинник логера від монтажу: `lse` · `lsi` · `both` — не весь ряд доведено від кварцу, — і тижні на LSI. Каже
    стовпчик `clock`; --clock — лише для CSV без нього, а названий інакше — BadFile."""
    rows = list(csv.DictReader(text.splitlines()))
    dated = [r for r in rows if r["utc_unix"] != "NA" and float(r["utc_unix"]) >= (since or 0.0)]
    said = {r["clock"] for r in dated if r.get("clock")}
    if named and said - {named}:
        raise BadFile(f"--clock {named}, а ряд логера каже {' і '.join(sorted(said))}: прибери --clock")
    said = said or {named or "lsi"}
    first = min((int(r["epoch"]) for r in dated), default=0)
    began = min((float(r["utc_unix"]) for r in rows if r["utc_unix"] != "NA" and int(r["epoch"]) == first), default=0.0)
    if since is not None and began >= since + 86400:       # почалась уже на дереві — епоха без UTC перед нею теж не домашня
        first = -1
    if any(r["utc_unix"] == "NA" and int(r["epoch"]) > first for r in rows):      # епоха без UTC — шапка
        said.add("lsi")
    return "both" if len(said) > 1 else said.pop(), {(int(float(r["utc_unix"])) + TZ) // BIN // (7 * PER_DAY) for r in dated if r.get("clock") == "lsi"}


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


def iso(day: int) -> str:
    return f"{dt.date(1970, 1, 1) + dt.timedelta(days=day):%Y-%m-%d}"


def on_day(t: float) -> int:
    """Доба за UTC+3, у якій лежить мить."""
    return int(t + TZ) // 86400


def judged(stood: int | None) -> tuple[str | None, str]:
    """Доба монтажу → (перша доба суду | None — цього літа не судимо, чому)."""
    if stood is None:
        return SEASONS[0][1], f"--mounted не дано, тож ніби датчик став до {SEASONS[0][0]}"
    for last, begin in SEASONS:
        if iso(stood) <= last:
            return begin, f"датчик став {iso(stood)}, не пізніше {last}"
    return None, f"датчик став {iso(stood)}, пізніше {SEASONS[-1][0]}: цього літа датчика не судимо"


def on_stem(tomst: dict) -> dict[int, float]:
    """Комірки TOMST без показів на упорі: там шток не міряв."""
    return cells((t, v[0]) for t, v in tomst.items() if 0 < v[0] < TOMST_TOP_UM)


def month(pack: list[tuple]) -> tuple[float | None, float | None]:
    """Доби вікна [(крок до завтра обох | None, ρ усередині доби | None)] → (ρ «від доби до доби», медіана «усередині доби»)."""
    steps, inside = [s for s, _ in pack if s], [w for _, w in pack if w is not None]
    rho = pearson(ranks([a for a, _ in steps]), ranks([b for _, b in steps])) if steps else None
    return rho, median(inside) if inside else None


def spread(packs: list[list[tuple]], draws: int) -> list[tuple[float, float]] | None:
    """95 % для медіани вікон, обох ритмів: перевибірка блоками по BLOCK сусідніх діб усередині кожного вікна, по колу. Стеля:
    коли схожі доби тримаються довше за блок, проміжок завузький (модель, звʼязок сусідніх діб 0.7: накриває правду в 79 %)."""
    rng, got = random.Random(SEED), []

    def again(pack: list[tuple]) -> list[tuple]:
        n = len(pack)
        starts = [rng.randrange(n) for _ in range(-(-n // BLOCK))]
        return [pack[(at + j) % n] for at in starts for j in range(BLOCK)][:n]
    for _ in range(draws):
        seen = [month(again(pack)) for pack in packs]
        if all(None not in w for w in seen):
            got.append([median(w[i] for w in seen) for i in (0, 1)])
    cut = len(got) // 40
    return [(v[cut], v[-1 - cut]) for v in (sorted(g[i] for g in got) for i in (0, 1))] if got else None


def rhythm(logger: dict, tomst: dict, lags: dict[int, int | None], first: int, days: int) -> dict:
    """Правило для двох приладів. «wave» — вікна того самого правила, де на комірках датчика намальовано середню добу TOMST,
    однакову щодня."""
    r, x = on_stem(tomst), cells(shifted(logger, lags, 0))
    slot: list[list[float]] = [[] for _ in range(PER_DAY)]
    for d in range(days):
        own = [k for k in range(first + d * PER_DAY, first + (d + 1) * PER_DAY) if k in r]
        if len(own) >= DAY_BINS:
            level = mean(r[k] for k in own)
            for k in own:
                slot[k % PER_DAY].append(r[k] - level)
    wave = {k: mean(slot[k % PER_DAY]) for k in x if slot[k % PER_DAY]}
    return {**rule(r, x, first, days), "wave": rule(r, wave, first, days)["windows"]}


def rule(r: dict[int, float], x: dict[int, float], first: int, days: int) -> dict:
    """Статистики правила для двох рядів комірок на вікні з `days` діб від комірки `first`."""
    day: list[tuple | None] = []
    for d in range(days):
        both = [k for k in range(first + d * PER_DAY, first + (d + 1) * PER_DAY) if k in r and k in x]
        if len(both) < DAY_BINS:
            day.append(None)
            continue
        p, q = [r[k] for k in both], [x[k] for k in both]
        day.append((mean(p), mean(q), max(p) - min(p), max(q) - min(q), pearson(p, q)))
    n, windows, packs, at = max(1, days // 30), [], [], 0
    for i in range(n):
        size = days // n + (i < days % n)
        part, at = day[at:at + size], at + size
        pack = [((b[0] - a[0], b[1] - a[1]) if a and b else None, a[4] if a else None) for a, b in zip(part, [*part[1:], None], strict=True)]
        got = month(pack)
        windows.append(got if None not in got and sum(1 for s, _ in pack if s) >= WINDOW_PAIRS else None)
        packs.append(pack)
    good = [d for d in day if d]
    runs = [(i, [d[4] for d in day[i:i + STRETCH] if d and d[4] is not None]) for i in range(max(1, days - STRETCH + 1))]
    worst = min(((median(v), i) for i, v in runs if len(v) >= WINDOW_PAIRS), default=None)      # (ρ, від котрої доби)
    return {"windows": windows, "packs": packs, "days": len(good), "of": days, "worst": worst,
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
        if s["worst"] and s["worst"][0] < IN_MIN:
            return "founder", f"«усередині доби» нижче 0.5 за {STRETCH} діб поспіль, хоч кожне вікно в межах"
        return "pass", "обидва ритми в межах"
    return "founder", "між межами"


def medians(s: dict, draws: int) -> list[str]:
    """Те, за чим судимо, з 95 %, і поруч — те саме для хвилі, яка дерева не торкалась."""
    have, out = [i for i, w in enumerate(s["windows"]) if w], []
    if have:
        sure = spread([s["packs"][i] for i in have], draws)
        both = [f"{name} ρ {median(s['windows'][i][j] for i in have):+.2f}" + (f" (95 %: {sure[j][0]:+.2f}…{sure[j][1]:+.2f})" if sure else "")
                for j, name in enumerate(("від доби до доби", "усередині доби"))]
        out.append(f"медіана вікон ({len(have)} із {len(s['windows'])}): {' · '.join(both)}, найгірше вікно {min(s['windows'][i][1] for i in have):+.2f}")
    if wave := [w[1] for w in s["wave"] if w]:
        out.append(f"намальована хвиля (середня доба TOMST, однакова щодня): усередині доби ρ {median(wave):+.2f}, найгірше вікно {min(wave):+.2f}; "
                   "від доби до доби — 0 за побудовою")
    return out


def kept(tomst: dict, start: float, end: float) -> str:
    """Запис TOMST між двома митями. Крок приладу — медіана самого ряду; показ на упорі — не вимір."""
    at = sorted(t for t, v in tomst.items() if 0 < v[0] < TOMST_TOP_UM and start <= t < end)
    name = f"запис TOMST {iso(on_day(start))} … {iso(on_day(end - 1))}"
    if len(at) < 2:
        return f"{name}: вимірів немає"
    step = median(b - a for a, b in itertools.pairwise(at))
    gap, since = max(((b - a, a) for a, b in itertools.pairwise([start, *at, end])), key=lambda v: v[0])
    return (f"{name}: вимірів {min(100.0, 100 * len(at) * step / (end - start)):.1f} %, найдовша перерва {gap / 86400:.1f} доби"
            + (f" від {iso(on_day(since))}" if gap >= 3600 else ""))


def levels(r: dict[int, float], x: dict[int, float], first: int, days: int, away: set[int]) -> list[tuple]:
    """Рівні й розмахи доби обох, як показують прилади: (доба, TOMST мкм, датчик мкм, розмах TOMST, розмах датчика). Рівень — другий
    ізгори показ, а комірки приїздів `away` не йдуть зовсім: показ під рукою лишився б у наростаючому максимумі до кінця сезону."""
    rows = []
    for d in range(days):
        both = [k for k in range(first + d * PER_DAY, first + (d + 1) * PER_DAY) if k in r and k in x]
        if len(both) >= DAY_BINS and len(free := [k for k in both if k not in away]) > 1:
            p, q = sorted(r[k] for k in free), sorted(x[k] for k in free)
            rows.append((first // PER_DAY + d, p[-2], q[-2], p[-1] - p[0], q[-1] - q[0]))
    return rows


def zeros(rows: list[tuple]) -> tuple[float, float]:
    """Від чого лічимо ріст: медіана перших діб кожного приладу."""
    return median(r[1] for r in rows[:EDGE_DAYS]), median(r[2] for r in rows[:EDGE_DAYS])


def growth(r: dict[int, float], x: dict[int, float], first: int, days: int, away: set[int]) -> list[tuple]:
    """`levels` від спільного старту — або нічого, коли спільних діб замало."""
    rows = levels(r, x, first, days, away)
    if len(rows) < 2 * EDGE_DAYS:
        return []
    p0, q0 = zeros(rows)
    return [(d, p - p0, q - q0, a, b) for d, p, q, a, b in rows]


def gap(r: dict[int, float], x: dict[int, float], day: int, off: set[int]) -> str:
    """Чому доби немає в рахунку. Без цього графік приписав би неповну добу TOMST нашому датчикові — або навпаки. На межі збитого тижня
    покази лягають на сусідню добу, тож і там порожнеча саморобного — «clock»: писав він чи мовчав, звідси не видно."""
    whole = range(day * PER_DAY, (day + 1) * PER_DAY)
    short = [name for name, v in (("tomst", r), ("sensor", x)) if sum(k in v for k in whole) < DAY_BINS]
    if off & {day // 7 + s for s in (-1, 0, 1)}:
        short = ["clock" if name == "sensor" else name for name in short]
    return "+".join(short) or "together"


def alone(v: dict[int, float], day: int, away: set[int]) -> float | None:
    """Рівень доби одного приладу, коли в другого вона неповна: другий ізгори показ, як у `levels`."""
    mine = [k for k in range(day * PER_DAY, (day + 1) * PER_DAY) if k in v]
    free = sorted(v[k] for k in mine if k not in away)
    return free[-2] if len(mine) >= DAY_BINS and len(free) > 1 else None


DAILY = "day,tomst_um,sensor_um,tomst_breath_um,sensor_breath_um,gap"


def curve(r: dict[int, float], x: dict[int, float], first: int, days: int, away: set[int], off: set[int], last: int) -> str:
    """CSV кривої: рядок на кожну добу від `first` до `last`."""
    rows = levels(r, x, first, days, away)
    counted, base = {row[0]: row[1:] for row in rows}, zeros(rows) if len(rows) >= 2 * EDGE_DAYS else None
    out = [DAILY]
    for d in range(first // PER_DAY, last):
        own = (None, None, None, None)
        if base:
            own = counted.get(d) or (alone(r, d, away), alone(x, d, away), None, None)
            own = (*(None if v is None else v - z for v, z in zip(own, base, strict=False)), *own[2:])
        why = ("" if base else "few") if d in counted else gap(r, x, d, off)
        out.append(",".join((iso(d), *("" if v is None else f"{v:.1f}" for v in own), why)))
    return "\n".join(out) + "\n"


def gained(rows: list[tuple]) -> list[list[int]]:
    """Зміна радіуса й незворотний приріст, кожне — [TOMST, датчик], цілі мкм від тієї самої медіани перших діб."""
    start, end, top = ([round(f([row[i] for row in part])) for i in (1, 2)] for f, part in (
        (median, rows[:EDGE_DAYS]), (median, rows[-EDGE_DAYS:]), (max, rows)))
    return [[b - a for a, b in zip(start, high, strict=True)] for high in (end, top)]


def growth_lines(rows: list[tuple]) -> list[str]:
    """Ріст словами. Рівні округлено до різниць, тож місяці сходяться з сезоном, а «різниця» — з двома числами перед нею."""
    def said(name: str, a: int, b: int) -> str:
        return f"  {name}: TOMST {a:+d} мкм, датчик {b:+d} мкм, різниця {b - a:+d} мкм" + (f" ({round(100 * (b - a) / a):+d} %)" if a > 50 else "")
    # межа місяця — перші пʼять діб по ній; крайній місяць, коротший за десять діб, окремо не лічиться
    cuts = [i for i in range(EDGE_DAYS, len(rows) - 2 * EDGE_DAYS + 1) if iso(rows[i][0])[:7] != iso(rows[i - 1][0])[:7]]
    parts = [*(rows[i:i + EDGE_DAYS] for i in (0, *cuts)), rows[-EDGE_DAYS:]]
    p, q = ([round(median(r[i] for r in part)) for part in parts] for i in (1, 2))
    radius, lasting = gained(rows)
    out = [said(f"зміна радіуса, разом із водою, {iso(rows[0][0])} … {iso(rows[-1][0])}", *radius),
           said("незворотний приріст (наростаючий максимум)", *lasting)]
    if cuts:
        ends = [*(iso(rows[i][0]) for i in (0, *cuts)), iso(rows[-1][0])]
        out.append("  зміна радіуса по місяцях, TOMST / датчик: " + " · ".join(
            f"{ends[i]}…{ends[i + 1]} {p[i + 1] - p[i]:+d} / {q[i + 1] - q[i]:+d}" for i in range(len(ends) - 1)))
    apart = [(r[0], r[2] - r[1]) for r in rows]
    far, (a, b) = max(apart, key=lambda v: abs(v[1])), max(itertools.pairwise(apart), key=lambda v: abs(v[1][1] - v[0][1]))
    out.append(f"  криві розійшлись найбільше {iso(far[0])}: {round(far[1]):+d} мкм; найбільший крок розходження — між {iso(a[0])} і {iso(b[0])}: "
               f"{round(b[1] - a[1]):+d} мкм")
    return out


def touch(r: dict[int, float], x: dict[int, float], lo: int, hi: int, busy: list[tuple[int, int]]) -> list[tuple[float, float]] | None:
    """Приїзд у комірках lo…hi → (сходинка, розкид) для TOMST, датчика й різниці. Сходинка — показ одразу після «поїхав» мінус
    показ перед «приїхав», мінус те, на скільки стовбур сам ходить у ці години (середнє сусідніх днів без приїзду); розкид —
    найбільше, на скільки той самий рахунок хибить у самих сусідніх днях. На 53 соснах Pfynwald із внесеною сходинкою 50 мкм:
    похибка — медіана 6 мкм, 90 % — до 21; розкид накриває 9 із 10. Дрібнішого за це дотику тут не видно."""
    was, now = ([k for k in near if k in r and k in x][:NEAR] for near in (range(lo - 1, lo - 1 - REACH, -1), range(hi + 1, hi + 1 + REACH)))
    if min(len(was), len(now)) < NEAR:
        return None

    def moved(m: int) -> tuple[float, float, float]:
        p, q = (mean(v[k + m] for k in now) - mean(v[k + m] for k in was) for v in (r, x))
        return p, q, q - p
    calm = [moved(m) for m in (n * PER_DAY for n in range(-AROUND, AROUND + 1)) if all(k + m in r and k + m in x for k in (*was, *now))
            and not any(a <= max(now) + m and b >= min(was) + m for a, b in busy)]              # серед busy — і він сам
    if len(calm) < CALM:
        return None
    return [(v - mean(c), max(abs(u - mean(c)) for u in c)) for v, c in zip(moved(0), zip(*calm, strict=True), strict=True)]


def touches(logger: dict, r: dict[int, float], x: dict[int, float], late: dict[int, int], trips: list[tuple[float, float]],
            busy: list[tuple[int, int]], first: int, days: int, away: set[int]) -> list[str]:
    """Сходинки на приїздах словами, і скільки з росту дали вони: той самий рахунок для рядів, як є, і без сходинок. Сходинку міряно
    за часом логера без тижневого зсуву: біля приїзду він найточніший, там його звірено з ноутбуком."""
    raw = cells((t, v[0]) for t, v in logger.items())
    mine = [i for i, (lo, hi) in enumerate(busy) if first <= lo and hi < first + days * PER_DAY]      # решта росту не псує

    def said(p: int, q: int, off: list[float]) -> str:
        return ", ".join(f"{name} {v:+d} (±{e:.0f}) мкм" for name, v, e in zip(("TOMST", "датчик", "різниця"), (p, q, q - p), off, strict=True))
    out, wide, steps = [], [], ([], [])           # steps — (остання комірка приїзду, мкм) TOMST і датчика, за годинником кожного
    for i in mine:
        when = "–".join(f"{dt.datetime.fromtimestamp(t + TZ, dt.timezone.utc):{f}}" for t, f in zip(trips[i], ("%Y-%m-%d %H:%M", "%H:%M"), strict=True))
        if not (got := touch(r, raw, *busy[i], busy)):
            out.append(f"    {when}: не обчислено — поруч бракує показів обох приладів або тихих сусідніх днів")
            continue
        hi, (p, q) = busy[i][1], (round(v) for v, _ in got[:2])
        wide.append([e for _, e in got])
        steps[0].append((hi, p))
        steps[1].append((hi + late.get(hi // (7 * PER_DAY), 0), q))
        out.append(f"    {when}: {said(p, q, wide[-1])}")
    if mine and not wide:
        out.append(f"    разом: не обчислено жодного приїзду з {len(mine)}")
    else:
        bare = ({k: v - sum(step for hi, step in own if k > hi) for k, v in series.items()} for series, own in zip((r, x), steps, strict=True))
        now, untouched = (gained(growth(*pair, first, days, away)) for pair in ((r, x), bare))
        off = [math.hypot(*e) for e in zip(*wide, strict=True)] or [0.0] * 3
        out += [f"    разом у {name}, приїздів {len(wide)} із {len(mine)}: {said(a[0] - b[0], a[1] - b[1], off)}"
                for name, a, b in zip(("зміні радіуса", "незворотному прирості"), now, untouched, strict=True)]
    return [f"  сходинки на приїздах — від рук, а не від дерева; звичний хід у ці години віднято (± — той самий рахунок у сусідні дні без приїзду, "
            f"менше за нього від нуля не відрізнити); приїздів у файлі {len(trips)}, у вікні росту {len(mine)}", *out]


def clock_row(lags: dict[int, int | None], bad: dict[int, int | None], clock: str, mounted: float | None, until: float) -> list[str]:
    """Рядок «годинник» критерію логера: найгірший тиждень від монтажу до кінця вікна."""
    out = []
    runs = [(k, len(list(g))) for k, g in itertools.groupby("?" if v is None else f"{v / 2:+.1f}" for v in lags.values())]
    out.append("зсуви тижнів, год («?» — не зведено): " + " · ".join(k + (f" ×{n}" if n > 1 else "") for k, n in runs))
    week = 7 * PER_DAY * BIN
    days = sorted({v for w, v in bad.items() if v and (mounted is None or (w + 1) * week - TZ > mounted)}, key=abs)      # удома температура чужа
    if days:
        out.append(f"⚠️ годинник логера збито на цілі доби: {', '.join(f'{d:+d}' for d in days)} — перевірити якорі й епохи у звіті `map`")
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
           daily: Path | None = None, trips: str | None = None, draws: int = DRAWS) -> tuple[list[str], str]:
    check_scale(scale)
    a, b = (dt.datetime.fromisoformat(d + "T00:00:00+03:00") for d in (start, end))
    first, days, over = (int(a.timestamp()) + TZ) // BIN, (b - a).days + 1, b.timestamp() + 86400
    since = moment(mounted) if mounted else None
    stood = None if since is None else on_day(since)                      # доба монтажу: доки щуп не на корі, шток на упорі сам
    went = None if trips is None else read_trips(trips)
    tomst, out = parse_tomst(tomst_texts, unit)
    logger, notes, stops = parse_logger(logger_text, scale or 1.0, (a.timestamp() if stood is None else (stood + 1) * 86400 - TZ, over))
    out += notes
    home = [t for t in logger if since is not None and t < since]         # удома — чужа температура й вільний шток
    gone = [f"до монтажу відкинуто вимірів логера: {len(home)}, {iso(on_day(min(home)))} … {iso(on_day(max(home)))} — звірити з ПЕРШИМ бланком «Монтаж»: рахується перший день датчика на стовбурі"] if home else []
    logger = {t: v for t, v in logger.items() if since is None or t >= since}
    if not tomst or not logger:
        return [*out, *gone, "ДАТЧИК: не обчислено — порожній ряд"], "na"
    if (start, end) != SEASON:
        out.append(f"⚠️ вікно {start} … {end} — НЕ з присуду ({SEASON[0]} … {SEASON[1]}): вирок нижче лише проба")
    begin, chosen = judged(stood) if (start, end) == SEASON else (start, "названо руками")
    skip = 0 if begin is None else (dt.date.fromisoformat(begin) - a.date()).days
    court = (first + skip * PER_DAY, days - skip)                         # вікно суду; first і days — ріст і крива
    lags = week_lags(logger, tomst)
    bad = wrong_days(logger, tomst, lags)
    clock, drifting = logger_clock(logger_text, clock, since)
    out += clock_row(lags, bad, clock, since, over)
    lags = {w: None if w in bad else v for w, v in lags.items()}
    week = 7 * PER_DAY
    seen, warm = ({w: len(list(g)) for w, g in itertools.groupby(sorted(cells((t, v[i]) for t, v in logger.items())), lambda c: c // week)}
                  for i in (0, 1))
    inside = {w for w in lags if court[0] < (w + 1) * week and w * week < first + days * PER_DAY}
    if mute := {w for w in inside if warm.get(w, 0) < 3 * PER_DAY <= seen.get(w, 0)}:       # термометр замовк, а датчик пише: звести нічим
        quartz = {w for w in lags if stood is not None and w * week >= (stood + 1) * PER_DAY} - drifting      # удома температура чужа
        astray = clock == "lsi" or "@lsi" in logger_text or any(bad.get(w) or abs(lags[w] or 0) * BIN / 3600 > CLOCK_PASS_H for w in quartz)
        trusted = set() if astray else mute & quartz
        lags |= dict.fromkeys(trusted, 0)
        out.append(f"термометр логера мовчав, тижнів: {len(mute)}; зсув годинника взято 0, за кварцом, — у {len(trusted)}, решта у вирок не йде")
    stop = sum(1 for t, v in tomst.items() if not 0 < v[0] < TOMST_TOP_UM and court[0] <= (t + TZ) // BIN < first + days * PER_DAY)
    if stop:
        out.append(f"⚠️ TOMST на упорі у {stop} рядках вікна — там референс не міряв, у рахунок не йде")
    s = rhythm(logger, tomst, lags, *court)
    out.append(f"сезон суду: {chosen}" if begin is None else
               f"сезон суду: {begin} … {end} — {chosen}; місяців суджено {sum(w is not None for w in s['windows'])} із {len(s['windows'])}")
    out += gone                                                           # назвати монтаж пізнішим — сховати поганий травень: мовчки не можна
    for i, w in enumerate(s["windows"], 1):
        out.append(f"вікно {i}: " + (f"від доби до доби ρ {w[0]:+.2f} · усередині доби ρ {w[1]:+.2f}" if w else "не обчислено"))
    out += medians(s, draws)
    if s["worst"]:
        low, at = s["worst"]
        out.append(f"найгірші {STRETCH} діб поспіль: {iso(court[0] // PER_DAY + at)} … {iso(court[0] // PER_DAY + min(at + STRETCH, court[1]) - 1)}, "
                   f"усередині доби ρ {low:+.2f}")
    if s["breath"]:
        out.append(f"днів у рахунку {s['days']} із {s['of']}; добовий розмах: TOMST {s['breath'][0]:.0f} мкм"
                   + (f", датчик {s['breath'][1]:.0f} мкм" if scale else ", датчик — без масштабу"))
    early = (today or dt.date.today().isoformat()) <= end                 # сезон іще йде — запис лічимо до останнього зчитування
    out.append(kept(tomst, a.timestamp() if since is None else since, min(over, max(tomst) + 1) if early else over))
    if scale:
        out.append(f"масштаб: {scale:+g} мкм на відлік — звірити з бланком «Монтаж», с. 1")
        settled = first if stood is None else (stood + 2) * PER_DAY       # раніше — дім, дорога і перша доба щупа на корі
        start_cell = max(first, settled)
        span = (start_cell, first // PER_DAY + days - start_cell // PER_DAY)
        near = [w for w in lags if (w + 1) * 7 * PER_DAY > start_cell and w * 7 * PER_DAY < first + days * PER_DAY]
        off = {w for w in near if lags[w] is None} if any(bad.get(w) for w in near) else set()      # десь збито добу — вірити лише зведеним тижням
        ours = {t: v for t, v in logger.items() if t not in stops and (t + TZ) // BIN >= settled and (t + TZ) // BIN // (7 * PER_DAY) not in off}
        late = {w: v or 0 for w, v in lags.items()}
        busy = [(int(p + TZ) // BIN, int(q + TZ) // BIN) for p, q in went or ()]
        away = {m for lo, hi in busy for k in range(lo, hi + 1) for m in (k, k + late.get(k // (7 * PER_DAY), 0))}      # за годинником кожного
        r, x = on_stem(tomst), cells(shifted(ours, late, 0))
        rows = growth(r, x, *span, away)
        home = f"; --mounted не дано: став датчик після {iso(first // PER_DAY - 2)} — додати, бо домашні покази підуть у ріст" if since is None else ""
        out.append(f"числа без вироку (присуд їх не судить){home}:" if rows else "числа без вироку: спільних діб замало")
        if off:
            out.append(f"  ⚠️ тижнів, де добу збито або не доведено, тут немає: {len(off)} із {len(near)}; виправити `map` і перерахувати")
        elif home and (alien := sum(lags[w] is None for w in near)):
            out.append(f"  ⚠️ тижнів, де температура логера не сходиться з TOMST: {alien} із {len(near)} — датчик міг бути ще вдома, тоді додати --mounted")
        if rows:
            out += growth_lines(rows)
            out += ["  сходинок на приїздах не видно: немає --trips"] if went is None else touches(ours, r, x, late, went, busy, *span, away)
        if daily:
            last = span[0] // PER_DAY + span[1]
            if early:                                                     # далі ще ніхто не міряв: це не тиша, а майбутнє
                last = min(last, max(on_day(max(tomst)), on_day(max(logger))))
            daily.write_text(curve(r, x, *span, away, off, last), encoding="utf-8")
            out.append(f"  крива по добах — {daily}")
    if begin is None:
        return [*out, f"ДАТЧИК: не обчислено — {chosen}"], "na"
    if early:
        return [*out, f"ДАТЧИК: ще рано — судимо після {end}"], "interim"
    for name, series in (("логера", logger), ("TOMST", tomst)):
        if (max(series) + TZ) // BIN < first + (days - 1) * PER_DAY:
            out.append(f"⚠️ ряд {name} обривається {dt.datetime.fromtimestamp(max(series), dt.timezone.utc):%Y-%m-%d} — раніше за кінець вікна")
    if not scale:
        return [*out, "ДАТЧИК: не обчислено — немає --um-per-reading зі стенда (межа 40 мкм)"], "na"
    kind, why = verdict(s)
    if clock != "lsi" and kind in ("pass", "fail"):                       # кварц, хоч би й частково: його тижні — ще раз, без зведення
        plain = verdict(rhythm(logger, tomst, {w: v if w in drifting else 0 for w, v in lags.items()}, *court))[0]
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
    def run(lg, tm=(ref,), sc=k, clock="lsi", today="2027-09-15", mounted="2027-04-24", window=SEASON, draws=40, **kw):
        return report(lg, list(tm), sc, clock, *window, today=today, mounted=mounted, draws=draws, **kw)

    def pick(lines: list[str], start: str) -> str:
        return next((x for x in lines if x.startswith(start)), "")

    def um(text: str) -> list[int]:
        """TOMST, датчик, різниця — з рядка звіту."""
        return [int(x) for x in re.findall(r"([+-]\d+)(?: \(±\d+\))? мкм", text)]

    def clock_line(lines: list[str]) -> str:
        return pick(lines, "годинник логера")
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
        return um(pick(lines, "  зміна радіуса, "))
    peak: dict[int, float] = {}                   # правда моделі — рахунком, якого скрипт не вживає: сирі 15-хв точки
    for t, v_ in stem:
        peak[on_day(t)] = max(peak.get(on_day(t), 0.0), v_)
    tops = [v_ for _, v_ in sorted(peak.items())][7:]          # від 1 травня
    a, b, gap = grown(lines)
    truth = median(tops[-5:]) - median(tops[:5])
    check("ріст за обома приладами — той, що закладено в модель", abs(a - truth) <= 5 and abs(b - truth) <= 12 and gap == b - a, (truth, lines))
    check("звіт називає масштаб, яким пораховано", [pick(run(sound, sc=s)[0], "масштаб: ").split(" — ")[0] for s in (k, -0.135, None)]
          == ["масштаб: +0.153 мкм на відлік", "масштаб: -0.135 мкм на відлік", ""], lines)
    got = [re.findall(r"водою, (\S+)", "".join(run(sound, mounted=m)[0]))[0] for m in (None, "2027-04-24", "2027-04-29", "2027-04-30", "2027-05-17")]
    check("ріст — від 1 травня, а став датчик пізніше — від другої доби після нього", got == ["2027-05-01"] * 3 + ["2027-05-02", "2027-05-19"], got)
    a, b, _ = grown(run(sound, sc=1.1 * k)[0])
    check("масштаб, хибний на 10 %, видно в рості, а ритм його не бачить", 0.08 < b / a - 1 < 0.13 and run(sound, sc=1.1 * k)[1] == "pass", (a, b))
    noon = moment("2027-07-10T12:00:00+03:00")
    lines, _ = run(as_logger([(t, v_ + 400 * (t >= noon)) for t, v_ in stem], temp, k, 2.5))
    check("сходинку названо днем і розміром", re.search(r"між 2027-07-09 і 2027-07-10: \+(39|40)\d мкм$", pick(lines, "  криві")) is not None, lines)
    check("без масштабу росту не вигадуємо", not any("радіус" in x or "приріст" in x for x in run(sound, sc=None)[0]))

    # сезон, де правду пораховано на папері: рівень доби — ціле число від дня, хвиля стала, погоди й шуму немає
    may1 = on_day(moment("2027-05-01"))

    def at(when: str) -> float:
        return moment(when.replace(" ", "T") + ":00+03:00")

    indoors = as_logger(stem, [(t, c if t >= at("2027-05-17 15:00") else 21 + 3 * math.sin(t / 5e4)) for t, c in temp], k, 2.5)
    got = [(any("не дано: став датчик після 2027-04-29 — додати" in x for x in y), any("міг бути ще вдома" in x for x in y)) for y in (
        run(lg, mounted=m)[0] for lg, m in ((sound, None), (indoors, None), (indoors, "2027-05-17")))]
    check("--mounted не дано — сказано, відколи датчик мав стояти; домашні тижні видно з чужої температури", got == [(True, False), (True, True), (False, False)], got)

    def plain(level, swing: float) -> list[tuple[int, float]]:
        return [(t, level(on_day(t) - may1) - swing * math.sin(2 * math.pi * ((t + TZ) % 86400 / 3600 - 7) / 24)) for t, _ in stem]

    def knock(series, when: float, step: float) -> list[tuple[int, float]]:
        return [(t, v_ + step * (t >= when)) for t, v_ in series]

    def quiet(series, **kw) -> str:
        return as_logger(series, temp, k, 0.0, **kw)
    # TOMST: +6 мкм за добу до 1 серпня, далі −4; датчик: +12 і −2. Рівні медіан — 3 травня, 3 червня, 3 липня, 3 і 29 серпня
    slope = lambda up, down: lambda d: 900 + up * min(d, 92) - down * max(0, d - 92)         # noqa: E731
    calm, twice = plain(slope(6, 4), 50), plain(slope(12, 2), 80)
    quiet_ref = as_tomst(calm, temp)
    lines, _ = run(quiet(twice), [quiet_ref], mounted=None)
    check("зміна радіуса — точна, різниця сходиться з двома числами", pick(lines, "  зміна радіуса, ").endswith(
          "2027-05-01 … 2027-08-31: TOMST +428 мкм, датчик +1024 мкм, різниця +596 мкм (+139 %)"), lines)
    check("незворотний приріст — найвище, чого сягнув радіус, хоч далі стовбур усох", pick(lines, "  незворотний приріст").endswith(
          "TOMST +540 мкм, датчик +1080 мкм, різниця +540 мкм (+100 %)"), lines)
    check("місяці — точні й разом дають сезон", pick(lines, "  зміна радіуса по місяцях").endswith(
          "2027-05-01…2027-06-01 +186 / +372 · 2027-06-01…2027-07-01 +180 / +360 · 2027-07-01…2027-08-01 +166 / +344 · 2027-08-01…2027-08-31 -104 / -52")
          and 186 + 180 + 166 - 104 == 428, lines)
    lines, _ = run(quiet(plain(slope(6, -6), 50)), [as_tomst(plain(slope(6, -6), 50), temp)], mounted=None)
    check("  найвища доба — остання: і вона в рахунку", um(pick(lines, "  незворотний приріст")) == [720, 720, 0] and grown(lines) == [708, 708, 0], lines)
    for rise, want in ((30, False), (60, True), (-80, False)):
        lines, _ = run(quiet(plain(lambda d: 900 + d, 50)), [as_tomst(plain(lambda d, rise=rise: 900 + rise * d / 118, 50), temp)], mounted=None)
        check(f"TOMST {rise:+d} мкм за сезон — відсоток {'є' if want else 'не друкується'}", grown(lines)[0] == rise and ("%" in pick(lines, "  зміна радіуса, ")) is want, lines)
    lines, _ = run(quiet(twice), [quiet_ref], mounted="2027-05-17")
    check("неповний місяць названо датами", " 2027-05-19…2027-06-01 +78 / +156 · " in pick(lines, "  зміна радіуса по місяцях"), lines)
    short = [run(quiet(twice), [quiet_ref], mounted=None, window=("2027-05-01", end))[0] for end in ("2027-06-04", "2027-06-12")]
    check("місяць із чотирьох діб окремо не лічиться, порожнього рядка немає", "по місяцях" not in "".join(short[0])
          and "2027-06-01…2027-06-12 +" in pick(short[1], "  зміна радіуса по місяцях"), short)
    for when, step, want in (("2027-07-10 12:00", 400, "між 2027-07-09 і 2027-07-10: +394 мкм"), ("2027-07-10 12:00", -400, "між 2027-07-10 і 2027-07-11: -400 мкм"),
                             ("2027-05-12 14:00", 60, "між 2027-05-11 і 2027-05-12: +54 мкм"), ("2027-05-12 08:00", -30, "між 2027-05-12 і 2027-05-13: -30 мкм")):
        lines, _ = run(quiet(knock(calm, at(when), step)), [quiet_ref])
        check(f"дотик {when}, {step:+d} мкм: названо пару діб, між якими він є", pick(lines, "  криві").endswith(want), lines)
    lines, _ = run(quiet(knock(calm, at("2027-06-14 12:00"), 150), keep=lambda t: not at("2027-06-10 00:00") <= t < at("2027-06-21 00:00")), [quiet_ref])
    check("дотик у дірці даних — пара діб обабіч дірки", pick(lines, "  криві").endswith("між 2027-06-09 і 2027-06-21: +150 мкм"), lines)

    def pin(text: str, hits) -> str:
        """Показ датчика — на упорі доріжки там, де hits(мить)."""
        head, *body = text.splitlines()
        return "\n".join([head, *(re.sub(r",\d+,([-\d.]+)$", r",65520,\1", x) if hits(int(x.split(",")[0])) else x for x in body)])
    lines, _ = run(pin(quiet(knock(calm, at("2027-05-12 12:00"), -100)), lambda t: at("2027-07-03 10:00") <= t < at("2027-07-03 11:30")), [quiet_ref])
    check("три покази на упорі доріжки сходинки не затуляють", pick(lines, "  криві").endswith("між 2027-05-12 і 2027-05-13: -100 мкм")
          and ": -100 мкм; " in pick(lines, "  криві") and any("логер: 3 вимірів на упорі" in x for x in lines), lines)
    # удома, в день монтажу й після зняття шток вільний і стоїть на упорі сам: лічити лише між ними
    free = pin(sound, lambda t: t < at("2027-05-10 13:00") or t >= at("2027-08-25 00:00") or at("2027-06-05 00:00") <= t < at("2027-06-05 02:00"))
    for m, end, want in (("2027-05-10", "2027-08-24", 4), ("2027-05-10", "2027-08-31", 4 + 7 * 48), (None, "2027-08-24", 9 * 48 + 26 + 4)):
        lines, _ = run(free, mounted=m, window=("2027-05-01", end))
        check(f"упори доріжки: монтаж {m}, кінець {end} — {want}", any(f"логер: {want} вимірів на упорі доріжки" in x for x in lines), lines[:4])

    # сезон суду за днем монтажу, по обидва боки кожної межі
    def carried(day_: str, keep=lambda t: True) -> str:                  # логер іде ще з кімнати, шток там вільний
        up_ = at(day_ + " 18:00")
        return as_logger([(t, v_ if t >= up_ else 2000.0) for t, v_ in stem], [(t, c if t >= up_ else 21 + 1.5 * math.sin(t / 5e4)) for t, c in temp], k, 1.0, keep=keep)

    for day_, begin, count in (("2027-05-05", "2027-05-01", 4), ("2027-05-06", "2027-06-01", 3), ("2027-05-31", "2027-06-01", 3),
                               ("2027-06-01", "2027-07-01", 2), ("2027-06-30", "2027-07-01", 2), ("2027-07-01", None, 0)):
        room_ = carried(day_)
        for clock_ in ("lsi", "lse"):
            lines, v = run(room_, clock=clock_, mounted=day_ + "T18:00+03:00")
            told = pick(lines, "сезон суду: ")
            check(f"датчик став {day_}, {clock_} — " + (f"судимо від {begin}, вікон {count}" if begin else "цього літа не судимо"),
                  v == ("pass" if begin else "na") and f"датчик став {day_}" in told and (f"{begin} … 2027-08-31" in told and told.endswith(f"місяців суджено {count} із {count}")
                  if begin else "не судимо" in told and "не судимо" in lines[-1]) and not any("НЕ з присуду" in x for x in lines), lines)
        if day_ == "2027-05-06":
            check("  а ріст іде від монтажу, сезону суду не чекає", "водою, 2027-05-08 … 2027-08-31" in pick(lines, "  зміна радіуса, "), lines)
    lines, v = run(carried("2027-05-10"), mounted="2027-05-10", window=("2027-05-01", "2027-08-30"))
    check("від 1 травня для датчика, що став 10-го, — лише руками, проба, і першого вікна бракує", v == "founder" and "вікно 1: не обчислено" in lines and any("НЕ з присуду" in x for x in lines), lines)
    for lost, want in ((2, "pass"), (3, "founder")):                     # чому межа 5 травня, а не 9-те
        gone_ = [at(f"2027-05-{d:02d} 00:00") for d in (13, 20, 27)[:lost]]
        lines, v = run(carried("2027-05-05", lambda t, gone_=gone_: not any(g <= t < g + 86400 for g in gone_)), mounted="2027-05-05T18:00+03:00")
        check(f"датчик став 5 травня, у травні втрачено діб: {lost} — {want}", v == want, lines)
    check("став пізніше 30 червня — сказано одразу, а не «ще рано»", run(sound, mounted="2027-07-01", today="2027-07-20")[1] == "na")
    lines, v = run(sound, mounted="2027-07-01", window=("2027-07-02", "2027-08-31"))
    check("  названий руками сезон дня монтажу не питає", v == "pass" and any("НЕ з присуду" in x for x in lines) and "названо руками" in pick(lines, "сезон суду: "), lines)
    for up_, begin in (("2027-05-05T23:59:59+03:00", "2027-05-01"), ("2027-05-06T00:00:00+03:00", "2027-06-01"), ("2027-05-05T21:00:00+00:00", "2027-06-01")):
        told = pick(run(sound, mounted=up_)[0], "сезон суду: ")
        check(f"доба монтажу — за UTC+3: {up_} — судимо від {begin}", told.startswith(f"сезон суду: {begin} … "), told)
    told = [pick(run(sound, mounted=m)[0], "до монтажу відкинуто").split(" — ")[0] for m in ("2027-05-20T12:00+03:00", "2028-05-20", "2027-04-24", None)]
    check("відкинуте до монтажу названо — скільки й за які дні", told == ["до монтажу відкинуто вимірів логера: 1272, 2027-04-24 … 2027-05-20",
          "до монтажу відкинуто вимірів логера: 6240, 2027-04-24 … 2027-08-31", "", ""], told)
    check("без --mounted — чотири вікна, і сказано чому", pick(run(sound, mounted=None)[0], "сезон суду: ").startswith("сезон суду: 2027-05-01 … 2027-08-31 — --mounted не дано"))

    # сходинки на приїздах: поки людина там, обидва прилади показують що завгодно
    def visit(series, came: str, left: str, step: float) -> list[tuple[int, float]]:
        noise = random.Random(came)
        return [(t, v_ + (noise.uniform(-300, 300) if at(came) <= t <= at(left) else step * (t > at(left)))) for t, v_ in series]
    def hands(lines: list[str]) -> list[list[int]]:
        """Скільки приїзди дали зміні радіуса і скільки — незворотному приростові."""
        return [um(pick(lines, f"    разом у {x}")) for x in ("зміні радіуса", "незворотному прирості")]
    ours, other = calm, calm
    for came, left, p, q in (("2027-06-14 11:20", "2027-06-14 12:45", 0, 60), ("2027-07-12 09:05", "2027-07-12 10:30", -40, 0),
                             ("2027-07-13 09:30", "2027-07-13 10:45", 35, -25)):
        other, ours = visit(other, came, left, p), visit(ours, came, left, q)
    book = "день;приїхав;поїхав;навіщо\n2027-07-13;9:30;10:45;поломка\n\n2027-04-24;8:00;14:00\n2027-06-14;11:20;12:45\n2027-07-12;9:05;10:30\n2027-07-12;09:05;10:30;план\n2027-09-05;10:00;12:00\n"
    lines, _ = run(quiet(ours), [as_tomst(other, temp)], trips=book)
    got = [um(x) for x in lines if x.startswith("    2027-")]
    check("сходинки на приїздах — точні, сусідній приїзд рахунку не псує", got == [[0, 60, 60], [-40, 0, 40], [35, -25, -60]]
          and "    2027-06-14 11:20–12:45: TOMST +0 " in "\n".join(lines), lines)
    check("  день монтажу й вересень не лічаться, разом — сума", "приїздів у файлі 5, у вікні росту 3" in pick(lines, "  сходинки на приїздах")
          and hands(lines) == [[-5, 35, 40]] * 2 and all(", приїздів 3 із 3: " in x for x in lines if x.startswith("    разом у ")), lines)
    dead = as_logger(ours, temp, k, 0.0, keep=lambda t: not at("2027-07-11 13:00") <= t < at("2027-07-12 10:45"))
    lines, _ = run(dead, [as_tomst(other, temp)], trips=book)
    check("датчик мовчав 20 годин до приїзду — сходинки немає, і це сказано", [("не обчислено" in x) for x in lines if x.startswith("    2027-")]
          == [False, True, False] and pick(lines, "    разом у ").startswith("    разом у зміні радіуса, приїздів 2 із 3: "), lines)
    lines, _ = run(dead, [as_tomst(other, temp)], trips="2027-07-12,9:05,10:30")
    check("  не обчислено жодного — так і сказано, а не нуль", "    разом: не обчислено жодного приїзду з 1" in lines and hands(lines) == [[], []], lines)
    check("приїздів у вікні не було — «разом» є, нулем", all(hands(run(quiet(calm), [quiet_ref], trips=x)[0]) == [[0, 0, 0]] * 2 for x in ("", "2027-04-24,8:00,14:00")))
    # приїзд краєм вікна входить у ріст частково: від медіан перших і останніх пʼяти діб і від найвищої доби (1 серпня), на папері
    for steps, radius, lasting in (({"2027-05-01": 150, "2027-08-30": 150}, 8, 30), ({"2027-08-27": -150}, -150, 0), ({"2027-05-30": 150}, 150, 150)):
        series = calm
        for day_, step in steps.items():
            series = visit(series, f"{day_} 10:00", f"{day_} 11:00", step)
        lines, _ = run(quiet(series), [quiet_ref], mounted=None, trips="".join(f"{day_},10:00,11:00\n" for day_ in steps))
        check(f"сходинки {steps}: у зміну радіуса увійшло {radius:+d}, у незворотний приріст {lasting:+d}", all(
              abs(a - b) <= 1 for a, b in zip(itertools.chain(*hands(lines)), (0, radius, radius, 0, lasting, lasting), strict=True))
              and f"приїздів {len(steps)} із {len(steps)}: " in pick(lines, "    разом у "), lines)
    # рука тисне обидва прилади на 300 мкм, доки людина біля дерева: ріст — той самий, що без неї, і доба довгого приїзду (1 серпня, найвища) лишається
    drift = lambda t: max(0.0, min(t - at("2027-07-15 10:30"), at("2027-07-29 10:30") - t)) / (7 * 86400) * 2.5         # noqa: E731
    for came, left, slip in (("2027-08-01 09:00", "2027-08-01 14:00", 0.0), ("2027-07-15 09:05", "2027-07-15 10:30", drift)):
        pressed, still = ([x for x in run(as_logger(a, temp, k, 0.0, slip), [as_tomst(a, temp)], trips=b)[0] if x.startswith(("  зм", "  не", "  кр"))]
                          for a, b in (([(t, v_ + 300 * (at(came) <= t <= at(left))) for t, v_ in calm], f"{came[:10]},{came[11:]},{left[11:]}"), (calm, None)))
        check(f"рука на приладах {came}–{left[11:]}: жодного рядка росту це не міняє", len(still) == 4 and pressed == still, (pressed, still))
    # вночі після приїзду годинник логера відстав, а тиждень зведено цілим (+2 год): у зведеному ряді сходинка датчика на стільки ж пізніша
    crest, trip = plain(lambda d: 900 + 6 * min(d, 89) - 4 * max(0, d - 89), 50), ("2027-07-29 10:00", "2027-07-29 10:20")     # найвища доба — день приїзду
    lines, _ = run(as_logger(visit(crest, *trip, -200), temp, k, 0.0, lambda t: 2.5 * (at("2027-07-30 00:00") <= t < at("2027-08-05 00:00"))),
                   [as_tomst(visit(crest, *trip, 200), temp)], trips="2027-07-29,10:00,10:20")
    check("сходинку віднято за годинником кожного приладу", " · +2.0 · " in lines[1] and all(
          abs(x - want) <= 10 for x, want in zip(itertools.chain(*hands(lines)), (200, -200, -400, 200, 0, -200), strict=True)), (hands(lines), lines[1]))
    level = [um(pick(run(quiet(calm), [quiet_ref])[0], x)) for x in ("  зміна радіуса, ", "  незворотний приріст")]
    for name, a, b in (("датчика", 1000, 0), ("TOMST", 0, 1000)):                       # 20 серпня, коли сосна вже стала: рекорд був би цілим сплеском
        lone = [[(t, v_ + push * (at("2027-08-20 15:00") <= t < at("2027-08-20 15:30"))) for t, v_ in calm] for push in (a, b)]
        got = [um(pick(run(quiet(lone[0]), [as_tomst(lone[1], temp)])[0], x)) for x in ("  зміна радіуса, ", "  незворотний приріст")]
        check(f"один показ {name} під чужою рукою, без приїзду, росту не міняє", got == level, (got, level))
    lines, _ = run(quiet(calm), [quiet_ref], trips="2027-07-15,00:00,23:29")
    check("приїзд на всю добу (описка в годинах) — доби немає, решта рахується", grown(lines) == level[0], lines)
    early_ = "".join(f"2027-05-0{d},10:00,11:00\n" for d in range(1, 8))                  # тихі сусідні дні лишились тільки у квітні
    got = [len([x for x in run(quiet(calm), [quiet_ref], mounted=m, trips=early_)[0] if x.startswith("    2027-05-01") and "не обчислено" not in x]) for m in ("2027-04-24", None)]
    check("приїзд 1 травня: квітневі дні на дереві — теж тихі сусіди, а без --mounted їх не видно", got == [1, 0], got)
    # хвиля більшає на 3 мкм щодня: сусіди з обох боків дають звичний хід точно, з одного — на кілька мкм хибно
    wider = [(t, 900 + 6 * (on_day(t) - may1) - (40 + 3 * (on_day(t) - may1)) * math.sin(2 * math.pi * ((t + TZ) % 86400 / 3600 - 7) / 24)) for t, _ in stem]
    lines, _ = run(quiet(visit(wider, "2027-06-14 11:20", "2027-06-14 12:45", 60)), [as_tomst(wider, temp)], trips="2027-06-14,11:20,12:45")
    check("звичний хід береться з обох боків приїзду", all(abs(x - want) <= 1 for x, want in zip(um(pick(lines, "    2027-")), (0, 60, 60), strict=True)), lines)
    daily_ = "".join(f"2027-06-{d},10:00,11:00\n" for d in range(10, 21))                 # 11 днів поспіль: у пʼяти приїздів тихих сусідів менш як три
    lines, _ = run(quiet(calm), [quiet_ref], trips=daily_)
    check("приїзди щодня — де тихих сусідніх днів менше трьох, не обчислено", [("не обчислено" in x) for x in lines if x.startswith("    2027-")]
          == [3 <= i <= 7 for i in range(11)], lines)
    home = random.Random(1)
    free = [(t, v_ if t >= at("2027-06-10 13:00") else home.uniform(-3000, 3000)) for t, v_ in visit(calm, "2027-06-13 10:00", "2027-06-13 11:00", 60)]
    lines, _ = run(quiet(free), [quiet_ref], mounted="2027-06-10", trips="2027-06-13,10:00,11:00")
    check("день монтажу у файл не вписано — домашні покази сходинки не псують", um(pick(lines, "    2027-")) == [0, 60, 60], lines)
    lines, _ = run(as_logger(visit(visit(stem, "2027-06-14 11:20", "2027-06-14 12:45", 60), "2027-08-03 09:00", "2027-08-03 10:00", -80), temp, k, 2.5),
                   trips="2027-06-14,11:20,12:45\n2027-08-03,9:00,10:00")
    got = [(um(x)[1] - want, int(re.findall(r"±(\d+)", x)[1])) for x, want in zip([x for x in lines if x.startswith("    2027-")], (60, -80), strict=True)]
    check("з погодою сходинка хибить, але в межах названого розкиду", all(abs(e) <= wide and 3 <= wide <= 40 for e, wide in got), (got, lines))
    both = [[int(x) for x in re.findall(r"±(\d+)", y)] for y in lines if y.startswith(("    2027-", "    разом у з"))]
    check("  розкид суми — корінь із суми квадратів", all(abs(c - math.hypot(a, b)) <= 1 for a, b, c in zip(*both, strict=True)), both)
    # LSI між візитами пливе, а на самому візиті його звірено: тижневий зсув тут зіпсував би час
    lines, _ = run(as_logger(visit(calm, "2027-07-15 09:05", "2027-07-15 10:30", 200), temp, k, 0.0, drift), [quiet_ref], trips="2027-07-15,09:05,10:30")
    check("годинник поплив після приїзду — сходинку взято за годинами приїзду", abs(um(pick(lines, "    2027-"))[1] - 200) <= 15
          and "+1." in lines[1], lines)
    check("без файла приїздів — сказано, що сходинок не видно", any("немає --trips" in x for x in run(sound)[0]))
    for text, word in (("2027-05-08,11:20", "рядок 1"), ("день,приїхав,поїхав\n08.05.2027,11:20,12:45", "рядок 2"), ("2027-05-08,11.20,12:45", "рядок 1"),
                       ("2027-05-08,12:45,11:20", "поїхав не пізніше"), ("О8 травня,11:20,12:45", "рядок 1")):
        try:
            said: object = read_trips(text)
        except BadFile as e:
            said = str(e)
        check(f"файл приїздів «{text.splitlines()[-1]}» — відмова з номером рядка", word in str(said), said)

    # запис TOMST: дві доби й сорок рядків випало; три доби на упорі — теж не вимір
    rows_ = ref.splitlines()
    first_row = next(i for i, (t, _) in enumerate(stem) if on_day(t) == on_day(moment("2027-06-10")))
    holes_ = {*range(first_row, first_row + 192), *range(first_row + 1000, first_row + 1200, 5)}
    lines, _ = run(sound, ["\n".join(x for i, x in enumerate(rows_) if i not in holes_)])
    check("запис TOMST: частка й найдовша перерва", pick(lines, "запис TOMST").endswith(
          f"2027-04-24 … 2027-08-31: вимірів {100 - 100 * 232 / 12480:.1f} %, найдовша перерва 2.0 доби від 2027-06-09"), lines)
    for edge_ in (0.0, 8890.0):
        stuck_ = as_tomst([(t, edge_ if first_row <= i < first_row + 288 else v_) for i, (t, v_) in enumerate(stem)], temp)
        check(f"  показ на упорі {edge_:.0f} мкм — не вимір", pick(run(sound, [stuck_])[0], "запис TOMST").endswith(
              f"вимірів {100 - 100 * 288 / 12480:.1f} %, найдовша перерва 3.0 доби від 2027-06-09"), pick(run(sound, [stuck_])[0], "запис TOMST"))
    half_ = "\n".join(rows_[:first_row + 40])
    check("  сезон іще йде — лік до останнього зчитування, минув — до кінця вікна", pick(run(sound, [half_], today="2027-06-11")[0], "запис TOMST").endswith(
          "2027-04-24 … 2027-06-10: вимірів 100.0 %, найдовша перерва 0.0 доби") and pick(run(sound, [half_])[0], "запис TOMST").endswith(
          "2027-08-31: вимірів 36.5 %, найдовша перерва 82.6 доби від 2027-06-10"), pick(run(sound, [half_])[0], "запис TOMST"))

    # медіана вікон і її 95 %
    mixed = [(t, (v_ + o) / 2) for (t, v_), (_, o) in zip(stem, season(random.Random(8), "2027-04-24", 130)[0], strict=True)]
    lines, _ = run(as_logger(mixed, temp, k, 20), draws=DRAWS)
    told = [[float(x) for x in re.findall(r"ρ ([+-][\d.]+)", y)] for y in lines if y.startswith("вікно ")]
    mid = [float(x) for x in re.findall(r"[+-]\d\.\d\d", pick(lines, "медіана вікон (4 із 4)"))]
    check("медіана вікон — та, за якою судимо, і лежить у своїх 95 %; найгірше вікно — найменше", len(mid) == 7
          and abs(mid[0] - median(x[0] for x in told)) <= 0.011 and mid[1] < mid[0] < mid[2] and abs(mid[3] - median(x[1] for x in told)) <= 0.011
          and mid[4] <= mid[3] <= mid[5] and mid[6] == min(x[1] for x in told), (told, mid))

    def drawn(rng: random.Random, tie: float) -> list[list[tuple]]:
        """Чотири вікна відомої правди: кроки з ρ 0.7, «усередині доби» — 0.85 ± 0.05, де сусідні доби схожі на tie."""
        out, z = [], rng.gauss(0, 1)
        for n in (31, 31, 31, 30):
            pack = []
            for i in range(n):
                u, w = rng.gauss(0, 1), rng.gauss(0, 1)
                z = tie * z + math.sqrt(1 - tie * tie) * rng.gauss(0, 1)
                pack.append(((u, 0.7 * u + math.sqrt(1 - 0.49) * w) if i < n - 1 else None, 0.85 + 0.05 * z))
            out.append(pack)
        return out
    one = drawn(random.Random(3), 0.5)
    check("  той самий ряд — той самий проміжок, до останнього знака", spread(one, 60) == spread(one, 60))
    ratio = []
    for tie in (0.0, 0.7):
        rng = random.Random(1)
        many = [[median(w[j] for w in map(month, drawn(rng, tie))) for j in (0, 1)] for _ in range(300)]     # справжній розкид між сезонами
        wide = [spread(drawn(rng, tie), 200) for _ in range(40)]
        ratio += [mean(w[j][1] - w[j][0] for w in wide) / 3.92 / math.sqrt(mean((m[j] - mean(x[j] for x in many)) ** 2 for m in many)) for j in (0, 1)]
    # смуги вузькі навмисно: блок 10 діб дає 0.95, блок 1 — 1.12 і 0.54, «90 %» — 0.90 і 0.63
    check("95 % — справжній розкид між сезонами, коли доби незалежні", all(1.0 < x < 1.11 for x in ratio[:3]), ratio)
    check("  блок 5 діб бачить і схожі сусідні доби, хоч не цілком (стеля названа)", 0.66 < ratio[3] < 0.85, ratio)

    # намальована хвиля: стовбур через день поспішає й спізнюється на 3 години, тож із середньою добою його ρ — cos 45°
    dance = [(t, 900 + 6 * (on_day(t) - may1) + 8 * (on_day(t) % 3) - 50 * math.sin(2 * math.pi * ((t + TZ) % 86400 / 3600 - 7 + 3 * (-1) ** on_day(t)) / 24)) for t, _ in stem]
    lines, _ = run(quiet(dance), [as_tomst(dance, temp)])
    got = [float(x) for x in re.findall(r"[+-]\d\.\d\d", pick(lines, "намальована хвиля"))]
    check("намальована хвиля: ρ — відома правда, а датчик на тих самих днях — одиниця", len(got) == 2 and all(abs(x - math.cos(math.pi / 4)) < 0.01 for x in got)
          and "усередині доби ρ +1.00" in pick(lines, "медіана вікон"), lines)
    night = "\n".join(x for (t, _), x in zip(calm, quiet_ref.splitlines(), strict=True) if t < at("2027-07-01 00:00") or (t + TZ) % 86400 >= 7200)
    check("  дві години ночі з липня випали — середню добу ріст не перекошує", "усередині доби ρ +1.00, найгірше вікно +1.00" in pick(
          run(quiet(calm), [night])[0], "намальована хвиля"), pick(run(quiet(calm), [night])[0], "намальована хвиля"))
    lost = parse_logger(as_logger(stem, temp, k, 2.5, keep=lambda t: not at("2027-06-01 00:00") <= t < at("2027-06-26 00:00")), k)[0]
    s = rhythm(lost, parse_tomst([ref])[0], dict.fromkeys(range(2900, 3100), 0), may1 * PER_DAY, 123)
    check("  її міряно на тих самих днях, що й датчик", [w is None for w in s["wave"]] == [w is None for w in s["windows"]] == [False, True, False, False], s["wave"])

    # масштаб і мить монтажу з бланка
    for sc, word in ((6.5, "--um-per-reading 0.154"), (-6.54, "--um-per-reading -0.153"), (1.53, "звір зі стендом"), (0.0153, "звір зі стендом"), (0.0, "звір зі стендом"),
                     (1.51 * SCALE_UM, "не може бути"), (SCALE_UM / 1.51, "не може бути")):
        try:
            said = run(sound, sc=sc)[1]
        except BadFile as e:
            said = str(e)
        check(f"масштаб {sc:.4g} — відмова і що робити", word in said, said)
    check("масштаб у межах — рахуємо", [check_scale(x) for x in (None, 0.153, -0.153, 1.49 * SCALE_UM, SCALE_UM / 1.49)] == [None] * 5)
    check("--mounted з годиною, як для 08, — той самий ріст", grown(run(sound, mounted="2027-05-17T15:00+03:00")[0]) == grown(run(sound, mounted="2027-05-17")[0]))
    for text in ("2027-04-24T15:00", "24.04.2027"):
        try:
            said = str(moment(text))
        except BadFile as e:
            said = str(e)
        check(f"--mounted {text} — відмова зі зразком", "2027-04-18" in said, said)

    flat = [(t, 2000.0) for t, _ in stem]
    check("мертвий датчик — провал", run(as_logger(flat, temp, k, 2.5))[1] == "fail")
    may = int(dt.datetime(2027, 6, 1, tzinfo=dt.timezone.utc).timestamp())
    stuck = [(t, v if not may <= t < may + 30 * 86400 else 2100.0) for t, v in stem]
    lines, v = run(as_logger(stuck, temp, k, 2.5))
    check("мертвий місяць — не проходить", v in ("fail", "founder"), lines)
    # датчик замовк на стику двох вікон (31 травня | 1 червня): кожне вікно в межах, а 30 діб поспіль — ні
    for since_, long_, want in (("2027-05-17", 30, "founder"), ("2027-05-24", 16, "founder"), ("2027-05-25", 14, "pass")):
        from_ = at(since_ + " 00:00")
        lines, v = run(as_logger([(t, 2100.0 if from_ <= t < from_ + long_ * 86400 else v_) for t, v_ in stem], temp, k, 2.5))
        told = [float(re.findall(r"[+-]\d\.\d\d", x)[1]) for x in lines if x.startswith("вікно ")]
        check(f"мертвий на стику вікон {long_} діб — {want}", v == want and len(told) == 4 and min(told) >= IN_MIN and ("за 30 діб поспіль" in lines[-1]) is (want == "founder"), lines)
        if long_ == 30:
            low = pick(lines, "найгірші 30 діб поспіль: ")
            check("  звіт називає саме ці 30 діб і їхню ρ", "2027-05-17 … 2027-06-15, усередині доби ρ " in low and abs(float(low.split("ρ ")[1])) < 0.1, low)
    lines, v = run(as_logger([(t, 2100.0 if at("2027-06-17 00:00") <= t < at("2027-07-17 00:00") else v_) for t, v_ in stem], temp, k, 2.5), mounted="2027-05-10")
    check("  і в сезоні з 1 червня: дати справжні", v == "founder" and "2027-06-17 … 2027-07-16, " in pick(lines, "найгірші 30 діб поспіль: "), lines)
    sine = {i: math.sin(2 * math.pi * i / PER_DAY) for i in range(40 * PER_DAY)}
    for name, holes_in, days_, want in (("20 діб із ρ — судимо", range(20, 30), 30, (-1.0, 0)), ("19 — ні", range(19, 30), 30, None),
                                        ("  32 доби — три відтинки, найгірший останній", (), 32, (-1.0, 2))):
        good_ = 16 if days_ == 32 else 0                          # перші доби справні: серед діб 2–31 мертвих 16 із 30
        got = rule(sine, {i: v_ if i // PER_DAY < good_ else -v_ for i, v_ in sine.items() if i // PER_DAY not in holes_in}, 0, days_)["worst"]
        check(f"30 діб поспіль: {name}", got == want or (got and want and abs(got[0] - want[0]) < 1e-9 and got[1] == want[1]), got)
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
    lines, _ = run(as_logger(stem, temp, k, 2.5, lambda t: -240.0 * (t >= at("2027-05-24 00:00"))))
    check("збито на 10 діб — тижнів зі збитою добою в рості немає, і сказано скількох", "2027-05-01 … 2027-05-23:" in pick(lines, "  зміна радіуса, ")
          and max(map(abs, um(pick(lines, "  криві")))) <= 12 and "тут немає: 13 із 17;" in pick(lines, "  ⚠️ тижнів"), lines)
    lines, _ = run(as_logger(stem, temp, k, 2.5, lambda t: 240.0 * (t < at("2027-05-20 00:00"))), mounted="2027-06-17")
    check("  збито лише вдома, до монтажу, — на ріст і застереження не впливає", "2027-06-19 … 2027-08-31" in pick(lines, "  зміна радіуса, ")
          and not any("доби:" in x or "⚠️" in x for x in lines), lines)
    check("на LSI годинник не судимо", "на LSI не судимо" in clock_line(run(sound)[0]))
    check("без дати монтажу годинник не судимо", "потрібна --mounted" in clock_line(run(sound, clock="lse", mounted=None)[0]))

    def sourced(quartz, text: str = sound) -> str:                   # CSV зі стовпчиком `clock`, як його пише режим `map`
        head, *body = text.splitlines()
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
    got = clock_line(run(undated(0), clock=None, mounted="2027-04-01")[0])
    check("епоха без UTC, а датована почалась уже після монтажу, — не домашня", got.endswith(unsure), got)
    def slid(hours) -> str:
        return as_logger(stem, temp, k, 2.5, hours)
    for name, csv_text, m, want in (("перша епоха дерева без UTC, кварц відстав на 3.5 год", undated(0, head=sourced(lambda t: True, slid(3.5))), "2027-04-01", "founder"),
                                    ("  те саме, а кварц іде точно", undated(0), "2027-04-01", "pass"),
                                    ("до липня LSI, і відстав лише він", sourced(lambda t: t >= july, slid(lambda t: 5.0 * (t < july))), "2027-04-24", "pass"),
                                    ("  навпаки, відстав кварц", sourced(lambda t: t >= july, slid(lambda t: 5.0 * (t >= july))), "2027-04-24", "founder")):
        lines, v = run(csv_text, clock=None, mounted=m)
        check(f"вирок датчику: {name} — {want}", v == want and ("лише на зведенні" in lines[-1]) is (want == "founder"), lines)
    torn_ = [x for x in undated(0).splitlines() if not (x[0].isdigit() and at("2027-05-19 00:00") <= int(x.split(",")[0]) < at("2027-05-23 00:00"))]
    got = clock_line(run("\n".join(torn_), clock=None, mounted="2027-05-20")[0])
    check("  перерва одразу після монтажу домашньої епохи чужою не робить", got.endswith("пройшов"), got)
    forced = run(sourced(lambda t: True).replace(",linear,", ",piecewise@lsi,"), clock=None)[0]
    check("UTC у межах LSI поверх кварцу — названо, а годинник суджено", any("@lsi" in x for x in forced)
          and clock_line(forced).endswith("пройшов"), forced)
    try:
        clash: object = run(sourced(lambda t: True), clock="lsi")[1]
    except BadFile as e:
        clash = str(e)
    check("--clock суперечить стовпчику CSV — відмова", "прибери --clock" in str(clash), clash)
    # термометр замовк, датчик пише: зсув 0 — лише на кварці, після монтажу й доки решта тижнів кварцу не сперечається
    def silent(csv_text: str, since: float) -> str:
        return "\n".join(re.sub(r"(,linear,\d+,)[-\d.]+", r"\1NA", x) if x[0].isdigit() and int(x.split(",")[0]) >= since else x
                         for x in csv_text.splitlines())
    dead = silent(sound, july)
    stand = dt.datetime.fromisoformat("2027-05-19T00:00:00+03:00").timestamp()       # доти — удома: хвиля та сама, слабша й на 4 год пізніша
    room = [(t, 18 + 0.4 * (temp[max(0, i - 16)][1] - 18) if t < stand else c) for i, (t, c) in enumerate(temp)]
    for name, csv_text, kw, want, whole, zero in (
            ("на кварці вирок є", dead, {}, "pass", 123, 9), ("на LSI — як доти, founder", dead, {"clock": "lsi"}, "founder", 61, 0),
            ("увесь сезон на кварці", silent(sound, 0), {}, "pass", 123, 18), ("без --mounted зсуву не вигадуємо", dead, {"mounted": None}, "founder", 61, 0),
            ("змонтовано 17 червня — домашні тижні не в рахунку", silent(sound, 0), {"mounted": "2027-06-17"}, "pass", 62, 9),
            ("удома до 19 травня температура запізнювалась — кварцу це не свідок", silent(as_logger(stem, room, k, 2.5), july),
             {"mounted": "2027-05-19"}, "pass", 92, 9),
            ("кварц, що до того відстав на 3.5 год", silent(slid(3.5), july), {}, "founder", 61, 0),
            ("кварц, що до того збився на добу", silent(slid(24), july), {}, "founder", 0, 0),
            ("кварц, що часом стояв («@lsi»)", dead.replace(",linear,", ",linear@lsi,"), {}, "founder", 61, 0),
            ("з липня LSI — нуль не для нього", silent(sourced(lambda t: t < july), july), {"clock": None}, "founder", 61, 0)):
        lines, v = run(csv_text, **{"clock": "lse", **kw})
        check(f"термометр замовк: {name}", v == want and pick(lines, "днів у рахунку").startswith(f"днів у рахунку {whole} із {whole if whole in (62, 92) else 123}" if whole else "")
              and f"за кварцом, — у {zero}, решта" in pick(lines, "термометр логера мовчав") and "пройшов" not in clock_line(lines), lines)
    check("термометр живий — рядка про тишу немає", not pick(run(sound, clock="lse")[0], "термометр логера мовчав"))
    other = season(random.Random(99), "2027-04-24", 130)[1]
    alien = as_logger(stem, [(t, c if t < july else 18 + (o - 18) * math.sin(t)) for (t, c), (_, o) in zip(temp, other, strict=True)], k, 2.5)
    lines, v = run(alien, clock="lse")
    check("половину тижнів не зведено — годинник не «пройшов», датчика не суджено",
          v == "founder" and clock_line(lines).endswith("не доведено") and "?" in lines[1].split("): ")[1], lines)
    check("  а в рості ці тижні є: доби ніде не збито", grown(lines) == grown(run(sound)[0]) and "тут немає" not in "".join(lines), lines)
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
    def edge(day, inside, breath=(100.0, 100.0), worst=0.9):
        return verdict({"windows": [(day, i) for i in inside], "breath": breath, "worst": (worst, 0)})[0]
    for want, got, what in (
            ("pass", edge(0.6, [0.8] * 4), "0.6 і 0.8"), ("founder", edge(0.59, [0.8] * 4), "доба 0.59"),
            ("founder", edge(0.2, [0.9] * 4), "доба 0.20"), ("fail", edge(0.19, [0.9] * 4), "доба 0.19"),
            ("founder", edge(0.9, [0.79] * 4), "усередині 0.79"), ("founder", edge(0.9, [0.5] * 4), "усередині 0.50"),
            ("fail", edge(0.9, [0.49] * 4), "усередині 0.49"), ("founder", edge(0.9, [0.9, 0.9, 0.9, 0.49]), "один місяць 0.49"),
            ("pass", edge(0.9, [0.9] * 4, worst=0.5), "30 діб поспіль 0.50"), ("founder", edge(0.9, [0.9] * 4, worst=0.49), "30 діб поспіль 0.49"),
            ("fail", edge(0.1, [0.9] * 4, worst=0.49), "30 діб поспіль 0.49, а доба 0.1"), ("fail", edge(0.9, [0.4] * 4, worst=0.3), "30 діб поспіль 0.3, а усередині 0.4"),
            ("pass", edge(0.9, [0.9] * 4, (40.0, 40.0)), "дихання 40"), ("founder", edge(0.9, [0.9] * 4, (39.0, 99.0)), "стовбур 39"),
            ("founder", edge(0.9, [0.4] * 4, (99.0, 39.0)), "датчик 39"), ("fail", edge(0.1, [0.4] * 4, (39.0, 39.0)), "доба 0.1 за 39 мкм"),
            ("na", edge(-0.6, [0.9] * 4), "доба −0.6"), ("fail", edge(-0.59, [0.9] * 4), "доба −0.59"),
            ("na", edge(-0.4, [-0.9] * 4), "обидва ритми відʼємні"), ("fail", edge(0.5, [-0.9] * 4), "ріст той самий, доба навпаки"),
            ("founder", verdict({"windows": [(0.1, 0.9), (0.1, 0.9), (0.9, 0.9), (0.9, 0.9)], "breath": (99.0, 99.0), "worst": (0.9, 0)})[0], "вікна 0.1 0.1 0.9 0.9"),
            ("founder", edge(0.9, [0.4, 0.4, 0.9, 0.9]), "усередині 0.4 0.4 0.9 0.9"),
            ("fail", edge(0.9, [0.4, 0.4, 0.4, 0.9]), "усередині 0.4 0.4 0.4 0.9"),
            ("pass", verdict({"windows": [(0.1, 0.9), (0.7, 0.9), (0.7, 0.9), (0.9, 0.6)], "breath": (99.0, 99.0), "worst": (0.9, 0)})[0], "вікна 0.1 0.7 0.7 0.9")):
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
        (box / "trips.csv").write_text("2027-06-14,11:20,12:45\n", encoding="utf-8-sig")       # так зберігає Numbers чи Excel
        (box / "quiet.csv").write_text(quiet(twice))
        (box / "data_92230003_0.csv").write_text(quiet_ref)
        said, exact = io.StringIO(), ["--logger", str(box / "quiet.csv"), "--tomst", str(box / "data_92230003_0.csv"), "--um-per-reading", "0.153",
                                      "--today", "2027-09-15"]
        with contextlib.redirect_stdout(said):
            main([*exact, "--trips", str(box / "trips.csv"), "--daily", str(box / "exact.csv")])
            main([*exact, "--mounted", "2027-05-17T15:00+03:00"])
        day = next((x for x in (box / "exact.csv").read_text().splitlines() if x.startswith("2027-06-15,")), "")
        check("крива по добах: кожен стовпчик — свого приладу", len(day.split(",")) == 6 and all(abs(float(x) - want) < 0.6 for x, want in zip(
              day.split(",")[1:5], (258, 516, 100, 160), strict=True)), day)
        check("файл приїздів із таблиці читається, а --mounted доходить до звіту", "приїздів у файлі 1, у вікні росту 1" in said.getvalue()
              and "водою, 2027-05-19 … 2027-08-31" in said.getvalue(), said.getvalue()[-900:])
        check("масштаб, переплутаний у 43 рази, і файл приїздів, якого немає, — код 1", [code("l.csv", "--um-per-reading", "6.54"),
              code("l.csv", "--um-per-reading", "0.153", "--trips", str(box / "nema.csv"))] == [1, 1])
        code("l.csv", "--um-per-reading", "0.153", "--daily", str(box / "daily.csv"))
        table = (box / "daily.csv").read_text().splitlines()
        kept_back = [(box / "daily.csv").exists(), code("dead.csv"), (box / "daily.csv").exists()]
        code("l.csv", "--daily", str(box / "daily.csv"))
        kept_back.append((box / "daily.csv").exists())
        check("прогін без кривої старої не лишає", kept_back == [True, 2, True, False], kept_back)
        check("--daily на чужий файл — відмова, і файл цілий", code("l.csv", "--um-per-reading", "0.153", "--daily", str(box / "l.csv")) == 1
              and (box / "l.csv").read_text() == sound)
        check("крива по добах: рядок на добу, обидва прилади", table[0].startswith("day,tomst_um,sensor_um") and len(table) == 124
              and table[1].startswith("2027-05-01,"), table[:3])

        def part(t: int, day: int, hours: tuple[float, float]) -> bool:       # чи лежить мить у цих годинах цього дня вікна
            return on_day(t) - may1 == day and hours[0] <= (t + TZ) % 86400 / 3600 < hours[1]

        def reasons(lg: str, tm: str, **kw) -> dict[str, str]:
            run(lg, [tm], daily=box / "gaps.csv", unit="um", **kw)      # одиниця названа: обрізаний ряд її не виказує
            return {row["day"]: row["gap"] for row in csv.DictReader((box / "gaps.csv").read_text().splitlines())}
        torn = [i for i, (t, _) in enumerate(calm) if part(t, 60, (0, 24)) or part(t, 70, (9, 10.5))]
        torn_ref = as_tomst([v for i, v in enumerate(calm) if i not in set(torn)], [v for i, v in enumerate(temp) if i not in set(torn)])
        why = reasons(quiet(twice, keep=lambda t: not (part(t, 40, (6, 12)) or part(t, 60, (0, 24)) or part(t, 50, (0, 24)) or part(t, 70, (15, 16.5)))), torn_ref)
        check("порожня доба каже, хто мовчав: саморобний · обидва · писали не разом", {d: g for d, g in why.items() if g} == {
              "2027-06-10": "sensor", "2027-06-20": "sensor", "2027-06-30": "tomst+sensor", "2027-07-10": "together"} and len(why) == 123, {d: g for d, g in why.items() if g})
        why = reasons(quiet(twice), as_tomst(*([v for v in s if not part(v[0], 60, (3, 9))] for s in (calm, temp))))
        check("мовчав лише TOMST — нашому датчикові тиші не приписано", {d: g for d, g in why.items() if g} == {"2027-06-30": "tomst"}, why)
        why = reasons(quiet(twice, late_h=lambda t: 24.0 if 33 <= on_day(t) - may1 < 75 else 0.0), quiet_ref)
        check("збита доба годинника — «clock», а не тиша", {g for g in why.values() if g} == {"clock"}, {d: g for d, g in why.items() if g})
        why = reasons(quiet(twice, late_h=lambda t: 24.0 if 33 <= on_day(t) - may1 < 75 else 0.0),
                      as_tomst(*([v for v in s if on_day(v[0]) - may1 != 50] for s in (calm, temp))))
        check("збита доба не ховає тиші TOMST", why["2027-06-20"] == "tomst+clock", why["2027-06-20"])
        reasons(quiet(twice, keep=lambda t: on_day(t) - may1 < 70), quiet_ref)
        tail = (box / "gaps.csv").read_text().splitlines()[-1].split(",")
        check("логер став — ріст TOMST у кривій лишається, саморобного немає", tail[0] == "2027-08-31" and tail[2:] == ["", "", "", "sensor"]
              and abs(float(tail[1]) - 420) < 1, tail)
        reasons(quiet(twice, keep=lambda t: on_day(t) - may1 < 4), quiet_ref)
        blank = (box / "gaps.csv").read_text().splitlines()
        check("спільних діб замало — крива без жодного числа, а не стара", len(blank) == 124 and all(x.split(",")[1:5] == [""] * 4 and x[-1] != "," for x in blank[1:]), blank[:3])
        half = [[v for v in s if on_day(v[0]) - may1 < 70 or part(v[0], 70, (0, 11))] for s in (calm, twice, temp)]
        why = reasons(as_logger(half[1], half[2], k, 0.0), as_tomst(half[0], half[2]), today="2027-07-10")
        check("сезон іще йде — крива кінчається останньою повною добою, майбутнє не тиша", list(why)[-1:] == ["2027-07-09"] and not any(why.values()), list(why.items())[-3:])
        ran = [subprocess.run([sys.executable, "-B", __file__, "--logger", str(box / "l.csv"), "--tomst", both[0], "--today", "2027-09-15", *more],
                              capture_output=True, text=True) for more in (["--um-per-reading", "0,153"], ["--um-per-reading", "сто"], ["--um-per-redaing", "0.153"])]
        check("десяткова кома в масштабі — теж число, а не число чи описка в ключі — 1 і «❌», а не «не обчислено»", [p.returncode for p in ran] == [0, 1, 1]
              and all(p.stderr.startswith("❌ ") for p in ran[1:]), [(p.returncode, p.stderr[-200:]) for p in ran])
        check("коди виходу: пройшов 0 · два прилади TOMST 1 · без масштабу 2 · бракує даних 3 · провал 4 · ще рано 5",
              codes == [0, 1, 2, 3, 4, 5], codes)
    print(f"{'✗ ' + str(len(bad)) + ' не пройшло' if bad else 'самотест: усе пройшло'}")
    return 1 if bad else 0


def main(argv: list[str] | None = None) -> int:
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.error = lambda said: sys.exit(f"❌ {said} — усі ключі: --help")       # код 1; сам argparse вийшов би з 2, а це «не обчислено»
    p.add_argument("--logger", help="CSV режиму `map` скрипта 08_logger_readout.py")
    p.add_argument("--tomst", nargs="+", help="усі файли data_*.csv ОДНОГО приладу TOMST")
    p.add_argument("--um-per-reading", type=number, help="мкм росту на одиницю показу, зі знаком (стенд KTR)")
    p.add_argument("--tomst-unit", choices=("raw", "um"), help="одиниця показу, якщо діапазон файла її не каже (Lolly: «Show micrometres»)")
    p.add_argument("--clock", choices=("lsi", "lse"), help="джерело RTC образу логера — лише для CSV без стовпчика `clock`")
    p.add_argument("--start", default=SEASON[0], help="перша доба вікна — лише для проби (типово сезон суду — за --mounted)")
    p.add_argument("--end", default=SEASON[1], help="остання доба вікна — лише для проби")
    p.add_argument("--mounted", help="день, коли став ДАТЧИК (другий виїзд), напр. 2027-04-18 чи 2027-04-18T15:00+03:00, як для 08: "
                                     "від нього сезон суду й годинник на кварці, домашні покази в рахунок не йдуть")
    p.add_argument("--trips", type=Path, help="файл приїздів, рядок на приїзд: 2027-05-08,11:20,12:45 — день, приїхав, поїхав")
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
    if a.daily and a.daily.exists():              # стара крива не мусить пережити прогін, що нової не дав: графік намалював би її
        if not a.daily.read_text(encoding="utf-8", errors="replace").startswith("day,tomst_um,"):
            print(f"❌ --daily {a.daily}: там уже лежить інший файл, не крива по добах — назвати інше імʼя")
            return 1
        a.daily.unlink()
    try:
        lines, kind = report(Path(a.logger).read_text(encoding="utf-8"),
                             [Path(f).read_text(encoding="utf-8", errors="replace") for f in a.tomst],
                             a.um_per_reading, a.clock, a.start, a.end, a.tomst_unit, a.mounted, a.today, a.daily,
                             a.trips.read_text(encoding="utf-8-sig") if a.trips else None)
    except (BadFile, OSError) as e:               # OSError — файла немає чи імʼя не те
        print(f"❌ {e}")
        return 1
    print("\n".join(lines))
    return {"pass": 0, "founder": 3, "fail": 4, "interim": 5}.get(kind, 2)


if __name__ == "__main__":
    sys.exit(main())
