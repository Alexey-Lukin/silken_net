# SPDX-License-Identifier: AGPL-3.0-or-later
class ApplicationController < ActionController::Base
  include LocaleSettable

  # [SEC.25 Ф3] Дзеркало реєстрації з `Api::V1::BaseController` — той успадковує
  # `ActionController::Base` напряму, тож спільного предка в них немає і список
  # мусить стояти в обох. Сьогодні під цим коренем живе лише `LocalesController`,
  # який ставить flash формою `flash[:x] =` (вона приймає будь-який ключ і без
  # реєстрації) — рядок тут коштує нуль і гасить клас: перша ж kwarg-форма,
  # написана під цим коренем, інакше зникла б мовчки.
  add_flash_types :success, :error, :pending, :security

  # Поріг — рівно той, що в каноні (`04_04 §3.6`, «Браузери»: його задає Tailwind v4), а не
  # `:modern`: той вищий, і браузер, у якому працює решта застосунку, діставав 406 на зміні
  # мови — єдиному, що живе під цим коренем.
  allow_browser versions: { safari: 16.4, chrome: 111, firefox: 128, ie: false }

  # Changes to the importmap will invalidate the etag for HTML responses
  stale_when_importmap_changes
end
