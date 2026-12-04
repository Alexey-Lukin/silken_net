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
  # @notes Renders a maintenance intervention in the live feed.
  def maintenance_record
    record = mock_maintenance_record
    render Dashboard::EventRow.new(event: record)
  end

  # @label Unknown Event Type
  # @notes Fallback rendering for an unrecognized event.
  def unknown_event
    event = OpenStruct.new(created_at: 3.seconds.ago)
    render Dashboard::EventRow.new(event: event)
  end

  private

  # 🔴 [TEST.12] `.allocate`, а НЕ `OpenStruct` з перевизначеним `is_a?`.
  # `EventRow` диспетчеризує типи через `case/when`, тобто через `Module#===`, який
  # Ruby-рівневого `is_a?` не бачить узагалі — перевірено рантаймом: override віддає
  # `true`, а `case` усе одно йде в `else`. Наслідок був не теоретичний: усі три
  # «типізовані» сценарії рендерили нейтральний `system_pulse`, тобто превʼю брехало
  # рівно тому глядачеві, заради якого існує. `.allocate` обходить ініціалізацію
  # ActiveRecord, зберігаючи класову ідентичність (той самий хід, що в `event_row_spec`).
  def mock_ews_alert
    cluster = OpenStruct.new(name: "Carpathian-9")
    alert = EwsAlert.allocate
    # Реальне значення enum'а, не display-рядок: із «Thermal Anomaly» компонент
    # їхав fail-open гілкою `humanize` — дефект, замаскований дефектом вище.
    alert.define_singleton_method(:alert_type) { "fire_detected" }
    alert.define_singleton_method(:cluster) { cluster }
    alert.define_singleton_method(:created_at) { 12.seconds.ago }
    alert
  end

  def mock_maintenance_record
    user = OpenStruct.new(first_name: "Olek")
    record = MaintenanceRecord.allocate
    record.define_singleton_method(:action_type) { "repair" }
    record.define_singleton_method(:user) { user }
    record.define_singleton_method(:created_at) { 2.minutes.ago }
    record
  end
end
