# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Dashboard::MapNode do
  # [TEST.12] Реальний незбережений `Tree`, і фікстура годує ДЖЕРЕЛА, а не результати.
  # `current_stress` — не колонка, а похідна (`latest_stress_index.to_f`), тож мок, який
  # клав її напряму, робив саме перетворення неперевірним і дозволяв задати комбінацію,
  # недосяжну на реальному записі.
  # 🔴 [ARCH.99] Другою похідною тут був `charge_percentage`, і подача її напряму
  # ховала не одиницю, а ПОРІГ: `map_controller` розгалужувався на `charge < 30`, тоді
  # як реальний вхід дає 18 % завжди. Тобто фікстура приховувала не хибне число, а
  # згорнуту гілку — величину знято цілком, разом із самим атрибутом.
  #
  # 🔴 `status` тепер ходить через справжній enum (`active/dormant/removed/deceased`),
  # тому вигадані `"stress"`/`"anomaly"` тут більше неможливі: вони належать ІНШІЙ моделі
  # (`TelemetryLog#bio_status` — самозвіт здоровʼя з пакета), і саме через них єдиний
  # статус, на який зважає `map_controller.js`, не перевірявся ніде.
  def build_tree(id: 3, did: "SNET-00000003", latitude: 49.44, longitude: 32.06,
                 latest_stress_index: 0.3, latest_voltage_mv: 4744, status: :active)
    Tree.new(
      id: id,
      did: did,
      latitude: latitude,
      longitude: longitude,
      latest_stress_index: latest_stress_index,
      latest_voltage_mv: latest_voltage_mv,
      status: status
    )
  end

  def render_component(tree:)
    component_class.new(tree: tree).call
  end

  let(:tree) { build_tree }
  let(:html) { render_component(tree: tree) }

  describe "div ID" do
    it "renders the map_node div with the correct tree ID" do
      expect(html).to include('id="map_node_3"')
    end
  end

  describe "data attributes for Stimulus" do
    it "sets the map_target to node" do
      expect(html).to include('data-map-target="node"')
    end

    it "sets the DID data attribute" do
      expect(html).to include('data-did="SNET-00000003"')
    end

    it "sets the latitude data attribute" do
      expect(html).to include("data-lat=")
      expect(html).to include("49.44")
    end

    it "sets the longitude data attribute" do
      expect(html).to include("data-lng=")
      expect(html).to include("32.06")
    end

    it "sets the stress data attribute" do
      expect(html).to include("data-stress=")
      expect(html).to include("0.3")
    end

    # 🔴 [ARCH.99] Носій ВИДАЛЕННЯ. Доти пін вимагав `data-charge="72"` — і саме
    # цей атрибут згортав рішення в `map_controller`: здорове дерево давало 18 %,
    # тож `charge < 30` було істинне завжди, і смарагдовий гомеостаз лишався
    # недосяжним для БУДЬ-ЯКОГО вузла — карта фарбувала ліс жовтим назавжди.
    # Спека цього не бачила, бо фікстура подавала відсоток напряму.
    it "emits no charge attribute — the map must not branch on a fabricated level" do
      expect(html).not_to include("data-charge")
    end

    it "sets the status data attribute" do
      expect(html).to include('data-status="active"')
    end

    # 🔴 [ARCH.84] Невиміряний стрес НЕ друкується взагалі — і це не косметика:
    # `.to_f` тут був ридер-підстановкою (nil → 0.0), а нуль у `map_controller`
    # означає смарагдовий «гомеостаз». Тобто дерево, якого нічний прохід не бачив
    # жодного разу, малювалось найздоровішим на карті. Відсутність атрибута
    # контролер читає окремим станом (порожнє кільце без пульсу).
    it "omits the stress attribute entirely when the tree was never analysed" do
      html = render_component(tree: build_tree(latest_stress_index: nil))

      expect(html).not_to include("data-stress")
      # ⊥ Решта вузла лишається: позиція й статус виміром стресу не гейтовані.
      expect(html).to include('data-status="active"')
      expect(html).to include("data-did=")
    end

    # ⊥ Ліхтар: справжній нуль ДРУКУЄТЬСЯ — «виміряно нулем» ≠ «не виміряно».
    it "still prints a genuinely measured zero" do
      html = render_component(tree: build_tree(latest_stress_index: 0.0))

      expect(html).to include('data-stress="0.0"')
    end
  end

  # Мапа мусить розрізняти дерево, що горить. Ознака — за критичною незакритою тривогою, а не за будь-якою: інакше збій
  # прошивки малював би пожежу. Вигляд маркера тримає браузерний приклад.
  describe "threat" do
    def threat_of(*alerts)
      tree = build_tree
      alerts.each { |alert| tree.unresolved_ews_alerts.build(alert) }
      render_component(tree: tree)[/data-threat="([^"]*)"/, 1]
    end

    it "names the kind of the critical alert, the fire first" do
      silence = { severity: :critical, alert_type: :field_audit }

      expect(threat_of(silence)).to eq("field_audit")
      expect(threat_of(silence, { severity: :critical, alert_type: :fire_detected })).to eq("fire_detected")
    end

    it "says nothing about a calm tree or a lesser alert" do
      expect(threat_of).to be_nil
      expect(threat_of({ severity: :medium, alert_type: :firmware_fault })).to be_nil
    end
  end

  describe "different tree statuses" do
    # 🔴 `map_controller.js` гілкується рівно на двох статусах: `removed` — danger-маркер,
    # `deceased` — сірий диск без пульсу. Доти спека ходила вигаданими `"stress"`/`"anomaly"`
    # з чужої моделі. Шлях штатний — `Tree#decommission!`/`#declare_deceased!` переводять сюди
    # й шлють `broadcast_map_update`. Вигляд маркера тримає браузерний приклад.
    it "passes the statuses the map controller branches on" do
      %i[removed deceased].each do |state|
        html = render_component(tree: build_tree(status: state))

        expect(html).to include(%(data-status="#{state}"))
      end
    end

    it "renders a dormant tree's status verbatim" do
      expect(render_component(tree: build_tree(status: :dormant))).to include('data-status="dormant"')
    end
  end

  describe "zero values" do
    # ⚠️ Пін на ЗНАЧЕННЯ, не на присутність атрибута: `data-stress=` рендериться
    # безумовно для будь-якого числа, тож попередня форма була зелена і при
    # правильній, і при зламаній обробці нуля.
    it "renders a zeroed node with explicit zeros, not blanks" do
      html = render_component(tree: build_tree(latest_stress_index: 0.0, latest_voltage_mv: 0))

      expect(html).to include('data-stress="0.0"')
    end
  end
end
