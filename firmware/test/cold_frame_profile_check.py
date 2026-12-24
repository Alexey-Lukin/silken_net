#!/usr/bin/env python3
# SPDX-License-Identifier: AGPL-3.0-or-later
"""cold_frame_profile_check.py — суха репетиція scripts/bench/09_cold_frame_profile.py без плати (HW.57).

Підміняє machine · onewire · ds18x20 і годинник MicroPython заглушками й перевіряє: порядок пінів
імпульсу (TX → RX → нуль), тривалості кадру й хвоста, сторож, вимкнення при винятку посеред кадру,
відмову до кадру, коли з двох термощупів не відповів хоч один, відмову на невідомій амплітуді й стелю
калібрування. Рівні струму, фронт і таймінги кремнію судить
стенд (docs/protocols/hardware/cold_frame_bench_sheet.md §3, крок 1), не ця перевірка.

    python3 cold_frame_profile_check.py ../scripts/bench/09_cold_frame_profile.py
"""

import contextlib
import importlib.util
import io
import sys
import types

STEP_US = 50  # кожне читання ticks_us просуває фальшивий годинник
# Свідки присуду, НЕЗАЛЕЖНІ від сталих скрипта: перевірка, що читала б cf.TX_US, не бачила б хибної
# сталої за побудовою (мутація «кадр на 1 мс коротший» пройшла б зеленою). Дім чисел — 01_03 §4 ⊕
# «Стенд холодного першого кадру»: 226.3 мс (`ruby tools/firmware/lora_airtime.rb pl=30`) і хвіст 0.6 с.
VERDICT_TX_US = 226300
VERDICT_RX_US = 600000
WDT_CEIL_MS = 8000  # консервативно нижче межі сторожа rp2 (≈ 8.3 с); кадр і хвіст мусять у нього влазити
HOLD_CEIL_S = 120  # стеля статичного рівня калібрування — аркуш §3 крок 1, незалежно від сталої скрипта
PIN_COST_US = 10  # ціна одного конструктора Pin(): без неї сходинка трьох Pin() на фронті була б невидима
SIO_OUT_SET, SIO_OE_SET, SIO_OE_CLR = 0xD0000014, 0xD0000024, 0xD0000028  # паспорт RP2040, IOPORT


class Clock:
    def __init__(self):
        self.us = 0
        self.calls = 0
        self.fail_after = None

    def ticks_us(self):
        self.calls += 1
        if self.fail_after is not None and self.calls > self.fail_after:
            raise RuntimeError("імітоване зависання посеред кадру")
        self.us += STEP_US
        return self.us


CLOCK = Clock()
EVENTS = []  # (мкс, пін, стан): стан ∈ {"hiz", "out0", "out1"}
WDTS = []


class Sio:
    """Засувки OUT і OE RP2040: подія на пін лише тоді, коли змінюється його вихід."""

    def __init__(self):
        self.out = 0
        self.oe = 0
        self.sio = 0  # FUNCSEL = SIO: після скиду функція NULL, OE пад не веде — пін Hi-Z
        self.writes = []  # (мкс, адреса, значення) — для перевірки «фронт одним записом»

    def state(self, n, oe=None, out=None):
        oe = self.oe if oe is None else oe
        out = self.out if out is None else out
        b = 1 << n
        if not (self.sio & b and oe & b):
            return "hiz"
        return "out1" if out & b else "out0"

    def _emit(self, before_oe, before_out):
        for n in range(30):
            was = self.state(n, before_oe, before_out)
            now = self.state(n)
            if was != now:
                EVENTS.append((CLOCK.us, n, now))

    def __setitem__(self, addr, val):
        self.writes.append((CLOCK.us, addr, val))
        oe, out = self.oe, self.out
        if addr == SIO_OUT_SET:
            self.out |= val
        elif addr == SIO_OE_SET:
            self.oe |= val
        elif addr == SIO_OE_CLR:
            self.oe &= ~val
        else:
            raise AssertionError(f"запис за чужою адресою 0x{addr:08x}")
        self._emit(oe, out)


SIO = Sio()


class Pin:
    IN, OUT = 0, 1

    def __init__(self, n, mode=None, pull=None, value=None):
        self.n = n
        CLOCK.us += PIN_COST_US
        if mode not in (Pin.IN, Pin.OUT):
            return  # Pin(PIN_OW) для 1-Wire — шина, не гілка
        b = 1 << n
        was = [SIO.state(k) for k in range(30)]
        SIO.sio |= b
        if mode == Pin.IN:
            SIO.oe &= ~b
        else:
            SIO.oe |= b
            SIO.out = (SIO.out | b) if value else (SIO.out & ~b)
        for k in range(30):
            if SIO.state(k) != was[k]:
                EVENTS.append((CLOCK.us, k, SIO.state(k)))

    def value(self, v):
        oe, out = SIO.oe, SIO.out
        b = 1 << self.n
        SIO.out = (SIO.out | b) if v else (SIO.out & ~b)
        SIO._emit(oe, out)


class WDT:
    def __init__(self, *, timeout):  # на rp2 перший позиційний — id, тож timeout лише ключем
        self.timeout = timeout
        self.feeds = 0
        WDTS.append(self)

    def feed(self):
        self.feeds += 1


PROBES = [(bytes([0x28, 1, 2, 3, 4, 5, 6, 0xA1]), -18.25), (bytes([0x28, 9, 8, 7, 6, 5, 4, 0xB2]), -17.5)]
BUS = list(PROBES)  # хто відповідає на шині зараз; випадки «щуп відпав» підміняють вміст


class DS18X20:
    def __init__(self, ow):
        pass

    def scan(self):
        return [rom for rom, _ in BUS]

    def convert_temp(self):
        pass

    def read_temp(self, rom):
        return dict(BUS)[rom]


def _sleep(s):
    CLOCK.us += int(s * 1_000_000)


def _sleep_ms(ms):
    CLOCK.us += int(ms * 1000)


def load(path, board="Raspberry Pi Pico with RP2040"):
    fake_time = types.SimpleNamespace(
        ticks_us=CLOCK.ticks_us,
        ticks_diff=lambda a, b: a - b,
        sleep=_sleep,
        sleep_ms=_sleep_ms,
    )
    stubs = {
        "machine": types.SimpleNamespace(Pin=Pin, WDT=WDT, mem32=SIO),
        "gc": types.SimpleNamespace(collect=lambda: None),
        "onewire": types.SimpleNamespace(OneWire=lambda pin: object()),
        "ds18x20": types.SimpleNamespace(DS18X20=DS18X20),
        "time": fake_time,
    }
    # machine · onewire · ds18x20 у CPython не існують, тож їхні заглушки лишаються в sys.modules:
    # скрипт імпортує ds18x20 ліниво, усередині temps(); повертається лише справжній time.
    real = {k: sys.modules.get(k) for k in ("time", "os", "gc")}
    sys.modules.update(stubs)
    sys.modules["os"] = types.SimpleNamespace(uname=lambda: types.SimpleNamespace(machine=board))
    try:
        spec = importlib.util.spec_from_file_location("cold_frame", path)
        mod = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(mod)
    finally:
        sys.modules.update(real)
    return mod


FAILS = []
CHECKS = [0]


def check(cond, what):
    CHECKS[0] += 1
    if not cond:
        FAILS.append(what)


def state_after(events, pin):
    st = "hiz"  # після скиду пад — вхід: подій ще немає
    for _, n, s in events:
        if n == pin:
            st = s
    return st


def first(events, pred):
    for i, e in enumerate(events):
        if pred(e):
            return i, e
    return None, None


def check_pulse(cf, amp):
    mark = len(EVENTS)
    out = io.StringIO()
    with contextlib.redirect_stdout(out):
        cf.pulse(amp)
    ev = EVENTS[mark:]
    branches = (cf.PIN_RX, cf.PIN_TX43, cf.PIN_TX53)
    tx_pins = cf.LEVELS[cf.TX_LEVEL[amp]]
    # фронт кадру: останній із пінів рівня TX стає HIGH
    ons = [first(ev, lambda e, p=p: e[1] == p and e[2] == "out1")[0] for p in tx_pins]
    if None in ons:
        check(False, f"{amp} мА: не всі гілки рівня TX піднялись")
        return
    on_idx = max(ons)
    t_on = ev[on_idx][0]
    check(
        len({ev[i][0] for i in ons}) == 1,
        f"{amp} мА: фронт одним записом (гілки рівня TX увімкнулись в одну мить)",
    )
    tx_mask = sum(1 << p for p in tx_pins)
    front = [w for w in SIO.writes if w[0] == t_on and w[1] == SIO_OE_SET]
    check(
        len(front) == 1 and front[0][2] & tx_mask == tx_mask,
        f"{amp} мА: рівно один запис OE_SET на фронті з усіма гілками рівня",
    )
    sync_idx, sync_ev = first(ev, lambda e: e[1] == cf.PIN_SYNC and e[2] == "out1")
    check(sync_ev is not None and sync_idx > on_idx, f"{amp} мА: SYNC піднявся після фронту кадру")
    # перехід TX → RX: перша гілка поза RX іде в hiz, RX лишається HIGH
    extra = [p for p in tx_pins if p != cf.PIN_RX]
    rx_idx, rx_ev = first(ev[on_idx + 1 :], lambda e: e[1] in extra and e[2] == "hiz")
    check(rx_ev is not None, f"{amp} мА: гілки TX відпущено")
    if rx_ev is None:
        return
    t_rx = rx_ev[0]
    rx_state = state_after(ev[: on_idx + 1 + rx_idx + 1], cf.PIN_RX)
    check(rx_state == "out1", f"{amp} мА: RX тримається на хвості")
    # нуль: RX іде в hiz, SYNC у 0
    _, off_ev = first(ev[on_idx + 1 + rx_idx + 1 :], lambda e: e[1] == cf.PIN_RX and e[2] == "hiz")
    check(off_ev is not None, f"{amp} мА: RX відпущено наприкінці хвоста")
    if off_ev is None:
        return
    t_off = off_ev[0]
    tx = t_rx - t_on
    rx = t_off - t_rx
    check(VERDICT_TX_US <= tx < VERDICT_TX_US + 20 * STEP_US, f"{amp} мА: кадр {tx} мкс проти присуду {VERDICT_TX_US}")
    check(VERDICT_RX_US <= rx < VERDICT_RX_US + 20 * STEP_US, f"{amp} мА: хвіст {rx} мкс проти присуду {VERDICT_RX_US}")
    for p in branches:
        check(state_after(EVENTS, p) == "hiz", f"{amp} мА: гілка GP{p} наприкінці у високому імпедансі")
    check(state_after(EVENTS, cf.PIN_SYNC) == "out0", f"{amp} мА: SYNC наприкінці 0")
    if amp == 43:
        check(
            not any(n == cf.PIN_TX53 and s == "out1" for _, n, s in ev),
            "43 мА: гілка TX53 не піднімалась",
        )
    w = WDTS[-1]
    check(
        (VERDICT_TX_US + VERDICT_RX_US) // 1000 < w.timeout <= WDT_CEIL_MS and w.feeds >= 2,
        f"{amp} мА: сторож {w.timeout} мс, годувань {w.feeds}",
    )
    line = out.getvalue().strip()
    check(line.startswith(f"#P,{amp},") and line.count("=") == 2, f"{amp} мА: рядок #P — {line!r}")


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        return 2
    # захист: не на RP2040 скрипт мусить відмовити ДО будь-якого запису в регістри
    try:
        load(sys.argv[1], board="Raspberry Pi Pico 2 with RP2350")
        check(False, "RP2350: скрипт не відмовив")
    except RuntimeError:
        pass
    check(not SIO.writes and not EVENTS, "RP2350: відмова до запису в регістри")
    cf = load(sys.argv[1])
    rx, t43, t53 = cf.PIN_RX, cf.PIN_TX43, cf.PIN_TX53
    check(len({rx, t43, t53, cf.PIN_SYNC, cf.PIN_OW}) == 5, "піни різні")
    check(
        {"rx": (rx,), "tx43": (rx, t43), "tx53": (rx, t43, t53)} == cf.LEVELS,
        "склад рівнів: rx ⊂ tx43 ⊂ tx53",
    )
    check(cf.TX_LEVEL == {43: "tx43", 53: "tx53"}, "амплітуди 43 і 53 — свої рівні")
    check(0 < cf.HOLD_MAX_S <= HOLD_CEIL_S, f"стеля калібрування {cf.HOLD_MAX_S} с ≤ {HOLD_CEIL_S}")
    for p in (cf.PIN_RX, cf.PIN_TX43, cf.PIN_TX53):
        check(state_after(EVENTS, p) == "hiz", f"імпорт: гілка GP{p} у високому імпедансі")

    check_pulse(cf, 53)
    check_pulse(cf, 43)

    # зависання посеред кадру: finally мусить відпустити всі гілки
    mark = len(EVENTS)
    CLOCK.fail_after = CLOCK.calls + 5
    try:
        cf.pulse(53)
        check(False, "зависання: виняток не піднявся")
    except RuntimeError:
        pass
    CLOCK.fail_after = None
    ev = EVENTS[mark:]
    check(any(s == "out1" for _, _, s in ev), "зависання: кадр устиг початись")
    for p in (cf.PIN_RX, cf.PIN_TX43, cf.PIN_TX53):
        check(state_after(EVENTS, p) == "hiz", f"зависання: гілка GP{p} відпущена")

    # живий лише один щуп (котрий — байдуже) або щуп віддає стан після скиду: відмова ДО кадру, бо
    # елемент дає один вердиктний імпульс, а без температури він не повторюється
    for what, bus in (
        ("відпав другий щуп", PROBES[:1]),
        ("відпав перший щуп", PROBES[1:]),
        ("щуп віддав 85.00", [PROBES[0], (PROBES[1][0], 85.0)]),
    ):
        mark, wdts = len(EVENTS), len(WDTS)
        BUS[:] = bus
        out = io.StringIO()
        try:
            with contextlib.redirect_stdout(out):
                cf.pulse(53)
            check(False, f"{what}: pulse() не відмовив")
        except RuntimeError:
            pass
        BUS[:] = PROBES
        check(not any(s == "out1" for _, _, s in EVENTS[mark:]), f"{what}: гілки не чіпались — елемент цілий")
        check(len(WDTS) == wdts and "#P" not in out.getvalue(), f"{what}: ні сторожа, ні рядка #P")

    # невідома амплітуда — жодна гілка не піднімається
    mark = len(EVENTS)
    try:
        cf.pulse(50)
        check(False, "амплітуда 50: ValueError не піднявся")
    except ValueError:
        pass
    check(not any(s == "out1" for _, _, s in EVENTS[mark:]), "амплітуда 50: гілки не чіпались")

    # калібрування: рівень тримається й відпускається; стеля й невідомий рівень — відмова
    mark = len(EVENTS)
    cf.hold("tx53", 1)
    ev = EVENTS[mark:]
    check(all(any(n == p and s == "out1" for _, n, s in ev) for p in cf.LEVELS["tx53"]), "hold: усі три гілки піднято")
    check(all(state_after(EVENTS, p) == "hiz" for p in cf.LEVELS["tx53"]), "hold: усі три гілки відпущено")
    for bad in (("tx53", cf.HOLD_MAX_S + 1), ("tx53", 0), ("bogus", 1)):
        try:
            cf.hold(*bad)
            check(False, f"hold{bad!r}: ValueError не піднявся")
        except ValueError:
            pass

    if FAILS:
        for f in FAILS:
            print("✗", f)
        print(f"cold_frame: {len(FAILS)} з {CHECKS[0]} перевірок червоні")
        return 1
    print(f"cold_frame: {CHECKS[0]} перевірок ✓ (послідовність пінів, тривалості, сторож, зависання, відмови)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
