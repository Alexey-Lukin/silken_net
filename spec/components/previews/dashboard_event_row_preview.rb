# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# @label Dashboard Event Row
# @display bg_color "#000"
class DashboardEventRowPreview < Lookbook::Preview
  # @label EWS Alert Event
  # @notes Renders a critical threat detection event in the live feed.
  def ews_alert
    alert = mock_ews_alert
    render Dashboard::EventRow.new(event: alert)
  end

  # ⊕ [DOC-T.131 · W1] Сценарії грошових транзакцій (мінт, спалення, кластерна винагорода) знято
  # разом із таблицею `blockchain_transactions`.

  # @label Maintenance Record Event
  # @notes Renders a maintenance intervention in the live feed, as those who work in the forest see it; a customer
  #   reads "Forester" instead of the name.
  def maintenance_record
    record = mock_maintenance_record
    render Dashboard::EventRow.new(event: record, current_user: User.new(role: :forester))
  end

  # @label Unknown Event Type
  # @notes Fallback rendering for an unrecognized event.
  def unknown_event
    event = OpenStruct.new(created_at: 3.seconds.ago)
    render Dashboard::EventRow.new(event: event)
  end

  private

  # 🔴 [TEST.12] Реальні незбережені записи, а НЕ `OpenStruct` з перевизначеним `is_a?`.
  # `EventRow` диспетчеризує типи через `case/when`, тобто через `Module#===`, який
  # Ruby-рівневого `is_a?` не бачить узагалі — перевірено рантаймом: override віддає
  # `true`, а `case` усе одно йде в `else`. Наслідок був не теоретичний: усі три
  # «типізовані» сценарії рендерили нейтральний `system_pulse`, тобто превʼю брехало
  # рівно тому глядачеві, заради якого існує.
  def mock_ews_alert
    # Реальне значення enum'а, не display-рядок: із «Thermal Anomaly» компонент
    # їхав fail-open гілкою `humanize` — дефект, замаскований дефектом вище.
    EwsAlert.new(alert_type: "fire_detected", cluster: Cluster.new(name: "Carpathian-9"), created_at: 12.seconds.ago)
  end

  def mock_maintenance_record
    MaintenanceRecord.new(action_type: "repair", user: User.new(first_name: "Olek"), performed_at: 2.minutes.ago)
  end
end
