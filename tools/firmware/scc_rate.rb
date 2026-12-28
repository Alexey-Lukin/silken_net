# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [E.63] Growth-points rate — параметрична модель смуги m(Δt), single-source.
# Канон (02_06 §7.1 · 03_04 §4.3) ПОСИЛАЄТЬСЯ сюди, не restate'ить magnitude.
# Дзеркало queen_energy_budget.rb (HW.39).
#
# ⊕ [DOC-T.131 · W1, 2026-12-04] Грошову половину знято разом із мінтом: поріг емісії
# (10 000 GP = 1 SCC), арбітр `MAX_SUPPLY`-деривації 05_03, anti-over-mint стелю, дзеркало
# стрес-моделі емісії (`tools/tokenomics/supply_stress.rb`, знятої тим самим зрізом) і CO₂-курс
# (тіло — тег `pre-w1-cut-2026-12-04`). Лишилось те, що W1 не зносить: бали кадру (формула Б4,
# `telemetry_logs.growth_points`, лист якоря v2) і робоча точка, яку судить
# `tx_cadence_budget.rb`. Імʼя файлу — історичне: на нього посилаються канон і гейти, а
# перейменування — окремий крок (кроку канону W1).
#
# Pure Ruby (no Rails). Виклик:
#   ruby tools/firmware/scc_rate.rb                        # звіт (робоча точка + стеля смуги)
#   ruby tools/firmware/scc_rate.rb --assert               # гейт на дефолтній Variant C (5533 с)
#   ruby tools/firmware/scc_rate.rb variant_c_s=6512 --assert  # гейт на іншій робочій точці (тут — CCM-точка)
#     (override, НЕ зміна дефолту — дзеркало uncertainty_budget.rb delta_t_s=; ARCH.8)
#
# ЧОМУ guard (adversarial-урок 2026-07-14): попередня канон-проза брала
# packets/day=24 і stored-GP/packet=50 як НЕЗАЛЕЖНІ числа — фізично несумісні
# (обидва = f(delta_t)). При Δt=3600s stored=38, не 50; для stored=50 → 40 пакетів,
# не 24. Guard виводить ОБИДВА з ОДНОГО delta_t → неможливо закодувати такий drift.
#
# Джерела (firmware/bio_contracts/metabolic_core.rb — заморожені placeholder [transitional]):
#   DELTA_T_FAST_S=600 (m=1.0), DELTA_T_SLOW_S=7200 (m=0.0)
#   wire = round(GP_HOMEO_MIN + m*(GP_HOMEO_MAX-GP_HOMEO_MIN)), 5..31
#   stored = 2*wire (backend ×2 upscale, FW.29-PACK; 03_04 (status & 0x1F) * 2 — на CCM-кадрі
#   2 × серверний перерахунок, що при відповідності заяви дорівнює тому самому, FW.66 (Б))
# Стеля [E.63 · HW.54]: DELTA_T_* = заморожені placeholder [transitional] (03_04 §4.3) —
# як свідка росту їх не калібруємо; за первинним елементом калібрувати нема на чому (01_03 §4, ⊕ Б4).
# Guard тримає self-consistency, НЕ фіксує точну magnitude.

DELTA_T_FAST_S = 600      # metabolic_core.rb: ≤ → m=1.0 (пік жвавості)
DELTA_T_SLOW_S = 7200     # metabolic_core.rb: ≥ → m=0.0 (мінімум)
GP_HOMEO_MIN   = 5        # 5-бітний wire-мінімум (FW.29-PACK)
GP_HOMEO_MAX   = 31       # 5-бітний wire-максимум
BACKEND_UPSCALE = 2       # backend ×2 (03_04 growth_points = (status_byte & 0x1F) * 2)

# Робоча точка delta_t: Variant C — ⚖️ founder 2026-09-26: дефолт = енергомодель
# `tx_cadence_budget.rb` (ECB-ера, обраний радіо-фронтенд: TX `RFO_LP` у SMPS + RX-вікно, яке
# прошивка відкриває щоциклу, + TCXO), тобто 5533 с ≈ 1.54 год — з 2026-09-29 без інференсу в
# циклі: пʼєзо з Солдата зрізано, і точка пішла за ланцюгом, як велить той самий присуд
# (⚖️ делеговано 2026-09-29; підстава, ціна й найслабша ланка — 02_06 §7.1).
# ⚠️ Точка ще ECB-ЕРИ (payload 16 Б, з прошивки знято). Чинний CCM-кадр 30 Б → ≈ 1.81 год, m ≈ 0.10, wire-GP 8.
# ⛔ Не правити ДЕФОЛТ тут поодинці: `tx_cadence_budget.rb --assert` звіряє його з енергомоделлю
#    (та сама сходинка wire-GP і бали/рік у межах u_Δt після EMA) і з дзеркалом у
#    uncertainty_budget.rb. `variant_c_s=` override — лише для гейта на іншій точці.
# (1 TX/год = Δt=3600s = energy-NEGATIVE без мітигацій, 02_03 §9.5 — НЕ baseline.)
VARIANT_C_S = 5533

# Арифметика `Δt → m → wire → бали/рік` — один дім із tx_cadence_budget.rb і uncertainty_budget.rb
# (lib/growth_steps.rb); числа смуги лишаються ТУТ.
require_relative "lib/growth_steps"
GS = SilkenGrowthSteps
BAND = { fast_s: DELTA_T_FAST_S, slow_s: DELTA_T_SLOW_S, gp_min: GP_HOMEO_MIN, gp_max: GP_HOMEO_MAX }.freeze

def stored_gp_per_packet(delta_t_s) = BACKEND_UPSCALE * GS.wire_gp(delta_t_s: delta_t_s, **BAND)

def gp_per_tree_year(delta_t_s)
  GS.gp_per_tree_year(delta_t_s: delta_t_s, stored_gp: stored_gp_per_packet(delta_t_s))
end

# Де робоча точка стоїть на сходинці wire-GP і що коштує крок униз — бали квантовані, і
# відстань до сходинки важить більше, ніж відсоток Δt (00_07 ARCH.8).
def step_note(delta_t_s)
  e = GS.step_edges(delta_t_s: delta_t_s, **BAND)
  drop = 100.0 * (1.0 - gp_per_tree_year(e[:down_s] + 1.0) / gp_per_tree_year(delta_t_s)) if e[:down_s]
  down = e[:down_s] && format("+%.0f с до %d→%d (−%.0f %% балів)", e[:down_s] - delta_t_s, e[:wire], e[:wire] - 1, drop)
  up = e[:up_s] && format("−%.0f с до %d→%d", delta_t_s - e[:up_s], e[:wire], e[:wire] + 1)
  "сходинка wire-GP #{e[:wire]}: " + [ up, down || "підлога — нижче сходинок немає" ].compact.join(" · ")
end

variant_c_s = VARIANT_C_S
ARGV.each do |arg|
  next unless arg.include?("=")

  key, val = arg.split("=", 2)
  abort("невідомий параметр: #{key} (є: variant_c_s)") unless key == "variant_c_s"
  variant_c_s = Float(val)
end
variant_c_h = (variant_c_s / 3600.0).round(2)

realistic = gp_per_tree_year(variant_c_s)     # робоча точка (дефолт: Variant C, 5533 с ≈ 1.54 год)
ceiling   = gp_per_tree_year(DELTA_T_FAST_S)  # стеля смуги (Δt=600s)

if ARGV.include?("--assert")
  errors = []
  # Self-consistency — пін ФОРМУЛИ, не величини робочої точки: на Δt = 3600 с пакетів 24 і
  # stored-GP 38 (рівно приклад шапки, що спростовує «24 × 50»), тобто 24 × 38 × 365 = 332 880
  # балів/рік. Літерали — свідомо: очікування, пораховане тією самою формулою, не впало б ніколи.
  # ⛔ Робочу точку тут не судимо (вікно на ній падало на сходинці wire 6 → 5 з хибним діагнозом
  # «формулу зламано» — адверсарне ревʼю 2026-09-26 · ⚖️ делеговано 2026-09-27, 00_07 ARCH.8).
  # Рух робочої точки судить tx_cadence_budget.rb --assert.
  errors << "stored GP на Δt=3600 с = #{stored_gp_per_packet(3600)} ≠ 38 — формула Δt → m → wire зламана" \
    unless stored_gp_per_packet(3600) == 38
  errors << format("бали/рік на Δt=3600 с = %.1f ≠ 332880 — packets×GP більше не з одного Δt", gp_per_tree_year(3600)) \
    unless (gp_per_tree_year(3600) - 332_880).abs < 0.5
  if errors.empty?
    puts "✅ scc_rate (бали): realistic(Δt=#{variant_c_h}h)=#{realistic.round} GP/дерево/рік (#{step_note(variant_c_s)}) · " \
         "стеля смуги(Δt=600s)=#{ceiling.round} (magnitude на placeholder-порогах [transitional], 03_04 §4.3, E.63)"
    exit 0
  end
  warn "❌ scc_rate FAIL:"
  errors.each { |e| warn "  - #{e}" }
  exit 1
else
  puts "GP/tree/year — realistic(Δt=#{variant_c_h}h)=#{realistic.round}, стеля смуги(Δt=600s)=#{ceiling.round}"
  puts "stored GP/packet — Variant-C=#{stored_gp_per_packet(variant_c_s)}, FAST=#{stored_gp_per_packet(DELTA_T_FAST_S)}"
  puts "робоча точка — #{step_note(variant_c_s)}"
end
