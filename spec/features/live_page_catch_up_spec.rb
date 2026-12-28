# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [UI.4] Сигнал «перечитай себе» чує лише той, хто слухає саме зараз, і вдруге його не каже ніхто. Нижче браузера цього
# не видно: сервер свій сигнал послав, підписка на екрані «підключена», а пожежі в списку немає.
RSpec.describe "Жива сторінка доганяє пропущене", :js do
  let(:organization) { create(:organization) }
  let(:cluster)      { create(:cluster, organization: organization) }
  let(:tree)         { create(:tree, cluster: cluster) }
  let(:password)     { "live-page-catch-up-1" }
  let!(:forester)    { create(:user, :forester, organization: organization, password: password) }
  let(:chronicle)    { %r{\A/trees/\d+/chronicle\z} }

  before { sign_in_as(forester, password: password) }

  after { page.current_window.resize_to(1440, 900) }

  def fire = create(:ews_alert, :fire, cluster: cluster, tree: create(:tree, cluster: cluster))

  def row_of(alert) = "#ews_alert_#{alert.id}"

  def signal = Turbo::StreamsChannel.broadcast_refresh_to(TurboStreams::Name.org(:alerts, organization))

  def open_live(path)
    visit_ok path
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
  end

  # Сокет упав, поки екран був темний; прокинувшись, ActionCable підключається наново.
  def asleep
    ActionCable.server.connections.each { |connection| connection.close(reason: "asleep", reconnect: true) }
    expect(page).to have_no_css("turbo-cable-stream-source[connected]", visible: :all)
    yield
    page.execute_script("document.dispatchEvent(new Event('visibilitychange', { bubbles: true }))")
  end

  # Сервер уже відповів, а до екрана відповідь іще їде: `arrive` її пускає, скасований запит — уже ні.
  def response_in_transit(method: "GET")
    page.execute_script(<<~JS, method)
      const fetch = window.fetch
      const method = arguments[0]
      window.fetch = (url, options) => fetch(url, options).then((response) => {
        if (options.method.toUpperCase() !== method) return response
        window.fetch = fetch
        return new Promise((resolve, reject) => {
          window.arrive = () => resolve(response)
          options.signal.addEventListener("abort", () => reject(options.signal.reason))
        })
      })
    JS
    yield
    wait_until("!!window.arrive")
  end

  def arrive = page.execute_script("window.arrive()")

  def acknowledge(alert)
    accept_confirm { within(row_of(alert)) { click_button(type: "submit") } }
  end

  # Фрейм лінивий: запит іде, щойно його видно. Тож вікно низьке, і до хроніки треба догортати: у високому вона встигала
  # довантажитись раніше, ніж приклад зламає їй мережу.
  def open_tree_above_its_chronicle
    page.current_window.resize_to(1440, 500)
    visit_ok "/trees/#{tree.id}"
    expect(page.evaluate_script("document.querySelector('turbo-frame#tree_chronicle').getBoundingClientRect().top > innerHeight")).to be(true)
  end

  def reach_chronicle = page.execute_script("document.querySelector('turbo-frame#tree_chronicle').scrollIntoView()")

  def prefetched = wait_until("performance.getEntriesByType('resource').some(({ name }) => name.endsWith('/alerts'))")

  # Підписку сервер підтвердить, лише коли приклад закриє чергу.
  def hold_subscriptions
    Queue.new.tap do |gate|
      allow_any_instance_of(Turbo::StreamsChannel).to receive(:subscribed).and_wrap_original do |subscribe|
        gate.pop
        subscribe.call
      end
    end
  end

  # Годинник сторінки йде вперед, а приклад не чекає.
  def pass(time) = page.execute_script("const now = Date.now; Date.now = () => now() + #{time.in_milliseconds}")

  def rereads
    -> { page.evaluate_script("performance.getEntriesByType('resource').filter(({ name }) => name.endsWith('/alerts')).length") }
  end

  # Прокинувшись, екран мовчки лишався вчорашнім — і виглядав підключеним. Сигнал перед сном несучий: морф знімає
  # `connected` із живої підписки, тож «утратила атрибут» ознакою розриву не є.
  it "перечитує список тривог, коли телефон прокинувся" do
    open_live "/alerts"
    heard = fire
    signal
    expect(page).to have_css(row_of(heard))

    missed = nil
    asleep { missed = fire }

    expect(page).to have_css(row_of(missed))
  end

  # Сигнал від власного натискання вкладка відкидає, тож число в меню міняє сама відповідь.
  it "каже в меню, скільки тривог лишилось, щойно людина закрила свою" do
    mine = fire
    last = fire
    menu = "#sidebar-navigation #{Navigation::AlertCount::SELECTOR}"
    open_live "/alerts"
    expect(page).to have_css(menu, text: "2")

    acknowledge(mine)
    expect(page).to have_css(menu, text: "1")

    acknowledge(last)
    expect(page).to have_no_css("#{menu} span")
  end

  # Радіотінь: старий сокет на закриття не відповідає, ActionCable за пів секунди кидає його й відкриває новий, а «відключено»
  # не каже нікому. `connected` увесь цей час стоїть, тож відрізнити обрив від другого підтвердження може лише сам сокет.
  it "перечитує список після обриву, про який браузер так і не дізнався" do
    open_live "/alerts"
    missed = fire

    page.execute_script(<<~JS)
      WebSocket.prototype.close = function () { Object.defineProperty(this, "readyState", { value: WebSocket.CLOSING }) }
      import("@hotwired/turbo-rails").then(({ cable }) => cable.getConsumer()).then(({ connection }) => connection.reopen())
    JS

    expect(page).to have_css(row_of(missed))
  end

  # Адресу стріму відкликали, поки телефон спав: підписка підключилась би до мертвої й мовчала б далі.
  it "дізнається нову адресу стріму, відкликану уві сні" do
    open_live "/alerts"

    asleep { organization.rotate_stream_epoch! }
    wait_until("atob(document.querySelector('turbo-cable-stream-source').getAttribute('signed-stream-name').split('--')[0]).includes('_e2')")
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)

    heard = fire
    signal
    expect(page).to have_css(row_of(heard))
  end

  # Решта сторінок, які сервер уміє віддати наново: кожна сама каже це на своєму стрімі.
  it "перечитує дашборд — і стрічку, і мапу" do
    tree
    open_live "/dashboard"

    asleep { create(:ews_alert, :fire, cluster: cluster, tree: tree) }

    expect(page).to have_text(/threat: fire detected/i)
    expect(page).to have_css(".custom-tree-marker[title='#{tree.did} — Fire Detected']", visible: :all)
  end

  it "перечитує кластер" do
    open_live "/clusters/#{cluster.id}"

    asleep { fire }

    expect(page).to have_css("#alerts_list", text: /fire detected/i)
  end

  it "перечитує актуатор — наказ, що провалився, поки ніхто не слухав, не лишається «виданим»" do
    command = create(:actuator_command, actuator: create(:actuator, gateway: create(:gateway, cluster: cluster)))
    open_live "/actuators/#{command.actuator_id}"

    asleep { command.update_columns(status: ActuatorCommand.statuses[:failed]) }

    expect(page).to have_css("#actuator_command_#{command.id} [data-command-state=failed]")
  end

  # Стрічка живе лише на екрані: сервер її не памʼятає й віддав би порожню.
  it "не стирає стрічки телеметрії, якої сервер відтворити не вміє" do
    open_live "/telemetry/live"
    Turbo::StreamsChannel.broadcast_prepend_to(TurboStreams::Name.org(:telemetry, organization),
                                               target: Telemetry::LiveStream::FEED_TARGET,
                                               html: "<tr><td>envelope heard</td></tr>")
    expect(page).to have_text("envelope heard")

    asleep { nil }

    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    sleep 0.5 # перечитування, якби воно було, стартує за 0,15 с
    expect(page).to have_text("envelope heard")
  end

  # Пропущеного вона не поверне, а виглядає підключеною — і тоді, коли її стара адреса вже нікому не потрібна.
  it "каже про пропуск там, де наздогнати його сторінка не вміє" do
    open_live "/telemetry/live"
    expect(page).to have_no_css("#flash_assertive", text: /out of date/i)

    asleep { nil }

    expect(page).to have_css("#flash_assertive", text: /out of date/i)
  end

  # Форму й сокет обриває той самий звʼязок, тож ці слова сходяться завжди, а не знати про власну дію дорожче.
  it "не заступає цим слів про форму, що не дійшла" do
    open_live "/telemetry/live"
    offline do
      find("form[action='/logout'] button").click
      expect(page).to have_css("#flash_assertive", text: /connection was lost/i)
    end

    asleep { nil }

    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    sleep 0.3 # спостерігач питає сокет асинхронно
    expect(page).to have_css("#flash_assertive", text: /connection was lost/i)
  end

  it "показує після «Назад» і те, що сталося, поки людина читала тривогу" do
    read = fire
    open_live "/alerts"
    find("a[href='/alerts/#{read.id}']").click
    settle_on("/alerts/#{read.id}")

    missed = fire
    page.go_back

    expect(page).to have_css(row_of(missed))
  end

  # Список відкрито, а сокет підключитись не встиг: телефон уже в кишені. Підписка на ньому перша, тож ознаки розриву немає.
  it "перечитує сторінку, чия підписка запізнилась" do
    subscriptions = hold_subscriptions
    visit_ok "/alerts"

    missed = fire
    pass(10.minutes)
    subscriptions.close

    expect(page).to have_css(row_of(missed))
  end

  # Посилання під курсором Turbo вантажить наперед і тримає до десяти секунд: сторінка нова, а дані — ні.
  it "перечитує сторінку, що чекала під курсором" do
    visit_ok "/clusters"
    link = find("#sidebar-navigation a[href='/alerts']")
    link.hover
    prefetched

    missed = fire
    pass(8.seconds)
    link.click

    expect(page).to have_css(row_of(missed))
  end

  # І перечитування Turbo годує тією самою відповіддю: сторінка «наздоганяла» копією, старшою за тривогу, а сервера не питала.
  it "питає сервера й тоді, коли список уже чекав під курсором" do
    read = fire
    open_live "/alerts"
    find("a[href='/alerts/#{read.id}']").click
    settle_on("/alerts/#{read.id}")
    find("#sidebar-navigation a[href='/alerts']").hover
    prefetched

    missed = fire
    page.go_back

    expect(page).to have_css(row_of(missed))
  end

  # Вкладку, яку телефон вивантажив із памʼяті, браузер відновлює зі свого диска — і сервера не питає.
  it "перечитує сторінку, яку браузер узяв із власного кешу" do
    open_live "/alerts"
    page.execute_script("window.open('about:blank')") # сторінку, що відкрила іншу, браузер живою в памʼяті не тримає
    visit "about:blank"

    missed = fire
    page.go_back
    page.driver.browser.page.command("Page.bringToFront") # друге вікно закрило цю вкладку, а сховану не перечитують

    expect(page).to have_css(row_of(missed))
    expect(page.evaluate_script("performance.getEntriesByType('navigation')[0].transferSize")).to eq(0)
  end

  # Дзеркало попередніх: сторінка, яку сервер щойно віддав, удруге себе не питає — чи її відкрили, чи на неї перейшли.
  it "не перечитує щойно відданої сторінки" do
    # Підмінено лише `Date.now`, а строк передзавантаженого під курсором Turbo пише справжнім `new Date()`: на повільній
    # машині воно здавалось простроченим, і ту саму сторінку питали двічі. Тож передзавантаження тут вимкнено.
    page.driver.browser.evaluate_on_new_document(<<~JS)
      Date.now = () => performance.timeOrigin + 4000
      document.addEventListener("turbo:before-prefetch", (event) => event.preventDefault())
    JS
    open_live "/alerts"
    sleep 0.5
    expect(rereads.call).to eq(0)

    pass(10.minutes)
    find("#sidebar-navigation a[href='/clusters']").click
    settle_on("/clusters")
    find("#sidebar-navigation a[href='/alerts']").click
    settle_on("/alerts")
    expect(page).to have_css("turbo-cable-stream-source[catch_up][connected]", visible: :all)
    sleep 0.5
    expect(rereads.call).to eq(1) # сам перехід
  end

  # Знімок, який Turbo малює першим, і свіжа сторінка просять той самий стрім: на повільному сервері обидва підтвердження
  # приходять уже свіжій. Друге — не нове підключення: слухати вона не переставала.
  it "не перечитує себе, коли ту саму підписку підтвердили двічі" do
    open_live "/alerts"
    find("#sidebar-navigation a[href='/clusters']").click
    settle_on("/clusters")
    subscriptions = hold_subscriptions
    find("#sidebar-navigation a[href='/alerts']").click
    settle_on("/alerts")
    wait_until("!document.documentElement.hasAttribute('data-turbo-preview')")
    page.execute_script(<<~JS)
      window.confirmed = 0
      new MutationObserver((records) => { window.confirmed += records.filter(({ target }) => target.hasAttribute("connected")).length })
        .observe(document, { subtree: true, attributeFilter: ["connected"] })
    JS
    sleep 0.3 # підписка свіжої сторінки дійшла до сервера

    expect do
      subscriptions.close
      wait_until("window.confirmed > 1") # ліхтар: підтверджень справді два
      sleep 0.5
    end.not_to change(&rereads)
  end

  # Пожежі йдуть пачкою, а звʼязок повільний: друга приходить, поки сторінка дотягує першу, — і саме її сигнал Turbo
  # відкидав мовчки.
  it "не губить тривоги, що прийшла посеред перечитування" do
    open_live "/alerts"
    response_in_transit { signal }

    missed = fire
    signal
    sleep 0.5 # сигнал дійшов і відкинутий: Turbo судить через 0,15 с
    arrive

    expect(page).to have_css(row_of(missed))
    # Наздогнала — і замовкла: інакше кожен екран перечитував би себе по колу.
    expect { sleep 1 }.not_to change(&rereads)
  end

  # Перечитування скасовувало форму, що саме летіла: людина не знала, чи її дія відбулась.
  it "не обриває натискання, яке ще летить, і доганяє після нього" do
    alert = fire
    open_live "/alerts"
    page.execute_script("document.addEventListener('turbo:submit-end', ({ detail }) => { window.pressed = detail.success })")
    response_in_transit(method: "POST") { acknowledge(alert) }

    missed = fire
    signal
    sleep 0.5 # сигнал дійшов: Turbo судить через 0,15 с
    arrive

    expect(page).to have_css(row_of(missed))
    expect(page.evaluate_script("window.pressed")).to be(true)
  end

  # І навпаки: натискання скасовує перечитування, що вже летить, — разом із тривогою, яку те несло.
  it "доганяє перечитування, яке обірвало саме натискання" do
    alert = fire
    open_live "/alerts"
    missed = fire
    response_in_transit { signal }

    acknowledge(alert)

    expect(page).to have_css(row_of(missed))
  end

  # Відповідь форми — теж перехід, і її тіло їде довше за заголовки: за цей час перечитування вже летить, а перехід його
  # обриває — разом із тривогою, яку те несло.
  it "доганяє перечитування, яке обірвала відповідь форми" do
    open_live "/alerts"
    page.execute_script("document.addEventListener('turbo:submit-end', () => { window.begun = true })")
    rest = Queue.new
    next_answer_in_pieces(%r{\A/alerts\z}) { rest.pop }
    select "UA · Українська", from: "locale"
    wait_until("window.begun")

    missed = fire
    response_in_transit { signal }
    rest.close

    expect(page).to have_css(row_of(missed))
    expect(page.evaluate_script("document.documentElement.lang")).to eq("uk")
  ensure
    rest&.close
  end

  # У пожежу кожна тривога змушує перечитатись кожен екран контори, і веб-сервер був зайнятий майже лише ними — на тій самій
  # машині, що розбирає кадри й сирени.
  describe "коли тривоги йдуть одна за одною" do
    def storm(signals)
      signals.times do
        signal
        sleep 0.4 # довше за 0,15 с, у які Turbo зливає сусідні сигнали, і за саме перечитування
      end
    end

    it "перечитує себе не частіше ніж тричі поспіль — і останньої тривоги не губить" do
      open_live "/alerts"
      hurry

      expect { storm(4) }.to change(&rereads).by(3)
      last = fire
      signal

      expect(page).to have_css(row_of(last), wait: 5)
      expect { sleep 2.5 }.not_to change(&rereads)
    end

    # Пожежа сталась, поки людина читала тривогу.
    def read_and_return(alert)
      find("a[href='/alerts/#{alert.id}']").click
      settle_on("/alerts/#{alert.id}")
      missed = fire
      page.go_back
      expect(page).to have_css(row_of(missed))
    end

    # «Назад» натискає людина, а не сигнал. Лічене разом із ними, четверте поспіль лишало старий список без слова, а пожежа
    # після трьох чекала, наче в шторм.
    it "«Назад» показує свіже щоразу, і в шторм теж, а дозволів у сигналів не забирає" do
      read = fire
      open_live "/alerts"
      4.times { read_and_return(read) }
      heard = fire
      signal
      expect(page).to have_css(row_of(heard))

      storm(4)
      read_and_return(read)
    end

    # «Стоп» вертає цю саму сторінку свіжою, і вдруге сервера про неї не питають.
    it "сторінки, яку принесла відповідь форми, до трьох разів не лічить" do
      actuator = create(:actuator, gateway: create(:gateway, cluster: cluster))
      open_live "/actuators/#{actuator.id}"
      1.upto(3) do |pressed|
        click_button(I18n.t("actuators.card.emergency_stop"))
        expect(page).to have_css("tbody tr", count: pressed)
      end

      create(:actuator_command, actuator: actuator)
      Turbo::StreamsChannel.broadcast_refresh_to([ actuator, :commands ])

      expect(page).to have_css("tbody tr", count: 4)
    end

    it "сховану не перечитує, доки на неї не глянуть" do
      open_live "/alerts"
      here = page.current_window
      other = open_new_window
      wait_until("document.hidden")

      missed = fire
      expect { storm(3) }.not_to change(&rereads)
      switch_to_window(other)
      switch_to_window(here)

      expect(page).to have_css(row_of(missed))
    end

    # Стрічка телеметрії наздогнати не вміє, тож відкласти її сигнал — загубити: з ним їде нова адреса стріму.
    it "сигналу сторінки, яка не наздожене, не відкладає" do
      open_live "/telemetry/live"
      open_new_window
      wait_until("document.hidden")

      organization.rotate_stream_epoch!

      address = Turbo::StreamsChannel.signed_stream_name(TurboStreams::Name.org(:telemetry, organization))
      expect(page).to have_css("turbo-cable-stream-source[signed-stream-name='#{address}']", visible: :all)
    end
  end

  # Кінець входу, новий пароль, інша організація: сервер рве сокет і вертатись не велить, бо підписався б він на ті самі
  # імена. Другого підключення, за яким сторінка доганяє, тоді не буде — і вона глухла назавжди, без слова.
  describe "коли сервер закрив сокет назавжди" do
    # Дія — в сусідньому вікні того самого браузера, а ця сторінка лишається відкритою.
    def next_door(path)
      here = page.current_window
      within_window(open_new_window) do
        visit_ok path
        yield
      end
      switch_to_window(here)
    end

    def switch_next_door(organization)
      next_door("/organizations") do
        find("form[action='/organizations/#{organization.id}/switch'] button").click
        settle_on("/")
      end
    end

    def change_password
      within("form[action='/account_security/password']") do
        fill_in "current_password", with: password
        fill_in "new_password", with: "live-page-catch-up-2"
        fill_in "new_password_confirmation", with: "live-page-catch-up-2"
        click_button(type: "submit")
      end
    end

    it "чує пожежу й після зміни пароля в сусідньому вікні" do
      open_live "/alerts"
      next_door("/account_security") do
        change_password
        expect(page).to have_css("#flash_assertive > div")
      end
      missed = fire
      signal

      expect(page).to have_css(row_of(missed), wait: 10)
      expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
      heard = fire
      signal
      expect(page).to have_css(row_of(heard))
    end

    it "показує нову організацію, коли перемкнулись у сусідньому вікні" do
      other = create(:organization)
      foreign = create(:ews_alert, :fire, cluster: create(:cluster, organization: other))
      forester.update!(role: :super_admin)
      known = fire
      open_live "/alerts"
      switch_next_door(other)

      expect(page).to have_css(row_of(foreign), wait: 10)
      expect(page).to have_no_css(row_of(known))
    end

    # Сокет рветься ще до того, як нова cookie доїде до вікна, що міняло пароль, а cookie в них одна: спитавши одразу, це
    # показало б форму входу при живому вході. Перевірки сокета тут кличе приклад, а не годинник.
    it "не питає сервера, доки нова cookie ще їде до сусіднього вікна" do
      page.driver.browser.evaluate_on_new_document(<<~JS)
        const every = window.setInterval
        window.setInterval = (run, ms) => ms === 2000 ? (window.check = run) : every(run, ms)
      JS
      open_live "/alerts"
      here = page.current_window
      answer = Queue.new
      allow(Rails.application).to receive(:call).and_wrap_original do |call, env|
        call.call(env).tap { answer.pop if env["PATH_INFO"] == "/account_security/password" }
      end
      next_door("/account_security") { change_password }
      expect(page).to have_no_css("turbo-cable-stream-source[connected]", visible: :all)

      page.execute_script("window.check()")
      sleep 0.5 # перечитування, якби воно було, стартує за 0,15 с
      answer.close
      within_window(windows.last) { expect(page).to have_css("#flash_assertive > div") }
      switch_to_window(here)
      missed = fire
      page.execute_script("window.check()")

      expect(page).to have_css(row_of(missed))
    ensure
      answer&.close
    end

    # Свіжих імен перечитування, що впало, не принесло, а старі вже чужі: піднятий сокет ніс би на екран попередню організацію.
    it "не слухає попередньої організації, поки перечитати себе не вдалося, — а тоді чує нову" do
      other = create(:organization)
      forester.update!(role: :super_admin)
      open_live "/alerts"
      hurry
      allow(Alerts::Index).to receive(:new).and_raise("база не відповідає")
      switch_next_door(other)

      expect(page).to have_css("#flash_assertive", text: /could not be refreshed/i, wait: 10)
      sleep 1 # піднятий сокет за цей час уже підписався б
      expect(page).to have_no_css("turbo-cable-stream-source[connected]", visible: :all)

      allow(Alerts::Index).to receive(:new).and_call_original
      address = Turbo::StreamsChannel.signed_stream_name(TurboStreams::Name.org(:alerts, other))
      expect(page).to have_css("turbo-cable-stream-source[signed-stream-name='#{address}'][connected]", visible: :all, wait: 10)
    end

    # Поки телефон спить, сервер його сокета не рве: рвати нічого. Прокинувшись, той сам дістає відмову — уже без
    # «підписка відпала», бо вона відпала раніше.
    it "просить увійти, коли вхід скінчили, поки телефон спав" do
      open_live "/alerts"

      asleep { forester.sessions.destroy_all }

      expect(page).to have_field("password", wait: 15)
    end

    it "каже про це там, де перечитати себе сторінка не вміє" do
      open_live "/telemetry/live"

      forester.update!(password: "live-page-catch-up-2")

      expect(page).to have_css("#flash_assertive", text: /could not be refreshed/i, wait: 10)
    end
  end

  describe "коли перечитати не вдалося" do
    # На обрив Turbo відповідав повним перезавантаженням: список, потрібний саме без звʼязку, ставав сторінкою
    # браузера «немає інтернету».
    it "лишає сторінку, каже, що вона застаріла, і доганяє, щойно звʼязок повернувся" do
      known = fire
      open_live "/alerts"
      missed = nil

      offline do
        page.execute_script(%q(Turbo.renderStreamMessage('<turbo-stream action="refresh"></turbo-stream>')))
        expect(page).to have_css("#flash_assertive", text: /could not be refreshed/i)
        expect(page).to have_css(row_of(known))
        missed = fire
      end

      expect(page).to have_css(row_of(missed))
      expect(page).to have_no_css("#flash_assertive", text: /could not be refreshed/i)
    end

    it "не міняє списку на сторінку помилки, і наступний сигнал працює" do
      known = fire
      open_live "/alerts"
      allow(Alerts::Index).to receive(:new).and_raise("база не відповідає")
      signal

      expect(page).to have_css("#flash_assertive", text: /could not be refreshed/i)
      expect(page).to have_css(row_of(known))

      allow(Alerts::Index).to receive(:new).and_call_original
      missed = fire
      signal
      expect(page).to have_css(row_of(missed))
    end

    # На слабкому каналі найдовше їде тіло, тож там звʼязок і рветься. Такого обриву Turbo не бачить: візит лишався початим,
    # кожен наступний сигнал відкидався — і сторінка глухла, хоч підписка виглядала живою.
    it "каже й про обрив посеред відповіді, і наступний сигнал працює" do
      known = fire
      open_live "/alerts"
      next_answer_in_pieces(%r{\A/alerts\z}) { raise IOError }
      signal

      expect(page).to have_css("#flash_assertive", text: /could not be refreshed/i)
      expect(page).to have_css(row_of(known))

      missed = fire
      signal
      expect(page).to have_css(row_of(missed))
    end

    # Наступного сигналу може й не бути: пожежа, якої бракує на екрані, вже сталася.
    it "пробує знову сама, і після «Назад» теж" do
      read = fire
      open_live "/alerts"
      find("a[href='/alerts/#{read.id}']").click
      settle_on("/alerts/#{read.id}")
      hurry
      missed = fire
      allow(Alerts::Index).to receive(:new).and_raise("база не відповідає")
      page.go_back
      expect(page).to have_css("#flash_assertive", text: /could not be refreshed/i)

      allow(Alerts::Index).to receive(:new).and_call_original

      expect(page).to have_css(row_of(missed), wait: 5)
    end

    # Сторінку, яку людина вже відкривала, Turbo на початку перечитування знімає в кеш, кадром пізніше, і прибирає з неї
    # тимчасове. Без звʼязку воно падає швидше за кадр — тож слово, щойно сказане, зникало, і ніхто його не бачив.
    it "лишає слово на екрані й тоді, коли перечитування впало одразу" do
      read = fire
      open_live "/alerts"
      find("a[href='/alerts/#{read.id}']").click
      settle_on("/alerts/#{read.id}")

      offline do
        page.execute_script("const frame = window.requestAnimationFrame; window.requestAnimationFrame = (paint) => frame(() => setTimeout(paint, 200))")
        page.go_back
        expect(page).to have_css("#flash_assertive", text: /could not be refreshed/i)
        sleep 0.5
        expect(page).to have_css("#flash_assertive", text: /could not be refreshed/i)
      end
    end

    # Перечитування впало, а підписка підключилась уже після нього: звʼязок є, тож чекати наступного сигналу нема чого.
    it "доганяє, щойно підключилась підписка" do
      read = fire
      open_live "/alerts"
      find("a[href='/alerts/#{read.id}']").click
      settle_on("/alerts/#{read.id}")

      missed = fire
      subscriptions = hold_subscriptions
      next_answer_in_pieces(%r{\A/alerts\z}) { raise IOError }
      page.go_back
      expect(page).to have_css("#flash_assertive", text: /could not be refreshed/i)
      subscriptions.close

      expect(page).to have_css(row_of(missed))
    end

    # У пожежу кожна тривога змушує перечитатись кожен екран контори, і разом вони впираються в ліміт запитів; бан адреси —
    # та сама відмова з іншим статусом. На неї Turbo міняв список на чужу сторінку або на рядок JSON.
    { 429 => "application/json", 403 => "text/html" }.each do |status, type|
      it "не міняє списку на відмову ліміту запитів (#{status})" do
        known = fire
        open_live "/alerts"
        edge_answers("GET", status, "Content-Type" => type, "Retry-After" => "1800")
        signal

        expect(page).to have_css("#flash_assertive", text: /could not be refreshed/i)
        expect(page).to have_css(row_of(known))
      end
    end

    # Дзеркало: про перехід людина просила сама, тож помилку бачить як помилку, а не старий список під плашкою.
    it "показує помилку, коли впав звичайний перехід" do
      known = fire
      open_live "/alerts"
      allow(Clusters::Grid).to receive(:new).and_raise("база не відповідає")
      find("#sidebar-navigation a[href='/clusters']").click

      expect(page).to have_no_css(row_of(known))
      expect(page).to have_no_text(/could not be refreshed/i)
    end

    # Перехід, про який людина просила, на обриві Turbo віддає браузерові; посеред тіла він завмирав, а сторінка під ним
    # глухла.
    it "довозить перехід, що обірвався посеред відповіді" do
      known = fire
      open_live "/alerts"
      next_answer_in_pieces(%r{\A/clusters\z}) { raise IOError }
      find("#sidebar-navigation a[href='/clusters']").click

      expect(page).to have_no_css(row_of(known))
      settle_on("/clusters")
      expect(page.status_code).to eq(200)
    end

    # Хроніку дерева сторінка дотягує сама, щойно до неї догортали: невдалий дотяг лишав вічний пульс без жодного слова або
    # англійське «Content missing».
    {
      "обірвався звʼязок"                   => ->(*) { edge_answers("GET", nil) },
      "звʼязок обірвався посеред відповіді" => ->(path) { next_answer_in_pieces(path) { raise IOError } },
      "відмовив ліміт запитів"              => ->(*) { edge_answers("GET", 429, "Content-Type" => "application/json", "Retry-After" => "60") },
      "проксі не дочекався сервера"         => ->(*) { edge_answers("GET", 502) },
      "сесія дожила свого строку"           => ->(*) { page.driver.browser.cookies.clear }
    }.each do |reason, happens|
      it "каже й про фрейм, що не довантажився: #{reason}" do
        open_tree_above_its_chronicle
        instance_exec(chronicle, &happens)

        reach_chronicle

        expect(page).to have_css("#flash_assertive > div", text: /could not be refreshed/i)
        expect(page).to have_no_text(/content missing/i)
      end
    end

    # Два дзеркала: слово каже лише про те, чого людині бракуватиме. Пішовши зі сторінки, вона сама скасувала запит фрейма.
    it "мовчить про запит, скасований навмисно" do
      open_tree_above_its_chronicle
      page.execute_script("document.addEventListener('turbo:before-fetch-response', () => { window.begun = true })")
      rest = Queue.new
      next_answer_in_pieces(chronicle) { rest.pop }
      reach_chronicle
      wait_until("window.begun")

      find("#sidebar-navigation a[href='/clusters']").click
      settle_on("/clusters")

      expect(page).to have_no_css("#flash_assertive > div")
    ensure
      rest&.close
    end

    # Посилання під курсором Turbo вантажить наперед: про це людина не просила й не знає. А натисне — сторінка відкриється.
    it "мовчить про посилання, що не довантажилось під курсором" do
      known = fire
      open_live "/alerts"
      cut = Queue.new
      next_answer_in_pieces(%r{\A/clusters\z}) { cut << true; raise IOError }
      link = find("#sidebar-navigation a[href='/clusters']")
      link.hover
      cut.pop
      sleep 0.3 # обрив доходить до сторінки

      expect(page).to have_no_css("#flash_assertive > div")
      link.click
      expect(page).to have_no_css(row_of(known))
      settle_on("/clusters")
    end

    # Плашка про натискання, що не дійшло, каже те, чого на перечитаній сторінці не знайти. Сторінку людина вже
    # відкривала, а відповідь іде довше за кадр — тоді Turbo знімає її в кеш і прибирає плашки ще до морфу.
    it "не змиває слів про форму, що не дійшла" do
      alert = fire
      open_live "/alerts"
      find("a[href='/alerts/#{alert.id}']").click
      expect(page).to have_current_path("/alerts/#{alert.id}")
      find("#sidebar-navigation a[href='/alerts']").click
      wait_until("!Turbo.navigator.currentVisit && !!document.querySelector('turbo-cable-stream-source[connected]')")

      offline do
        acknowledge(alert)
        expect(page).to have_css("#flash_assertive", text: /connection was lost/i)
      end
      missed = fire
      response_in_transit { signal }
      arrive

      expect(page).to have_css(row_of(missed))
      expect(page).to have_css("#flash_assertive", text: /connection was lost/i)
    end
  end
end
