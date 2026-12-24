# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Alerts::Index do
  # Component is i18n-aware. Existing assertions match the English copy.
  around { |ex| I18n.with_locale(:en) { ex.run } }

  # 🔴 [SEC.31] Цей пін стереже не компонент, а ПІДСТАВУ чужого реєстрового рядка.
  # `browser_contour_registry` оголошує гілку `alerts#index` недосяжною саме тому,
  # що фільтр не може подати значення поза enum'ом — тобто недосяжність тримається
  # на ВІДНОШЕННІ двох множин, і жоден приклад доти його не перевіряв. Правка, що
  # додасть у фільтр значення, якого enum не має, зробить ту підставу хибною
  # мовчки: реєстр лишиться зеленим, бо він судить форму рядка, не його правду.
  # ⚠️ Чесна межа: розходження в бік «зайве у фільтрі» ламає й сам рендер, тож
  # клас частково ГУЧНИЙ. Цінність піна не в тому, що дефект був би тихим, а в
  # тому, що він називає ПРИЧИНУ (решта прикладів упали б як обвал рендера) і
  # стереже підставу чужого рядка — на випадок, коли розійдеться інший бік:
  # enum звузиться, а фільтр лишиться повним.
  let(:html)   { render_component(alerts: alerts, pagy: mock_pagy(count: 63), organization: org) }
  let(:alerts) { [ build_alert(id: 1, severity: "critical"), build_alert(id: 2, severity: "medium") ] }
  let(:org)    { build_org }

  it "не пропонує severity, якої модель не знає" do
    expect(described_class::FILTER_SEVERITIES).to all(satisfy { |s| EwsAlert.severities.key?(s) })
  end

  # 🔴 [TEST.12] Реальний незбережений `EwsAlert`, і вирішальне тут не типи, а
  # ПОХІДНИЙ предикат: сторінка рендерить `Alerts::Row`, який гілкується на
  # `status_resolved?`, а мок оголошував лише `status`. `OpenStruct` віддавав на
  # предикат `nil`, тож рядок був «не resolved» ЗАВЖДИ — і resolved-вигляд не
  # перевірявся тут ніде. Сусідній `row_spec` деривував його чесно, тобто дефект
  # указувала асиметрія двох спек однієї родини.
  def build_alert(id: 1, alert_type: :fire_detected, severity: :critical, status: :active)
    EwsAlert.new(id: id, alert_type: alert_type, severity: severity, status: status, created_at: Time.current)
  end

  # [TEST.12] Реальний незбережений `Organization`. `TurboStreams::Name.org`
  # (lib/turbo_streams/name.rb) деривує адресу стріму fail-closed із `.id` і
  # `.stream_epoch` — обидва РЕАЛЬНІ методи моделі (колонка `stream_epoch integer
  # DEFAULT 1 NOT NULL`), не поля, що фікстура собі призначає. `stream_epoch`
  # несе саму адресу стріму [SEC.25 Ф3] — без нього дім імен падає fail-closed, і
  # це правильно: `_e` без числа було б одним іменем на всі покоління.
  def build_org(id: 42, name: "ForestCorp", stream_epoch: 7)
    Organization.new(id: id, name: name, stream_epoch: stream_epoch)
  end


  describe "turbo stream subscription" do
    it "includes turbo-cable-stream-source when organization is provided" do
      expect(html).to include("turbo-cable-stream-source")
    end

    it "subscribes to org-specific stream channel" do
      expect(html).to include("turbo-cable-stream-source")
      # The stream name is signed/base64-encoded; verify the raw channel attribute is present
      expect(html).to include('channel="Turbo::StreamsChannel"')
    end

    it "does not render turbo stream when organization is nil" do
      html = render_component(alerts: alerts, pagy: mock_pagy(count: 63), organization: nil)
      expect(html).not_to include("ews_alerts_org_")
    end
  end

  describe "header section" do
    # [I18N.1-нейминг] Див. system_audits: сторінка з однією секцією не повторює
    # власне ім'я — воно приходить із layout (h1), а не з компонента.
    it "does not duplicate the page name the layout already renders" do
      expect(html).not_to include("Active Threats Matrix")
    end

    it "renders the monitoring subtitle" do
      expect(html).to include("Monitoring live telemetry")
    end

    # [UI.20] Фільтр іменує його видимий текст (WCAG 2.5.3): `aria-label` перекривав його
    # фразою, яка в трьох мовах не містила навіть слова з кнопки.
    %w[all critical medium low].each do |label|
      it "names the «#{label}» filter link by its visible text — no aria-label" do
        link = Nokogiri::HTML.fragment(html).css("a").find { |a| a.text.strip == label }
        expect(link).not_to be_nil
        expect(link["aria-label"]).to be_nil
      end
    end
  end

  describe "table structure" do
    it "renders Severity column header" do
      expect(html).to include("Severity")
    end

    it "renders alerts_list tbody id" do
      expect(html).to include('id="alerts_list"')
    end

    # 🔴 Приклад, який доти НЕ МІГ існувати: `status_resolved?` приходив із мока
    # як `nil`, тож СКРІЗЬ ЧЕРЕЗ СТОРІНКУ список малював незакриту тривогу для
    # будь-якого статусу. ⚠️ Не читай це як «resolved не покритий ніде» — сусідній
    # `row_spec` тримає його чесно (мутація валить обидва приклади). Дім дефекту
    # саме в АСИМЕТРІЇ: одна спека родини деривує предикат, друга його вигадує,
    # і сторінковий тракт лишався єдиним, де закритий стан не рендерився ніколи.
    # Пін тримає ОБИДВА боки — присутність закритого вигляду і відсутність
    # активного: сама лише присутність зелена й тоді, коли рендеряться обидва.
    it "renders a resolved alert in its resolved presentation, not the active one" do
      out = render_component(alerts: [ build_alert(status: :resolved) ], pagy: mock_pagy(count: 1), organization: org)

      expect(out).to include("✓ Closed")
      # [UI.3] Доти дискримінатором тут стояла `opacity-40` — і вона ж була
      # дефектом (2.46:1). Роль перебрав власний фон; пара «має sunken ⊥ не має
      # hover:sunken» лишається двобічною, як і задумано вище.
      expect(out).to include("bg-gaia-surface-sunken")
      expect(out).not_to include("hover:bg-gaia-surface-sunken")
    end
  end

  describe "pagination" do
    it "renders pagination links" do
      expect(html).to include("page=")
    end

    # [UI.7] Доти «Далі» вело на `/alerts?page=2`: критичні ставали всіма, закриті — активними.
    it "carries the active filters into the page link and marks the chosen chip" do
      doc = Nokogiri::HTML.fragment(
        render_component(alerts: alerts, pagy: mock_pagy(count: 63), organization: org,
                         filters: { status: "resolved", severity: "critical" })
      )

      expect(doc.at_css("a[rel=next]")["href"]).to eq("/alerts?page=2&severity=critical&status=resolved")
      expect(doc.css("a[aria-current]").map { |link| link.text.strip }).to eq([ "critical", "closed" ])
      expect(doc.text).to include("Filtered view")
    end

    # `/alerts` без фільтрів показує лише активні: «показати всі» з екрана закритих обіцяло б те,
    # чого там немає.
    it "promises only the active alerts behind the reset link" do
      link = Nokogiri::HTML.fragment(
        render_component(alerts: alerts, pagy: mock_pagy(count: 1), organization: org, filters: { status: "resolved" })
      ).css("a[href='/alerts']").map { |a| a.text.strip }

      expect(link).to include("Show all active")
    end

    it "claims no filter on the full list" do
      expect(html).not_to include("Filtered view")
      expect(Nokogiri::HTML.fragment(html).css("a[aria-current]")).to be_empty
    end
  end

  # 🔴 [UI.6] Докстрінг компонента сам називає це проводкою в ДВА щаблі:
  # «current_user тут транзитний — сам список його не вживає, але веде далі в
  # Alerts::Row, де від нього залежить видимість кнопки закриття. Проводка мусить
  # пройти ОБИДВА щаблі: контролер → Index → Row.» Жоден приклад доти не подавав
  # `current_user:` узагалі (дефолт компонента — `nil`), тож сам факт передачі
  # `Index → Alerts::Row.new(current_user:)` не перевірявся тут НІКОЛИ — а
  # контролер (`alerts_controller#index`) передає його ЗАВЖДИ. `Row`-предикат
  # (`forest_commander?`) уже доведений мутацією в `row_spec`; тут — лише сам
  # ЩАБЕЛЬ проводки.
  describe "current_user проводка в Alerts::Row [UI.6]" do
    it "forester+, поданий у Index, дістає кнопку закриття в рядку" do
      out = render_component(alerts: [ build_alert(status: :active) ], pagy: mock_pagy(count: 1),
                             organization: org, current_user: build_stubbed(:user, :forester))
      expect(out).to include("Close alert")
    end

    it "subscriber, поданий у Index, тієї самої кнопки не дістає" do
      out = render_component(alerts: [ build_alert(status: :active) ], pagy: mock_pagy(count: 1),
                             organization: org, current_user: build_stubbed(:user, :subscriber))
      expect(out).not_to include("Close alert")
    end
  end
end
