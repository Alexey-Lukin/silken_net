# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module SilkenNet
  # ⚖️ [SEC.37] Дім ПОЯВИ моменту для людини: дата, час і ЗОНА їдуть разом. Зона — ділянки
  # (`clusters.time_zone`), бо «коли» тут питання про місце, і кожен читач бачить ті самі
  # цифри; де ділянки немає (журнал аудиту, прошивки) — явний UTC.
  #
  # Живе в `lib`, а не в компоненті, бо той самий момент друкують ТРИ шари: сторінка
  # (`ApplicationComponent#moment_label`), проза тривоги (`EwsAlert`) і лист про неї.
  # Поки проза мала власну форму, клітинка казала «11:00 EET», а текст поруч — «09:00:00Z».
  module MomentLabel
    module_function

    # @param seconds [Boolean] де порядок подій рахують секундами (накази, журнал аудиту)
    # @param full_zone [Boolean] доказова сторінка: зона повним іменем, бо абревіатура буває
    #   числом (`-04`) або спільною для кількох поясів. 🔴 І зсув поруч: в осінню ніч
    #   переведення 03:40 настає РАНІШЕ за 03:10, і без зсуву підпис знову «раніше» за візит.
    def call(moment, zone: nil, seconds: false, full_zone: false)
      return if moment.nil?

      local = moment.in_time_zone(zone || "UTC")
      clock = seconds ? "%H:%M:%S" : "%H:%M"
      return local.strftime("%d.%m.%y // #{clock} %Z") unless full_zone
      return local.strftime("%d.%m.%Y // #{clock} UTC") if zone.nil?

      local.strftime("%d.%m.%Y // #{clock} #{local.time_zone.tzinfo.identifier} (%:z)")
    end
  end
end
