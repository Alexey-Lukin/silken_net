# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module SilkenNet
  # [INF.17] Дім звіту про ПРОКОВТНУТУ помилку: код пішов далі, тож людина дізнається про неї лише звідси.
  #
  # 🔴 Голий `capture_exception` тут мовчить саме тоді, коли потрібен. Недоступна база несе причиною
  # `PG::ConnectionBad`, Redis — `CannotConnectError`, обидва в `excluded_exceptions`, а SDK дивиться на весь
  # ланцюг причин: загублені кадри батча не дали жодної події. Той список — про шум НЕОБРОБЛЕНИХ помилок, а явний
  # виклик шумом не буває. Тож відсіяне їде повідомленням, його список не судить.
  # ⛔ У повідомленні — лише клас: текст такої помилки буває URL-ом із паролем.
  module SentryReport
    module_function

    def capture(error, **options)
      return Sentry.capture_exception(error, **options) unless Sentry.configuration&.exception_class_allowed?(error) == false

      Sentry.capture_message(error.class.name, level: :error, backtrace: error.backtrace, **options)
    end
  end
end
