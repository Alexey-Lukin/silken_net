# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Сторінка без дверей існує лише для того, хто знає її адресу напамʼять. Греп за `*_path` такої не бачить: хелпер
# стояв у пагінації самої недосяжної сторінки. Тому міряємо тим, чим ходить людина, — посиланнями від дашборда.
RSpec.describe "Двері до сторінок", type: :request do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:tree) { create(:tree, cluster: cluster) }
  let!(:actuator) { create(:actuator, gateway: create(:gateway, cluster: cluster)) }

  before { create(:ews_alert, :fire, cluster: cluster, tree: tree) }

  # Одна сторінка на екшен: друга така сама повторила б ті самі двері. Кожне видиме посилання мусить відчинитись —
  # двері у відмову гірші за їх відсутність.
  def pages_reachable_by(user)
    sign_in_via_form(user, password: "password12345")
    visited = {}
    queue = [ "/dashboard" ]

    while (path = queue.shift)
      route = Rails.application.routes.recognize_path(path.split("?").first)
      page = "#{route[:controller].delete_prefix("api/v1/")}##{route[:action]}"
      next if visited.key?(page)

      Prosopite.pause { get path } # десяток сторінок з одного рядка — це обхід, а не N+1 сторінки
      expect(response).to be_successful, "#{path} відповів #{response.status}, а двері туди видно"
      visited[page] = path
      next unless response.media_type == "text/html"

      queue.concat(Nokogiri::HTML5(response.body).css("a[href^='/']").map { |link| link["href"] })
    end

    visited.keys
  end

  it "ведуть лісника до дерева, його паспорта, актуаторів і журналу їхніх наказів" do
    expect(pages_reachable_by(create(:user, :forester, organization: organization)))
      .to include("trees#index", "trees#show", "actuators#index", "actuators#show")
  end

  it "ведуть замовника до дерев, а до актуаторів — ні: їхній контролер його не пустить" do
    pages = pages_reachable_by(create(:user, :subscriber, organization: organization))

    expect(pages).to include("trees#index", "trees#show")
    expect(pages).not_to include("actuators#index", "actuators#show")
  end

  it "ведуть адміна до профілю члена екіпажу" do
    expect(pages_reachable_by(create(:user, :admin, organization: organization))).to include("users#show")
  end

  it "лишають до «Аварійної зупинки» два натискання від сторінки кластера" do
    sign_in_via_form(create(:user, :forester, organization: organization), password: "password12345")

    get "/clusters/#{cluster.id}"
    door = Nokogiri::HTML5(response.body).at_css("a[href='/clusters/#{cluster.id}/actuators']")
    expect(door).to be_present, "на сторінці кластера немає посилання на актуатори"

    get door["href"]
    expect(Nokogiri::HTML5(response.body).at_css("form[action*='/actuators/#{actuator.id}/execute?action_payload=STOP']"))
      .to be_present
  end

  # Сітка вузлів Королеви й рядок тривоги називають дерево, тож мусять до нього й вести.
  it "ведуть до дерева і зі сторінки шлюзу, і з рядка тривоги — ще й після її закриття" do
    sign_in_via_form(create(:user, :forester, organization: organization), password: "password12345")
    alert = tree.ews_alerts.sole
    door = "a[href='/trees/#{tree.id}']"

    [ "/gateways/#{actuator.gateway_id}", "/alerts", "/alerts/#{alert.id}" ].each do |page|
      Prosopite.pause { get page }
      expect(Nokogiri::HTML5(response.body).at_css(door)).to be_present, "на #{page} немає посилання на дерево"
    end

    patch "/alerts/#{alert.id}/resolve", headers: { "Accept" => "text/vnd.turbo-stream.html" }
    expect(response.body).to include(%(href="/trees/#{tree.id}"))
  end
end
