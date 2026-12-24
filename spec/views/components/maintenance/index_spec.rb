# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Maintenance::Index do
  # 🔴 [TEST.12] Тут стояв ЛОКАЛЬНИЙ `def mock_pagy`, що віддавав рівно ту
  # `OpenStruct`-підробку, яку `spec/quality/pagy_fixture_is_real_spec.rb`
  # оголошує вимерлою: `vars` (методу з таким іменем `Pagy::Offset` не має),
  # публічний `series` (у гема `protected`) і `count`/`last` як НЕЗАЛЕЖНІ поля,
  # тоді як гем виводить `last` із `count`/`limit` — тобто стан, недосяжний за
  # побудовою. Гейт лишався зеленим, бо міряє СПІЛЬНИЙ хелпер, а локальне
  # визначення затінює його всередині файлу. Фікстура тепер приходить із дому
  # (`PhlexComponentHelper#mock_pagy` → справжній `Pagy::Offset`); межу тримає
  # `spec/quality/shared_fixture_home_spec.rb`.

  def build_user(first_name: "Ivan", last_name: "Koval")
    User.new(first_name: first_name, last_name: last_name)
  end

  # [TEST.12] `display_identifier` тут мок оголошував ЯВНО, тож рядок «ціль» рендерився —
  # це слабший випадок, ніж у `show_spec`, і так його й треба читати. Реальним він стає
  # заради самого зв'язку: на `Tree` ідентифікатор ПОХІДНИЙ від `did`, тож розійтись
  # із моделлю більше нема чому.
  def build_maintainable(did: "SNET-00000042")
    Tree.new(did: did)
  end

  # 🔴 Вартість тепер ПОХІДНА: доти фікстура подавала `total_cost` числом, тобто
  # компонент форматував значення, якого модель не обчислювала. Ставку не дублюємо —
  # вхід задається годинами й запчастинами, як у справжньому записі.
  def build_record(id: 1, action_type: :inspection, performed_at: 2.hours.ago,
                   hardware_verified: false, labor_hours: nil, parts_cost: nil,
                   photos_count: 0, maintainable_type: "Tree",
                   user: nil, maintainable: nil, notes: "Routine check")
    rec_user = user || build_user
    rec_maintainable = maintainable || build_maintainable

    # photos_attachments mock
    photos_mock = instance_double(ActiveRecord::Associations::CollectionProxy, size: photos_count)

    r = MaintenanceRecord.new(
      id: id,
      action_type: action_type,
      performed_at: performed_at,
      hardware_verified: hardware_verified,
      labor_hours: labor_hours,
      parts_cost: parts_cost,
      user: rec_user,
      maintainable: rec_maintainable,
      notes: notes
    )
    r.maintainable_type = maintainable_type
    # Стаб ActiveStorage лишається — він підміняє БЛОБИ, а не наш запис (та сама межа,
    # що в `show_spec`: підмінюємо сховище файлів, не поведінку моделі).
    r.define_singleton_method(:photos_attachments) { photos_mock }
    r
  end

  def render_component(records:, pagy:, **options)
    ApplicationController.renderer.render(
      component_class.new(records: records, pagy: pagy, **options),
      layout: false
    )
  end

  let(:record) { build_record }
  let(:html) { render_component(records: [ record ], pagy: mock_pagy) }

  # =========================================================================
  # [E.20] МАРКЕР «ЧЕКАЄ ПІДПИСУ» У САМОМУ РЯДКУ
  # Він стоїть у рядку, а не лише за фільтром, свідомо: фільтр знаходить того, хто
  # вже ШУКАЄ, а подавач заявки не шукає — він вважає, що подав.
  # =========================================================================
  describe "biomass claim marker" do
    def biomass_row(attested_by_id: nil)
      r = build_record(id: 42, action_type: :biomass_extraction, notes: "Biomass extraction")
      r.biomass_yield_kg = 125.5
      r.attested_by_id = attested_by_id
      r
    end

    it "мовчить на не-biomass рядку" do
      expect(html).not_to include("Awaiting attestation")
    end

    it "називає незасвідчену заявку просто в реєстрі" do
      out = render_component(records: [ biomass_row ], pagy: mock_pagy)
      expect(out).to include("Awaiting attestation")
    end

    it "мовчить на підписаній заявці" do
      out = render_component(records: [ biomass_row(attested_by_id: 99) ], pagy: mock_pagy)
      expect(out).not_to include("Awaiting attestation")
    end

    it "пропонує чергу «чекають засвідчення» у смузі фільтрів" do
      expect(html).to include("pending_attestation=1")
    end
  end

  describe "header" do
    it "renders the Maintenance Records heading" do
      expect(html).to include("Maintenance Records")
    end

    # 🔴 [TEST.12] Доти пін стояв на «2 interventions», і двійка була ДЕФОЛТОМ
    # локальної підробки — тобто приклад доводив збіг із фікстурою, а не те, що
    # компонент читає `pagy.count`. Тепер лічильник задається явно й НЕ дорівнює
    # `records.size` (7 проти 1), тож пін розрізняє два джерела, які на дефолті
    # виглядали б однаково.
    it "renders the record count from pagy, not the rendered slice" do
      html = render_component(records: [ record ], pagy: mock_pagy(count: 7))

      expect(html).to include("7 interventions")
    end

    it "renders Register Intervention link" do
      expect(html).to include("Register Intervention")
    end
  end

  # [UI.7] Черга «чекають засвідчення» на другій сторінці ставала повним журналом.
  describe "active filter" do
    def filtered(filters)
      Nokogiri::HTML.fragment(render_component(records: [ record ], pagy: mock_pagy(count: 120), filters: filters))
    end

    it "travels with the page link and is named on the page" do
      doc = filtered(pending_attestation: "1")

      expect(doc.at_css("a[rel=next]")["href"]).to eq("/maintenance_records?page=2&pending_attestation=1")
      expect(doc.css("a[aria-current]").map { |link| link["href"] })
        .to eq([ "/maintenance_records?pending_attestation=1" ])
      expect(doc.text).to include("Filtered view")
    end

    it "marks exactly the chosen action type" do
      expect(filtered(action_type: "repair").css("a[aria-current]").map { |link| link["href"] })
        .to eq([ "/maintenance_records?action_type=repair" ])
    end

    it "keeps the full journal free of filter claims" do
      doc = filtered({})

      expect(doc.at_css("a[rel=next]")["href"]).to eq("/maintenance_records?page=2")
      expect(doc.css("a[aria-current]")).to be_empty
      expect(doc.text).not_to include("Filtered view")
    end
  end

  describe "action type filters" do
    it "renders filter links for each action type" do
      expect(html).to include("inspection")
      expect(html).to include("repair")
      expect(html).to include("installation")
    end

    it "renders a verified-only filter" do
      expect(html).to include("Verified Only")
    end

    it "renders a clear filter link" do
      expect(html).to include("Clear")
    end
  end

  describe "table rows" do
    it "renders technician name" do
      expect(html).to include("Ivan Koval")
    end

    # 🔴 [I18N.1] Доти цей приклад пінив СИРИЙ токен — тобто вимагав неперекладеної
    # мітки в рядку. Пін мусить жити в НЕ-базовій локалі: в англійській мітка
    # («Inspection») від токена відрізняється лише регістром, тож база до дефекту
    # сліпа. Негативна половина ловить регресію назад на enum.
    it "renders the localized action label in the row, never the raw enum token" do
      uk_html = I18n.with_locale(:uk) { render_component(records: [ record ], pagy: mock_pagy) }

      expect(uk_html).to include("Огляд")
      expect(uk_html).not_to include(">inspection<")
    end

    it "renders the maintainable type" do
      expect(html).to include("Tree")
    end

    it "renders the DID of the maintainable" do
      expect(html).to include("SNET-00000042")
    end

    it "renders a timestamp for performed_at" do
      # performed_at is 2.hours.ago, formatted as dd.mm.yy // HH:MM
      expect(html).to match(/\d{2}\.\d{2}\.\d{2} \/\/ \d{2}:\d{2}/)
    end
  end

  describe "hardware verified indicator" do
    it "renders the verified checkmark for hardware_verified records" do
      verified_record = build_record(hardware_verified: true)
      html = render_component(records: [ verified_record ], pagy: mock_pagy)
      expect(html).to include("✓")
    end

    it "renders the pending indicator for unverified records" do
      html = render_component(records: [ build_record(hardware_verified: false) ], pagy: mock_pagy)
      expect(html).to include("◌")
    end
  end

  describe "photo count" do
    it "renders photo count when photos are attached" do
      record_with_photos = build_record(photos_count: 3)
      html = render_component(records: [ record_with_photos ], pagy: mock_pagy)
      expect(html).to include("📷 3")
    end

    it "renders em dash when no photos attached" do
      html = render_component(records: [ build_record(photos_count: 0) ], pagy: mock_pagy)
      expect(html).to include("—")
    end
  end

  describe "cost display" do
    it "renders cost in dollars when total_cost is positive" do
      record_with_cost = build_record(labor_hours: 2.0, parts_cost: 175.50)
      expected = (2.0 * MaintenanceRecord::LABOR_RATE_PER_HOUR) + 175.50

      html = render_component(records: [ record_with_cost ], pagy: mock_pagy)
      expect(html).to include("$#{expected.round(2)}")
    end
  end

  describe "empty state" do
    it "renders no interventions message when records are empty" do
      html = render_component(records: [], pagy: mock_pagy(count: 0))
      expect(html).to include("No interventions recorded")
    end
  end

  describe "action badge fallback" do
    # ⚠️ Досяжно ЛИШЕ стабом ридера — `action_type` справжній enum (див. `show_spec`).
    it "uses the gray fallback color for an unknown action_type" do
      rec = build_record
      allow(rec).to receive(:action_type).and_return("calibration")

      html = render_component(records: [ rec ], pagy: mock_pagy)
      expect(html).to include("text-gaia-text-subtle")
    end
  end

  describe "row with missing user, maintainable and timestamp" do
    it "renders gracefully when those fields are nil" do
      rec = build_record(performed_at: nil)
      rec.user = nil
      rec.maintainable = nil
      # 🔴 Порядок несучий: занулення поліморфної асоціації зчищає Й `maintainable_type`,
      # тож без цього рядка приклад перевіряв би вже іншу гілку — «типу немає» замість
      # реального стану «FK занулено, тип лишився». Мок цього не показував: у ньому два
      # поля були незалежні, і рядок «Tree //» виживав випадково.
      rec.maintainable_type = "Tree"
      html = render_component(records: [ rec ], pagy: mock_pagy)
      expect(html).to include("Tree //") # maintainable_type still renders
      expect(html).to include("—")        # maintainable&.display_identifier || "—"
    end
  end

  # ⚖️ [SEC.37, founder 2026-10-25] Рядок — у зоні СВОЄЇ ділянки, з абревіатурою зони.
  describe "performed_at in each row's site zone [SEC.37]" do
    it "prints the row in its site zone" do
      tree = Tree.new(did: "SNET-00000042", cluster: Cluster.new(time_zone: "Asia/Tokyo"))
      record = build_record(performed_at: Time.utc(2026, 5, 23, 20, 0, 0), maintainable: tree)

      expect(render_component(records: [ record ], pagy: mock_pagy)).to include("24.05.26 // 05:00 JST")
    end
  end
end
