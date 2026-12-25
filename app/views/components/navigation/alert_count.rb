# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Navigation
  # Скільки тривог ще не закрито — число біля пункту меню; нуля не малює.
  class AlertCount < ApplicationComponent
    # Адреса числа для дії потоку. Меню на сторінці стоїть двічі (бічне й висувне), тож це атрибут, а не `id`. Місце
    # лишається й тоді, коли числа немає: тривога, що повернеться, мусить мати куди лягти.
    SELECTOR = "[data-alert-count]"

    def initialize(count:)
      @count = count
    end

    def view_template
      return unless @count.positive?

      span(class: "bg-status-danger text-status-danger-text text-micro px-1.5 py-0.5 rounded-sm shrink-0") { @count }
    end
  end
end
