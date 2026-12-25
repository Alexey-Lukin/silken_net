# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Shared helpers для браузерного (feature) шару.
#
# Конвенція та сама, що в `PhlexComponentHelper`: модуль включається САМ у все
# під `spec/features/` через metadata-хук унизу файлу — окремо підключати не треба.
#
# 🧱 **Що належить цьому шару, а що ні — правило живе в каноні `04_06 §B.1.4`**
# (критерій одним рядком: приклад виправданий лише тоді, коли нижче він
# неможливий У ПРИНЦИПІ; дзеркальна половина — доказовне request-спекою сюди НЕ
# дублюється). Тут його не переказуємо, щоб не завести другий дім.
#
# ─────────────────────────────────────────────────────────────────────────────
# ⚠️ СТЕЛІ ШАРУ (виміряні, не припущені) — читай, перш ніж діагностувати «флейк»
# ─────────────────────────────────────────────────────────────────────────────
#
#   1. Capybara скоупить пошук у `/html/body`, тож `have_css("html.dark")` не
#      матчить НІКОЛИ. Пінься за вузол усередині `body`, який мутує контролер.
#   2. `evaluate_script` НЕ чекає нічого — на відміну від матчерів Capybara. Тож
#      для будь-якої асинхронної зміни (Turbo-візит, морф, відповідь стріму)
#      спершу дочекайся DOM-зміни через `have_css`, і лише ПОТІМ читай скриптом,
#      інакше прочитаєш стан ДО неї. Живий приклад — перемикання локалі в
#      `dashboard_browser_smoke_spec`: спершу `have_css` на локалізований
#      `aria-label`, і лише потім читання `documentElement.lang`.
#   3. ⚠️ Тут стояло «Leaflet пінниться на ЗОВНІШНІЙ CDN, тож сценарії на мапу
#      недосяжні» — знято 2026-08-03 як ХИБНЕ, і воно ж було третім домом того
#      самого діагнозу. Причин було дві, обидві виміряні: недосяжний CDN валив
#      статичний `import` і разом з ним УВЕСЬ контролер (не лише мапу), а
#      головна — `nodeTargetConnected` приходить РАНІШЕ за `connect()`, тож
#      перше ж геолоковане дерево кидало виняток до створення `this.map`.
#      Модуль тепер локальний, ініціалізація ідемпотентна, приклад на мапу живе
#      в `dashboard_browser_smoke_spec.rb`.
#   3а. 🔴 Успадкована звідти пастка, яка коштує години: локальний
#      `public/assets/.manifest.json` тримає Propshaft на **Static**-резолвері.
#      ГУЧНА половина: після будь-якого нового піна ВСІ браузерні приклади
#      падають на логіні (asset не в манифесті → stub гасить теги → сторінка
#      без JS), і симптом виглядає як зламана автентифікація.
#      🔴 ТИХА половина, дорожча (виміряно 2026-08-17): той самий резолвер
#      віддає ЗАСТАРІЛИЙ дайджест CSS — приклади не падають, а ПРОХОДЯТЬ,
#      міряючи знімок стилів довільної давнини. Свіжий `tailwindcss:build`
#      до браузера не доходить, тож прилад червонить на вже полагодженому коді.
#      ✅ Лік — ВИДАЛИТИ `public/assets/`, не оновлювати її: CI прекомпіляції
#      свідомо не робить (`ci.yml`, крок `feature-test`), а оновлений манифест
#      лишає локальний прогін на резолвері, якого в CI немає, і протухає при
#      наступній правці CSS. `assets:precompile` доречний, лише коли предметом
#      є САМЕ Static-шлях. Дім класу → `04_06 §B.1.4`.
#   4. `FEATURE_TEST=1` вимикає SimpleCov-поріг — власний прогін цього шару дає
#      ≈0% глобального покриття, тож без прапорця гейт хибно впав би (`04_06 §B.3`).
#   5. 🔴 Не «лагодь» приклад моком: замоканий Stimulus доводив би, що працює мок,
#      а не застосунок — тобто рівно те, заради чого шар і існує, зникає.
#   6. 🔴 Адреса — не доказ, що сторінку намальовано: Turbo міняє її на ПОЧАТКУ візиту.
#      «Немає тексту X» одразу за `have_current_path` судить іще попередню сторінку й
#      зелене на зламаному коді через раз (виміряно). Чекай кінця — `settle_on`.
#
module FeatureHelper
  # Логін через СПРАВЖНЮ форму, а не через підміну сесії.
  #
  # 🔴 Саме форма, і це не церемонія: підміна сесії обійшла б `establish_session`,
  # тобто той самий salt-стемп (`session[:ps]`, SEC.16), від якого залежить
  # половина сценаріїв цього шару — включно з «сесія протухла». Приклад, що
  # логіниться в обхід, довів би поведінку, якої в проді немає.
  #
  # ⚠️ Поле форми зветься `email`, а колонка — `email_address`: форма йде через
  # `form_with url:` без моделі, тож імена полів свої. Розбіжність реальна.
  #
  # Хелпер САМ чекає на завершення візиту — це синхронізація, а не твердження,
  # тож приклад лишається вільним пінити те, заради чого написаний. Без цього
  # кожен наступний приклад повторював би `have_current_path` як ритуал.
  def sign_in_as(user, password:)
    visit "/login"
    fill_in "email", with: user.email_address
    fill_in "password", with: password
    click_button type: "submit"

    expect(page).to have_current_path(%r{/dashboard}), "логін не довів до дашборда"

    # 🔴 [UI.3] Шлях — НЕ доказ, що сторінка жива: 403 і 500 рендеряться на ТОМУ Ж
    # шляху, тож `have_current_path` пропускає обидва, а кожен наступний крок прикладу
    # мовчки міряє `Errors::Page`. У всьому `spec/features/` пінів на статус було
    # НУЛЬ, тобто клас накривав усі браузерні приклади разом. Тут він знімається
    # ОДНИМ місцем, бо через цей хелпер проходить кожен логін.
    expect(page.status_code).to eq(200),
                                "дашборд віддав #{page.status_code} — приклад далі міряв би сторінку помилки"
  end

  # Після трьох перечитувань поспіль жива сторінка чекає до 18 с (`application.js`). Події, між якими в житті години, у
  # прикладі йдуть одна за одною, а чекати стільки він не може: скорочує саме ту паузу.
  def hurry
    page.execute_script("const wait = window.setTimeout; window.setTimeout = (run, ms) => wait(run, ms >= 15000 ? 2000 : ms)")
  end

  # Чекає кінця візиту, а не адреси (стеля 6). Для «Назад» це потрібно двічі: до кінця візиту немає ще й знімка, і
  # замість кешу приклад міряв би свіжу сторінку з сервера.
  def settle_on(path)
    expect(page).to have_current_path(path)
    wait_until("!Turbo.navigator.currentVisit")
  end

  def wait_until(js) = Timeout.timeout(Capybara.default_max_wait_time) { sleep 0.05 until page.evaluate_script(js) }

  # Звʼязок обривається для всього, що браузер шле всередині блоку.
  def offline
    network = lambda do |cut|
      page.driver.browser.page.command("Network.emulateNetworkConditions", offline: cut, latency: 0,
                                                                           downloadThroughput: -1, uploadThroughput: -1)
    end
    network.call(true)
    yield
  ensure
    network.call(false)
  end

  # На кожен наступний запит цим методом відповідає не застосунок, а край перед ним — Cloudflare, проксі, ліміт запитів;
  # без статусу не відповідає ніхто.
  def edge_answers(method, status, headers = {})
    page.driver.browser.network.intercept
    page.driver.browser.on(:request) do |request|
      next request.continue unless request.method == method
      next request.abort unless status

      request.respond(responseCode: status, responseHeaders: { "Content-Type" => "text/html" }.merge(headers),
                      body: "<!doctype html><title>edge</title><h1 id=\"edge\">edge</h1>")
    end
  end

  # Наступна відповідь на цю адресу їде шматками: заголовки й перші байти — одразу, решта — після блока, а кине він помилку —
  # ніколи. Ділить її сам сервер, тож браузер бачить справжнє повільне чи обірване тіло, а не підставний `fetch`.
  def next_answer_in_pieces(path)
    divided = false
    allow(Rails.application).to receive(:call).and_wrap_original do |call, env|
      status, headers, body = call.call(env)
      next [ status, headers, body ] if divided || status != 200 || !env["PATH_INFO"].match?(path)

      divided = true
      html = body.each.to_a.join
      body.close
      [ status, headers.except("content-length"), Enumerator.new { |out| out << html[0, 100]; yield; out << html[100..] } ]
    end
  end

  # Запит наступної форми застряг у браузері: `release_form` пускає той, що застряг першим; скасований — уже ні.
  def hold_next_form
    page.execute_script(<<~JS)
      const fetch = window.fetch
      window.fetch = (url, options) => {
        if (options.method.toUpperCase() === "GET") return fetch(url, options)

        window.fetch = fetch
        return new Promise((resolve, reject) => {
          (window.heldForms ??= []).push(() => fetch(url, options).then(resolve, reject))
          options.signal.addEventListener("abort", () => reject(options.signal.reason))
        })
      }
    JS
  end

  def release_form = page.execute_script("window.heldForms.shift()()")

  # Сервер на форму вже відповів, а тіло відповіді, буває, ще їде: Turbo судить за заголовками.
  def await_answer
    page.execute_script("window.answered = false; document.addEventListener('turbo:submit-end', () => { window.answered = true }, { once: true })")
    yield
    wait_until("window.answered")
  end

  # [UI.3] Візит із перевіркою, що сторінка справді відкрилась. Прямий `visit` цього
  # не каже: гейтована сторінка від негейтованого актора віддає 403 на СВОЄМУ шляху,
  # тож `have_current_path` після неї зелений — саме так probe приладу контрасту
  # колись зібрав нуль пар і не поскаржився.
  def visit_ok(path)
    visit path

    expect(page.status_code).to eq(200),
                                "#{path} віддав #{page.status_code} — далі приклад міряв би `Errors::Page`"
  end
end

RSpec.configure do |config|
  config.include FeatureHelper, file_path: %r{spec/features/}
end
