#!/usr/bin/env ruby
# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [HW.9] Бюджет площі плати Солдата — другий прохід: КОРТЬЯРДИ, не корпуси.
# Канон (`02_01 §3.5`) друкує результат і посилається сюди; перелік деталей із
# джерелом кожного числа живе тут, бо сума в прозі не має чим себе перевиміряти.
#
# ⚫ ЧАСТКОВО ЗАПИС з Б2 (`01_03 §4`, ⚖️ founder 2026-11-24). ЖИВЕ: кортьярди сторін і їхня сума — вхід розводки
# (`00_07` HW.9) і кореня контуру, який тепер назве подання кріплення капсули (`00_07` DOC-T.131 «Б2 — подання»);
# відомий недооблік живої частини — член розвʼязки МК (🔗-нога HW.9).
# ЗАПИС: радіальний ланцюг купола (прилив · комір · сокет) стояв на фланці й байонеті, що пішли з Б2; пакет кореня
# (`--package`) знято звуженням HW.9 2026-12-14 — руху кореня не буде, тож кожне «пакетом після осі 3» нижче — запис;
# рефи на `02_02 §4.4` і `01_01 §5.5` ведуть на надгробки (тіла — тег `pre-b2-cut-2026-12-04`); `--assert` пінить
# канон `02_01 §3.5` як дзеркало, а не поточний вузол.
#
# Pure Ruby (no Rails / no bundle). Виклик:
#   ruby tools/firmware/board_area_budget.rb                         # сторони · важелі · потрібний Ø
#   ruby tools/firmware/board_area_budget.rb --booster nn02_224 --edlc fc --diameter 21
#   ruby tools/firmware/board_area_budget.rb --pos19 verdict   # поз. 19 за присудом ⚖️ 2026-09-30 (до кореня не застосовано — пакет кореня, `--package`)
#   ruby tools/firmware/board_area_budget.rb --standoffs m2x8_stop  # стійки між деками без гвинтів — ⚖️ founder 2026-10-05, поз. 25 (член пакета кореня, `--package`)
#   ruby tools/firmware/board_area_budget.rb --assert     # модель ⟷ канон: два якорі + ціль контуру
#
# 🔑 Кортьярд — межа, за яку сусідня деталь не заходить (IPC-7351 nominal). Тож
# сума кортьярдів, більша за корисну площу сторони, означає «не розводиться ЗА
# ЖОДНОГО розведення», і рядок заповнення 100 % нижче є ПІДЛОГОЮ, а не прогнозом.
# Кортьярди типових корпусів — бібліотека KiCad (`kicad-footprints`, генератор за
# IPC-7351 nominal; межі шару F.CrtYd, зчитано 2026-09-29), вендорних — їхні
# креслення; джерело названо в кожному рядку.
#
# ⛔ СТЕЛІ, ОГОЛОШЕНІ ВГОЛОС — усе нижче тягне відповідь лише ВГОРУ:
#   • clearance-зона бустера не рахується: для землі нашого розміру числа немає
#     в жодній прочитаній публікації (`02_01 §5.2`: 40 × 12 для NN03-310,
#     20–60 × 11 для інших деталей) — рахується лише кортьярд самої деталі. З 2026-10-12 є
#     число для найвужчої зони, яку бере тестова плата HW.33 (пади + 1.0 мм — наш вибір, креслення
#     виробника зазору не нормує): сегмент над хордою ≈ 96 мм² для NN02-224 і ≈ 58 мм² для NN02-201
#     (30 % і 18 % диска вартової Ø20.37, на Ø21.87 — 26 % і 16 %; генератор плат друкує мм²). Кортьярд бустера ↓ лежить
#     у ньому цілком, тож неврахованим лишається ≈ 53 і ≈ 32 мм². Чи досить цієї зони, судить вісь 3
#     RF-макета на однодековому проксі (остаточно — зібраний вузол, HW.9), і провал її лише розширить;
#     у суму не додано, бо калькулятор рухає ціль, а ціль рухається пакетом кореня (рух — один, після осі 3, ⚖️ founder 2026-10-13; `--package`, `00_07` HW.9);
#   • стійки між поверхами (`02_01 §5.3`) рахуються лише прочитанням `--standoffs` — член пакета кореня (`--package`),
#     дефолт без них; UART-пади BFU-лоадера (умовні, `00_07` SEC.24) і тест-точки поза SWD не рахуються;
#   • поз. 19 (RF-тракт) — до присуду 2026-09-30 клас без P/N (≈ 11 пасивів); за присудом (⚖️ founder,
#     `02_01 §3.1`: дискретне узгодження AN5457 A.1.7 + SPDT BGS12WN6) рядок рахується поіменно —
#     `POS19["verdict"]` нижче, — але ДЕФОЛТ лишається класовим: рядок присуду зсуває ціль контуру вище
#     застосованого кореня Ø29.8, а новий рух кореня — пакетом після осі 3 (⚖️ founder 2026-10-13; `--package`, `00_07` HW.9);
#     `--assert` пінить ОБИДВІ цілі як дзеркала канону, `--pos19 verdict` друкує другу;
#   • заповнення 70 / 60 % — наше прочитання щільності ручного розведення, НЕ
#     вимір; друкується, щоб показати чутливість, і вердикту не несе.

require "json"

USABLE_EDGE_MM = 0.3      # відступ міді від краю — `02_01 §3.5`
# Радіальний ланцюг купола, дзеркало `52` §rim_boss_radial_budget (правити в домі):
# стеля плати = Ø радома − 2 × 4.715 (стінка + прилив) − 2 × (стінка коміра + зазор ходу). Зазор ходу тут 0, хоча
# `82` показав, що ненульовий потрібен (02_02 §4.4) — його рух у ціль іде пакетом кореня (`--package`, `00_07` HW.9).
BOSS_BAND_MM   = 4.715
# 0.2 — канонний SLM-дефолт `slm_min_wall_mm` (01_01 §5.5), керівний із 2026-10-01 на SLM-маршруті:
# `73_collar_wall_inversion` показав, що міцність стінки не задає (зріз кореня вушка тримає 457 Н уже
# на цій підлозі) — ⊕ 2026-10-13: на номіналі стиску; на верху вікна для кільця, що не релаксує, `88` просить більше,
# і це умовний член пакета кореня (⚖️ founder 2026-10-13, `02_02 §4.4`) — `--package` друкує його окремо. На CNC-маршруті стінку задає цех (не задано), а вендорська підлога перекриває дефолт [⊕ 2026-11-15: член пакета — `--package` друкує; ⚖️ founder: не рухати корінь без числа вендорів];
# будь-яке з двох понад 0.2 — як і ненульовий зазор ходу коміра — знову відкриває купол. ⚠️ Стеля: вимога ДРЕНАЖУ кишень, яку та сама модель
# зробила обовʼязковою, може зрушити геометрію сокета — тоді й цей рядок (`00_07` HW.33 · `02_02 §4.4`).
# ⊕ 2026-12-21: коміра немає з Б2, ногу коміра (`00_07` HW.33) зрізано 2026-12-19 — член 2 × COLLAR_WALL_MM лишається в
# ланцюзі запису й у пінах `--assert`, а чи лишиться він у вузлі, вирішує подання кріплення капсули (`00_07` DOC-T.131).
COLLAR_WALL_MM = 0.2
# Купол читається з маніфесту CAD, не переписується сюди: ⚖️ founder 2026-09-29 (корінь) відкрив фриз Ø25,
# і з 2026-09-30 Ø купола ВИВЕДЕНО з цілі цього калькулятора (radome.json `dome_diameter_mm`, провенанс —
# `_provenance.json`). Пін нижче тримає коло замкненим: ціль → купол → стеля → заповнення ≤ 70 %.
RADOME_CEM     = JSON.parse(File.read(File.expand_path("../cad/cem/radome.json", __dir__)))
DOME_MM        = RADOME_CEM.fetch("dome_diameter_mm")
CEILING_MM     = DOME_MM - (2 * BOSS_BAND_MM) - (2 * COLLAR_WALL_MM)   # стеля контуру на цьому куполі
FIRST_PASS_CEILING_MM = 15.17   # стеля до кореня (купол Ø25) — якір першого проходу, ІСТОРІЯ
FILL_LEVELS    = [ 1.0, 0.7, 0.6 ].freeze

def rect(w, h) = w * h
def disc(d) = Math::PI / 4 * d * d
C0402 = rect(1.82, 0.92)  # KiCad C_0402_1005Metric
R0402 = rect(1.86, 0.94)  # KiCad R_0402_1005Metric
C0603 = rect(2.96, 1.46)  # KiCad C_0603_1608Metric
SOT23_6 = rect(4.10, 3.40) # KiCad SOT-23-6 — TPS22860 лише DBV: єдиний orderable (TI SLVSD04, addendum 10-11-2025)
# Член пакета кореня, не дефолту: ⚖️ founder 2026-11-08 (`02_01 §3.1`) — pull-down `ON` поз. 21 і 23 (SLVSD04 §9.2.2.2).
TPS22860_ON_PULLDOWNS = 2 * R0402

# Поз. 19 — два прочитання (див. стелі в шапці). За присудом: TX-ланка AN5457 A.1.7 L1·C1·L2·C2·C3·L3·C′·C″·C4 (9),
# VR_PA C9·C10·L6 (3), після ключа C6·C7·L4·C8 (4), RX L5·C11·C12·C13 (4) = 20 × 0402 (опційні C3/C13 — угору) +
# керування ключем R·C на CTRL і C на VDD-гейті ≈ 3 × 0201, тут як 0402 (угору) + SPDT BGS12WN6 PG-TSNP-6 0.7 × 1.1
# з 0.25 на бік (кортьярд корпусу — конвенція бустера вище; KiCad-кортьярда TSNP-6 не зчитано).
POS19 = {
  "class"   => [ "RF-тракт — КЛАС до присуду: ≈ 11 × 0402 + SPDT WSON-6 1.5 × 1.5 (поз. 19)", 11 * C0402 + rect(2.40, 2.04) ],
  "verdict" => [ "RF-тракт за присудом ⚖️ 2026-09-30: 23 × 0402 + BGS12WN6 TSNP-6 0.7 × 1.1 + 0.25/бік (поз. 19)", 23 * C0402 + rect(1.20, 1.60) ]
}.freeze

# Стійки між деками — позитивний упор Z (⚖️ founder 2026-10-05, `02_01 §3.4` поз. 24), × 2; форма й P/N — `m2x8_stop`
# (⚖️ founder 2026-10-05, поз. 25 `02_01 §3.1`; паспорти — `docs/protocols/hardware/deck_standoff_shortlist.md`). Кортьярд = пад або торець + 0.25
# на бік: верх Power Deck — кільцевий пад (M2 Ø5.3 · M2.5 Ø6.0), низ RF Deck — торець корпусу (Ø4.35 · Ø5.1),
# верх RF Deck — голова гвинта ISO 7045 (dk 4.0 · 5.0; P/N гвинта не обрано). Отвір під хвостовик іде крізь
# Power Deck на його низ, якого модель не рахує (там проміжок pogo). Дефолт — без стійок: рух цілі — пакетом кореня (`--package`).
STANDOFFS = {
  "none"   => [ "без стійок (дефолт; член пакета кореня, `00_07` HW.9)", {} ],
  "m2x8"   => [ "стійки Würth WA-SMSI M2 × 8.0 `9774080243R` × 2 (з гвинтами — відкинуто присудом HW.9 2026-10-05)",
                { "Power Deck, верх" => 2 * disc(5.80), "RF Deck, низ" => 2 * disc(4.85), "RF Deck, верх" => 2 * disc(4.50) } ],
  "m2x8_stop" => [ "стійки Würth WA-SMSI M2 × 8.0 `9774080243R` × 2 БЕЗ гвинтів — лише упор (⚖️ founder 2026-10-05, HW.9)",
                   { "Power Deck, верх" => 2 * disc(5.80), "RF Deck, низ" => 2 * disc(4.85) } ],
  "m25x10" => [ "стійки Würth WA-SMSI M2.5 × 10.0 `9774100151R` × 2 з гвинтами (дельта B2B 10.0: різьбової M2 × 10 у серії немає — каталог Würth, M2 0.5…8 мм)",
                { "Power Deck, верх" => 2 * disc(6.50), "RF Deck, низ" => 2 * disc(5.60), "RF Deck, верх" => 2 * disc(5.50) } ],
  "m25x10_stop" => [ "стійки Würth WA-SMSI M2.5 × 10.0 `9774100151R` × 2 БЕЗ гвинтів — форма присуду під B2B 10.0 (⚖️ founder 2026-10-05, HW.9)",
                     { "Power Deck, верх" => 2 * disc(6.50), "RF Deck, низ" => 2 * disc(5.60) } ]
}.freeze
# ⚖️ founder 2026-09-29 (`02_01 §6`): пʼєзо з Солдата зрізано — поз. 5 (пʼєзо) і поз. 6 (кламп BAT54S
# + DNP-поріг перед EXTI) на платі немає. Бустер носія не має (поз. 4), а контур креслять під ОБВІДНУ
# обох кандидатів — більший NN02-224 (⚖️ делеговано 2026-09-29, `00_07` HW.33; врізка `02_01 §3.5`):
# тож дефолт нижче — рішення присуду, а не CLI (in-silico §Critical Rules #9), а сусідній кандидат
# друкується поруч рядком `бустер — теж вхід цілі`.
BOOSTER = { # поз. 4 — корпус + 0.25 на бік; дві родини, що габаритно влазять (`02_01 §5.2`)
  "nn02_201" => [ "Ignion NN02-201 7.0 × 3.0", rect(7.50, 3.50) ],
  "nn02_224" => [ "Ignion NN02-224 12.0 × 3.0", rect(12.50, 3.50) ]
}.freeze
# ⚖️ founder 2026-09-29 (02_03 §12.1): обрано `kr` з автоматизованою пайкою виводів; `fc` ВІДХИЛЕНО, але
# лишається — його рядок і є доказом, на якому стоїть відмова (квадратна основа → геометрична ціль).
EDLC = { # поз. 3 — [назва, низ RF Deck, пади на верху RF Deck]
  # Диск Ø11.5 + 0.25 на бік, виводи до W1 12.4, отвори Ø1.10 + кільце 0.35 (Eaton TD 4327).
  "kr" => [ "EDLC Eaton KR-5R5H474-R, горизонтальний THT, reflow заборонено", disc(12.0) + (2 * rect(1.30, 0.45)), 2 * disc(2.30) ],
  # Основа 16.3 × 16.3 + 0.25 на бік; H 9.5 — лише за B2B 10 (KEMET S6011_FC, 2026-02-13).
  "fc" => [ "EDLC KEMET FC0H474ZFTBR32-SS, SMD лише reflow, −40…+85 °C, H 9.5 — лише за B2B 10", rect(16.80, 16.80), 0.0 ]
}.freeze
B2B = { # поз. 12 — Samtec FW-D-SM Rev D: розмах падів 6.86, контур 6.35 · CLP-1XX-D Rev W: корпус 6.78 × 3.05, пади 4.70
  header: rect(6.85, 7.36),
  socket: rect(7.28, 5.20)
}.freeze

def parts(booster:, rigid_flex:, edlc: "kr", pos19: "class", standoffs: "none")
  power = [
    [ "BQ25570 VQFN-20 3.5 × 3.5 (поз. 2; KiCad QFN-20-1EP_3.5x3.5mm)", rect(4.76, 4.76) ],
    [ "L1 22 µH Coilcraft LPS4018-223MRC (поз. 15, ⚖️ 2026-10-05; land pattern 4.40 × 3.89 + 0.25/бік)", rect(4.90, 4.40) ],
    [ "L2 10 µH Würth 74479889310 (поз. 15, ⚖️ 2026-10-05; проксі KiCad L_1008_2520Metric ≥ його 3.7 × 2.7)", rect(3.90, 2.70) ],
    [ "буфер 47 µF 1210 (поз. 9)", rect(4.60, 3.20) ],
    [ "CIN · CSTOR 4.7 µF 0603 × 2 (SLUSBH2G §8.2: мінімум)", 2 * C0603 ],
    [ "CREF 10 nF · CBYP 0.01 µF 0402 × 2 (SLUSBH2G §8.2)", 2 * C0402 ],
    [ "дільники 0402 × 9 (поз. 10; `02_03 §5`)", 9 * R0402 ],
    [ "OVP: TLV840 SOT-23-5 + DMN2990UFA (проксі SOT-1123) + 0402 × 2 (поз. 14)", rect(4.10, 3.40) + rect(1.70, 1.10) + 2 * R0402 ]
  ]
  rf_bottom = [ [ EDLC.fetch(edlc)[0] + " (поз. 3)", EDLC.fetch(edlc)[1] ] ]
  unless rigid_flex
    power << [ "B2B header Samtec FW-SM 2 × 5 (поз. 12)", B2B[:header] ]
    rf_bottom << [ "B2B socket Samtec CLP 2 × 5 (поз. 12)", B2B[:socket] ]
  end
  rf_top = [
    [ "STM32WLE5CC UFQFPN48 (поз. 1; KiCad QFN-48-1EP_7x7mm)", rect(8.26, 8.26) ],
    [ "розвʼязка DS13105 Rev 12 рис. 14: 0402 × 3 + 0603 × 2", 3 * C0402 + 2 * C0603 ],
    [ "TCXO NT2016SF (поз. 16; проксі Crystal_SMD_2016-4Pin) + 0402 × 3", rect(3.00, 2.60) + 3 * C0402 ],
    [ "LSE-кварц Abracon ABS06-107-32.768kHz-T (поз. 17, ⚖️ клас 2026-10-05 · P/N 2026-10-06; 2.0 × 1.2, клас 2012) + 0402 × 2", rect(3.00, 2.20) + 2 * C0402 ],
    [ "SMPS MLZ2012M150W 0805 + 470 nF 0603 (поз. 18)", rect(3.50, 1.70) + C0603 ],
    POS19.fetch(pos19),
    [ BOOSTER.fetch(booster)[0] + " + узгоджувальна ланка 0402 × 3 (поз. 4; П — розкладці треба ≥ 4 місця, пакет HW.9)", BOOSTER.fetch(booster)[1] + 3 * C0402 ],
    [ "BME280 LGA-8 2.5 × 2.5 + 0402 × 2 (поз. 20)", rect(2.82, 3.08) + 2 * C0402 ],
    [ "ключ BME280 TPS22860 SOT-23-6 (поз. 21)", SOT23_6 ],
    [ "SE05x DNP (проксі QFN-20 3 × 3) + 0402 × 3 (поз. 13)", rect(4.26, 4.26) + 3 * C0402 ],
    [ "ключ Vcap-sense TPS22860 SOT-23-6 + 0402 × 2 (поз. 23)", SOT23_6 + 2 * R0402 ],
    [ "SWD-пади × 5, Ø1.0 (⚖️ 2026-09-27: на всіх платах серії)", 5 * rect(1.50, 1.50) ],
    # Кишеня вента (⚖️ founder 2026-09-29, `02_01 §3.4`; геометрія в radome.json з 2026-09-30, `00_07` HW.32): камера
    # сідає на плату довкола BME280 — її стінка є землею прокладки, тож відбиток корпусу (отвір + 2 × стінка)
    # мінус кортьярд сенсора, який уже стоїть рядком вище. Саму прокладку жоден BOM ще не несе.
    [ "кишеня BME280 — земля прокладки за кортьярдом сенсора (HW.32; radome.json pocket_*)",
      rect(RADOME_CEM.fetch("pocket_opening_width_mm") + (2 * RADOME_CEM.fetch("pocket_wall_mm")),
           RADOME_CEM.fetch("pocket_opening_depth_mm") + (2 * RADOME_CEM.fetch("pocket_wall_mm"))) - rect(2.82, 3.08) ]
  ]
  rf_top << [ "пади THT-виводів EDLC × 2 (поз. 3)", EDLC.fetch(edlc)[2] ] if EDLC.fetch(edlc)[2].positive?
  sides = { "Power Deck, верх" => power, "RF Deck, низ" => rf_bottom, "RF Deck, верх" => rf_top }
  label, areas = STANDOFFS.fetch(standoffs)
  areas.each { |side, area| sides.fetch(side) << [ label, area ] }
  sides
end

def usable(d) = disc(d - (2 * USABLE_EDGE_MM))
def diameter_for(area) = (2 * Math.sqrt(area / Math::PI)) + (2 * USABLE_EDGE_MM)
def radome_for(board_d) = board_d + (2 * BOSS_BAND_MM) + (2 * COLLAR_WALL_MM)
def sums(sides) = sides.transform_values { |rows| rows.sum { |_, a| a } }

def report_sides(sides, diameter)
  u = usable(diameter)
  sums(sides).each do |side, total|
    puts format("  %-18s %7.1f мм² із %.1f → %4.0f %%", side, total, u, 100 * total / u)
  end
  total = sums(sides).values.sum
  puts format("  %-18s %7.1f мм² із %.1f → %4.0f %%", "усі три сторони", total, 3 * u, 100 * total / (3 * u))
end

def required(sides)
  s = sums(sides)
  FILL_LEVELS.map do |fill|
    bind = diameter_for(s.values.max / fill)
    even = diameter_for(s.values.sum / 3 / fill)
    format("заповнення %3.0f %%: без перенесення між сторонами Ø%.1f · з вільним перенесенням Ø%.1f (радом ≈ Ø%.1f)",
           100 * fill, bind, even, radome_for(even))
  end
end

# Геометрична підлога низу RF Deck (in-silico §Critical Rules #11: деталь судиться на КОЖНІЙ осі
# оболонки). EDLC і сокет B2B стоять на ОДНІЙ стороні, і сума площ цього не бачить: квадрат основи FC
# потребує кола з його діагоналлю, а сокет — сегмента біля краю EDLC. Центр EDLC зсувається від центру
# плати на s, сокет прикладено з протилежного боку; s підбирається. Фаски основи FC вендор не нормує
# (креслення S6011_FC: фаски на двох кутах без розміру), тож квадрат — повний, тобто верхня межа.
EDLC_SHAPE = { "kr" => [ :disc, 6.0, 6.45 ],     # Ø12.0 з кортьярдом, виводи до W1 12.4 + 0.5
               "fc" => [ :square, 8.4, 8.4 ] }.freeze # основа 16.3 × 16.3 + 0.25 на бік
SOCKET_EXTENT = [ 5.20, 3.64 ].freeze            # CLP з кортьярдом: радіально · половина вздовж краю

def geometric_floor(edlc, socket:)
  kind, half, reach = EDLC_SHAPE.fetch(edlc)
  radius = (0..6000).map do |i|
    s = i / 1000.0
    pts = kind == :disc ? [ [ -s - half, 0.0 ], [ -s, reach ] ] : [ [ -s - half, half ], [ -s + half, half ] ]
    pts << [ -s + half + SOCKET_EXTENT[0], SOCKET_EXTENT[1] ] if socket
    pts.map { |x, y| Math.hypot(x, y) }.max
  end.min
  (2 * radius) + (2 * USABLE_EDGE_MM)
end

# Ціль контуру = більше з двох осей: площа за 70 % заповнення (рівномірно по трьох сторонах) ·
# геометрична підлога. ⚠️ Бустер — теж її вхід: носія немає (поз. 4), тож ціль береться під обвідну.
def target_for(booster:, edlc:, rigid_flex:, pos19: "class", standoffs: "none")
  area = diameter_for(sums(parts(booster:, edlc:, rigid_flex:, pos19:, standoffs:)).values.sum / 3 / 0.7)
  [ area, geometric_floor(edlc, socket: !rigid_flex) ]
end

# Самоперевірка. Якорі — числа, яких модель не вигадувала: корисна площа першого проходу (історія) і
# купол CAD, ВИВЕДЕНИЙ з цілі цього калькулятора (radome.json). Решта — не якорі, а ДЗЕРКАЛА: канон
# цитує вихід моделі, тож пін ловить дрейф канону від моделі, але не помилку самої моделі.
# 🔑 Пін «купол ≥ радом під ціль» замикає коло: новий рядок BOM тягне ціль угору → купол у CAD
# відстає → пін червоніє, доки корінь не рухнуть знову або не приймуть заповнення понад 70 %.
if __FILE__ == $PROGRAM_NAME && ARGV == [ "--assert" ] # CLI лише при прямому запуску: `require_relative` (`standoff_layout_fit.rb`) бере константи й геометрію
  near = ->(value, canon) { (value - canon).abs < 0.05 }
  target = ->(booster, rigid) { target_for(booster:, edlc: "kr", rigid_flex: rigid).max }
  fill_on_ceiling = sums(parts(booster: "nn02_224", edlc: "kr", rigid_flex: false)).values.sum / (3 * usable(CEILING_MM))
  # ⚫ З Б2 ці піни тримають ЗАПИС канону `02_01 §3.5` (дзеркала, не поточний вузол): ланцюг «ціль → купол» стояв на
  # фланці й байонеті, «умовний член пакета» — на пакеті кореня, знятому 2026-12-14; переглядає їх подання кріплення
  # капсули (`00_07` DOC-T.131), і доти вони мусять лишатися зеленими як дзеркала.
  checks = {
    "корисна площа на Ø15.17 = 166.7 мм² (`02_01 §3.5`, перший прохід — стеля до кореня, історія)" => near.(usable(FIRST_PASS_CEILING_MM), 166.7),
    "стеля Ø15.17 ⟷ радом Ø25 до кореня (`52` §rim_boss_radial_budget, історія)" => (radome_for(FIRST_PASS_CEILING_MM) - 25.0).abs < 1e-9,
    "ціль kr · nn02_224 (обвідна бустерів ⚖️ HW.33, з кільцем кишені HW.32): пара B2B Ø20.0, rigid-flex Ø18.5 (`02_01 §3.5`)" =>
      near.(target.("nn02_224", false), 19.97) && near.(target.("nn02_224", true), 18.54),
    "сусідній кандидат, kr · nn02_201: пара B2B Ø19.7, rigid-flex Ø18.2 (`02_01 §3.5`, ціна обвідної)" =>
      near.(target.("nn02_201", false), 19.70) && near.(target.("nn02_201", true), 18.24),
    "купол radome.json Ø#{DOME_MM} ≥ радом під ціль (пара B2B) у межах 0.05 — ціль → купол замкнено (`02_01 §3.5`, 2026-09-30)" =>
      radome_for(target.("nn02_224", false)) - DOME_MM <= 0.05,
    format("заповнення трьох сторін на стелі цього купола (Ø%.2f) ≤ 70 %% + округлення купола до 0.1", CEILING_MM) =>
      fill_on_ceiling <= 0.705,
    # Друге прочитання поз. 19 — дзеркало канону, НЕ якір: ціль за присудом стоїть над куполом навмисно (рух кореня — пакетом після осі 3).
    "поз. 19 за присудом ⚖️ 2026-09-30 (пакет HW.9): +17.1 мм², ціль пари B2B Ø20.24, rigid-flex Ø18.82 (`02_01 §3.5`)" =>
      near.(POS19["verdict"][1] - POS19["class"][1], 17.1) &&
      near.(target_for(booster: "nn02_224", edlc: "kr", rigid_flex: false, pos19: "verdict").max, 20.24) &&
      near.(target_for(booster: "nn02_224", edlc: "kr", rigid_flex: true, pos19: "verdict").max, 18.82),
    "умовний член пакета — стінка коміра за міцністю з `88` (⚖️ founder 2026-10-13): поле є й стоїть над друкованою підлогою" =>
      JSON.parse(File.read(File.expand_path("../in_silico/cache/mechanical/oring_reaction_band.json", __dir__)))
          .dig("band", "window_top", "collar_wall_strength_asks_mm_ring_never_relaxes").to_f > COLLAR_WALL_MM
  }
  checks.each { |name, ok| puts "#{ok ? 'OK  ' : 'FAIL'} #{name}" }
  exit(checks.values.all? ? 0 : 1)
end

# Пакет кореня (`00_07` HW.9) — ОДИН рух цілі під усі члени, що зсувають її над застосований купол; рух — один, після вердикту
# осі 3 RF-макета (⚖️ founder 2026-10-13); тут лише число, яке той рух візьме. Члени понад дефолт:
#   • поз. 19 за присудом і стійки `m2x8_stop` — рядки вище;
#   • четверте місце узгоджувальної ланки — розкладка вміщає і П, і Т (`02_01 §5.3`);
#   • clearance-сегмент над хордою — геометрія генератора плат осі 3 (`tools/pcb/hw33_rf_axis3_boards`, найвужча зона,
#     ⚖️ founder 2026-10-12): бустер на колі r − 0.5, хорда на 1.0 мм за падами. Сегмент — жорсткий keep-out, тож він
#     ВІДНІМАЄТЬСЯ від корисної площі (його частина всередині корисного кола), а не ділиться на заповнення разом із
#     кортьярдами; посадка бустера (12.2 × 3.2, DS_NN02-224 §2.7) лежить у ньому й окремо не рахується. Площа росте з Ø,
#     тож ціль — нерухома точка. Верх RF Deck — завжди; низ — друге прочитання «наскрізний keep-out», за нашим
#     прочитанням евал-плат (текст DS/UM шарів зони не називає);
#   • зазор ходу коміра — рядки маршрутів `82` (верхня межа design clearance рядка);
#   • pull-down 1 МΩ на `ON` обох ключів TPS22860 (поз. 21 і 23, верх RF Deck; ⚖️ founder 2026-11-08, `02_01 §3.1`) —
#     2 × 0402: дефолт описує застосований корінь, тож ратифікований рядок, що зсуває ціль над куполом, іде сюди.
# Умовні члени дає складальник: пара `R_OC` (+1 × 0402 на верху Power Deck) друкується окремо; keep-out THT-падів EDLC
# під міні-хвилю розміру не має. ⛔ Стелі — усі тягнуть відповідь ВГОРУ, тобто ціль тут НИЖНЯ межа: геометричну підлогу
# низу RF Deck із наскрізним сегментом (EDLC і сокет поза ним) модель не рахує; рівномірне заповнення 70 % розмазує сегмент
# по трьох сторонах — на цілі «лише верх» верх RF Deck разом із сегментом уже понад 100 % корисної, тож це прочитання
# вимагає переносу деталей із верху. ⚠️ Окремо й у ДВА боки: самі 70 % — наше прочитання щільності, а не стеля,
# тож «нижня межа» умовна на ньому.
CLEARANCE_JSON = File.expand_path("../in_silico/cache/mechanical/collar_running_clearance.json", __dir__)
ORING_BAND_JSON = File.expand_path("../in_silico/cache/mechanical/oring_reaction_band.json", __dir__)

# Хорда clearance-сегмента — координата від центру плати Ø d (відʼємна: сегмент лежить за нею, біля краю); бустер на колі
# r − 0.5, хорда на 1.0 мм за падами, як у генераторі плат.
def booster_chord(d)
  r = d / 2.0
  ex, ey, pad_h = 6.1, 1.6, 3.2   # NN02-224: пади 2.2 × 3.2 на кроці 7.8 + 2.2, корпус 12.0 × 3.0 — як у генераторі
  -Math.sqrt(((r - 0.5)**2) - (ex**2)) + ey + (pad_h / 2) + 1.0
end

# Сегмент над хордою на колі радіуса rc.
def booster_segment(d, edge: 0.0)
  chord = booster_chord(d)
  rc = (d / 2.0) - edge
  depth = rc + chord
  (rc * rc * Math.acos((rc - depth) / rc)) - ((rc - depth) * Math.sqrt((2 * rc * depth) - (depth * depth)))
end

# Кортьярди (без бустера — він у сегменті) ÷ 0.7 + сегмент у корисному колі на одній чи двох сторонах ≤ 3 × корисна.
def package_target(rigid_flex:, through:, r_oc: false)
  base = sums(parts(booster: "nn02_224", edlc: "kr", rigid_flex:, pos19: "verdict", standoffs: "m2x8_stop")).values.sum
  fixed = base - BOOSTER["nn02_224"][1] + C0402 + TPS22860_ON_PULLDOWNS + (r_oc ? R0402 : 0.0)
  d = 20.0
  30.times { d = diameter_for(((fixed / 0.7) + (booster_segment(d, edge: USABLE_EDGE_MM) * (through ? 2 : 1))) / 3) }
  [ [ d, geometric_floor("kr", socket: !rigid_flex) ].max, booster_segment(d, edge: USABLE_EDGE_MM) ]
end

return unless __FILE__ == $PROGRAM_NAME # далі — лише CLI

if ARGV == [ "--package" ]
  routes = JSON.parse(File.read(CLEARANCE_JSON)).fetch("routes")
  dome = ->(d, gap) { d + (2 * BOSS_BAND_MM) + (2 * (COLLAR_WALL_MM + gap)) }
  puts "Пакет кореня (00_07 HW.9) — ціль контуру під усі члени; купол radome.json Ø#{DOME_MM}, рух кореня — один, після осі 3 (⚖️ founder 2026-10-13) і з числом мін-стінки коміра від бюро й цеху (⚖️ founder 2026-11-15)"
  puts "  ⚫ ЗАПИС: пакет кореня знято звуженням HW.9 2026-12-14 — руху кореня не буде; контур назве подання кріплення " \
       "капсули (00_07 DOC-T.131)"
  puts "  ⚠️ ціль — НИЖНЯ межа (сегмент розмазано по трьох сторонах, EDLC під наскрізним сегментом не рахується) — умовно на прочитанні щільності 70 %"
  puts format("  члени понад дефолт: поз. 19 за присудом %+.1f · стійки m2x8_stop %+.1f · четверте місце ланки %+.1f · pull-down ON ключів TPS22860 %+.1f мм²; сегмент — keep-out у корисному колі (нижче), кортьярд бустера %.1f лежить у ньому й окремо не рахується",
              POS19["verdict"][1] - POS19["class"][1], STANDOFFS["m2x8_stop"][1].values.sum, C0402, TPS22860_ON_PULLDOWNS, BOOSTER["nn02_224"][1])
  [ [ "пара B2B", false ], [ "rigid-flex", true ] ].each do |label, rigid|
    [ [ "сегмент лише на верху RF Deck", false ], [ "наскрізний keep-out (верх + низ RF Deck)", true ] ].each do |reading, through|
      d, seg = package_target(rigid_flex: rigid, through:)
      d_oc, = package_target(rigid_flex: rigid, through:, r_oc: true)
      domes = routes.map { |r| format("%s Ø%.2f", r.fetch("route"), dome.(d, r.fetch("design_clearance_bound_mm"))) }
      puts format("  %-10s %-42s ціль Ø%.2f (сегмент у корисному колі %.1f мм²; з парою R_OC Ø%.2f) → купол: %s",
                  label, reading, d, seg, d_oc, domes.join(" · "))
    end
  end
  strength_wall = JSON.parse(File.read(ORING_BAND_JSON)).dig("band", "window_top", "collar_wall_strength_asks_mm_ring_never_relaxes")
  puts format("  умовний член — стінка коміра за міцністю %.3f мм замість %.1f (`88`: верх вікна стиску, кільце без релаксації, контур без теплової чутливості; ⚖️ founder 2026-10-13, 02_02 §4.4): +%.2f мм до кожного купола вище, доки не прийдуть крива сили й релаксація компаунда; `89`: це нижня межа, не оцінка (росте з жорсткістю контуру й допуском натягу) — член — нижня межа (⚖️ founder 2026-10-13, повернення; 02_02 §4.4)",
              strength_wall, COLLAR_WALL_MM, 2 * (strength_wall - COLLAR_WALL_MM))
  puts "  член — мін-стінка коміра на маршруті фланця: більше з двох — стінка за міцністю (рядок вище) і мінімум маршруту від бюро й цеху; " \
       "числа ще немає; дані осі 3 є, а відповідей немає — пакет повертається founder-у з вибором «чекати далі чи рухати» (⚖️ founder 2026-11-15, 00_07 HW.9)"
  no_seg = target_for(booster: "nn02_224", edlc: "kr", rigid_flex: false, pos19: "verdict", standoffs: "m2x8_stop").max
  puts format("  без сегмента (поз. 19 і стійки) — ціль Ø%.2f → купол: %s; ціль дефолту Ø%.2f під купол Ø%.1f",
              no_seg, routes.map { |r| format("Ø%.2f", dome.(no_seg, r.fetch("design_clearance_bound_mm"))) }.join(" · "),
              target_for(booster: "nn02_224", edlc: "kr", rigid_flex: false).max, DOME_MM)
  exit 0
end

opts = { booster: "nn02_224", edlc: "kr", diameter: CEILING_MM, pos19: "class", standoffs: "none" }
ARGV.each_slice(2) do |flag, value|
  case flag
  when "--booster" then opts[:booster] = value
  when "--edlc" then opts[:edlc] = value
  when "--diameter" then opts[:diameter] = Float(value)
  when "--pos19" then opts[:pos19] = value
  when "--standoffs" then opts[:standoffs] = value
  else abort "Usage: #{$PROGRAM_NAME} [--booster #{BOOSTER.keys.join('|')}] [--edlc #{EDLC.keys.join('|')}] [--diameter мм] [--pos19 #{POS19.keys.join('|')}] [--standoffs #{STANDOFFS.keys.join('|')}]"
  end
end
abort "невідомий --booster" unless BOOSTER.key?(opts[:booster])
abort "невідомий --edlc" unless EDLC.key?(opts[:edlc])
abort "невідомий --pos19" unless POS19.key?(opts[:pos19])
abort "невідомий --standoffs" unless STANDOFFS.key?(opts[:standoffs])
variant = opts.slice(:booster, :edlc, :pos19, :standoffs)

base = parts(**variant, rigid_flex: false)
puts "Бюджет площі плати Солдата — кортьярди (HW.9, другий прохід)"
puts format("Купол radome.json Ø%.1f → стеля контуру Ø%.2f (− 2 × %.3f прилив − 2 × %.1f комір); до кореня — Ø%.2f на куполі Ø25",
            DOME_MM, CEILING_MM, BOSS_BAND_MM, COLLAR_WALL_MM, FIRST_PASS_CEILING_MM)
puts "  ⚫ радіальний ланцюг (прилив · комір) — запис до Б2: фланця й байонета немає; контур і купол назве подання " \
     "кріплення капсули (00_07 DOC-T.131)"
puts format("Контур Ø%.2f → корисна площа сторони %.1f мм² (відступ міді %.1f мм)",
            opts[:diameter], usable(opts[:diameter]), USABLE_EDGE_MM)
puts
base.each do |side, rows|
  puts "#{side}:"
  rows.each { |name, area| puts format("  %6.1f  %s", area, name) }
end
puts
puts "Сума кортьярдів проти корисної площі:"
report_sides(base, opts[:diameter])

puts
puts format("Важелі (кожен — окремо, на контурі Ø%.2f):", opts[:diameter])
flex = parts(**variant, rigid_flex: true)
puts format("  rigid-flex замість пари B2B: усе %.0f %% (−%.1f мм²)",
            100 * sums(flex).values.sum / (3 * usable(opts[:diameter])), B2B.values.sum)
third = sums(base).values.sum + B2B.values.sum
puts format("  третій поверх (+2 сторони, +друга пара B2B): %.0f %% за площею; вертикаль — `52`: над RF Deck лишається 4.15 мм, а друга пара FW/CLP забирає ≥ 1.6 + 7.72",
            100 * third / (5 * usable(opts[:diameter])))

puts
puts "Корінь — який контур закриває (Ø плати; радом за незмінних приливу #{BOSS_BAND_MM} і коміра #{COLLAR_WALL_MM}):"
puts "  пара B2B:"
required(base).each { |line| puts "    #{line}" }
puts "  rigid-flex:"
required(flex).each { |line| puts "    #{line}" }

puts
puts "Ціль контуру = більше з двох: площа (70 % заповнення, рівномірно) · геометрія низу RF Deck; бустер #{opts[:booster]}:"
EDLC.each_key do |key|
  [ [ "пара B2B", false ], [ "rigid-flex", true ] ].each do |label, rigid|
    area, geo = target_for(**variant, edlc: key, rigid_flex: rigid)
    target = [ area, geo ].max
    puts format("  %-3s %-10s площа Ø%.1f · геометрія Ø%.1f → Ø%.1f (радом ≈ Ø%.1f)",
                key, label, area, geo, target, radome_for(target))
  end
end
sweep = BOOSTER.keys.map do |key|
  pair = [ false, true ].map { |rigid| target_for(booster: key, edlc: opts[:edlc], rigid_flex: rigid, pos19: opts[:pos19]).max }
  format("%s пара B2B Ø%.1f (радом ≈ Ø%.1f) / rigid-flex Ø%.1f", key, pair[0], radome_for(pair[0]), pair[1])
end
puts "  бустер — теж вхід цілі (поз. 4 без носія; контур — під обвідну, ⚖️ HW.33), #{opts[:edlc]}: #{sweep.join(' · ')}"

other = opts[:pos19] == "class" ? "verdict" : "class"
alt = [ false, true ].map { |rigid| target_for(**variant, rigid_flex: rigid, pos19: other).max }
over = radome_for(alt[0]) > DOME_MM + 0.05
puts format("поз. 19 — друге прочитання (--pos19 %s): %+.1f мм² → пара B2B Ø%.2f (радом ≈ Ø%.2f) / rigid-flex Ø%.2f — %s",
            other, POS19.fetch(other)[1] - POS19.fetch(opts[:pos19])[1], alt[0], radome_for(alt[0]), alt[1],
            over ? "НАД куполом radome.json (запис: пакет кореня знято звуженням HW.9 2026-12-14; контур назве подання кріплення капсули)" : "під куполом radome.json")

# Стійки — член того самого пакета кореня: друкуються окремо й разом із поз. 19 за присудом, бо корінь рухається ОДИН раз.
STANDOFFS.each_key do |key|
  next if key == "none"

  alone = target_for(booster: opts[:booster], edlc: opts[:edlc], rigid_flex: false, pos19: "class", standoffs: key).max
  both = target_for(booster: opts[:booster], edlc: opts[:edlc], rigid_flex: false, pos19: "verdict", standoffs: key).max
  puts format("стійки --standoffs %s: %+.1f мм² → пара B2B Ø%.2f (радом ≈ Ø%.2f); разом із поз. 19 за присудом Ø%.2f (радом ≈ Ø%.2f) — %s",
              key, STANDOFFS.fetch(key)[1].values.sum, alone, radome_for(alone), both, radome_for(both),
              radome_for(alone) > DOME_MM + 0.05 ? "НАД куполом radome.json (запис: пакет кореня знято звуженням HW.9 2026-12-14; контур назве подання кріплення капсули)" : "під куполом radome.json")
end
