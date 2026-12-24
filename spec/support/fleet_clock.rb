# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Час для історій про тишу флоту. `travel` тут бреше: `Gateway.online`/`offline` судять `CURRENT_TIMESTAMP` бази, якого
# він не рухає, — тож старіють РЯДКИ, а не годинник. Мітка, що старіє в житті, мусить старіти й тут; нова колонка чи
# параметр часу в цих таблицях потребує рядка нижче, інакше історія мовчки судить стару мить.
module FleetClock
  ALERT_TIME_PARAMS = %w[last_seen_at last_poll_at returned_at cluster_heard_at].freeze

  def time_passes(duration)
    seconds = duration.to_i
    shift(Gateway, %w[last_seen_at last_poll_at], seconds)
    shift(Tree, %w[last_seen_at], seconds)
    shift(EwsAlert, %w[created_at resolved_at], seconds)

    EwsAlert.where(alert_type: EwsAlert::COMMS_SILENCE_TYPES).find_each do |alert|
      aged = alert.message_params.to_h do |param, value|
        aged_value = (Time.zone.iso8601(value) - seconds).utc.iso8601 if ALERT_TIME_PARAMS.include?(param)
        [ param, aged_value || value ]
      end
      alert.update_columns(message_params: aged)
    end
  end

  private

  def shift(model, columns, seconds)
    model.update_all(columns.map { |column| "#{column} = #{column} - make_interval(secs => #{seconds})" }.join(", "))
  end
end
