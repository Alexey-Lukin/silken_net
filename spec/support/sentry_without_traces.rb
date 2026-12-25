# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "sentry/test_helper"

# Приклади рахують ЗВІТИ про помилки, а тестовий транспорт складає поруч і трейси запитів. Кого з них узяти, SDK вирішує
# жеребом від номера трейсу, а не від зерна сюїти: з часткою 0.001 приклад на три запити раз на триста з лишком прогонів
# бачив зайву подію, і повтор із тим самим зерном був зелений. Частку самого застосунку судить `sentry_spec`.
module SentryWithoutTraces
  def setup_sentry_test
    super do |config|
      config.traces_sample_rate = 0
      yield config if block_given?
    end
  end
end

Sentry::TestHelper.prepend(SentryWithoutTraces)
