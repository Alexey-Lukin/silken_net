#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""logger_readout_parity.py — [FW.70] зчитувач журналу логера проти СПРАВЖНЬОГО виводу консолі.

Формат рядків журналу живе у двох домах: його друкує прошивка (LogJ_Format, LogC_Status —
firmware/common/logger_journal.h · logger_console.h), а читає стендовий скрипт
firmware/scripts/bench/08_logger_readout.py. Власний `--selftest` скрипта годується рядками,
складеними руками, тож доводить копію формату, а не прошивку. Ця перевірка бере вивід самої
консолі: `test_logger_journal --console-visit` друкує два візити до дерева (встановлення й
зчитування) кодом образу, а рядки «# W,…» кажуть, що саме писали в журнал.

Що судить:
  1. кожен рядок прошивки зчитувач розбирає (`#E` дорівнює розібраному, битих нуль);
  2. виміри дампа — рівно записані, у тому самому порядку (показ, пів-градуси, NA);
  3. два візити дають одну епоху з лінійною мапою, а UTC кожного виміру — у межах 2 с від
     годинника хоста, яким фікстура «дивилась» на пристрій, що спішить на RATE;
  4. вирок `judge` на сезоні, який прогнав код прошивки (`--pilot-season <історія>`: розклад циклу
     → вимір → журнал → консоль чотирьох візитів), — той, що відомий з історії наперед: справний
     логер, мовчазний BME280, датчик із пропусками чи обірваною землею, мертва комірка Flash і комірка, що бреше, місяць без запису, а також
     три петлі скидів —
     пес над мертвим WUT, мокрий порт, елемент, що помирає вже після вікна суду, — і дві втрати
     живлення між сусідніми візитами; на кварці — справний і той, що став посеред сезону;
  5. джерело годинника скрипт бере з останнього поля `#S`, надрукованого прошивкою: без `--clock` судить, `lse`
     поверх LSI відкидає, `lsi` поверх кварцу `map` приймає з позначкою;
  6. наскрізь: `map` → CSV → 11_tomst_rhythm.py, і його рядок «годинник» каже те саме, що рядок `judge`, — зокрема
     коли кварц став, а візит після того один (UTC тих вимірів немає), і коли кварц сумарно простояв 49 хв.

Стеля: UART, скид і годинник тут змодельовано — залізо судить стенд (RUNBOOK §6, буліт «Журнал
логера на кремнії»). Вимір, якого скид застав у RAM (перша половина пари), фікстура не моделює:
кількість вимірів перед кожним візитом парна (сезон п. 4 цього не тримає — там скид губить пару, як
на платі). Межі присуду п. 4 не звіряє по краях — це самотест скрипта; тут — що між прошивкою й
вироком нічого не загубилось і не вигадалось. З рядка `#S` зчитувач бере лише секунди й джерело
годинника — решти його полів ця перевірка не судить. Потребує Python ≥ 3.10.

    logger_readout_parity.py <test_logger_journal> <08_logger_readout.py>
"""
import datetime as dt
import importlib.util
import re
import subprocess
import sys
import tempfile
from pathlib import Path

RATE = 0.02            # годинник пристрою спішить на 2 % — у межах LSI зчитувача
U0 = 1_770_000_000.0   # UTC хоста в мить першого банера
UTC_TOL_S = 2.0        # якір — ±1 с на кожному кінці


def half_degrees(h: int) -> str:
    """Пів-градуси → рядок, яким їх друкує прошивка: «-12.5», «0.0», «23.5»."""
    sign, h = ("-", -h) if h < 0 else ("", h)
    return f"{sign}{h // 2}.{'5' if h & 1 else '0'}"


def fail(msg: str) -> int:
    print(f"❌ logger_readout parity: {msg}")
    return 1


def season(binary: str, story: str) -> list[str]:
    """Сезон історії → тексти захоплень у порядку візитів, з UTC хоста після кожного `#S`."""
    rate = 0.0 if story.startswith("quartz") else RATE
    out = subprocess.run([binary, "--pilot-season", story], capture_output=True, text=True, check=True).stdout
    texts: list[list[str]] = []
    now0: int | None = None
    now = 0                                    # хід часу фікстури: календар пристрою міг скинутись
    for line in out.splitlines():
        if line.startswith("# NOW,"):
            now = int(line[6:])
            now0 = now if now0 is None else now0
        elif line.startswith("# FILE,"):
            texts.append([])
        else:
            texts[-1].append(line)
            if line.startswith("#S,"):
                texts[-1].append(f"#H,{U0 + (now - now0) / (1.0 + rate):.1f}")
    return ["\n".join(t) + "\n" for t in texts]


def check_seasons(binary: str, readout) -> str | None:
    """Вироки всіх історій; None — усі збіглись."""
    mounted, until = U0 + 2 * 86400.0, U0 + 170 * 86400.0
    for story, want, says in (
        # показ фікстури — пила: кожен 900-й вимір падає на ≈ 19 тис. відліків, і ці кроки зчитувач мусить назвати
        ("good", "pass", (r"запис: (?:99\.\d|100\.0) %", r"без показу 0 із (\d+)", r"температура є в (\d+) із \1\)",
                          r"показ СТРИБАЄ: 9 із 82\d\d кроків, уперше 2026-02-20, востаннє 2026-0\d-\d\d; звичайний 21 \(у сосен 7–38\), найбільший 19130,",
                          r"скиди у вікні: кнопка чи порт 2 \((?!.*зависав)")),
        ("no-bme", "pass", (r"запис: (?:99\.\d|100\.0) %", r"температура є в 0 із \d+\) — мороз не суджено")),
        ("pot-na", "pass", (r"запис: (?:99\.\d|100\.0) %", r"без показу (?!0 )\d+ із")),
        ("gnd-open", "pass", (r"без показу 0 із \d+, на упорі доріжки [1-9]\d{3} ",)),
        # мертва комірка на місці заголовка сторінки: журнал обходить її, ряд цілий, а кільце коротше — і звіт це каже
        ("dead-cell", "pass", (r"запис: (?:99\.\d|100\.0) %", r"сторінок кільця журнал обійшов: 1 ")),
        # комірка, що «взяла» запис, а лягло інше слово: один `#X`, а не друга пара з тією самою міткою — на ній ділилась би епоха
        ("lying-cell", "pass", (r"запис: (?:99\.\d|100\.0) %", r"рядків #X [^\n]*: 1\n", r"живлення не зникало")),
        ("dead-month", "fail", (r"найдовша перерва 29\.\d доби",)),
        # петля скидів не сміє стирати вже записане: провал видно провалом, а не «рідкими візитами»
        ("dog-loop", "fail", (r"найдовша перерва 29\.\d доби", r"ПЕС 1 .*логер зависав")),
        ("wet-port", "pass", (r"запис: 98\.\d %", r"найдовша перерва 3\.0 доби")),
        ("dying-cell", "pass", (r"запис: 100\.0 %",)),
        ("two-outages", "founder", (r"запис: 97\.\d %, найдовша перерва 2\.0…4\.0 доби(?!.*швидкість годинника однієї)",
                                    r"є епоха живлення без якоря.*— пройшов",
                                    r"скидались: 2 ")),
        ("quartz", "na", (r"запис: (?:99\.\d|100\.0) %", r"годинник: судить 11_tomst", r"годинник ще не суджено")),
        ("quartz-stops", "founder", (r"запис: (?:99\.\d|100\.0) %", r"годинник: кварц став посеред ряду", r"скидались: 1 .*ПЕС 1 ")),
    ):
        lines, got = readout.judge(season(binary, story), mounted, until, None)
        text = "\n".join(lines)
        if got != want:
            return f"сезон «{story}»: вирок {got}, чекав {want}\n{text}"
        missing = [p for p in says if not re.search(p, text, re.S)]
        if missing:
            return f"сезон «{story}»: у звіті немає {missing}\n{text}"
        if re.search("⚠️ (епоха|файл)", text):                 # шнура тут немає: перекрученій цифрі взятись нізвідки
            return f"сезон «{story}»: справний дамп названо перекрученим\n{text}"
    return None


def check_clock_field(binary: str, script: str) -> str | None:
    """CLI скрипта на справжніх рядках `#S`: джерело — з поля, суперечність — відмова або позначка."""
    with tempfile.TemporaryDirectory() as tmp:
        def stored(story: str) -> list[Path]:
            files = [Path(tmp) / f"{story}_{n}.txt" for n in range(4)]
            for f, text in zip(files, season(binary, story), strict=True):
                f.write_text(text)
            return files

        def run(files: list[Path], *args: str) -> tuple[int, str]:
            r = subprocess.run([sys.executable, script, args[0], *map(str, files), *args[1:]], capture_output=True, text=True)
            return r.returncode, r.stdout + r.stderr

        quartz, lsi = stored("quartz"), stored("good")
        mounted = ("--mounted", "2026-02-04T02:40+00:00", "--until", "2026-07-22T00:00+00:00")
        for want, says, files, args in (
                (0, ",lse\n", quartz, ("map",)), (0, ",lse\n", quartz, ("map", "--clock", "lse")),
                (0, "⚠️  --clock lsi", quartz, ("map", "--clock", "lsi")), (0, "@lsi,", quartz, ("map", "--clock", "lsi")),
                (1, "❌ --clock lse", lsi, ("map", "--clock", "lse")), (1, "❌ --clock lsi", quartz, ("judge", "--clock", "lsi", *mounted)),
                (2, "судить 11_tomst", quartz, ("judge", *mounted))):
            rc, out = run(files, *args)
            if rc != want or says not in out:
                return f"{' '.join(args)}: код {rc}, чекав {want} і «{says}»\n{out[-600:]}"
        # рядок без поля (старий образ чи обрізаний): в одному файлі — джерело кажуть решта, в усіх — його треба назвати
        for files, want, says in ((quartz[1:2], 2, "судить 11_tomst"), (quartz, 1, "--clock lsi|lse")):
            for f in files:
                f.write_text(re.sub(r"(#S,\d+,\d,\d,\d,\d+,\d+,\d+,\d),\d", r"\1", f.read_text()))
            rc, out = run(quartz, "judge", *mounted)
            if rc != want or says not in out:
                return f"judge, без поля файлів {len(files)}: код {rc}, чекав {want} і «{says}»\n{out[-600:]}"
    return None


STOOD_S = 2940                                 # кварц сумарно простояв 49 хв: понад ±200 ppm, але в межах години присуду


def check_clock_chain(binary: str, script: str, readout) -> str | None:
    """Консоль прошивки → `map` → CSV → 11_tomst_rhythm.py: рядок «годинник» обох скриптів — про одне й те саме.
    За TOMST тут температура самого сезону в справжньому часі. Монтаж — 1 березня: на самому початку ряду рівна сходинка
    модельної температури збігається сама з собою через 14 діб, і добу там не довести."""
    mounted, until = 1772312400.0, U0 + 170 * 86400.0

    def truth(texts: list[str], moved=lambda t: 0) -> str:
        """Ряд, де UTC відомий точно, → файл TOMST."""
        rows = [(int(r["utc_unix"]), r["temp_c"]) for r in readout.map_captures(texts)[0]]
        return "".join(f"{n};{dt.datetime.fromtimestamp(t + moved(t), dt.timezone.utc):%Y.%m.%d %H:%M};4;{c};-200;-200;500;206;0;\n"
                       for n, (t, c) in enumerate(rows))

    quartz, stops, good = (season(binary, x) for x in ("quartz", "quartz-stops", "good"))
    late = [re.sub(r"#H,([\d.]+)", lambda m: f"#H,{float(m.group(1)) + STOOD_S:.1f}", t) if n > 1 else t for n, t in enumerate(quartz)]
    with tempfile.TemporaryDirectory() as tmp:
        box = Path(tmp)
        for name, texts, tomst, named, judged, clock in (
                ("кварц", quartz, truth(quartz), (), "судить 11_tomst", "пройшов"),
                ("кварц став, візит після того один", stops[:3], truth(quartz), (), "кварц став посеред ряду", "кварц став посеред ряду або є епоха без UTC"),
                ("кварц став, візитів два", stops, truth(quartz), (), "кварц став посеред ряду", "кварц став посеред ряду або є епоха без UTC"),
                ("LSI", good, truth(good), (), "ішов від LSI — не судимо", "на LSI не судимо"),
                ("кварц простояв 49 хв", late, truth(quartz, lambda t: STOOD_S if t > U0 + 60 * 86400 else 0), ("--clock", "lsi"),
                 "поза межами кварцу", "пройшов")):
            files = [box / f"{n}.txt" for n in range(len(texts))]
            for f, text in zip(files, texts, strict=True):
                f.write_text(text)
            (box / "data_1_0.csv").write_text(tomst)
            said = next((x for x in readout.judge(texts, mounted, until, None)[0] if x.startswith("годинник: ")), "")
            subprocess.run([sys.executable, script, "map", *map(str, files), "--out", str(box / "l.csv"), "--force", *named],
                           capture_output=True, check=True)
            out = subprocess.run([sys.executable, str(Path(script).with_name("11_tomst_rhythm.py")), "--logger", str(box / "l.csv"),
                                  "--tomst", str(box / "data_1_0.csv"), "--mounted", "2026-03-01", "--start", "2026-03-01",
                                  "--end", "2026-07-20", "--today", "2026-12-01"], capture_output=True, text=True).stdout
            line = next((x for x in out.splitlines() if x.startswith("годинник логера: ")), out[-300:])
            if judged not in said or not line.endswith(clock):
                return f"ланцюг «{name}»: judge — «{said}», чекав «{judged}»; 11 — «{line}», чекав «{clock}»"
    return None


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    binary, script = sys.argv[1], sys.argv[2]
    out = subprocess.run([binary, "--console-visit"], capture_output=True, text=True, check=True).stdout
    spec = importlib.util.spec_from_file_location("logger_readout", script)
    readout = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(readout)

    written: list[tuple[int, str, str]] = []   # (секунди пристрою, показ, температура) — як записано
    files: dict[str, list[str]] = {}
    visit_dev: dict[str, int] = {}
    cur: list[str] | None = None
    name = ""
    dev0: int | None = None
    for line in out.splitlines():
        if line.startswith("# W,"):
            t, rd, tc = line[4:].split(",")
            written.append((int(t), rd, "NA" if tc == "NA" else half_degrees(int(tc))))
        elif line.startswith("# FILE,"):
            name = line[7:]
            cur = files.setdefault(name, [])
        elif cur is None:
            return fail(f"рядок консолі до першого візиту: {line!r}")
        else:
            cur.append(line)
            if line.startswith("#S,"):   # як `capture`: після кожного `#S` — UTC хоста
                dev = int(line.split(",")[1])
                dev0 = dev if dev0 is None else dev0
                visit_dev[name] = dev
                cur.append(f"#H,{U0 + (dev - dev0) / (1.0 + RATE):.1f}")
    if sorted(files) != ["install", "readout"] or not written or dev0 is None:
        return fail(f"фікстура віддала візити {sorted(files)} і {len(written)} записів — чекав install і readout")
    texts = {k: "\n".join(v) + "\n" for k, v in files.items()}

    # 1 · 2 — кожен рядок розібрано, виміри дампа дорівнюють записаним
    for visit, want in (("install", written[:4]), ("readout", written)):
        dump = readout.parse_capture(texts[visit])["dump"]
        if not readout.dump_whole(dump):
            return fail(f"{visit}: дамп не цілий — `#E`={dump['end']}, розібрано {len(dump['records'])}, "
                        f"битих {dump['bad']}: зчитувач не розуміє рядка прошивки")
        got = [(r["s"], r["reading"], r["temp"]) for r in dump["records"] if r["kind"] == "meas"]
        if got != want:
            diff = next((i for i, (g, w) in enumerate(zip(got, want, strict=False)) if g != w), min(len(got), len(want)))
            return fail(f"{visit}: виміри дампа ≠ записаним ({len(got)} проти {len(want)}); перша розбіжність "
                        f"#{diff}: дамп {got[diff] if diff < len(got) else '—'}, "
                        f"записано {want[diff] if diff < len(want) else '—'}")

    # 3 — два візити → одна епоха, лінійна мапа, UTC у межах якоря
    rows, report, whole = readout.map_captures([texts["install"], texts["readout"]])
    if not whole or len(rows) != len(written):
        return fail(f"map: дамп цілий={whole}, рядків {len(rows)} проти {len(written)} записаних")
    bad_report = [ln for ln in report if "не призначено" in ln or "розходяться" in ln or "обрізаний" in ln]
    if bad_report or not any("якорів 2, мапа linear" in ln for ln in report):
        return fail("map: якорі двох візитів не дали лінійної мапи — " + " | ".join(report))
    lo, hi = visit_dev["install"], visit_dev["readout"]
    for row, (s, rd, tc) in zip(rows, written, strict=True):   # довжини звірено вище
        want_map = "linear" if lo <= s <= hi else "linear-extrap"
        want_utc = U0 + (s - dev0) / (1.0 + RATE)
        if (row["board_s"], row["reading"], row["temp_c"], row["epoch"], row["map"]) != (s, rd, tc, 0, want_map):
            return fail(f"map: рядок {row} ≠ записаному ({s}, {rd}, {tc}, епоха 0, {want_map})")
        if abs(float(row["utc_unix"]) - want_utc) > UTC_TOL_S:
            return fail(f"map: UTC виміру {s} — {row['utc_unix']}, чекав {want_utc:.0f} ± {UTC_TOL_S:.0f} с")
    # 4 — сезон кодом прошивки → вирок
    if wrong := check_seasons(binary, readout) or check_clock_field(binary, script) or check_clock_chain(binary, script, readout):
        return fail(wrong)
    print(f"✅ logger_readout parity: {len(written)} вимірів із консолі прошивки розібрано й відображено в UTC "
          f"(два візити, одна епоха, лінійна мапа); вироки сезонів — як в історіях, годинник `judge` і 11_tomst — згодні")
    return 0


if __name__ == "__main__":
    sys.exit(main())
