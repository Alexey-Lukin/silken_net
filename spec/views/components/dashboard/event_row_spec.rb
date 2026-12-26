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

    # Червоне «Загроза» над тривогою, яку вже закрили, читалось як пожежа, що триває.
    it "says a closed alert is closed, in a neutral tone" do
      event.status = :resolved

      expect(html).to include("Closed: Fire Detected in Carpathian-7")
      expect(html).not_to include("Threat:")
      expect(html).not_to include("text-status-danger-accent")
    end

    # Новий вогонь живе в рядку старої тривоги: «місяць тому» казало б про вогонь, що горить зараз.
    it "counts from the event, not from the birth of the row" do
      event.assign_attributes(created_at: 40.days.ago, message_params: { crossed_at: 2.hours.ago.iso8601 })

      expect(html).to include("about 2 hours ago")
    end
  end

  # ⊕ [DOC-T.131 · W1] Гілку грошових транзакцій (`BlockchainTransaction`) знято разом із
  # таблицею: стрічка подій збирає тривоги й обслуговування.

  describe "with a MaintenanceRecord event" do
    let(:event) do
      MaintenanceRecord.new(action_type: "repair", user: User.new(first_name: "Taras"),
                            performed_at: 5.minutes.ago, created_at: 1.minute.ago)
    end
    let(:html) { render_component(event: event, current_user: User.new(role: :forester)) }

    # ⚖️ [SEC.18, founder 2026-12-26] Те саме правило, що на сторінці дерева.
    it "замовникові й без глядача каже роботу, а замість людини — «лісник»" do
      [ User.new(role: :subscriber), nil ].each do |viewer|
        rendered = render_component(event: event, current_user: viewer)

        expect(rendered).to include("Repair: by Forester")
        expect(rendered).not_to include("Taras")
      end
    end

    it "renders the maintenance summary" do
      expect(html).to include("Repair")
      expect(html).to include("Taras")
    end

    it "uses warning color for maintenance events" do
      expect(html).to include("text-status-warning-text")
    end

    it "counts from the work, not from its submission" do
      event.performed_at = 9.days.ago

      expect(html).to include("9 days ago")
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
    # `system_fault` — тип, що в проді СПРАВДІ буває без кластера (газ гаманця якоря, ARCH.82).
    let(:event) { EwsAlert.new(alert_type: "system_fault", created_at: 1.minute.ago) }

    it "falls back to the Unknown cluster label" do
      expect(render_component(event: event)).to include("Unknown")
    end
  end

  # Без імені — людина, чий акаунт стерто: підпис «Система» приписав би її роботу платформі.
  describe "MaintenanceRecord by a person without a name" do
    let(:event) { MaintenanceRecord.new(action_type: "inspection", user: User.new, performed_at: 1.minute.ago) }

    it "calls the author unknown, never the platform" do
      expect(render_component(event: event, current_user: User.new(role: :forester))).to include("Inspection: by Unknown")
    end
  end
end
