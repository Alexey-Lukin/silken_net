# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [ARCH.58] Черговий дивиться на сирену, а наказ їй дає протокол. Нижче браузера не видно, чи дізнається про це його
# сторінка: наказ записано, шлюз його забрав, сирена виє — а на екрані «спокій».
RSpec.describe "Сторінка актуатора наживо", :js do
  let(:cluster) { create(:cluster) }
  let(:gateway) { create(:gateway, :online, cluster: cluster) }
  let(:siren) { create(:actuator, :fire_siren, gateway: gateway) }
  let(:password) { "actuator-live-1" }

  before do
    HardwareKeyService.provision(gateway)
    sign_in_as(create(:user, :forester, organization: cluster.organization, password: password), password: password)
  end

  def watch(**query)
    visit_ok "/actuators/#{siren.id}?#{query.to_query}"
    expect(page).to have_css("turbo-cable-stream-source[connected]", visible: :all)
    hurry
  end

  def card(...) = find("#actuator_#{siren.id}", ...)

  def region = find("[data-command-announcer-target=region]")

  def poll(query = {}) = Downlink::PendingQueueService.poll_reply(gateway: gateway, query: query)

  it "веде наказ протоколу від появи до кінця — і в журналі, і на самій сирені" do
    watch
    card(text: /never/i)

    EmergencyResponseService.call(create(:ews_alert, :fire, cluster: cluster, tree: create(:tree, cluster: cluster)))
    expect(page).to have_css("tbody tr", text: "ACTIVATE_SIREN")
    card.assert_selector("[data-command-state=issued]")

    poll
    card.assert_selector("[data-command-state=sent]")

    order = siren.commands.sole
    poll("cmd" => order.idempotency_token)
    card(text: /physical state:\s*active/i).assert_no_text(/never/i)

    ResetActuatorStateWorker.new.perform(order.id)
    card(text: /physical state:\s*idle/i).assert_selector("[data-command-state=confirmed]")
  end

  # ⚖️ 2026-08-20: озвучують лише кінець наказу. «Стоп» гасить усю чергу разом, тож кінців буває кілька за одну мить.
  it "каже скрінрідерові про кожен наказ, що скінчився, і мовчить про решту" do
    orders = create_list(:actuator_command, 2, actuator: siren)
    watch

    poll
    expect(page).to have_css("tbody [data-command-state=sent]")
    expect(region).to have_no_text(/command/i)

    stop = create(:actuator_command, :override_stop, actuator: siren)
    expect(page).to have_css("tbody [data-command-state=failed]", count: 2)
    orders.each { |order| expect(region).to have_text("Command ##{order.id}: failed") }

    stop.fail!("шлюз не прийшов")
    expect(region).to have_text("Command ##{stop.id}: failed", exact: true)
  end

  # Новий наказ зсуває журнал, і на другу сторінку приходить рядок, що скінчився давно: оголосити його — сказати неправду.
  it "лишає людину на її сторінці журналу й не каже про кінець, який на неї лише зсунувся" do
    create_list(:actuator_command, 21, actuator: siren, status: :confirmed)
    watch(page: 2)

    create(:actuator_command, actuator: siren)

    expect(page).to have_css("tbody tr", count: 2)
    card.assert_selector("[data-command-state=issued]")
    expect(region).to have_no_text(/command/i)
  end
end
