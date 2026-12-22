#!/usr/bin/env ruby
# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [DOC-T.131 · Б3] Строк первинного елемента вузла — формула, на якій стоять роки присудів Б3
# (`01_03 §4` ⊕ «Б3 — напрям живлення» і ⊕ «Б3 «тракт»»). Доти вона жила лише в поданні, а числа — у прозі присуду.
#
# Pure Ruby (no Rails / no bundle). Виклик:
#   ruby tools/firmware/primary_cell_life.rb                       # записи присудів + куди йде заряд + інші прочитання
#   ruby tools/firmware/primary_cell_life.rb interval_min=60 capacity_ah=1.9   # власний випадок (база — тракт Б3)
#   ruby tools/firmware/primary_cell_life.rb --assert              # гейт: модель відтворює роки, надруковані в 01_03 §4
#
# Модель — баланс ЗАРЯДУ, не енергії: за LDO струм з елемента ≈ струм навантаження, тож напруга елемента
# у рахунок не входить, доки він тримає тракт.
#   Кл/рік = сон (МК + радіо + PVD + IQ тракту + витік буфера) + кадри × ціна кадру + саморозряд
#   роки   = ємність / (Кл/рік)
# Ціна кадру (Лоренц · TX · RX-вікно · TCXO) і струм сну STOP2 ЧИТАЮТЬСЯ з `tx_cadence_budget.rb` — він їхній дім.
#
# ⛔ СТЕЛІ, ОГОЛОШЕНІ ВГОЛОС — усе, чого модель не несе, тягне роки ВНИЗ (рух самої ери кадру й сну — в обидва боки,
# останній блок звіту):
#   • ємність — паспортна, за +20 °C і до 2.0 В; мороз (рядки «ємність на морозі» — з графіка очима), пасивації й
#     першого імпульсу після неї немає — їх судить стенд холодного першого кадру (`00_07` HW.57);
#   • саморозряд — «< 1 %/рік зберігання при +20 °C», екстрапольований лінійно на весь строк; літо під радомом більше;
#   • період пробудження — ПРИПУЩЕННЯ: будильника WUT у прошивці ще немає (`00_07` FW.49), і відвантажений код
#     передає на кожному пробудженні;
#   • холостого ядра МК у RX-вікні й датчика дендрометра в ціні кадру немає (перше оголошує сам `tx_cadence_budget.rb`);
#   • стеля строку вузла — кора (`01_04 §5.5`), а не елемент;
#   • `--assert` судить записи присудів, не підставлені параметри, і доводить, що модель відтворює запис, а не що запис
#     правдивий. Ємність, саморозряд, витік, PVD й IQ — з присудів; довжину кадру (30 Б, CCM), RX-вікно й Лоренца присуд
#     не називає — вони з подань Б3 (корпус естафет, `handoff/2026-11-23_b3_power_submission.md`).

SECONDS_PER_YEAR = 365.25 * 86_400
CANON = File.expand_path("../../docs/01_03_EBFC_Enzymatic_Bio_Fuel_Cell.md", __dir__)
CADENCE = File.read(File.expand_path("tx_cadence_budget.rb", __dir__))

def from_cadence(pattern, what) = Float(CADENCE[pattern, 1] || abort("tx_cadence_budget.rb: не знайдено #{what}"))
def cadence(name) = from_cadence(/^\s*#{name}:\s*([\d.]+)/, "параметра #{name}")
def airtime_ms(bytes) = from_cadence(/^\s*\[ "[^"]+", #{bytes}, ([\d.]+),/, "ери #{bytes} Б")

# Ціна кадру в мілікулонах, знята з шини 3.3 В.
def frame_mc(bytes, lorenz: true)
  air = airtime_ms(bytes)
  rx = cadence("t_rx_ms")
  radio = (cadence("i_tx_ma") * air) + (cadence("i_rx_ma") * rx) + (cadence("i_tcxo_ma") * (air + rx))
  (radio / 1000.0) + (lorenz ? cadence("lorenz_mj") / cadence("v_out") : 0.0)
end

# Тракт Б3 (⊕ «Б3 «тракт»», 2026-11-24): LS 14500 → TPS7A02 → STM32WLE5 у STOP2, PVD увімкнено, буфер — кераміка.
TRACT = {
  capacity_ah: 2.6,          # Saft LS 14500, +20 °C, до 2.0 В (умова струму різниться між ревізіями паспорта — 01_03 §4)
  self_discharge_pct: 1.0,   # % ємності на рік, верх «< 1 %»
  i_mcu_na: from_cadence(/\[ "STOP2 \+ RTC[^"]*", ([\d.]+) \]/, "рядка STOP2"),
  i_radio_na: 140.0,         # радіо у warm sleep — DS13105 Rev 12, Табл. 28
  i_pvd_na: 1100.0,          # IDD(BOR_PVD) typ — DS13105 Табл. 35; у Standby зі сплячим радіо PVD не працює (Табл. 8, прим. 5)
  i_tract_na: 25.0,          # IQ TPS7A02 typ
  i_leak_na: 0.0,            # витік буфера: кераміка — наноампери, не рахуємо
  payload_b: 30.0,
  interval_min: 60.0
}.freeze

def charge_c_per_year(p, lorenz: true)
  sleep_na = p[:i_mcu_na] + p[:i_radio_na] + p[:i_pvd_na] + p[:i_tract_na] + p[:i_leak_na]
  { "сон" => sleep_na * 1e-9 * SECONDS_PER_YEAR,
    "кадри" => frame_mc(Integer(p[:payload_b]), lorenz:) / 1000.0 * SECONDS_PER_YEAR / (p[:interval_min] * 60.0),
    "саморозряд" => p[:capacity_ah] * 3600.0 * p[:self_discharge_pct] / 100.0 }
end

def years(p, lorenz: true) = p[:capacity_ah] * 3600.0 / charge_c_per_year(p, lorenz:).values.sum

# Записи присудів: перший рахував витік EDLC 2 мкА, без PVD і без IQ тракту; другий — навпаки; третій — другий із мФ-буфером.
B3 = TRACT.merge(i_pvd_na: 0.0, i_tract_na: 0.0, i_leak_na: 2000.0).freeze
LEAKY = TRACT.merge(i_leak_na: 2000.0).freeze
# [мітка, параметри, інтервал хв, надруковано, уривок 01_03 §4, що його несе]
VERDICTS = [
  [ "Б3, щогодини", B3, 60.0, "33", "при кадрі щогодини — ≈ 33 роки" ],
  [ "Б3, що 15 хв", B3, 15.0, "17", "≈ 33 роки, що 15 хв — ≈ 17 " ],
  [ "тракт, щогодини", TRACT, 60.0, "36", "при кадрі щогодини — ≈ 36 років" ],
  [ "тракт, що 15 хв", TRACT, 15.0, "17.5", "≈ 36 років, що 15 хв — ≈ 17.5" ],
  [ "тракт + мФ-буфер 2 мкА", LEAKY, 60.0, "29", "≈ 2 мкА — строк ≈ 29 років" ]
].freeze

def as_printed(value, like) = format("%.#{like[/\.(\d+)/, 1].to_s.size}f", value)

def assert_verdicts
  canon = File.read(CANON)
  bad = VERDICTS.filter_map do |label, p, min, want, quote|
    got = as_printed(years(p.merge(interval_min: min)), want)
    next "#{label}: модель дає #{got}, присуд друкує #{want}" unless got == want

    "#{label}: уривка «#{quote.strip}» у 01_03 §4 немає — запис рушив, звір модель" unless canon.include?(quote)
  end
  abort("primary_cell_life ✗\n  · #{bad.join("\n  · ")}") unless bad.empty?
  puts "primary_cell_life ✓ — роки присудів Б3 (01_03 §4) відтворено"
end

def custom_case(args)
  custom = args.to_h do |a|
    k, v = a.split("=", 2)
    abort("невідомий параметр: #{k} (є: #{TRACT.keys.join(', ')})") unless v && TRACT.key?(k.to_sym)
    [ k.to_sym, Float(v) ]
  end
  p = TRACT.merge(custom)
  abort("capacity_ah й interval_min мусять бути > 0, струми — не відʼємні") if p[:capacity_ah] <= 0 || p[:interval_min] <= 0 || p.values.any?(&:negative?)
  puts format("%.1f року", years(p))
  charge_c_per_year(p).each { |k, v| puts format("  %-11s %6.1f Кл/рік", k, v) }
end

def report
  puts "Записи присудів Б3 (01_03 §4):"
  VERDICTS.each { |label, p, min, want, _| puts format("  %-26s %5.1f року (надруковано %s)", label, years(p.merge(interval_min: min)), want) }
  puts "\nТракт Б3, кадр 30 Б щогодини — куди йде заряд:"
  charge_c_per_year(TRACT).each { |k, v| puts format("  %-11s %6.1f Кл/рік", k, v) }
  puts "\nТой самий тракт, інші прочитання (роки: щогодини / що 15 хв):"
  [ [ "Лоренца на пристрої немає (CCM-ера, FW.66 (Б))", TRACT, false ],
    [ "ціль сну Standby + SRAM2, без PVD", TRACT.merge(i_mcu_na: 490.0, i_pvd_na: 0.0), true ],
    [ "ємність на морозі 1.9 А·год (−20 °C, графік очима)", TRACT.merge(capacity_ah: 1.9), true ],
    [ "ємність на морозі 1.65 А·год (−40 °C, графік очима)", TRACT.merge(capacity_ah: 1.65), true ] ].each do |label, p, lorenz|
    puts format("  %-54s %4.1f / %4.1f", label, years(p, lorenz:), years(p.merge(interval_min: 15.0), lorenz:))
  end
end

if $PROGRAM_NAME == __FILE__
  if ARGV.delete("--assert")
    abort("--assert судить записи присудів на їхніх входах — параметрів не бере") if ARGV.any?
    assert_verdicts
  elsif ARGV.any? then custom_case(ARGV)
  else
    report
  end
end
