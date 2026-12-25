#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""04_lse_drift.py — [bench] LSE/RTC drift проти host-годинника (FW.49/FW.20).

pyOCD читає RTC-календар (TR/DR/SSR) через SWD без зупинки ядра і порівнює
з host time.time() (NTP-синхронізованим). Вихід — CSV t_host vs t_rtc і підсумковий
рядок drift ppm ± 1σ поруч із МЕЖЕЮ ХОСТА. σ — розкид навколо прямої (квантування SSR і
джиттер читань); годинник хоста сам блукає на десятки мс (NTP), і це межа точності
±(--host-ms / проліт), якої σ не бачить, — на годинній полиці камери вона ≈ ±5.6 ppm.
t_rtc несе частку секунди з SSR і PREDIV_S (RTC_PRER): цілі секунди дали б похибку
квантування, скорельовану з часом (пилка з періодом 1/(drift · interval) точок), — вона
зсуває нахил на одиниці ppm, і σ її не показує. Кімнатний прогін = FW.49 sanity; у термокамері
±60°C = FW.20 TRL-7 — прогін на кожну полицю температури, ppm(T) — з кількох CSV.

Що у фіт не йде (лічиться й друкується): рядки без календаря чи без частки SSR; ЗАСТИГЛІ —
значення, що дорівнює попередньому (у STOP2 тіньові регістри не оновлюються — `main.c` після
сну кличе Silken_Rtc_Resync); точки далі за 0.5 с від робастної прямої (медіана нахилів пар) —
дефолт тіньових регістрів одразу після скиду (2000-01-01 00:00:00) чи застаріле перше читання
після сну. Фолт SWD на зразку пише рядок і не зупиняє прогін; 10 поспіль — зупинка й фіт.

    04_lse_drift.py --hours 24 [--interval 60] [--out CSV [--force]] [--host-ms 20]
    04_lse_drift.py --fit CSV     # ppm із наявного CSV (перерваний чи камерний прогін)
    04_lse_drift.py --plan        # лише кроки, без заліза
    04_lse_drift.py --self-check  # дата з DR, фіт на синтетиці з викидами

Код виходу: 0 = ppm є · 1 = замало точок для фіту · 2 = pyocd немає, --out уже є (перезаписати —
--force) чи не відкрився, CSV для --fit не читається, зонда немає чи SWD не з'єднався, регістри RTC не читаються
(PREDIV_S = 0). Збій посеред прогону (диск повний, SWD) — рядок ❌, а далі фіт за тим, що встигло прийти.

Залежність: pip install pyocd && pyocd pack --install stm32wl
"""

from __future__ import annotations

import argparse
import calendar
import contextlib
import csv
import datetime
import io
import math
import resource
import statistics
import sys
import tempfile
import time
from pathlib import Path
from unittest import mock

# RM0461: RTC base 0x4000_2800; зсуви — stm32wle5xx.h, RTC_TypeDef
RTC_BASE = 0x40002800
RTC_TR = RTC_BASE + 0x00  # год/хв/сек BCD
RTC_DR = RTC_BASE + 0x04  # дата BCD
RTC_SSR = RTC_BASE + 0x08  # sub-second (down-counter); на 0x28 у WL — CALR
RTC_ICSR = RTC_BASE + 0x0C  # INITS — біт 4: календар ініціалізовано (рік ≠ 0)
RTC_PRER = RTC_BASE + 0x10  # PREDIV_S — біти 14:0
ICSR_INITS = 1 << 4
OUTLIER_S = 0.5   # далі від робастної прямої — викид, не дрейф
FAULTS_MAX = 10   # стільки фолтів SWD поспіль — сеанс мертвий

PLAN = """\
— план LSE-drift вимірювання —
1. pyocd pack --install stm32wl            # CMSIS-pack (flash-алгоритм + регістри)
2. Підключити ST-LINK SWD; живлення плати від PPK2/LDO (НЕ міряти струм одночасно
   з SWD-сесією — дебаг-домен тягне мА і вбиває floor-вимір). Образ, що спить у STOP2,
   SWD не відповідає без бітів налагодження в DBGMCU_CR (прошивка їх не ставить) —
   рядок 4.1 RUNBOOK; після прогону — POR, біти переживають системний скид.
3. Скрипт раз на --interval c читає RTC_SSR → TR → DR (читання SSR/TR замикає
   тіньові TR/DR до читання DR — порядок HAL_RTC_GetTime) і пише CSV поруч із
   host-часом; під'єднання — attach, ядро не зупиняється.
4. Наприкінці (і на Ctrl-C) — фіт Δ(t_rtc) проти Δ(t_host) → ppm ± 1σ і межа хоста. Поза
   бюджетом кварца: спершу — чи INITS = 1 (на році 00 HAL_RTC_Init входить в INIT на кожному
   старті, хоч від чого йде RTC, тож скиди під час прогону додають втрату — RUNBOOK §6, (5а);
   виняток один — soldier_lora_e5_cycle_lse на кварці: останнє поле `#S` — 1) і скільки рядків
   відкинуто; лише тоді — load-капи LSE (FW.49 bench bring-up).
"""


def bcd(v: int) -> int:
    return (v >> 4) * 10 + (v & 0x0F)


def rtc_unix(tr: int, dr: int) -> int | None:
    """TR/DR BCD (24-год формат) → секунди календаря як UTC; дата чи час поза календарем → None.

    Повна дата, не лише день місяця: інакше прогін через межу місяця дав би стрибок назад."""
    try:
        dt = datetime.datetime(2000 + bcd((dr >> 16) & 0xFF), bcd((dr >> 8) & 0x1F), bcd(dr & 0x3F),
                               bcd((tr >> 16) & 0x3F), bcd((tr >> 8) & 0x7F), bcd(tr & 0x7F))
    except ValueError:
        return None
    return calendar.timegm(dt.timetuple())


def subsecond(ssr: int, prediv_s: int) -> float | None:
    """SSR — лічильник униз від PREDIV_S: частка секунди = (PREDIV_S − SS) / (PREDIV_S + 1) (RM0461 RTC_SSR).

    SS > PREDIV_S буває лише після операції зсуву — тоді частки не беремо."""
    return (prediv_s - ssr) / (prediv_s + 1) if 0 <= ssr <= prediv_s else None


def usable(points: list[tuple[float, float | None]]) -> tuple[list[tuple[float, float]], int, int]:
    """Без календаря — геть; значення, що дорівнює попередньому, — застигле (тіньові регістри у STOP2)."""
    out: list[tuple[float, float]] = []
    missing = frozen = 0
    prev = None
    for h, r in points:
        if r is None:
            missing += 1
        elif prev is not None and r == prev:
            frozen += 1
        else:
            out.append((h, r))
            prev = r
    return out, missing, frozen


def _lsq(pts: list[tuple[float, float]]) -> tuple[float, float, float] | None:
    """МНК нахилу Δt_rtc від Δt_host → (нахил, його σ, проліт с); < 3 точок → None."""
    n = len(pts)
    if n < 3:
        return None
    h0, r0 = pts[0]
    xy = [(h - h0, r - r0) for h, r in pts]
    mx, my = sum(x for x, _ in xy) / n, sum(y for _, y in xy) / n
    sxx = sum((x - mx) ** 2 for x, _ in xy)
    if sxx == 0:
        return None
    slope = sum((x - mx) * (y - my) for x, y in xy) / sxx
    res = sum((y - my - slope * (x - mx)) ** 2 for x, y in xy)
    return slope, math.sqrt(res / (n - 2) / sxx), xy[-1][0] - xy[0][0]


def fit_ppm(points: list[tuple[float, float]]) -> tuple[float, float, int, float, int] | None:
    """[(t_host, t_rtc)] → (ppm, σ ppm, n, проліт с, викидів): робастна пряма → викиди геть → МНК."""
    if len(points) < 3:
        return None
    # нахил — медіана пар «i ↔ i + n/2»: база в пів-прольоту гасить квантування SSR, а одиничний
    # викид псує не більше двох пар (сусідні кроки дали б нахил із похибкою ±1/(256 · interval))
    m = len(points) // 2
    steps = [(points[i + m][1] - points[i][1]) / (points[i + m][0] - points[i][0])
             for i in range(len(points) - m) if points[i + m][0] > points[i][0]]
    if not steps:
        return None
    q = statistics.median(steps)
    h0 = points[0][0]
    b = statistics.median(r - q * (h - h0) for h, r in points)
    keep = [(h, r) for h, r in points if abs(r - b - q * (h - h0)) <= OUTLIER_S]
    f = _lsq(keep)
    if f is None:
        return None
    slope, se, span = f
    return (slope - 1.0) * 1e6, se * 1e6, len(keep), span, len(points) - len(keep)


def report(points: list[tuple[float, float | None]], label: str, host_ms: float) -> int:
    pts, missing, frozen = usable(points)
    f = fit_ppm(pts)
    if f is None:
        print(f"❌ {label}: замало точок для фіту (потрібно ≥ 3 придатних; без календаря {missing}, застиглих {frozen})")
        return 1
    ppm, se, n, span, outliers = f
    floor = host_ms / 1000 / span * 1e6
    print(f"✅ {label}: drift {ppm:+.2f} ppm ± {se:.2f} (1σ розкиду) · межа хоста ± {floor:.2f} ppm "
          f"({host_ms:g} мс / {span / 3600:.2f} год) — {n} точок")
    dropped = missing + frozen + outliers
    if dropped:
        share = dropped / len(points)
        print(f"   відкинуто {dropped} з {len(points)}: без календаря чи фолт SWD {missing} · застиглих {frozen} · викидів {outliers}"
              + (" — ⚠️ понад п'яту частину: плата спить між читаннями, скидається чи рветься SWD — вимір під питанням"
                 if share > 0.2 else ""))
    return 0


def read_csv(path: str) -> list[tuple[float, float | None]]:
    with open(path, newline="") as fh:
        rows = list(csv.DictReader(fh))
    return [(float(r["t_host_unix"]), float(r["rtc_unix"]) if r["rtc_unix"] else None) for r in rows]


def bench_day(regs, *argv: str) -> tuple[int, str]:
    """main() на підставному pyOCD: regs — регістри плати; виняток — SWD не з'єднався; None — зонда немає."""
    session = mock.MagicMock()
    session.__enter__.side_effect = [regs if isinstance(regs, Exception) else session]
    session.__exit__.return_value = False
    session.target.read32 = getattr(regs, "__getitem__", None)

    def chosen(blocking=True, **_):
        assert not blocking, "без зонда pyOCD чекав би його вічно"
        return regs and session
    helpers = mock.Mock(ConnectHelper=mock.Mock(session_with_chosen_probe=chosen))
    with mock.patch.dict(sys.modules, {"pyocd": mock.Mock(), "pyocd.core": mock.Mock(), "pyocd.core.helpers": helpers,
                                       "pyocd.core.exceptions": mock.Mock(Error=RuntimeError)}), \
            mock.patch.object(sys, "argv", ["04", *argv]), contextlib.redirect_stdout(io.StringIO()) as said:
        return main(), said.getvalue()


def self_check() -> int:
    tr, dr = 0x235959, 0x260131  # 2026-01-31 23:59:59
    assert rtc_unix(tr, dr) == calendar.timegm((2026, 1, 31, 23, 59, 59, 0, 0, 0))
    assert rtc_unix(tr, 0x26A131) == rtc_unix(tr, dr)            # WDU = 5 (біти 15:13) — не місяць
    assert rtc_unix(0x000000, 0x260201) - rtc_unix(tr, dr) == 1  # межа місяця — +1 с, не стрибок
    for bad_tr, bad_dr in ((0, 0x000000), (0, 0x260100), (0, 0x260132), (0x250000, 0x260101)):
        assert rtc_unix(bad_tr, bad_dr) is None, (hex(bad_tr), hex(bad_dr))  # місяць 0 · день 0 · 32 січня · година 25
    assert subsecond(249, 249) == 0.0 and subsecond(0, 249) == 249 / 250 and subsecond(300, 249) is None
    for drift_ppm in (20.0, -35.0, 50000.0):                     # кварц у межах · LSI на відсотки
        # календар із часткою SSR (1/256 с): цілими секундами той самий ряд дав би 16.9 ± 0.27 замість 20
        pts = [(1e9 + k * 60.0, math.floor((2e9 + k * 60.0 * (1 + drift_ppm * 1e-6)) * 256) / 256) for k in range(1440)]
        ppm, se, n, span, out = fit_ppm(pts)
        assert abs(ppm - drift_ppm) < 4 * se + 0.2 and n == 1440 and span == 1439 * 60.0 and out == 0, (drift_ppm, ppm, se)
    # викиди й застиглі: дефолт після скиду, застаріле читання й повтор значення — поза фітом
    base = [(1e9 + k * 60.0, 2e9 + k * 60.0 * (1 + 20e-6)) for k in range(200)]
    dirty = [*base[:50], (base[50][0], 946684800.0), *base[51:100], (base[100][0], base[99][1]),
             (base[100][0] + 1, base[100][1] - 30.0), *base[101:], (2e9, None)]
    pts, missing, frozen = usable(dirty)
    ppm, se, n, span, out = fit_ppm(pts)
    assert missing == 1 and frozen == 1 and out == 2 and abs(ppm - 20.0) < 0.5, (missing, frozen, out, ppm)
    assert fit_ppm([(0.0, 0.0), (1.0, 1.0)]) is None
    # другий відрізок під імʼям першого не стирає його; відмова на регістрах RTC порожнього файла не лишає
    rtc = {RTC_PRER: 249, RTC_ICSR: ICSR_INITS, RTC_SSR: 0, RTC_TR: 0x235959, RTC_DR: 0x260131}
    with tempfile.TemporaryDirectory() as tmp:
        kept, fresh = Path(tmp) / "lsi_i.csv", Path(tmp) / "lsi_ii.csv"
        kept.write_text("перший відрізок\n")
        for regs, out, says in ((rtc, kept, "--force"), ({**rtc, RTC_PRER: 0}, fresh, "PREDIV_S = 0")):
            rc, said = bench_day(regs, "--hours", "0.0001", "--interval", "0.1", "--out", str(out))
            assert rc == 2 and says in said, (rc, said)
        assert kept.read_text() == "перший відрізок\n" and not fresh.exists()
        for regs, says in ((None, "зонда не видно"), (RuntimeError("SWD/JTAG communication failure"), "communication failure")):
            for out in ((str(fresh),), (str(kept), "--force")):
                rc, said = bench_day(regs, "--out", *out)
                assert rc == 2 and says in said, (rc, said)
        assert kept.read_text() == "перший відрізок\n" and not fresh.exists()
        bench_day(rtc, "--hours", "0.0001", "--interval", "0.1", "--out", str(kept), "--force")
        assert kept.read_text().startswith("t_host_unix,"), kept.read_text()
        # збій файла — не збій SWD: про дроти мовчимо, а точки, зняті до повного диска, доходять до фіту
        rc, said = bench_day(rtc, "--out", str(Path(tmp) / "теки немає" / "x.csv"))
        assert rc == 2 and "No such file" in said and "дроти" not in said, (rc, said)

        class Ticking(dict):
            """Календар, що йде: кожне читання SSR — на 1/250 с далі."""
            now = 0

            def __getitem__(self, reg: int) -> int:
                self.now += reg == RTC_SSR
                return {RTC_SSR: 249 - self.now % 250, RTC_TR: self.now // 250}.get(reg, dict.get(self, reg))

        soft, hard = resource.getrlimit(resource.RLIMIT_FSIZE)
        resource.setrlimit(resource.RLIMIT_FSIZE, (300, hard))       # далі ОС у файл не пише, як на повному диску
        try:
            rc, said = bench_day(Ticking(rtc), "--hours", "0.0002", "--interval", "0.01", "--out", str(fresh))
        finally:
            resource.setrlimit(resource.RLIMIT_FSIZE, (soft, hard))
        assert rc == 0 and "File too large" in said and "обірвано" in said and "drift" in said and "дроти" not in said, (rc, said)
    print("✅ self-check: дата з DR (межа місяця · WDU · поза календарем), фіт ppm з викидами й застиглими, наявний CSV цілий, SWD без зонда")
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--hours", type=float, default=24.0)
    p.add_argument("--interval", type=float, default=60.0)
    p.add_argument("--out", default=None)
    p.add_argument("--force", action="store_true", help="перезаписати наявний --out")
    p.add_argument("--fit", metavar="CSV", help="ppm із наявного CSV цього скрипта")
    p.add_argument("--host-ms", type=float, default=20.0,
                   help="припущене блукання годинника хоста (NTP), мс — межа точності поруч із σ")
    p.add_argument("--plan", action="store_true")
    p.add_argument("--self-check", action="store_true")
    args = p.parse_args()

    if args.self_check:
        return self_check()
    if args.plan:
        print(PLAN)
        return 0
    if args.fit:
        try:
            points = read_csv(args.fit)
        except (OSError, KeyError, ValueError) as e:
            print(f"❌ {args.fit} не читається як CSV цього скрипта ({e})")
            return 2
        return report(points, args.fit, args.host_ms)

    try:
        from pyocd.core.exceptions import Error as PyocdError  # type: ignore
        from pyocd.core.helpers import ConnectHelper  # type: ignore
    except ImportError:
        print(f"❌ у {sys.executable} немає pyocd — RUNBOOK §0, рядок «Python»; або --plan")
        return 2

    out = args.out or f"bench_lse_drift_{int(time.time())}.csv"
    if Path(out).exists() and not args.force:  # відрізки (і) та (іі) кроку (5а) різняться в команді однією літерою
        print(f"❌ {out} уже є — інше --out або --force")
        return 2
    points: list[tuple[float, float | None]] = []
    fh = None
    # дефолт pyOCD — connect_mode="halt": зупинене ядро зупиняє вікно консолі
    # логера, а пес IWDG лічить далі (RUNBOOK §6, крок (5а))
    try:
        # blocking=False: без зонда pyOCD чекав би його вічно
        session = ConnectHelper.session_with_chosen_probe(
            blocking=False, target_override="stm32wle5jcix", options={"connect_mode": "attach"}
        )
        if session is None:
            print("❌ зонда не видно — перевір ST-LINK і його USB")
            return 2
        with session, open(out, "w", newline="") as fh:
            target = session.target
            prediv_s = target.read32(RTC_PRER) & 0x7FFF
            if prediv_s == 0:
                print("❌ PREDIV_S = 0 — регістри RTC не читаються (RTC без тактування APB чи образ без MX_RTC_Init)")
                return 2
            print(f"PREDIV_S = {prediv_s} — частка секунди 1/{prediv_s + 1}")
            if not target.read32(RTC_ICSR) & ICSR_INITS:
                print("⚠️  INITS = 0 (рік 00): HAL_RTC_Init входить в INIT на кожному старті, хоч від чого йде RTC, тож "
                      "кожен скид під час прогону додає втрату часу до виміряного дрейфу (RUNBOOK §6, (5а)); виняток "
                      "один — soldier_lora_e5_cycle_lse на кварці: останнє поле `#S` — 1")
            w = csv.writer(fh)
            w.writerow(["t_host_unix", "rtc_unix", "rtc_ssr", "note"])

            faults = 0
            t_end = time.time() + args.hours * 3600.0
            while time.time() < t_end:
                try:
                    # SSR останнім замкнув би TR/DR до наступного DR — і рядок ніс би
                    # календар попередньої ітерації (stm32wlxx_hal_rtc.c, HAL_RTC_GetTime)
                    ssr = target.read32(RTC_SSR)  # замикає тіньові TR/DR
                    tr = target.read32(RTC_TR)
                    dr = target.read32(RTC_DR)  # відмикає
                except Exception as e:  # фолт SWD: скид плати, STOP2 без DBGMCU, збій USB
                    faults += 1
                    w.writerow([f"{time.time():.3f}", "", "", f"fault:{type(e).__name__}"])
                    fh.flush()
                    points.append((time.time(), None))
                    if faults >= FAULTS_MAX:
                        print(f"❌ {FAULTS_MAX} фолтів SWD поспіль ({type(e).__name__}) — зупинка, фіт за тим, що є")
                        break
                    time.sleep(args.interval)
                    continue
                faults = 0
                t_host, t_rtc, frac = time.time(), rtc_unix(tr, dr), subsecond(ssr, prediv_s)
                note = "" if t_rtc is not None else "no-date"
                if t_rtc is not None and frac is None:
                    note, t_rtc = "no-ssr", None  # цілі секунди повернули б пилку квантування
                elif t_rtc is not None:
                    t_rtc += frac
                w.writerow([f"{t_host:.3f}", "" if t_rtc is None else f"{t_rtc:.5f}", ssr, note])
                fh.flush()
                points.append((t_host, t_rtc))
                time.sleep(args.interval)
    except KeyboardInterrupt:
        print("⏹ перервано — фіт за тим, що встигло прийти")
    except (OSError, PyocdError) as e:  # не трейсбек: його код 1 тут — «замало точок»; OSError — здебільшого файл, не плата
        print(f"❌ {type(e).__name__}: {e}"
              + (" — SWD: живлення плати, дроти SWDIO/SWCLK/GND, інша програма на зонді" if isinstance(e, PyocdError) else "")
              + (" — прогін обірвано, фіт за тим, що встигло прийти" if points else ""))
        if not points:
            return 2
    finally:
        if fh and not points:  # відкрили, а нічого не виміряли — порожній файл не мусить заступати наступної спроби
            Path(out).unlink()
    return report(points, out, args.host_ms)


if __name__ == "__main__":
    sys.exit(main())
