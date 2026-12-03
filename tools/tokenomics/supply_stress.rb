#!/usr/bin/env ruby
# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [E.67] Стрес-тест СТАБІЛЬНОСТІ SUPPLY протоколу — параметрична модель, single-source.
# Канон (05_03 · 04_01 SystemParameter) ПОСИЛАЄТЬСЯ сюди, не restate'ить magnitude:
# редагуєш число — тут, канон тримає лише висновки.
# Дзеркало scc_rate.rb (E.63) / queen_energy_budget.rb (HW.39).
#
# Pure Ruby (no Rails / no bundle). Виклик:
#   ruby tools/tokenomics/supply_stress.rb                    # звіт: три магнітуди емісії
#   ruby tools/tokenomics/supply_stress.rb trees=2000000      # override PARAMS-ключа
#     ⚠️ «будь-якого» тут стояло й було НЕПРАВДОЮ для двох ключів із сімнадцяти —
#     `scc_per_tree_year` і `slash_gamma_voted` кожен сценарій задає явно, тож їхній
#     override мовчки не робив нічого (виміряно вичерпно 2026-08-30). Тепер вони
#     відмовляють ГУЧНО — підстава й перелік у `MATRIX_OWNED` наприкінці файлу.
#     ⊕ 2026-12-03: `slash_gamma_voted` знято зрізом W4 разом із governance-зондом —
#     у `MATRIX_OWNED` лишився один ключ.
#   ruby tools/tokenomics/supply_stress.rb --assert           # гейт: інваріанти в assert_run
# ⚠️ Кількість інваріантів тут СВІДОМО не названа: попередня редакція казала «5»,
# коли їх стало шість, тобто шапка описувала власне тіло хибно. Лік — не оновити
# число (воно протухне на наступному доданому), а не мати його: перелік читається
# з `assert_run`, і він там пронумерований.
#
# ⛔ ПРЕДМЕТ — стабільність емісії протоколу, НЕ дохідність токена. Формулювання
# несуче, не стилістичне: [BIZ.22] вимагає прибрати investor-лексику й мову
# очікуваного доходу з продуктових артефактів (Howey fact-pattern). Модель відповідає
# на «чи впирається supply у стелю і коли», ніколи на «скільки заробить власник».
#
# ЧОМУ guard: канон 05_03 виводить MAX_SUPPLY з ланцюга «10k GP=1 SCC · 2k SCC=1 tCO₂
# ≈ 20M дерево-років (≈2M дерев × 10 р.)». Цей ланцюг живе ПРОЗОЮ в одному рядку і
# ніде не перерахований — тобто будь-яка зміна emission_threshold або MAX_SUPPLY
# лишає його правдоподібним і хибним. Інваріант 1 нижче ВІДТВОРЮЄ деривацію
# чисельно: модель мусить дати 10 років на канонічному вході, інакше розійшлись
# або константи, або сама деривація.
#
# Джерела (де живуть вхідні числа):
#   MAX_SUPPLY · конверсія GP→SCC · деривація 20M дерево-років — 05_03 (контракт-SSOT
#     contracts/SilkenCarbonCoin.sol: MAX_SUPPLY = constant, НЕ DAO-параметр)
#   emission_threshold · dynamic_tax_rate · bounds — `SystemParameter::BOUNDS`
#     (дім — 04_01; on-chain-шлях параметрів знято зрізом W4, 2026-12-03)
#   scc_per_tree_year — tools/firmware/scc_rate.rb (E.63, placeholder-пороги [transitional], 03_04 §4.3)
#
# СТЕЛІ [E.67] — що модель НЕ стверджує:
#   • Ціни й попиту тут немає ЗА ПОБУДОВОЮ: канон їх не має (00_04 «не зафіксовано»,
#     00_01 «фіатні суми НЕ фіксуються»), тож будь-яка цінова крива була б нашою
#     вигадкою з виглядом специфікації. Модель міряє КІЛЬКІСТЬ, не вартість.
#   • scc_per_tree_year — на placeholder-порогах [transitional] [E.63] (03_04 §4.3): realistic
#     (`REALISTIC_SCC_PER_TREE_YEAR` — дзеркало робочої точки scc_rate.rb) ⊥ фізична стеля
#     при Δt=600 s (її друкує scc_rate.rb) ⊥ канон-арбітр 50 (05_03). Розкид центрального
#     входу широкий; сценарії нижче беруть усі три, і саме тому вихід подається діапазоном,
#     а не числом.
#   • Крива флоту — НАШЕ припущення (канон моделі учасників не має): лінійний ramp
#     до trees за ramp_years, далі плато.
#   • Механізму звільнення cap у моделі немає, бо немає його й у бекенді: слешинг знято
#     зрізом W2 (2026-12-03), ESG-погашення — [ARCH.95] (В). Контрактний `slash()` живе до
#     W1, але писача в бекенді не має. Тож модель ДЕТЕРМІНОВАНА: стохастичною в ній була
#     лише подія спалення, і з нею пішли `n_trials`/`seed` — лишені, вони стали б
#     інертними ключами, яких ця шапка гучно не терпить (`MATRIX_OWNED` наприкінці).

# Realistic SCC/дерево/рік — ДЗЕРКАЛО `tools/firmware/scc_rate.rb` на його дефолтній робочій точці
# (Variant C, 5533 с — ⚖️ 2026-09-26: = енергомодель). Константа, а не виклик: модель pure-script і
# сусіда не кличе. ⛔ Правити лише разом із scc_rate.rb — його `--assert` звіряє це число.
REALISTIC_SCC_PER_TREE_YEAR = 13.68
PARAMS = {
  # ── горизонт і флот (НАШЕ припущення — канон моделі учасників не має) ────────
  trees: 2_000_000,       # канонічний pilot-флот деривації 05_03
  ramp_years: 0,          # 0 = флот одразу повний (форма канон-деривації)
  horizon_years: 100,     # стеля симуляції; horizon > цього = "не впирається"
  # ── емісія ──────────────────────────────────────────────────────────────────
  scc_per_tree_year: 50.0, # канон-арбітр 05_03; realistic — REALISTIC_SCC_PER_TREE_YEAR, стеля 326 [E.63]
  max_supply: 1_000_000_000.0, # SilkenCarbonCoin.sol MAX_SUPPLY — constant
  # ── dynamic tax (05_03 · 04_01) ─────────────────────────────────────────────
  dynamic_tax_rate: 0.02,          # bounds 0 .. 0.10
  insurance_pool_threshold: 100_000.0 # SCC; податок ON поки treasury нижче
  # ⊕ [DOC-T.131 · W3] Доданок страхових виплат (Internal-mode мінтив новий SCC) знято
  # разом зі страховим трактом зрізом W3 2026-12-02 — емісія лишилась одна: ріст.
  # ⊕ [DOC-T.131 · W2] Гілку спалення (формула вироку, частота подій, траєкторії Монте-Карло)
  # знято зрізом W2 2026-12-03; тіло — тег `pre-w2-cut-2026-12-03`.
}.freeze

MONTHS = 12

# Флот на місяць m: лінійний ramp до PARAMS[:trees], далі плато.
def fleet_at(prm, month)
  ramp_months = prm[:ramp_years] * MONTHS
  return prm[:trees] if ramp_months <= 0 || month >= ramp_months

  prm[:trees] * (month + 1).to_f / ramp_months
end

# Один місячний крок. Повертає оновлений стан (supply/treasury у МОНЕТАХ SCC).
#
# ⚠️ Одиниця тут МОНЕТИ, і це не деталь: wallets.balance у проді — БАЛИ, а курс
# 10 000:1. Модель, що змішала б їх, помилилась би рівно в emission_threshold разів
# (той самий клас, що [ARCH.88]/[ARCH.95]). Тому emission_threshold у крок не
# входить взагалі — scc_per_tree_year уже виражений у монетах (scc_rate.rb робить
# конверсію GP→SCC на своєму боці).
def step(state, prm, month)
  trees = fleet_at(prm, month)

  # 1. Емісія. Податок ТЕЖ мінтиться (окремим елементом батча на treasury),
  #    тож у supply йде повний gross — 05_03 §Dynamic Tax.
  gross = trees * prm[:scc_per_tree_year] / MONTHS
  taxing = state[:treasury] < prm[:insurance_pool_threshold]
  tax = taxing ? gross * prm[:dynamic_tax_rate] : 0.0
  state[:supply] += gross
  state[:treasury] += tax

  state
end

# Одна траєкторія (модель детермінована). Повертає роки до пробиття cap (nil — не впирається),
# кінцевий supply і treasury.
def run(prm)
  state = { supply: 0.0, treasury: 0.0 }
  months = (prm[:horizon_years] * MONTHS).to_i
  breach_month = months.times.find do |m|
    step(state, prm, m)
    state[:supply] >= prm[:max_supply]
  end
  { years: breach_month && (breach_month + 1) / 12.0, final_supply: state[:supply], treasury: state[:treasury] }
end

def scenario(prm, over)
  run(prm.merge(over))
end

def fmt_years(value)
  value.nil? ? "не впирається" : format("%.1f р.", value)
end

def report(prm)
  puts "SUPPLY-стрес [E.67] — MAX_SUPPLY=#{(prm[:max_supply] / 1e9).round(2)}B SCC · " \
       "флот=#{prm[:trees]}"
  puts

  rows = [
    [ "канон-арбітр (50 SCC/дерево/рік)", { scc_per_tree_year: 50.0 } ],
    [ "realistic Δt=1.54h (#{REALISTIC_SCC_PER_TREE_YEAR})", { scc_per_tree_year: REALISTIC_SCC_PER_TREE_YEAR } ], # ECB-ера; CCM → ≈1.81h (ARCH.8)
    [ "фізична стеля Δt=600s (326)",      { scc_per_tree_year: 326.0 } ]
  ]

  printf("%-34s %14s\n", "сценарій", "cap за")
  rows.each do |name, over|
    printf("%-34s %14s\n", name, fmt_years(scenario(prm, over)[:years]))
  end

  puts
  base = scenario(prm, { scc_per_tree_year: REALISTIC_SCC_PER_TREE_YEAR })
  puts "Treasury (dynamic tax) на кінець realistic-прогону: " \
       "#{(base[:treasury] / 1e3).round(1)}k SCC — поріг вимкнення " \
       "#{(prm[:insurance_pool_threshold] / 1e3).round(0)}k"
end

def assert_run(prm)
  errors = []

  # 1. КАНОН-АРБІТР: 05_03 виводить MAX_SUPPLY як ≈2M дерев × 10 років × 50
  #    SCC/дерево/рік. Модель мусить відтворити саме 10 років — інакше розійшлись
  #    константи або сама деривація.
  # ⚠️ horizon_years ПРИБИТО явно, не успадковується: інакше легітимний override
  # (`horizon_years=5` для звіту) робить канонічні 10 р. недосяжними, і гейт
  # червоніє на КОРЕКТНОМУ коді — а найдешевша реакція на такий гейт послабити його.
  arb = scenario(prm, { trees: 2_000_000, scc_per_tree_year: 50.0, ramp_years: 0, horizon_years: 30 })
  if arb[:years].nil? || !(9.5..10.5).cover?(arb[:years])
    errors << "канон-арбітр 05_03 (2M дерев × 50 SCC/рік) дав #{fmt_years(arb[:years])}, " \
              "очікується ≈10 р. — MAX_SUPPLY↔деривація розійшлись"
  end

  # 2. ⚫ МОНОТОННІСТЬ і 3. ⚫ BASELINE BURN = 0 — знято зрізом W2 (2026-12-03, `01_03 §4` ⊕
  #    «П4 — W2»): механізму зменшення supply в моделі більше немає, тож обидва піни стали б
  #    твердженнями ЗА ПОБУДОВОЮ — зеленими на порожній множині. Ратифікований поріг №3
  #    («burn без positive-A неможливий», ⚖️ 2026-08-30, E.67, делеговано) втратив предмет разом
  #    із самим спаленням; тіла асертів — тег `pre-w2-cut-2026-12-03`.

  # 4. ОДИНИЦЯ: supply у МОНЕТАХ. Якби модель десь застосувала курс 10 000:1
  #    (бали замість монет), річна емісія розійшлась би на 4 порядки.
  #    ⚖️ РАТИФІКОВАНО 2026-08-30 (E.67, делеговано) як ACCEPTANCE-поріг:
  #    «supply деномінований у МОНЕТАХ» — клас одиниці, що вже двічі коштував
  #    грошей на живому шляху (ARCH.95; скіл web3-pipeline #20).
  one_year = scenario(prm, { trees: 1_000, scc_per_tree_year: 10.0, horizon_years: 1 })
  expected = 10_000.0
  unless (one_year[:final_supply] - expected).abs < expected * 0.02
    errors << "одиниця supply зламана: 1000 дерев × 10 SCC/рік дало " \
              "#{one_year[:final_supply].round} замість ≈#{expected.round} (бали⊥монети?)"
  end

  # 5. TAX-ГІСТЕРЕЗИС: податок мусить ВИМКНУТИСЬ, щойно treasury дійде порога —
  #    це негативний зворотний зв'язок, а не постійний збір.
  taxed = scenario(prm, { scc_per_tree_year: REALISTIC_SCC_PER_TREE_YEAR, horizon_years: 5 })
  ceiling = prm[:insurance_pool_threshold] * 1.5
  errors << "treasury=#{taxed[:treasury].round} перевищив #{ceiling.round} — " \
            "гістерезис податку не спрацював" if taxed[:treasury] > ceiling

  # 6. ⚫ GOVERNANCE-РОЗРИВ [E.67] — знято зрізом W4 (2026-12-03, `01_03 §4` ⊕ «П4 — W4»):
  #    on-chain-шляху параметрів більше немає, тож стану «ланцюг прийняв ⊥ бекенд відкинув»
  #    не існує, і пін на його ІСНУВАННЯ був би піном на порожній множині. Ратифікований
  #    поріг («голос поза бекенд-межею не сміє тихо набути чинності», ⚖️ 2026-08-30, E.67,
  #    делеговано) позначено на місці в нозі E.67 (`00_07`); тіло асерта — тег `pre-w4-cut-2026-12-03`.
  #    Асерт знаку опуклої кривої вироку, що став на його місце в W4, знято зрізом W2 разом із
  #    гілкою спалення (тіло — тег `pre-w2-cut-2026-12-03`).

  if errors.empty?
    puts "✅ supply_stress: канон-арбітр=#{fmt_years(arb[:years])} · " \
         "realistic=#{fmt_years(scenario(prm, { scc_per_tree_year: REALISTIC_SCC_PER_TREE_YEAR })[:years])} · " \
         "одиниця=монети (magnitude на placeholder-порогах [transitional], 03_04 §4.3, E.63)"
    exit 0
  end
  warn "❌ supply_stress FAIL:"
  errors.each { |e| warn "  - #{e}" }
  exit 1
end

# 🔴 [E.67] Ключі, чий CLI-override НІЧОГО НЕ РОБИТЬ — і мовчати про це не можна,
# бо шапка вище обіцяє «override будь-якого PARAMS-ключа». Виміряно вичерпно
# 2026-08-30 (кожен із 17 ключів прогнано з абсурдним значенням проти базового
# виводу): інертні рівно ДВА (⊕ 2026-12-03: другий — `slash_gamma_voted` — знято зрізом W4
# разом із зондом, лишився один), і це не збіг — обидва називають ту саму вісь, задля
# показу якої модель і існує, тож КОЖЕН її споживач задає їх ЯВНО:
#   · scc_per_tree_year — матриця сценаріїв бере всі три канонічні магнітуди
#     (realistic ⊥ 50 ⊥ 326) поіменно; глобальний override схлопнув би саме те
#     порівняння, заради якого вихід подається діапазоном, а не числом;
#   · slash_gamma_voted — governance-зонд свідомо ганяв ОБИДВА боки межі (запис 2026-08-30; ключ знято W4)
#     (пом'якшити ⊥ посилити), бо інваріант 6 пінить і існування розриву, і знак.
# ⛔ Тому лік — не «зробити їх живими» (це зламало б обидва вимірювачі), а гучна
# межа: мовчазний no-op тут гірший за відмову, бо повний правдоподібний звіт
# відповідає на питання, якого читач НЕ ставив. Клас — оголошення без механізму
# (сиблінг інертних kwargs у SEC.17): знак того, що поверхня рекламує важіль,
# якого за нею немає.
MATRIX_OWNED = {
  scc_per_tree_year: "вісь матриці сценаріїв (#{REALISTIC_SCC_PER_TREE_YEAR} ⊥ 50 ⊥ 326) — правити самі сценарії"
}.freeze

params = PARAMS.dup
assert_mode = ARGV.delete("--assert")
ARGV.each do |arg|
  key, val = arg.split("=", 2)
  key = key.to_sym
  abort("невідомий параметр: #{key} (є: #{PARAMS.keys.join(', ')})") unless PARAMS.key?(key)
  if MATRIX_OWNED.key?(key)
    abort("❌ #{key}= НЕ впливає ні на що: #{MATRIX_OWNED[key]}. " \
          "Кожен сценарій задає цей ключ явно, тож override мовчки дав би той самий звіт " \
          "про ІНШЕ питання. Дефолт (#{PARAMS[key]}) лишається лише як fallback. [E.67]")
  end
  params[key] = val.include?(".") ? Float(val) : Integer(val)
end
params.freeze

assert_mode ? assert_run(params) : report(params)
