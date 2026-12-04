# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Гейт ДОСТАВКИ ручки: кожен `SystemParameter`-ключ, який сіє `db/seeds.rb`, мусить
# мати канал, яким його значення доходить до поведінки, — його читає код
# (`SystemParameter.current(:key)`). Другого каналу — мапи on-chain-синку, з якої ключ
# виставляв DAO, — більше немає: його знято зрізом W4 (2026-12-03, 01_03 §4 ⊕ «П4 — W4»).
#
# Народився з ARCH.104: сідові рядки з нулем читачів ОБОМА каналами — ручка, яку
# нікому крутити. ⚠️ Периметр назвав саме цей гейт, а не пункт: трекер перелічував
# пʼять ключів, перший прогін знайшов ВІСІМ (три хардверні — залишок шкали заряду,
# знятої ARCH.99 — не стояли в жодному переліку). Тому число тут не фіксується:
# питати треба прогоном. 🔴 **Чому клас дожив — гейт над цією парою вже
# існував і був зелений ЗА ПОБУДОВОЮ:** крок `Governance-bounds sync` (GOV.3) звіряє
# `db/seeds.rb` ⟷ `PARAMETER_MAP`, але лише МЕЖІ ключів, які в мапі Є — сідовий рядок
# ПОЗА мапою для нього не існує взагалі. Тобто він чесно відповідає на «чи узгоджені
# спільні ключі», а читається як «сіди звірені»: класична форма «гейт перевіряє
# ІСНУВАННЯ там, де дефект у ПОКРИТТІ» (`ssot-maintenance` §Guard-craft #8). Цей гейт
# закриває саме вісь покриття й GOV.3 не дублював. ⊕ 2026-12-03: GOV.3 знято зрізом W4 —
# межі мають один дім (`SystemParameter::BOUNDS`), який читають і сіди, і продовий
# bootstrap, тож пари для звірки не лишилось. ⊕ 2026-12-04: `BOUNDS` і продовий bootstrap
# знято зрізом W1 (DOC-T.131) — межу рядок несе лише власними `min_value`/`max_value`.
#
# 🔒 Стелі, названі чесно:
#   · Судиться ДОСТАВКА, ніколи ДОРЕЧНІСТЬ значення. Прочитаний ключ із безглуздим
#     числом пройде.
#   · Читачі беруться ЛІТЕРАЛАМИ. Динамічних сайтів у периметрі скану (`app/**/*.rb`,
#     `lib/**/*.rb`) НЕМАЄ: єдиний (`treasury/monitor_service` — ключ із мапи гаманців)
#     знято зрізом W1 (DOC-T.131). ⚠️ Поза периметром (`.rake` скан не читає) один є —
#     `lib/tasks/treasury.rake` бере `param_key` гаманця семплера якоря, тобто
#     `oracle_min_balance_eth`, який і так читає літералом `Ethereum::StateAnchorService`.
#     Зʼявиться такий споживач у периметрі — його треба оголосити в
#     `DYNAMIC_READERS` поіменно, і це свідома ціна за те, що статичний скан не
#     бачить обчисленого ключа.
#   · Перемога цього гейта — ПОРОЖНЯ множина порушень, тож живість він доводить
#     САМОПЕРЕВІРКОЮ ДЕТЕКТОРА (позитивний ⊥ негативний контроль), а не популяцією
#     порушників (§Guard-craft #61). Плюс ліхтарі на ВХОДИ: якщо парсер сідів або
#     скан читачів мовчки зламається, обидві множини стануть порожні й гейт
#     зазеленіє назавжди (§Guard-craft #28).
module SystemParameterDeliveryGate
  SEEDS_PATH = Rails.root.join("db/seeds.rb")
  CODE_GLOBS = [ Rails.root.join("app/**/*.rb"), Rails.root.join("lib/**/*.rb") ].freeze

  # Динамічні читачі: ключ обчислюється, тож літерал у коді не стоїть. Оголошується
  # ПОІМЕННО з підставою — мовчазний виняток тут дорівнював би дірці розміром у цей
  # споживач.
  # ⊕ [DOC-T.131 · W1] Порожньо: `Treasury::MonitorService` (мапа гаманців) знято разом із мінтом.
  DYNAMIC_READERS = {}.freeze

  module_function

  # Ключі, які сіє `db/seeds.rb`. Форма запису одна — `{ key: "…", value: …`.
  def seeded_keys(text = SEEDS_PATH.read)
    text.scan(/\{\s*key:\s*"([a-z0-9_]+)"/).flatten.uniq
  end

  # Ключі, прочитані ЛІТЕРАЛОМ. Дві форми виклику, обидві реальні в дереві:
  # `current(:key…)` і `current_values(key: …)`.
  # 🔴 Повнорядкові коментарі відкидаються ДО скану: докстрінг `SystemParameter` наводить
  # приклади рівно на обидва засіяні ключі, тож скан із коментарями «доставляв» їх сам —
  # прибраний справжній читач лишав гейт зеленим (виміряно мутацією 2026-12-04, адверсар W1).
  # Стеля: коментар у хвості рядка коду (`x # SystemParameter.current(:k)`) лишається видимим.
  def literal_read_keys(sources)
    sources.flat_map do |src|
      code = src.each_line.grep_v(/\A\s*#/).join
      code.scan(/SystemParameter\.current\(\s*:([a-z0-9_]+)/).flatten +
        code.scan(/SystemParameter\.current_values\(([^)]*)\)/m).flatten.flat_map { |a| a.scan(/([a-z0-9_]+):/).flatten }
    end.uniq
  end

  # Оголошених динамічних споживачів немає (W1). 🔴 Коли зʼявиться — читати його мапу БЕЗ
  # `rescue`: спершу тут стояло `rescue StandardError → []` над невірним іменем константи, і
  # воно тихо перетворило `NameError` на «динамічних читачів немає» — гейт видав ВПЕВНЕНИЙ
  # список зайвих ключів, тобто хибне звинувачення (§Guard-craft #47).
  def dynamic_read_keys = []

  def code_sources = CODE_GLOBS.flat_map { |g| Dir[g] }.map { |f| File.read(f) }

  def orphans
    delivered = literal_read_keys(code_sources) + dynamic_read_keys
    seeded_keys - delivered
  end
end

RSpec.describe "SystemParameter delivery", type: :model do
  # ── Ліхтарі на ВХОДИ. Без них кожне твердження нижче зелене на порожньому наборі.
  # ⊕ [DOC-T.131 · W2] Переміряно 2026-12-03: засіяних 16 → 8 (вісім ключів родини слешингу пішли
  # зі зрізом W2), літерально прочитаних 16 → 9 (вісім живих + `nonexistent_key` із прикладу в шапці
  # моделі). Свідома зміна популяції, не колапс парсера; підлоги тримають запас у два ключі, як
  # ліхтар, а не як пін складу. Відтворити: `SystemParameterDeliveryGate.seeded_keys.size` і
  # `SystemParameterDeliveryGate.literal_read_keys(SystemParameterDeliveryGate.code_sources).size`.
  # ⊕ [DOC-T.131 · W1] Переміряно 2026-12-04: засіяних 8 → 2 (`emission_threshold`, `dynamic_tax_rate`,
  # `insurance_pool_threshold`, `mint_volume_hourly_max_scc`, `mint_circuit_breaker_enabled` і
  # `oracle_min_balance_matic` пішли з мінтом; лишились
  # `oracle_min_balance_eth` і `tree_silence_threshold_hours`), прочитаних 9 → 3 (ці два +
  # `nonexistent_key`). Запасу більше немає: підлога = живий лік, і зняття ще одного ключа
  # почервонить ліхтар — так і має бути, бо тоді перевіряти буде нічого.
  # ⊕ [DOC-T.131 · W1-фікси] Прочитаних 3 → 2: скан більше не читає коментарів, тож `nonexistent_key`
  # (приклад у шапці моделі) з популяції випав — лишились два справжні читачі
  # (`Ethereum::StateAnchorService`, `TreeStalenessSweepWorker`). Підлога = живий лік.
  it "is a live check (the seed file and the read surface are both non-empty)" do
    expect(SystemParameterDeliveryGate.seeded_keys.size).to be >= 2,
                                                            "парсер сідів дав замало ключів — форма запису змінилась, гейт осліп"
    expect(SystemParameterDeliveryGate.literal_read_keys(SystemParameterDeliveryGate.code_sources).size).to be >= 2,
                                                                                                            "скан читачів дав замало ключів — форма виклику змінилась, гейт осліп"
  end

  # ── САМОПЕРЕВІРКА ДЕТЕКТОРА. Перемога — порожня множина порушників, тож живість
  # доводить пара контролів на фікстурі, а не наявність жертв у дереві.
  describe "the detector itself" do
    let(:seed_line)    { '{ key: "totally_made_up_knob", value: "1", value_type: "integer" }' }
    let(:reader_line)  { "SystemParameter.current(:already_read_elsewhere, default: 1)" }

    it "sees a seeded key (positive control)" do
      expect(SystemParameterDeliveryGate.seeded_keys(seed_line)).to eq([ "totally_made_up_knob" ])
    end

    it "does not invent a key where the seed form is absent (negative control)" do
      expect(SystemParameterDeliveryGate.seeded_keys(reader_line)).to be_empty
    end

    it "counts a literal reader (positive control)" do
      expect(SystemParameterDeliveryGate.literal_read_keys([ "SystemParameter.current(:some_knob, default: 1)" ]))
        .to eq([ "some_knob" ])
    end

    it "does not count a reader named only in a comment (negative control)" do
      docstring = "  #   SystemParameter.current(:some_knob, default: 1)\n" \
                  "  #   SystemParameter.current_values(other_knob: 2)\n"
      expect(SystemParameterDeliveryGate.literal_read_keys([ docstring ])).to be_empty
    end
  end

  # ── Сам інваріант.
  it "leaves no seeded key without a delivery channel" do
    orphans = SystemParameterDeliveryGate.orphans

    expect(orphans).to be_empty,
                       "сідові ключі, яких не читає код — ручка, яку нікому крутити " \
                       "(ARCH.104): #{orphans.sort.join(', ')}. Присуд по кожному окремо: зняти сід ⊥ дротувати " \
                       "читача."
  end
end
