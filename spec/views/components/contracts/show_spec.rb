# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Contracts::Show do
  def build_org(name: "Cherkasy Forest Fund")
    Organization.new(name: name)
  end

  # [TEST.12] Реальний незбережений `Cluster`. ⚠️ `active_threats?` лишається стабом
  # НАВМИСНО — це запит у БД (`ews_alerts.unresolved.critical.exists?`), а не дані
  # запису; підміняємо звертання до сховища, не поведінку моделі.
  def build_cluster(name: "Carpathian-Alpha", health_index: 0.85,
                    total_active_trees: 42, active_threats: false)
    c = Cluster.new(name: name, health_index: health_index, active_trees_count: total_active_trees)
    allow(c).to receive(:active_threats?).and_return(active_threats)
    c
  end

  # 🔴 [TEST.12] Тут мок розщепив ОДНЕ сховище на два незалежні поля.
  # `early_exit_fee_percent` / `min_days_before_exit` —
  # не колонки, а `store_accessor` НАД `cancellation_terms`: на реальному записі
  # заповнити хеш означає заповнити акцесори, і навпаки. `OpenStruct` цього зв'язку
  # не має, тож фікстура з правильними ключами лишала акцесори порожніми, і секція
  # розірвання рендерилась із `0` / `no` / `—` — тобто саме там, де спека вважала
  # її заповненою. Слід розщеплення видно в самій спеці: третій контекст
  # («populated values») існував ЛИШЕ щоб дописати те, чого хеш не дав.
  # ⊕ [DOC-T.131 · W1] Емісію кластера (kwarg `cluster_emission:`) і леджер емісії знято разом
  # із мінтом.
  def build_contract(id: 99, status: :active, org: nil, cluster: nil,
                     total_service_fee: 50_000,
                     start_date: 6.months.ago, end_date: 6.months.from_now,
                     cancellation_terms: nil)
    NaasContract.new(
      id: id,
      status: status,
      organization: org || build_org,
      cluster: cluster,
      total_service_fee: total_service_fee,
      start_date: start_date,
      end_date: end_date,
      cancellation_terms: cancellation_terms
    )
  end

  def render_component(contract:)
    ApplicationController.renderer.render(component_class.new(contract: contract), layout: false)
  end

  describe "contract header" do
    let(:contract) { build_contract(id: 99, status: "active") }
    let(:html) { render_component(contract: contract) }

    it "renders the contract ID in the hero" do
      expect(html).to include("#99")
    end

    it "renders organization name" do
      expect(html).to include("Cherkasy Forest Fund")
    end

    it "renders Contract Identity label" do
      expect(html).to include("Contract Identity")
    end

    it "renders the status in uppercase" do
      expect(html).to include("ACTIVE")
    end

    it "renders no cluster emission (W1)" do
      expect(html).not_to include("Cluster Emission")
    end
  end

  describe "cluster backing asset panel" do
    context "when cluster is present" do
      let(:contract) { build_contract(cluster: build_cluster) }
      let(:html) { render_component(contract: contract) }

      it "renders Backing Asset Health section" do
        expect(html).to include("Backing Asset Health")
      end

      it "renders Cluster Vitality metric" do
        expect(html).to include("Cluster Vitality")
      end

      it "renders Active Soldiers count" do
        expect(html).to include("42")
      end
    end

    context "when cluster is nil" do
      let(:contract) { build_contract(cluster: nil) }
      let(:html) { render_component(contract: contract) }

      it "does not render backing asset panel" do
        expect(html).not_to include("Backing Asset Health")
      end
    end
  end

  describe "legal vault" do
    context "with cancellation_terms present" do
      let(:contract) do
        build_contract(cancellation_terms: {
          "early_exit_fee_percent" => 15,
          # Історичний ключ форфейтури — навмисно: після зрізу W2 (⚖️ founder 2026-12-03, Q1)
          # картка не друкує рядка «спалення нарахованого» навіть тоді, коли ключ лежить у даних.
          "burn_accrued_points" => true,
          "min_days_before_exit" => 30
        })
      end

      let(:html) { render_component(contract: contract) }

      it "renders Cancellation Terms section" do
        expect(html).to include("Cancellation Terms")
      end

      # [ARCH.84] «0%» комісії за дострокове розірвання — ЗАКОННА умова договору,
      # тож `|| 0` робив «умову не задано» невідрізнимим від «розірвання
      # безкоштовне», і саме в панелі LEGAL VAULT. Чесний сусід у тому ж блоці —
      # `min_days_before_exit || "—"`. Грошовий двійник закрито У-ВЕЙ:
      # `calculate_early_exit_fee` знято цілком [BIZ.22, ⚖️ 2026-08-30], тож
      # питання «скільки стягувати за незаданої умови» більше не має предмета.
      context "when the fee term itself is absent" do
        let(:contract) do
          build_contract(cancellation_terms: { "min_days_before_exit" => 30 })
        end

        it "does not print a fabricated zero percent" do
          expect(html).to include("Cancellation Terms")
          expect(html).not_to match(/Early Exit Fee[^<]*<\/[^>]*>\s*<[^>]*>\s*0\s*%/i)
          expect(html).not_to include("0%")
        end
      end

      it "renders the Smart Contract Data section" do
        expect(html).to include("Smart Contract Data")
      end

      # 🔴 Ці три ассерти доти жили в ОКРЕМОМУ контексті, що виставляв акцесори
      # руками поверх хеша-заглушки `{"present" => true}` — ключа, якого в схемі
      # немає. Контекст був не зайвою ретельністю, а протезом: мок розщепив
      # сховище, тож заповнений хеш не давав значень, і їх довелося дописувати
      # другим шляхом. На реальному записі шлях один, тож і контекст один.
      it "renders the values the terms hash itself carries" do
        expect(html).to include(">15%<")
        expect(html).to include(">30<")
      end

      # Клас СЛОВО (`05_05 §3.2`): рядок «спалити нараховане: так» без механізму обіцяв би
      # клієнтові дію, якої продукт не виконує.
      it "prints no forfeiture row, even with the legacy key in the data" do
        expect(html).not_to include("Burn Accrued")
        expect(html).not_to include(">Yes<")
      end
    end

    context "without cancellation terms" do
      let(:html) { render_component(contract: build_contract(cancellation_terms: nil)) }

      it "still renders the legal vault without cancellation section" do
        expect(html).to include("Smart Contract Data")
      end
    end
  end

  describe "backing asset alert states" do
    it "flags vitality in the danger accent when cluster health is below 70%" do
      contract = build_contract(cluster: build_cluster(health_index: 0.5))
      html = render_component(contract: contract)
      expect(html).to include(">50%<")
      expect(html).to include("text-status-danger-accent")
    end

    it "renders a DANGER threat status when the cluster has active threats" do
      contract = build_contract(cluster: build_cluster(active_threats: true))
      html = render_component(contract: contract)
      expect(html).to include("DANGER")
    end

    # 🔴 [ARCH.84] Передумова цього приклада ПОМЕРЛА. Тут стояло «гард проти nil, якого
    # модель не вміє віддати» — і воно було правдою рівно доти, доки ридер підставляв
    # `|| 1.0`. Тепер `nil` є ЗВИЧАЙНИМ станом кластера, тож гілка не гард, а поведінка,
    # і пінити її треба як поведінку: не «0%» (це вимір, і то найгірший), а власний стан.
    it "renders «not measured» — never a fabricated 0% — when the cluster has no reading" do
      cluster = build_cluster
      allow(cluster).to receive(:health_index).and_return(nil)

      html = render_component(contract: build_contract(cluster: cluster))

      expect(html).to include(I18n.t("ui.measurement.not_measured"))
      expect(html).not_to include(">0%<")
    end

    # 🔴 Пара до попереднього, і саме вона робить його доказовим: невиміряний кластер
    # НЕ сміє дістати тривожну пульсацію (її підстава — вимір), а виміряний поганий —
    # мусить. Без цієї пари обидва стани злились би в «не зелений».
    it "withholds the degradation alarm from an unmeasured cluster but keeps it for a measured bad one" do
      unmeasured = build_cluster
      allow(unmeasured).to receive(:health_index).and_return(nil)
      measured_bad = build_cluster(health_index: 0.2)

      unmeasured_html = render_component(contract: build_contract(cluster: unmeasured))
      measured_html   = render_component(contract: build_contract(cluster: measured_bad))

      # [UI.3] Детектор ПЕРЕНЕСЕНО з `animate-pulse` на колір: рух знято з вузла,
      # що несе текст, а розрізняльну роль ніс і несе колір. Логіка пари
      # (невиміряний ⊥ виміряний-поганий) лишається та сама.
      expect(unmeasured_html).not_to include("text-status-danger-accent")
      expect(measured_html).to include("text-status-danger-accent")
    end
  end

  describe "hero with missing optional fields [coverage / defensive]" do
    it "renders the hero when organization and contract dates are nil" do
      contract = build_contract(start_date: nil, end_date: nil)
      contract.organization = nil
      html = render_component(contract: contract)
      expect(html).to include("Contract Identity")
    end
  end
end
