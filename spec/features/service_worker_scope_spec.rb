# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [UI.18] Сервіс-воркер ніде не реєструється, тож тут виконується сам його файл — у браузері, бо `Request` і `URL` там
# справжні. Предмет — що він забирає собі: перехоплене офлайн дістає «прийнято» й виконується саме, через години.
RSpec.describe "Офлайн-черга ловить лише створення запису", :js do
  def intercepted(paths)
    page.evaluate_script(<<~JS, Rails.root.join("app/views/pwa/service-worker.js").read, paths)
      ((source, paths) => {
        const listeners = {}
        const worker = { addEventListener: (type, listener) => { listeners[type] = listener } }
        new Function("self", "fetch", source)(worker, () => new Promise(() => {}))

        return paths.filter((path) => {
          let taken = false
          listeners.fetch({ request: new Request(path, { method: "POST" }), respondWith: () => { taken = true } })
          return taken
        })
      })(arguments[0], arguments[1])
    JS
  end

  # Браузер шле POST і там, де Rails бачить PATCH чи DELETE: справжній метод їде в `_method`.
  it "не чіпає підпису, перевірки, правки й видалення фото" do
    visit "/login"

    expect(intercepted(%w[/maintenance_records /maintenance_records/7 /maintenance_records/7/attest
                          /maintenance_records/7/verify /maintenance_records/7/photos/3])).to eq([ "/maintenance_records" ])
  end
end
