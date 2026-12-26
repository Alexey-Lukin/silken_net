# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe TreeChronicle::TextFormatter do
  # 🔴 [I18N.1] Свідки локалізації. Приклади нижче пінять БАЗОВУ локаль, а в ній
  # шаблон і його англійський попередник збігаються ПОБАЙТОВО — тобто вони зелені
  # і до, і після переведення на ключі, тож нічого про механізм не доводять. Ці —
  # у не-базовій, з негативною половиною на регресію назад в англійську.
  describe "localization (non-base locale)" do
    it "takes the maintenance title from the label home, not from .humanize" do
      record = MaintenanceRecord.new(action_type: :repair)

      expect(I18n.with_locale(:uk) { described_class.maintenance_title(record) }).to eq("Ремонт")
      expect(I18n.with_locale(:uk) { described_class.maintenance_title(record) }).not_to include("Repair")
    end

    # Українська розрізняє три форми на 1/3/7, тож англійське `-s` тут ховає
    # цілий клас. Форми дає `rails-i18n` через `distance_of_time_in_words` —
    # власного plural-блоку в ключі немає. ⊕ Цей приклад є ДРУГИМ свідком тієї
    # самої осі, що «sub-day» нижче: мутація на добову шкалу червонить обидва,
    # і це подвійне покриття, а не колізія.
    it "agrees the duration noun with the number (three Ukrainian forms)" do
      alert = ->(days) {
        EwsAlert.new(created_at: Time.zone.now - days.days, resolved_at: Time.zone.now)
      }

      texts = I18n.with_locale(:uk) do
        [ 1, 3, 7 ].map { |d| described_class.recovery_description(alert.call(d)) }
      end

      expect(texts[0]).to include("1 день")
      expect(texts[1]).to include("3 дні")
      expect(texts[2]).to include("7 днів")
    end
  end

  describe ".homeostasis_title" do
    it "returns the homeostasis title" do
      expect(described_class.homeostasis_title).to eq("Homeostasis status band")
    end
  end

  describe ".homeostasis_description" do
    context "when avg_z is present" do
      let(:insight) { OpenStruct.new(avg_z: 29.4) }

      # ⛔ [E.64 ⚖️ 2026-09-05] Рядок ніс ДВІ хиби, і обидві пінились тут як норма:
      # «σ» як одиницю для БЕЗРОЗМІРНОГО Z (σ — параметр Прандтля, інша величина;
      # клас ARCH.86 «unit: kOhm») і слово «stable» — твердження про поведінку,
      # виведене з ОДНОГО добового середнього. Вердикт «гомеостаз» лишається (він
      # зі `stress_index`, багатосигнального); Z тепер подано як те, чим є — число.
      it "shows Z as a plain number, with no fabricated unit and no stability claim" do
        result = described_class.homeostasis_description(insight)
        expect(result).to include("29.4")
        expect(result).not_to include("σ")
        expect(result).not_to include("stable")
      end
    end

    context "when avg_z is nil" do
      let(:insight) { OpenStruct.new(avg_z: nil) }

      it "falls back to N/A" do
        result = described_class.homeostasis_description(insight)
        expect(result).to include("N/A")
        expect(result).not_to include("σ")
      end
    end
  end

  describe ".stress_title" do
    it "returns the stress title" do
      expect(described_class.stress_title).to eq("Elevated Stress Detected")
    end
  end

  describe ".stress_description" do
    context "when stress_index and max_temp are present" do
      let(:insight) { OpenStruct.new(stress_index: 0.753, max_temp: 42) }

      it "includes stress percentage and temperature" do
        result = described_class.stress_description(insight)
        expect(result).to include("75.3%")
        expect(result).to include("42°C")
        expect(result).to include("Recommendation: monitoring")
      end
    end

    # [ARCH.84] Доти цей приклад цементував дефект — і найгірше, що чесна
    # відповідь на те саме питання стояла ТРЬОМА рядками нижче («falls back to
    # N/A for temperature»). Пін цілиться у відбиток («Stress index: N/A.»), бо
    # голий `include("N/A")` пройшов би через сусідню температуру.
    context "when stress_index is nil" do
      let(:insight) { OpenStruct.new(stress_index: nil, max_temp: 38) }

      it "names the unmeasured state instead of a fabricated zero" do
        result = described_class.stress_description(insight)
        expect(result).to include("Stress index: N/A.")
        expect(result).not_to include("Stress index: 0")
      end
    end

    # ⊥ Ліхтар: нуль тут ДОСЯЖНИЙ — здорове дерево дає рівно `0.0`, тож без цієї
    # половини «не виміряно» не відрізнити від «виміряли, вийшов нуль».
    context "when stress_index is a measured zero" do
      let(:insight) { OpenStruct.new(stress_index: 0.0, max_temp: 21) }

      it "prints it as a number" do
        expect(described_class.stress_description(insight)).to include("Stress index: 0.0%.")
      end
    end

    context "when max_temp is nil" do
      let(:insight) { OpenStruct.new(stress_index: 0.5, max_temp: nil) }

      it "falls back to N/A for temperature" do
        result = described_class.stress_description(insight)
        expect(result).to include("Max temperature: N/A.")
      end
    end
  end

  describe ".fraud_title" do
    it "returns the fraud title" do
      expect(described_class.fraud_title).to eq("AI Guard Anomaly")
    end
  end

  describe ".fraud_description" do
    context "when deviation_from_baseline is present" do
      # deviation_from_baseline — частка 0.0..1.0 (InsightGeneratorService#calculate_deviation);
      # раніше стаб був pre-scaled 47.2 і маскував рендер "0.35%" замість "35%".
      let(:insight) { OpenStruct.new(deviation_from_baseline: 0.472) }

      it "renders the deviation fraction as a percentage" do
        result = described_class.fraud_description(insight)
        expect(result).to include("47.2%")
        expect(result).to include("AI Guard detected anomaly")
      end
    end

    context "when deviation_from_baseline is nil" do
      let(:insight) { OpenStruct.new(deviation_from_baseline: nil) }

      it "falls back to N/A" do
        result = described_class.fraud_description(insight)
        expect(result).to end_with("> N/A")
      end
    end
  end

  describe ".alert_icon" do
    {
      "fire_detected"     => "🔥",
      "chainsaw_detected" => "🪚",
      "severe_drought"    => "💧",
      "system_fault"      => "⚠",
      "field_audit"       => "🔍",
      "firmware_fault"    => "⚙"
    }.each do |alert_type, expected_icon|
      it "returns #{expected_icon} for #{alert_type}" do
        expect(described_class.alert_icon(alert_type)).to eq(expected_icon)
      end
    end

    it "returns ⚠ for unknown alert types" do
      expect(described_class.alert_icon("unknown_type")).to eq("⚠")
    end

    it "handles symbol input via to_s" do
      expect(described_class.alert_icon(:fire_detected)).to eq("🔥")
    end
  end

  describe ".alert_title" do
    {
      "fire_detected"     => "Fire Detected",
      "chainsaw_detected" => "Suspected Logging",
      "severe_drought"    => "Severe Drought",
      "system_fault"      => "System Fault",
      "field_audit"       => "Field Audit",
      "firmware_fault"    => "Firmware Fault"
    }.each do |alert_type, expected_title|
      it "returns '#{expected_title}' for #{alert_type}" do
        alert = OpenStruct.new(alert_type: alert_type)
        expect(described_class.alert_title(alert)).to eq(expected_title)
      end
    end

    it "humanizes unknown alert types" do
      alert = OpenStruct.new(alert_type: "custom_alert")
      expect(described_class.alert_title(alert)).to eq("Custom alert")
    end
  end

  describe ".alert_description" do
    it "returns the alert message when present" do
      alert = OpenStruct.new(message: "Temperature exceeded 60°C")
      expect(described_class.alert_description(alert)).to eq("Temperature exceeded 60°C")
    end

    it "returns fallback text when message is nil" do
      alert = OpenStruct.new(message: nil)
      expect(described_class.alert_description(alert)).to eq("Alert triggered")
    end
  end

  describe ".recovery_title" do
    it "returns the recovery title" do
      expect(described_class.recovery_title).to eq("Incident Resolved")
    end
  end

  describe ".recovery_description" do
    # Реальний запис: тривалість лічить `EwsAlert#occurred_at`, і підробка віддавала б те, чого модель не каже.
    def closed_alert(created_at:, resolved_at: Time.current, **attributes)
      EwsAlert.new(created_at: created_at, resolved_at: resolved_at, **attributes)
    end

    it "includes the duration in days" do
      result = described_class.recovery_description(closed_alert(created_at: 3.days.ago))

      expect(result).to include("Incident closed.")
      expect(result).to include("Duration: 3 days.")
    end

    # Рядок старої тривоги несе новий вогонь — закрили саме його.
    it "counts from the event, not from the birth of the row" do
      alert = closed_alert(created_at: 40.days.ago, message_params: { crossed_at: 2.hours.ago.iso8601 })

      expect(described_class.recovery_description(alert)).to include("Duration: about 2 hours.")
    end

    # 🔴 Носій ОДИНИЦІ, а не форми слова. Доти тривалість рахувалась як
    # `((resolved_at - created_at) / 1.day).round`, тож усе, вирішене того ж дня,
    # друкувалось «Duration: 0 days.» — величина, яку читач не може відрізнити
    # від «щойно закрито» й від «даних немає». Негативна половина тут несуча:
    # позитив («about 3 hours») зелений і на будь-якій іншій справній шкалі,
    # а червоніє на поверненні до діб саме `0 days`.
    it "renders the honest unit of a sub-day incident instead of a zero-day duration" do
      result = described_class.recovery_description(closed_alert(created_at: 3.hours.ago))

      expect(result).to include("about 3 hours")
      expect(result).not_to match(/\b0 days?\b/)
    end

    it "includes duration and notes" do
      result = described_class.recovery_description(
        closed_alert(created_at: 1.day.ago, resolution_log: [ { "text" => "Root cause identified" } ]), viewer: User.new(role: :forester)
      )

      expect(result).to include("Duration: 1 day.")
      expect(result).to include("Root cause identified")
    end

    it "omits the duration without resolved_at" do
      result = described_class.recovery_description(closed_alert(created_at: 2.days.ago, resolved_at: nil))

      expect(result).to include("Incident closed.")
      expect(result).not_to include("Duration")
    end

    it "omits the notes section without resolution entries" do
      expect(described_class.recovery_description(closed_alert(created_at: 5.days.ago)))
        .to eq("Incident closed. Duration: 5 days.")
    end
  end

  describe ".maintenance_title" do
    # 🔴 [I18N.1] Доти цей приклад звався «humanizes the action_type» і їхав на
    # `sensor_replacement` — значенні, якого в enum'і НЕМАЄ. Тобто він пінив
    # `.humanize` на вході, недосяжному в проді, і саме тому обхід дому міток
    # прожив непоміченим. Тепер — реальне значення через дім.
    it "takes the label from the action_type home" do
      record = MaintenanceRecord.new(action_type: :repair)
      expect(described_class.maintenance_title(record)).to eq("Repair")
    end

    # Fail-open лишається носієм: невідоме значення друкується сирим, а не валить
    # сторінку — і саме це червонить гейт парності, коли enum виростає без мітки.
    it "falls back to the raw value for a type with no label yet" do
      record = OpenStruct.new(action_type: "sensor_replacement")
      expect(described_class.maintenance_title(record)).to eq("sensor_replacement")
    end
  end

  describe ".maintenance_description" do
    context "with user and notes" do
      let(:record) do
        MaintenanceRecord.new(user: User.new(first_name: "Taras", last_name: "Shevchenko"), notes: "Replaced ADC module")
      end

      it "includes technician name and notes" do
        result = described_class.maintenance_description(record, viewer: User.new(role: :forester))
        expect(result).to include("Technician Taras Shevchenko")
        expect(result).to include("Replaced ADC module")
      end
    end

    context "without user" do
      let(:record) do
        MaintenanceRecord.new(notes: "Routine check")
      end

      it "falls back to Unknown technician" do
        result = described_class.maintenance_description(record, viewer: User.new(role: :forester))
        expect(result).to include("Technician Unknown")
      end
    end

    context "without notes" do
      let(:record) do
        MaintenanceRecord.new(user: User.new(first_name: "Ivan", last_name: "Franko"), notes: nil)
      end

      it "shows 'No notes' fallback" do
        result = described_class.maintenance_description(record, viewer: User.new(role: :forester))
        expect(result).to include("No notes")
      end
    end

    context "with empty notes" do
      let(:record) do
        MaintenanceRecord.new(user: User.new(first_name: "Ivan", last_name: "Franko"), notes: "")
      end

      it "shows 'No notes' fallback for blank notes" do
        result = described_class.maintenance_description(record, viewer: User.new(role: :forester))
        expect(result).to include("No notes")
      end
    end

    context "with very long notes" do
      let(:record) do
        MaintenanceRecord.new(user: User.new(first_name: "Lesya", last_name: "Ukrainka"), notes: "A" * 200)
      end

      it "truncates notes to 120 characters" do
        result = described_class.maintenance_description(record, viewer: User.new(role: :forester))
        # truncate(120) adds "..." so total ≤ 120
        notes_part = result.split(": ", 2).last
        expect(notes_part.length).to be <= 120
      end
    end

    %i[forester admin super_admin].each do |role|
      it "називає людину тому, хто працює в лісі: #{role}" do
        record = MaintenanceRecord.new(user: User.new(first_name: "Taras", last_name: "Shevchenko"), notes: "Replaced ADC module")

        expect(described_class.maintenance_description(record, viewer: User.new(role: role))).to include("Taras Shevchenko", "Replaced ADC")
      end
    end

    it "тому, хто в лісі не працює, не називає ні людини, ні її слів" do
      record = MaintenanceRecord.new(user: User.new(first_name: "Taras", last_name: "Shevchenko"), notes: "Replaced ADC module")

      [ User.new(role: :subscriber), nil ].each do |viewer|
        expect(described_class.maintenance_description(record, viewer: viewer)).to eq("Done by a forester.")
      end
    end
  end

  # ⊕ [DOC-T.131 · W1] `.blockchain_title` / `.blockchain_description` (рядки мінту/спалення хроніки)
  # знято разом із гаманцем і транзакціями.
end
