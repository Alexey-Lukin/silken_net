#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""02_selftest_attest.py — [bench] атестація кремнію: крипто (FW.2 CCM + sym KAT) і BME280 (HW.32).

Host-сторона (test_ccm_selftest/test_sym_selftest) ганяє ті самі вектори на моку блока AES
за RM0461. PASS на платі означає «кремній ≡ OpenSSL»; FAIL за зеленого host — не той .elf,
наше звернення до CRYP, HAL або кремній, у такому порядку перевірки (RUNBOOK 2.1).

Шлях звіту — той, що має прошивка: POST у `firmware/soldier/main.c`
(`#if defined(CCM_SELFTEST)`) кладе результат у два глобали,
`g_ccm_selftest_failed` і `g_sym_selftest_failed`, а через UART POST не друкується
(консоль логера FW.70 у вікні на старті його не несе).

    02_selftest_attest.py --plan                       # кроки дня
    02_selftest_attest.py --elf soldier.elf [--sn SN]  # прочитати глобали через SWD
    02_selftest_attest.py --bme --elf soldier.elf      # POST BME280 (HW.32): rc · t° · тиск · RH · індекс
    02_selftest_attest.py --self-check                 # перевірити парсер на еталонному виводі

Значення глобала: -1 = startup відпрацював, а POST ні (плата не дійшла до нього),
0 = PASS, N > 0 = N KAT-векторів упало; поза −1…100 (у --bme — rc поза −4…1) — не результат, а
залишок завантажувача CubeProgrammer: його код лежить за тими самими адресами, доки плату після
прошивки не перезапустили. Збірку без -DCCM_SELFTEST видає відсутність символу в .elf, не значення.

Код виходу скрипта — не значення глобала: 0 = PASS (або явний --plan) · 1 = FAIL · 2 = інструмент (без
--elf, nm чи CLI не знайдено чи не запустився, nm не прочитав --elf, CLI не підключився, вивід не розпарсився) · 3 = вердикту немає (POST не біг,
у SRAM не результат POST, символу немає в .elf, SRAM_RST = 0). CLI — зі змінної STM32_PROGRAMMER_CLI, як у 00 і 01,
інакше STM32_Programmer_CLI з PATH.

POST BME280 (`#if defined(BME280_SELFTEST)`, образ-самотест mini несе його разом із CCM_SELFTEST)
кличе той самий `Bme280_Sense`, що й кадр, і кладе п'ять слів: `g_bme280_post_rc` (1 = POST
не біг, 0 = OK, < 0 — код першого кроку, що впав, `bme280.h`) і значення. PASS тут — лише
«значення в паспортному діапазоні»; правдивість судить кімнатний еталон поруч.

Чому mode=UR, а не HOTPLUG: Солдат майже весь час у STOP2, а DBG_STOP прошивка не
вмикає — у сні SWD до нього не достукається. SRAM переживає скид (лише з SRAM_RST = 1 — нижче), а UR зупиняє ядро
на векторі скиду ДО startup, тож читаємо значення, яке POST лишив у попередньому
прогоні. Тому: прошивка → RST → ≥ 5 с (POST іде першим у main) → скрипт.

SRAM переживає скид ЛИШЕ з option-бітом SRAM_RST = 1 (FLASH_OPTR біт 25; 0 — «SRAM1 and
SRAM2 are erased when a system reset occurs», а скид під UR — системний). З нулем вердикт
міряв би стирання, а не POST: стерту SRAM база CLI подає нулями, тож на будь-якому кремнії
це був би код PASS (а в --bme — хибний FAIL). Скрипт читає FLASH_OPTR тим самим процесом CLI,
що й глобали, і з SRAM_RST = 0 вердикту не дає. Один процес — один скид і один знімок
(виведено з того, що -c відкриває одне зʼєднання на процес; на кремнії не звірено).
Стеля: код PASS = 0 = значення стирання, тож гвард закриває лише стирання скидом під UR,
а не глобали, яких ядро після стирання ще не переписало — тому після SRAM_RST=1 потрібен POR.
"""

from __future__ import annotations

import argparse
import os
import re
import subprocess
import sys

PLAN = """\
— план крипто-атестації —
1. Бенч-збірка .elf Солдата з -DCCM_SELFTEST: на LoRa-E5 mini — таргет soldier_lora_e5_selftest
   (не логер soldier_lora_e5 — у ньому POST-ів немає, FW.70), кроки збірки — RUNBOOK 2.1
   (повний .elf плати вузла — board-freeze, 00_07 FW.46).
2. firmware/scripts/bench/00_flash.sh --elf soldier.elf --execute
3. Натиснути RST, зачекати ≥ 5 с: POST іде в main() до головного циклу, а доти за адресами глобалів
   лежить код завантажувача CubeProgrammer (скрипт відповість кодом 3).
4. 02_selftest_attest.py --elf soldier.elf  — ТОЙ САМИЙ .elf, що щойно прошито: скрипт не звіряє
   образ на платі з --elf, тож за адресами самотесту на прошитому логері прочитав би чужу SRAM
   → читання обох глобалів через SWD
   (mode=UR — ядро стає на векторі скиду до startup, SRAM зберігає результат POST, якщо
   SRAM_RST = 1 — скрипт читає FLASH_OPTR тим самим знімком і з нулем вердикту не дає;
   HOTPLUG до сплячого в STOP2 Солдата не достукається) → вердикт.
5. PASS → фліп FW2_CCM_ENABLED (firmware) + TELEMETRY_CCM_ENABLED (backend) за
   чеклистом 03_05 «FW.2 flip-checklist» — разом з e2e-днем CCM і повтором SEC.40 (RUNBOOK 2.1b); енергетичний гейт ARCH.8 фліп не тримає (03_05 (ґ) ⊕ 2026-11-27).
6. BME280 (HW.32, RUNBOOK 2.2б): той самий образ, `--bme --elf soldier.elf` → t° · тиск · RH
   поруч із кімнатним термометром і барометром; settle після сну цей POST не міряє.
"""

SYMBOLS = ("g_ccm_selftest_failed", "g_sym_selftest_failed")
BME_SYMBOLS = ("g_bme280_post_rc", "g_bme280_post_t_centi", "g_bme280_post_p_pa",
               "g_bme280_post_rh_q10", "g_bme280_post_vpd", "g_bme280_bus_errors")
BME_RC = {1: "POST не біг", -1: "NACK / збій шини", -2: "chip-id ≠ 0x60 — не BME280",
          -3: "конверсія не скінчилась у бюджет", -4: "конверсії не було (скид-патерн)"}
LEFTOVER = "у SRAM не результат POST, а залишок завантажувача CubeProgrammer: RST, ≥ 5 с і повторити"
PROGRAMMER = os.environ.get("STM32_PROGRAMMER_CLI") or "STM32_Programmer_CLI"
FLASH_OPTR = 0x58004020           # stm32wle5xx.h: FLASH_REG_BASE + OPTR (0x20)
OPTR_SRAM_RST = 1 << 25           # FLASH_OPTR_SRAM_RST: 1 — SRAM1+2 НЕ стираються системним скидом


def sram_survives_reset(optr: int) -> bool:
    """FLASH_OPTR → чи тримає SRAM результат POST через скид під UR (r32_word дає int32 зі знаком)."""
    return bool(optr & OPTR_SRAM_RST)


def symbol_address(nm_output: str, name: str) -> int | None:
    """Рядок `nm`: «20000abc D g_ccm_selftest_failed» → адреса або None."""
    m = re.search(rf"^([0-9A-Fa-f]{{8}})\s+\w\s+{re.escape(name)}$", nm_output, re.M)
    return int(m.group(1), 16) if m else None


def r32_word(stdout: str, addr: int) -> int | None:
    """Вивід `-r32 <addr> 4` («0x20000ABC : FFFFFFFF») → int32 або None.

    Форма та сама, що в FactoryFlashing::UidReadout (keyed на адресу, толерантна
    до 0x і регістру); точний формат live-CLI — bench-confirm (RUNBOOK 1.3). Кольорові коди CLI
    друкує і в пайп, упритул до тексту, — знімаються перед розбором."""
    plain = re.sub(r"\x1b\[[0-9;]*m", "", stdout)
    m = re.search(rf"(?:0x)?{addr:08X}\s*:\s*(?:0x)?([0-9A-Fa-f]{{8}})\b", plain, re.I)
    if not m:
        return None
    word = int(m.group(1), 16)
    return word - (1 << 32) if word & 0x80000000 else word


def verdict(values: dict[str, int]) -> tuple[int, str]:
    if any(not -1 <= v <= 100 for v in values.values()):   # векторів у наборах — одиниці
        return 3, f"{values}: {LEFTOVER}"
    if any(v == -1 for v in values.values()):
        return 3, "POST не виконувався — startup відпрацював, а до POST у main() плата не дійшла"
    failed = {k: v for k, v in values.items() if v != 0}
    if failed:
        return 1, f"FAIL: {failed} — CCM не вмикати; де шукати — RUNBOOK 2.1"
    return 0, "PASS: кремній ≡ OpenSSL ≡ backend за обома наборами KAT"


def verdict_bme(v: dict[str, int]) -> tuple[int, str]:
    rc = v["g_bme280_post_rc"]
    if not -4 <= rc <= 1:
        return 3, f"rc {rc}: {LEFTOVER}"
    if rc == 1:
        return 3, "POST BME280 не виконувався — плата не дійшла до нього в main()"
    if rc != 0:
        return 1, f"FAIL: rc {rc} ({BME_RC[rc]}) — шина, ключ PB10, адреса, живлення VDD/VDDIO"
    t, p_hpa = v["g_bme280_post_t_centi"] / 100, v["g_bme280_post_p_pa"] / 100
    rh, idx = v["g_bme280_post_rh_q10"] / 1024, v["g_bme280_post_vpd"]
    shown = f"t {t:.2f} °C · P {p_hpa:.1f} гПа · RH {rh:.1f} % · vpd_index {idx}"
    # паспортні діапазони BST-BME280-DS001 §1.1: −40…+85 °C · 300…1100 гПа · 0…100 %RH; індекс 0 = сентинел
    if not (-40 <= t <= 85 and 300 <= p_hpa <= 1100 and 0 <= rh <= 100 and idx >= 1):
        return 1, f"FAIL: значення поза паспортним діапазоном — {shown}"
    if v["g_bme280_bus_errors"] != 0:            # Bme280_Sense повторює замір сам і збій ховає
        return 1, f"FAIL: датчик відповів лише з повтору — шина на межі (дріт, підтяжка, довжина) — {shown}"
    return 0, f"PASS (діапазон): {shown} — звір із кімнатним еталоном"


def self_check() -> int:
    nm = "20000a10 D g_ccm_selftest_failed\n20000a14 D g_sym_selftest_failed\n"
    assert symbol_address(nm, "g_ccm_selftest_failed") == 0x20000A10
    assert symbol_address(nm, "g_ccm") is None
    assert r32_word("0x20000A10 : 00000000", 0x20000A10) == 0
    assert r32_word("20000a14 : FFFFFFFF", 0x20000A14) == -1
    assert r32_word("0x20000A14 : 00000003", 0x20000A10) is None
    assert r32_word("\x1b[39;49m0x20000A10 : \x1b[39;49m\x1b[0m00000002\x1b[0m", 0x20000A10) == 2   # кольори CLI 2.24.0
    assert verdict({"a": 0, "b": 0})[0] == 0
    assert verdict({"a": 0, "b": 2})[0] == 1
    assert verdict({"a": -1, "b": 0})[0] == 3
    for junk in (248645314, -1302659069):       # слова завантажувача CubeProgrammer за адресами глобалів
        assert verdict({"a": junk, "b": 0})[0] == verdict({"a": 0, "b": junk})[0] == 3
    assert verdict({"a": 100, "b": 0})[0] == 1
    assert verdict({"a": 101, "b": 0})[0] == verdict({"a": -2, "b": 0})[0] == 3
    assert sram_survives_reset(0x3FFFF0AA)      # заводське FLASH_OPTR (RM0461 §3.8.7, 02_01 §7)
    assert not sram_survives_reset(0x3DFFF0AA)  # те саме з SRAM_RST = 0
    assert sram_survives_reset(r32_word("0x58004020 : BFFFF0AA", FLASH_OPTR))  # біт 31 → int32 < 0
    ok = {"g_bme280_post_rc": 0, "g_bme280_post_t_centi": 2508, "g_bme280_post_p_pa": 100653,
          "g_bme280_post_rh_q10": 47445, "g_bme280_post_vpd": 80, "g_bme280_bus_errors": 0}
    assert verdict_bme(ok)[0] == 0
    assert verdict_bme({**ok, "g_bme280_post_rc": 1})[0] == 3
    assert verdict_bme({**ok, "g_bme280_post_rc": -2})[0] == 1
    assert verdict_bme({**ok, "g_bme280_bus_errors": 1})[0] == 1
    assert verdict_bme({**ok, "g_bme280_post_rc": -4})[0] == 1
    assert verdict_bme({**ok, "g_bme280_post_rc": 111888})[0] == verdict_bme({**ok, "g_bme280_post_rc": -5})[0] == 3
    assert verdict_bme({**ok, "g_bme280_post_vpd": 0})[0] == 1
    assert verdict_bme({**ok, "g_bme280_post_p_pa": 0})[0] == 1
    print("✅ self-check: парсер nm/-r32 і обидва вердикти")
    return 0


def main() -> int:
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--elf", help="бенч-збірка з -DCCM_SELFTEST, та сама, що прошита")
    p.add_argument("--sn", help="серійник ST-LINK (станція з кількома зондами)")
    p.add_argument("--freq", type=int, help="частота SWD, кГц (STLINK-V3 без неї — 8000; нижча — для довгих дротів)")
    p.add_argument("--nm", default="arm-none-eabi-nm")
    p.add_argument("--bme", action="store_true", help="POST BME280 (HW.32) замість крипто-KAT")
    p.add_argument("--plan", action="store_true")
    p.add_argument("--self-check", action="store_true")
    args = p.parse_args()
    if args.freq is not None and args.freq <= 0:
        p.error("--freq: додатне число кГц")

    if args.self_check:
        return self_check()
    if args.plan or not args.elf:
        print(PLAN)
        return 0 if args.plan else 2

    try:
        nm_run = subprocess.run([args.nm, args.elf], capture_output=True, text=True)
    except OSError as e:
        print(f"❌ {args.nm} не запустився ({e.strerror}) — ARM-тулчейн у PATH (RUNBOOK §0, «Preflight ноутбука») або --nm <шлях>")
        return 2
    if nm_run.returncode != 0:
        print(f"❌ {args.nm} не прочитав {args.elf} (exit {nm_run.returncode}) — шлях до .elf відносно поточного каталогу:\n{nm_run.stderr[-300:]}")
        return 2
    nm_out = nm_run.stdout
    connect = (["-c", "port=SWD", "mode=UR"] + ([f"sn={args.sn}"] if args.sn else [])
               + ([f"freq={args.freq}"] if args.freq is not None else []))
    names, flag = (BME_SYMBOLS, "-DBME280_SELFTEST") if args.bme else (SYMBOLS, "-DCCM_SELFTEST")
    addrs: dict[str, int] = {}
    for name in names:
        addr = symbol_address(nm_out, name)
        if addr is None:
            print(f"❌ {name} немає в {args.elf} — збірка без {flag}; на LoRa-E5 mini POST несе "
                  "лише образ-самотест soldier_lora_e5_selftest, а логер soldier_lora_e5 — ні "
                  f"(RUNBOOK {'2.2б' if args.bme else '2.1'})")
            return 3
        addrs[name] = addr
    reads = [arg for addr in (FLASH_OPTR, *addrs.values()) for arg in ("-r32", f"0x{addr:08X}", "4")]
    try:
        run = subprocess.run([PROGRAMMER, *connect, *reads], capture_output=True, text=True)
    except OSError as e:
        print(f"❌ {PROGRAMMER} не запустився ({e.strerror}) — STM32_PROGRAMMER_CLI=<шлях до самого файлу CLI> або CLI у PATH "
              "(RUNBOOK §0, «Preflight ноутбука»)")
        return 2
    if run.returncode != 0:
        print(f"❌ CLI не підключився (exit {run.returncode}) — зонд, NRST джиґа, живлення, частота SWD (--freq):\n{run.stdout[-300:]}")
        return 2
    out = run.stdout
    optr = r32_word(out, FLASH_OPTR)
    if optr is None:
        print(f"❌ вивід -r32 для FLASH_OPTR не розпарсився — звір формат CLI (RUNBOOK 1.3):\n{out[-300:]}")
        return 2
    if not sram_survives_reset(optr):
        print(f"❌ вердикту немає: SRAM_RST = 0 (FLASH_OPTR = 0x{optr & 0xFFFFFFFF:08X}) — скид під mode=UR "
              "стер SRAM1+2, тож глобали несуть стирання, а не результат POST "
              f"({'нулі дали б хибний FAIL' if args.bme else 'нуль і є код PASS'}). "
              "Спершу SRAM_RST=1, тоді POR і дати платі завантажитись (RUNBOOK 1.2), і повторити")
        return 3
    values: dict[str, int] = {}
    for name, addr in addrs.items():
        value = r32_word(out, addr)
        if value is None:
            print(f"❌ вивід -r32 для {name} не розпарсився — звір формат CLI (RUNBOOK 1.3):\n{out[-300:]}")
            return 2
        values[name] = value

    code, text = verdict_bme(values) if args.bme else verdict(values)
    print(("✅ " if code == 0 else "❌ ") + text)
    return code


if __name__ == "__main__":
    sys.exit(main())
