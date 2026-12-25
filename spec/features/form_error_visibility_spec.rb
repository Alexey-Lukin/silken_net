# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# 🔴 [SEC.25] Приклади, які НЕ доказовні нижче — і критерій шару тут той самий,
# що в браузерному прикладі PRG-класу (`04_06 §B.1.4`), лише вісь інша.
# ⚠️ Живого другого зразка в дереві зараз немає — це оголошено в `04_06`.
#
# Дефект цієї осі — «людина не бачить причини», а не «сервер не віддав тіла».
# Request-спека міряє ВІДПОВІДЬ, тоді як викидає її КЛІЄНТ: Turbo рендерить
# сабміт-відповідь лише поза 2xx, і саме тому вся ця вісь відкрилась 200-ками,
# які він ковтав мовчки. Тобто пін на тіло відповіді лишається зеленим і тоді,
# коли на екрані не змінюється НІЧОГО.
#
# ⚠️ Тому на відмову форми тут рівно два приклади — по одному на МЕХАНІЗМ сабміту, а не по
# одному на форму. Їх у дереві два, і вони ламаються незалежно:
#   * `form_with` — Rails будує форму й CSRF сам (`TreeFamilies::Form`);
#   * рукописна `form(...)` з hidden `_method` + рукописним токеном
#     (`Settings::Show`) — форма, чий клас уже стріляв в UI.7, коли токена
#     забули зовсім.
# Решта чотири поверхні доказовні на дешевшому шарі й сюди не дублюються.
RSpec.describe "Причина відмови видима у справжньому браузері", :js do
  let(:organization) { create(:organization, name: "Boreal Trust") }
  let(:password)     { "form-error-visible-1" }
  let!(:admin)       { create(:user, :admin, organization: organization, password: password) }

  # ⚠️ Ролі різні НЕ для повноти покриття, а тому що гарди різні: створення родини
  # сидить під `authorize_super_admin!, only: [:new, :create, …]`, тоді як
  # налаштування організації відкриті адмінові. Взяти одного актора на обидва
  # приклади означало б або 403 у першому, або нереалістичного актора в другому.
  let!(:super_admin) { create(:user, :super_admin, organization: organization, password: password) }

  # `form_with`-механізм. До фіксу форма перемальовувалась із порожнім `name`,
  # і єдиним сигналом відмови був заголовок сторінки.
  it "показує причину після сабміту form_with-форми" do
    sign_in_as(super_admin, password: password)
    visit_ok "/tree_families/new"

    fill_in "tree_family[name]", with: ""
    within("main") { click_button(type: "submit") }

    # ⚠️ Роль і текст — ОДНЕ твердження, не два. `FlashMessages` тримає порожній
    # `role="alert"` у кожному дашборді за a11y-контрактом, тож окремий
    # `have_css('[role="alert"]')` був би істинний на будь-якій сторінці й не
    # падав би ніколи.
    expect(page).to have_css('[role="alert"]', text: "Name can't be blank")
  end

  # Рукописна `form(...)` + hidden `_method=patch`. Той самий доказ, інший тракт:
  # тут Rails форму не будує, тож і сабміт, і CSRF, і рендер 422 їдуть шляхом,
  # який попередній приклад не проходить.
  it "показує причину після сабміту рукописної форми з hidden _method" do
    sign_in_as(admin, password: password)
    visit_ok "/settings"

    fill_in "organization[billing_email]", with: "not-an-email"
    within("main") { click_button(type: "submit") }

    expect(page).to have_css('[role="alert"]', text: "Billing email is invalid")
  end

  # Відмови тут немає взагалі: запит не дійшов, і сервер про нього не знає. А щойно людина пішла зі сторінки, «Назад»
  # вертає їй уведене — без давнього обриву.
  it "каже, що форма не дійшла, і лишає введене" do
    tree = create(:tree, cluster: create(:cluster, organization: organization))
    sign_in_as(admin, password: password)
    visit_ok "/maintenance_records/new?maintainable_type=Tree&maintainable_id=#{tree.id}"
    fill_in "maintenance_record[notes]", with: "Bark intact, sensor head reseated."

    offline do
      within("main") { click_button(type: "submit") }
      expect(page).to have_css("#flash_assertive", text: /connection was lost/i)
    end
    expect(page).to have_field("maintenance_record[notes]", with: "Bark intact, sensor head reseated.")

    find("#sidebar-navigation a[href='/clusters']").click
    settle_on("/clusters")
    page.go_back
    expect(page).to have_field("maintenance_record[notes]", with: "Bark intact, sensor head reseated.")
    expect(page).to have_no_css("#flash_assertive", text: /connection was lost/i)
  end

  # Лісник закриває тривоги одну за одною, а канал повільний. Turbo тримає одну форму на сторінку, тож друге натискання
  # скасовувало запит першого: та тривога лишалась активною — без жодного слова.
  it "не дає другій дії скасувати першу, що ще летить, і каже про це", :aggregate_failures do
    first, second = create_list(:ews_alert, 2, cluster: create(:cluster, organization: organization), tree: nil)
    row, next_row = [ first, second ].map { |alert| "#ews_alert_#{alert.id}" }
    sign_in_as(admin, password: password)
    visit_ok "/alerts"
    page.execute_script("window.confirm = () => true")
    hold_next_form

    [ row, next_row, next_row ].each { |alert| within(alert) { click_button(type: "submit") } }
    expect(page).to have_css("#flash_assertive > div", text: /not accepted/i, count: 1)

    release_form
    expect(page).to have_no_css("#{row} button")
    expect([ first, second ].map { |alert| alert.reload.status }).to eq(%w[resolved active])

    # Перша завершилась, і жива сторінка перечитала себе, а слово про другу лишається, доки її не повторять.
    page.execute_script(<<~JS)
      document.addEventListener("turbo:load", () => { window.reread = true }, { once: true })
      Turbo.renderStreamMessage('<turbo-stream action="refresh"></turbo-stream>')
    JS
    wait_until("window.reread")
    expect(page).to have_css("#flash_assertive", text: /not accepted/i)
    within(next_row) { click_button(type: "submit") }
    expect(page).to have_no_css("#{next_row} button")
    expect(page).to have_no_css("#flash_assertive > div")
  end

  # Turbo судить форму за заголовками: кнопка вже ввімкнена, а сторінка ще їде — і, доїхавши, скасовувала все, що летить.
  describe "коли на дію вже відповіли, а її сторінка ще їде" do
    let(:tree) { create(:tree, cluster: create(:cluster, organization: organization)) }
    let(:rest) { Queue.new }

    before do
      sign_in_as(admin, password: password)
      visit_ok "/maintenance_records/new?maintainable_type=Tree&maintainable_id=#{tree.id}"
      select MaintenanceRecord.action_type_label("inspection"), from: "maintenance_record[action_type]"
      fill_in "maintenance_record[notes]", with: "Bark intact, sensor head reseated."
      next_answer_in_pieces(%r{\A/maintenance_records/\d+\z}) { rest.pop }
      await_answer { save }
      hold_next_form
    end

    after { rest.close }

    def save = within("main") { click_button(type: "submit") }

    def let_the_page_arrive
      rest.close
      settle_on("/maintenance_records/#{tree.maintenance_records.sole.id}")
    end

    it "не приймає іншої — і каже про це й на тій сторінці" do
      select "UA · Українська", from: "locale"
      let_the_page_arrive

      expect(page).to have_css("#flash_assertive", text: /not accepted/i)
    end

    # Поле могли встигнути виправити, тож мовчки не спиняємо й тієї самої кнопки. А сторінка, яку вона принесла, — уже
    # зроблене: кликати там повторити — просити дубля.
    it "не шле тієї самої вдруге, а на її сторінці повторити не кличе" do
      save
      expect(page).to have_css("#flash_assertive", text: /not accepted/i)
      expect(page.evaluate_script("window.heldForms")).to be_nil
      let_the_page_arrive

      expect(page).to have_no_css("#flash_assertive > div")
    end
  end

  # Дія вже відбулась, а відповідь обірвалась посеред тіла. Turbo судить за заголовками й рахував таку форму успішною:
  # сторінка не ворухнулась, і слова не було жодного.
  it "каже й про відповідь, що обірвалась посередині" do
    tree = create(:tree, cluster: create(:cluster, organization: organization))
    sign_in_as(admin, password: password)
    visit_ok "/maintenance_records/new?maintainable_type=Tree&maintainable_id=#{tree.id}"
    select MaintenanceRecord.action_type_label("inspection"), from: "maintenance_record[action_type]"
    fill_in "maintenance_record[notes]", with: "Bark intact, sensor head reseated."
    next_answer_in_pieces(%r{\A/maintenance_records/\d+\z}) { raise IOError }

    within("main") { click_button(type: "submit") }

    expect(page).to have_css("#flash_assertive", text: /connection was lost/i)
    expect(page).to have_field("maintenance_record[notes]", with: "Bark intact, sensor head reseated.")
    expect(tree.maintenance_records.count).to eq(1)
  end

  # Тіло запиту, більше за 100 МБ, Cloudflare не пропускає, а на чужу сторінку Turbo перезавантажує форму: введене зникало
  # без жодного слова. Тож зайве спиняє сам браузер — до відправлення.
  it "не відправляє фото, яких край не пропустить, і лишає введене" do
    stub_const("Maintenance::Form::PHOTO_BYTES_PER_SAVE", 1_000)
    tree = create(:tree, cluster: create(:cluster, organization: organization))
    sign_in_as(admin, password: password)
    visit_ok "/maintenance_records/new?maintainable_type=Tree&maintainable_id=#{tree.id}"
    fill_in "maintenance_record[notes]", with: "Bark intact, sensor head reseated."
    edge_answers("POST", 413)

    attach_file "maintenance_record[photos][]", Rails.public_path.join("icon.png")
    within("main") { click_button(type: "submit") }
    sleep 0.5 # за цей час край уже відповів би

    expect(page).to have_field("maintenance_record[notes]", with: "Bark intact, sensor head reseated.")
    expect(refusal_on("maintenance_record[photos][]")).to include("100 MB")

    attach_file "maintenance_record[photos][]", Rails.public_path.join("robots.txt") # менше за межу
    expect(refusal_on("maintenance_record[photos][]")).to be_empty
  end

  def refusal_on(field) = find_field(field).evaluate_script("this.validationMessage")

  # На чужу сторінку Turbo перезавантажував форму разом з уведеним, а на JSON — мовчав: людина або писала все наново, або
  # тиснула ще й ще. Ліміт просить повторити згодом, отже форма мусить дочекатись; проксі не знає, чи дійшов запит до сервера.
  # Бан триває куди довше за ліміт, тож строку слово не називає.
  [ [ 429, { "Retry-After" => "60" }, /too many requests came from here.*send it again later/i ],
    [ 403, { "Retry-After" => "1800" }, /too many requests came from here.*send it again later/i ],
    [ 504, {}, /not known whether the request got through/i ] ].each do |status, headers, word|
    it "лишає введене й каже, що сталося, коли замість застосунку відповів край (#{status})" do
      tree = create(:tree, cluster: create(:cluster, organization: organization))
      sign_in_as(admin, password: password)
      visit_ok "/maintenance_records/new?maintainable_type=Tree&maintainable_id=#{tree.id}"
      fill_in "maintenance_record[notes]", with: "Bark intact, sensor head reseated."
      edge_answers("POST", status, headers)

      within("main") { click_button(type: "submit") }

      expect(page).to have_css("#flash_assertive", text: word)
      expect(page).to have_field("maintenance_record[notes]", with: "Bark intact, sensor head reseated.")
    end
  end

  # «Назад» малює сторінку зі знімка Turbo, сервера не питаючи: плашка про давню дію зʼявлялась знову — і знову
  # перебивала скрінрідер. Регіон при цьому мусить лишитись: порожній він теж частина контракту.
  it "не оголошує давню дію вдруге після «Назад»" do
    alert = create(:ews_alert, cluster: create(:cluster, organization: organization), tree: nil)
    sign_in_as(admin, password: password)
    visit_ok "/alerts/#{alert.id}"
    click_button("Take it")
    expect(page).to have_css("#flash_polite", text: /is now yours/i)

    page.execute_script("Turbo.visit('/clusters')")
    settle_on("/clusters")
    page.go_back

    settle_on("/alerts/#{alert.id}")
    expect(page).to have_css("#flash_polite", visible: :all, exact_text: "")
  end

  # Дзеркало: про хроніку, що вантажиться сама, ніхто не просив — її збій не сміє забрати відкритої сторінки.
  it "лишає сторінку на місці, коли впав фрейм, який вантажився сам" do
    tree = create(:tree, cluster: create(:cluster, organization: organization))
    allow(TreeChronicleService).to receive(:call).and_raise("chronicle is down")
    sign_in_as(admin, password: password)
    visit_ok "/trees/#{tree.id}"

    page.execute_script("document.querySelector('turbo-frame#tree_chronicle').scrollIntoView()")

    expect(page).to have_css("#flash_assertive", text: /could not be refreshed/i)
    expect(page).to have_no_text(/content missing/i)
    expect(page).to have_current_path("/trees/#{tree.id}")
  end

  # А от гортання всередині тієї самої хроніки — уже натискання людини, і відповідь мусить дійти до неї.
  {
    "вхід, коли хроніку гортають із протухлою сесією" => [ -> { admin.update!(password: "form-error-visible-2") }, "input[type=password]" ],
    "помилку, коли хроніку гортають, а сервер мовчить" => [ -> { edge_answers("GET", 502) }, "#edge" ]
  }.each do |answer, (happens, shown)|
    it "показує #{answer}" do
      tree = create(:tree, cluster: create(:cluster, organization: organization))
      create_list(:maintenance_record, 21, maintainable: tree, user: admin) # одною подією більше за сторінку
      sign_in_as(admin, password: password)
      visit_ok "/trees/#{tree.id}"
      page.execute_script("document.querySelector('turbo-frame#tree_chronicle').scrollIntoView()")
      following = find("turbo-frame#tree_chronicle a[rel=next]")
      instance_exec(&happens)

      following.click

      expect(page).to have_css(shown)
      expect(page).to have_no_text(/content missing/i)
    end
  end
end
