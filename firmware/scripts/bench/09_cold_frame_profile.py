# SPDX-License-Identifier: AGPL-3.0-or-later
"""09_cold_frame_profile.py — [bench:cold-frame] генератор профілю стенда холодного першого кадру (HW.57).

MicroPython на клоні Pico (RP2040), не CPython: плата задає профіль сталого струму без радіо
(⚖️ 2026-12-10 «Профіль, дві амплітуди») через стік на ОП — три GPIO сумуються в напругу
уставки, ОП тримає її на шунті 10 Ом. Схема, калібрування, критерій і порядок сеансу —
docs/protocols/hardware/cold_frame_bench_sheet.md; тут лише профіль, сторож і температура.

Скопіювати на плату як cold_frame.py (mpremote cp 09_cold_frame_profile.py :cold_frame.py), у REPL:
    import cold_frame as cf
    cf.hold("rx", 120)  # калібрування: стільки секунд (без числа — 60; понад HOLD_MAX_S — ValueError; Ctrl-C — теж off)
    cf.temps()          # [(ROM, °C), …] обох DS18B20 — запиши, котрий ROM на якому елементі
    cf.pulse(53)        # крок 1 дерева аркуша; cf.pulse(43) — крок 2
Після pulse() плата перезавантажується сторожовим таймером за ≈ 2 с — штатно: зависання з піном
у HIGH скидає її, а скид повертає піни у високий імпеданс, і стік стає на нуль (дільник уставки).
REPL при цьому обривається — перепідключитись і знову `import cold_frame as cf`; hold() у ці 2 с не
запускати. hold() сторожа не має — лише без елемента. Якщо з двох DS18B20 не відповів хоч один або
віддав 85.00 (стан після скиду — вимір не відбувся), pulse() падає ДО кадру: елемент лишається
невикористаним. Скрипт — лише для RP2040: пише в регістри SIO.

Суха репетиція послідовності пінів без плати: `make -C firmware/test cold_frame`
(firmware/test/cold_frame_profile_check.py — заглушки machine/onewire/ds18x20 і фальшивий годинник).
"""

import gc
import os
import time

from machine import WDT, Pin, mem32

if "RP2040" not in os.uname().machine:
    raise RuntimeError("лише RP2040: адреси SIO нижче — з паспорта RP2040")

PIN_RX = 2  # GP2 — гілка RX (16.6 мА); піни — [вибір] аркуша §2
PIN_TX43 = 3  # GP3 — разом із RX дає 43 мА
PIN_TX53 = 4  # GP4 — разом із RX і TX43 дає 53 мА
PIN_SYNC = 5  # GP5 — тригер осцилографа: HIGH від фронту кадру до кінця хвоста
PIN_OW = 6  # GP6 — шина 1-Wire обох DS18B20 (4.7 кОм до 3V3)
PROBES = 2  # термощупів на шині — по одному на елемент трактів А і Б

TX_US = 226300  # ефір 30-Б кадру (`ruby tools/firmware/lora_airtime.rb pl=30`, присуд 2026-12-10)
RX_US = 600000  # RX-хвіст ≈ 16.6 мА × 0.6 с (той самий присуд)
WDT_MS = 2000  # сторож імпульсу: кадр і хвіст ≪ 2 с
HOLD_MAX_S = 120  # стеля статичного рівня калібрування

_BRANCHES = (PIN_RX, PIN_TX43, PIN_TX53)
LEVELS = {
    "rx": (PIN_RX,),
    "tx43": (PIN_RX, PIN_TX43),
    "tx53": (PIN_RX, PIN_TX43, PIN_TX53),
}
TX_LEVEL = {43: "tx43", 53: "tx53"}

# Гілки перемикає ОДИН запис у регістри SIO — паспорт RP2040, «IOPORT Registers»: SIO_BASE
# 0xd0000000, GPIO_OUT_SET +0x014, GPIO_OE_SET +0x024, GPIO_OE_CLR +0x028. Засувка OUT стоїть у 1,
# гілку вмикає лише OE: так фронт кадру — одна шина, без сходинки трьох Pin(), а неактивна гілка —
# високий імпеданс, не LOW (LOW поставив би її резистор паралельно резистору вузла й зсунув рівні,
# на яких калібрували сусідні гілки).
_SIO = 0xD0000000
_OUT_SET = _SIO + 0x014
_OE_SET = _SIO + 0x024
_OE_CLR = _SIO + 0x028


def _mask(pins):
    return sum(1 << n for n in pins)


_ALL = _mask(_BRANCHES)


def _setup():
    for n in _BRANCHES:
        Pin(n, Pin.OUT, value=0)  # FUNCSEL = SIO; LOW на мить лише тягне вузол уставки до нуля
    mem32[_OE_CLR] = _ALL
    mem32[_OUT_SET] = _ALL


def _drive(level):
    on = _mask(LEVELS[level])
    mem32[_OE_SET] = on
    mem32[_OE_CLR] = _ALL & ~on


def off():
    mem32[_OE_CLR] = _ALL
    Pin(PIN_SYNC, Pin.OUT, value=0)


def hold(level, seconds=60):
    """Калібрування: тримати рівень level ("rx" · "tx43" · "tx53") seconds секунд, потім off.

    Сторожа тут немає — лише без елемента (Korad на місці тракту чи елемента, аркуш §3 кроки 1–2).
    """
    if level not in LEVELS:
        raise ValueError("level: rx · tx43 · tx53")
    if not 0 < seconds <= HOLD_MAX_S:
        raise ValueError(f"seconds: 1…{HOLD_MAX_S}")
    try:
        _drive(level)
        time.sleep(seconds)
    finally:
        off()


def temps():
    """[(ROM у hex, °C), …] — усі DS18B20 на шині, у порядку сканування."""
    import ds18x20
    import onewire

    ds = ds18x20.DS18X20(onewire.OneWire(Pin(PIN_OW)))
    roms = ds.scan()
    ds.convert_temp()
    time.sleep_ms(750)
    return [("".join(f"{b:02x}" for b in r), ds.read_temp(r)) for r in roms]


def pulse(amp):
    """Один кадр: TX amp мА × TX_US, далі RX × RX_US, далі нуль. Друкує рядок `#P,…`."""
    if amp not in TX_LEVEL:
        raise ValueError("amp: 43 · 53")
    t = temps()  # до сторожа: перетворення бере 750 мс
    # вердиктний імпульс у елемента один: без обох температур він пропав би, а повторити його не можна
    if len(t) != PROBES or any(c == 85 for _, c in t):
        raise RuntimeError(f"термощупи {t}: треба {PROBES} живі, без 85.0 — кадр не пішов, елемент цілий")
    wdt = WDT(timeout=WDT_MS)
    sync = Pin(PIN_SYNC, Pin.OUT, value=0)
    gc.collect()  # прибирання купи — до кадру, не посеред нього
    try:
        t0 = time.ticks_us()
        _drive(TX_LEVEL[amp])
        sync.value(1)
        while time.ticks_diff(time.ticks_us(), t0) < TX_US:
            pass
        t1 = time.ticks_us()
        _drive("rx")
        wdt.feed()
        while time.ticks_diff(time.ticks_us(), t1) < RX_US:
            pass
        t2 = time.ticks_us()
    finally:
        off()
    wdt.feed()
    cells = ";".join(f"{rom}={c:.2f}" for rom, c in t)
    print(f"#P,{amp},{cells},{time.ticks_diff(t1, t0)},{time.ticks_diff(t2, t1)}")


_setup()
off()
