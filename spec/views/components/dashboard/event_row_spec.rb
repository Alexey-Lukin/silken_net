# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Dashboard::EventRow do
  # Специфікації типово йдуть під :en, і саме англійські рядки тут асертуються.
  # ⚠️ Коментар на цьому місці доти казав, що рядки компонента «intentional display
  # text (not i18n-keyed)» — це було НЕПРАВДОЮ від першого дня: `event_summary`
  # увесь на `t(".…")`. Проза стереже читача, а не код, тож хибна проза переживає
  # будь-який зелений прогін.
  around { |ex| I18n.with_locale(:en) { ex.run } }

  # [TEST.12] Реальні незбережені записи всюди: клас-ідентичність для `case/when`
  # незбережений `new` тримає так само добре, як колишній `allocate`, а enum-сеттер
  # ще й відкидає значення, яких модель не знає (синг触тон приймав будь-що).

  describe "with an EwsAlert event" do
    let(:event) do
      # Реальне значення enum'а, а не вигаданий display-рядок: із «Thermal
      # Anomaly» компонент їхав fail-open гілкою `humanize`, тож спека перевіряла
      # шлях, якого в проді не буває.
      EwsAlert.new(alert_type: "fire_detected", cluster: Cluster.new(name: "Carpathian-7"),
                   created_at: 30.seconds.ago)
    end
    let(:html) { render_component(event: event) }

    it "renders the threat summary" do
      expect(html).to include("Threat:")
      expect(html).to include("Fire Detected")
      expect(html).to include("Carpathian-7")
    end

    it "uses the danger accent for alert events" do
      expect(html).to include("text-status-danger-accent")
    end
  end

  # ⊕ [DOC-T.131 · W1] Гілку грошових транзакцій (`BlockchainTransaction`) знято разом із
  # таблицею: стрічка подій збирає тривоги й обслуговування.

  describe "with a MaintenanceRecord event" do
    let(:event) do
      MaintenanceRecord.new(action_type: "repair", user: User.new(first_name: "Taras"),
                            created_at: 5.minutes.ago)
    end
    let(:html) { render_component(event: event) }

    it "renders the maintenance summary" do
      expect(html).to include("Repair")
      expect(html).to include("Taras")
    end

    it "uses warning color for maintenance events" do
      expect(html).to include("text-status-warning-text")
    end
  end

  describe "with an unknown event type" do
    let(:event) { OpenStruct.new(created_at: 10.seconds.ago) }
    let(:html) { render_component(event: event) }

    it "renders fallback text" do
      expect(html).to include("System pulse detected")
    end

    it "uses the gaia subtle text token for unknown events" do
      expect(html).to include("text-gaia-text-subtle")
    end
  end

  describe "best practices compliance" do
    let(:event) { OpenStruct.new(created_at: 1.minute.ago) }
    let(:html) { render_component(event: event) }

    it "uses semantic text-tiny instead of arbitrary sizes" do
      expect(html).to include("text-tiny")
      expect(html).not_to include("text-[")
    end

    it "uses gap instead of space-x for flex layout" do
      expect(html).to include("gap-4")
    end
  end

  describe "EwsAlert with no cluster" do
    let(:event) do
      alert = EwsAlert.allocate
      # 🔴 [TEST.12] Доти тут стояло `"Seismic"` — значення поза enum (`EwsAlert.new`
      # на ньому кидає `ArgumentError`). Приклад цього не асертував, тож дефект був
      # ЛАТЕНТНИЙ: `.allocate` пропускає те, що конструктор відкинув би, а перший пін
      # на заголовок зацементував би «Seismic» замість продового заголовка
      # (виміряно тоді: локаль-ключа `alerts.types.Seismic` немає → fail-open `humanize`).
      # [ARCH.102] Виправлений тоді `seismic_anomaly` сам покинув enum — семпл переїхав
      # на `system_fault`: тип, що в проді СПРАВДІ буває без кластера (його пише
      # монітор скарбниці, ARCH.82).
      alert.define_singleton_method(:alert_type) { "system_fault" }
      alert.define_singleton_method(:cluster) { nil }
      alert.define_singleton_method(:created_at) { 1.minute.ago }
      alert
    end

    it "falls back to the Unknown cluster label" do
      expect(render_component(event: event)).to include("Unknown")
    end
  end

  describe "MaintenanceRecord with no user or action" do
    let(:event) do
      record = MaintenanceRecord.allocate
      record.define_singleton_method(:action_type) { nil }
      record.define_singleton_method(:user) { nil }
      record.define_singleton_method(:created_at) { 1.minute.ago }
      record
    end

    it "renders the maintenance summary with the System fallback user" do
      expect(render_component(event: event)).to include("by System")
    end
  end
end
