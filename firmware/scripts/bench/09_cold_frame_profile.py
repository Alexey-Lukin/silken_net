# SPDX-License-Identifier: AGPL-3.0-or-later
"""09_cold_frame_profile.py — [bench:cold-frame] генератор профілю стенда холодного першого кадру (HW.54).

MicroPython на клоні Pico (RP2040), не CPython: плата задає профіль сталого струму без радіо
(⚖️ 2026-12-10 «Профіль, дві амплітуди») через стік на ОП — три GPIO сумуються в напругу
уставки, ОП тримає її на шунті 10 Ом. Схема, калібрування, критерій і порядок сеансу —
docs/protocols/hardware/cold_frame_bench_sheet.md; тут лише профіль, сторож і температура.

Скопіювати на плату як cold_frame.py (mpremote cp 09_cold_frame_profile.py :cold_frame.py), у REPL:
    import cold_frame as cf
    cf.hold("rx")       # калібрування: рівень тримається до HOLD_MAX_S (Ctrl-C — теж off)
    cf.temps()          # [(ROM, °C), …] обох DS18B20 — запиши, котрий ROM на якому елементі
    cf.pulse(53)        # крок 1 дерева аркуша; cf.pulse(43) — крок 2
Після pulse() плата перезавантажується сторожовим таймером — штатно: зависання з піном у HIGH
скидає її, а скид повертає піни у високий імпеданс, і стік стає на нуль (дільник уставки).

Суха репетиція послідовності пінів без плати: `make -C firmware/test cold_frame`
(firmware/test/cold_frame_profile_check.py — заглушки machine/onewire/ds18x20 і фальшивий годинник).
"""

import time

from machine import WDT, Pin

PIN_RX = 2  # GP2 — гілка RX (16.6 мА); піни — [вибір] аркуша §2
PIN_TX43 = 3  # GP3 — разом із RX дає 43 мА
PIN_TX53 = 4  # GP4 — разом із RX і TX43 дає 53 мА
PIN_SYNC = 5  # GP5 — тригер осцилографа: HIGH від фронту кадру до кінця хвоста
PIN_OW = 6  # GP6 — шина 1-Wire обох DS18B20 (4.7 кОм до 3V3)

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


def _hiz(n):
    # Неактивна гілка — високий імпеданс, не LOW: LOW поставив би її резистор паралельно
    # резистору вузла й зсунув рівні, на яких калібрували сусідні гілки.
    Pin(n, Pin.IN, None)


def _drive(level):
    on = LEVELS[level]
    for n in _BRANCHES:
        if n in on:
            Pin(n, Pin.OUT, value=1)
        else:
            _hiz(n)


def off():
    for n in _BRANCHES:
        _hiz(n)
    Pin(PIN_SYNC, Pin.OUT, value=0)


def hold(level, seconds=60):
    """Калібрування: тримати рівень level ("rx" · "tx43" · "tx53") seconds секунд, потім off."""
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
    wdt = WDT(timeout=WDT_MS)
    sync = Pin(PIN_SYNC, Pin.OUT, value=0)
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


off()
