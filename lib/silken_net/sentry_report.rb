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
    REPEAT_INTERVAL = 1.hour
    REPORTED_AT = {} # [клас помилки, місце] => Time

    module_function

    def capture(error, **options)
      return Sentry.capture_exception(error, **options) unless Sentry.configuration&.exception_class_allowed?(error) == false

      Sentry.capture_message(error.class.name, level: :error, backtrace: error.backtrace, **options)
    end

    # Для місць, куди та сама помилка приходить із кожним запитом чи пакетом: мертва база за годину вичерпала б
    # квоту подій, і Sentry оглух би до решти. Місце — рядок НАШОГО коду: перший кадр у таких помилок спільний
    # (драйвер), і друга вада сховалась би за першою. Нитка гема нашого рядка не має, тож там місце — весь стек.
    # Гонка двох потоків коштує зайвої події, не пропущеної.
    def capture_once(error)
      key = [ error.class.name, Rails.backtrace_cleaner.clean(error.backtrace.to_a).first || error.backtrace ]
      now = Time.current
      return if REPORTED_AT[key] && REPORTED_AT[key] > now - REPEAT_INTERVAL

      REPORTED_AT[key] = now
      capture(error)
    end

    # Підписник `Rails.error`: туди Solid Cable, Solid Cache і пул ActiveRecord віддають проковтнуте.
    # 🔴 Самого `handled` замало. Писач Solid Cable загортає запис у голий `executor.wrap`, а той звітує першим, як
    # про необроблене, і повторного звіту Rails уже не приймає. Решту необробленого — запити, джоби, вебсокети —
    # Sentry бере сам, і там чинний список відсіяних, який звідси був би обійдений.
    def report(error, handled:, source: nil, **)
      capture_once(error) if handled || source == "application.active_support"
    end
  end
end
