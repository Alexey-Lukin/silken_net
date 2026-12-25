# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [ARCH.58] «Аварійна зупинка» — фізична дія, і людина мусить бачити її долю там, де натиснула. Нижче браузера цього не
# видно: стрім і броадкаст кожен окремо здорові, а цілі для нового наказу на сторінці могло й не бути.
RSpec.describe "Аварійна зупинка у справжньому браузері", :js do
  let(:organization) { create(:organization) }
  let(:actuator) { create(:actuator, gateway: create(:gateway, cluster: create(:cluster, organization: organization))) }
  let(:password) { "emergency-stop-1" }
  let!(:forester) { create(:user, :forester, organization: organization, password: password) }

  before { sign_in_as(forester, password: password) }

  def press_stop
    click_button(I18n.t("actuators.card.emergency_stop"))
    expect(page).to have_css("#actuator_#{actuator.id} [data-command-state=issued]")
    actuator.commands.last
  end

  # Королева мовчить, наказ протух: тривоги про це не буде — для наказу оператора свідком вважається саме цей бейдж.
  it "не лишає «Видано» над наказом, що провалився" do
    visit_ok "/actuators/#{actuator.id}"
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    command = press_stop

    command.update_columns(status: ActuatorCommand.statuses[:failed])
    ActuatorCommandWorker.broadcast_command_state_static(command)

    expect(page).to have_no_css("[data-command-state=issued]")
    expect(page).to have_css("[data-command-state=failed]", count: 2) # картка й журнал
  end

  it "зі списку кластера веде туди, де долю наказу видно" do
    visit_ok "/clusters/#{actuator.gateway.cluster_id}/actuators"

    command = press_stop

    expect(page).to have_current_path("/actuators/#{actuator.id}")
    expect(page).to have_css("tbody #command_status_frame_#{command.id}")
  end

  # Два пристрої зупиняють один за одним, а канал повільний: другий «Стоп» мовчки скасовував перший. Перший веде на свою
  # сторінку, тож слово про другий мусить дійти й туди.
  it "не дає другому «Стопу» скасувати перший", :aggregate_failures do
    siren = create(:actuator, :fire_siren, gateway: actuator.gateway)
    visit_ok "/clusters/#{actuator.gateway.cluster_id}/actuators"
    hold_next_form

    [ siren, actuator ].each { |device| stop(device) }
    release_form

    expect(page).to have_current_path("/actuators/#{siren.id}")
    expect(page).to have_css("#flash_assertive", text: /not accepted/i)
    expect([ siren, actuator ].map { |device| device.commands.count }).to eq([ 1, 0 ])
  end

  # Перший наказ уже прийнято, а сторінка його ще їде. Повтор іде одразу, і слово про відмову зникає з ним; сторінка першого,
  # доїхавши, скасовувала його — так само мовчки, як доти другий «Стоп» скасовував перший.
  it "приймає повтор, щойно на перший «Стоп» відповіли, і доводить його до кінця", :aggregate_failures do
    siren = create(:actuator, :fire_siren, gateway: actuator.gateway)
    visit_ok "/clusters/#{actuator.gateway.cluster_id}/actuators"
    hold_next_form
    rest = Queue.new
    next_answer_in_pieces(%r{\A/actuators/#{siren.id}\z}) { rest.pop }

    [ siren, actuator ].each { |device| stop(device) }
    await_answer { release_form }
    hold_next_form
    stop(actuator)
    expect(page).to have_no_css("#flash_assertive > div")
    rest.close
    sleep 0.5 # за цей час сторінка першого вже доїхала б
    release_form

    settle_on("/actuators/#{actuator.id}")
    expect(page).to have_no_css("#flash_assertive > div")
    expect([ siren, actuator ].map { |device| device.commands.count }).to eq([ 1, 1 ])
  ensure
    rest&.close
  end

  # Відповідь першого обірвалась посеред тіла: сторінки, куди слову їхати, не буде, а там, куди людина пішла сама, повторювати
  # нічого.
  it "не везе слова про відмову туди, куди людина пішла сама" do
    siren = create(:actuator, :fire_siren, gateway: actuator.gateway)
    visit_ok "/clusters/#{actuator.gateway.cluster_id}/actuators"
    hold_next_form
    next_answer_in_pieces(%r{\A/actuators/#{siren.id}\z}) { raise IOError }

    [ siren, actuator ].each { |device| stop(device) }
    release_form
    expect(page).to have_css("#flash_assertive", text: /connection was lost/i)

    find("#sidebar-navigation a[href='/clusters']").click
    settle_on("/clusters")
    expect(page).to have_no_css("#flash_assertive > div")
  end

  def stop(device) = within("#actuator_#{device.id}") { click_button(type: "submit") }

  # А решти дій «Стоп» не чекає: спинити його заради мови інтерфейсу — заборонити рівно тоді, коли він потрібен.
  it "не чекає, поки долетить інша форма" do
    visit_ok "/actuators/#{actuator.id}"
    hold_next_form
    select "UA · Українська", from: "locale"
    expect(page).to have_css("form[aria-busy=true]")

    press_stop
  end
end
