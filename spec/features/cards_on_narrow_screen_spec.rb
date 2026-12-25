# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [ARCH.108] Меню забирає чверть вікна, тож на планшеті картки стояли по три там, де вміщається одна, і слово замість числа —
# «Не виміряно» — накривало сусідню. У розмітці цього не видно, а коротка англійська й число ховають і від ока.
RSpec.describe "Картки на вузькому екрані", :js do
  let(:organization) { create(:organization) }
  let(:cluster)      { create(:cluster, organization: organization) }
  let(:tree)         { create(:tree, cluster: cluster) }
  let(:password)     { "cards-on-narrow-1" }
  let!(:user)        { create(:user, :super_admin, organization: organization, password: password) }
  let!(:record)      { create(:maintenance_record, maintainable: tree, user: user) }

  before { create(:gateway, cluster: cluster) }

  after { page.current_window.resize_to(1440, 900) }

  def pages
    [ "/dashboard", "/reports", "/system_health", "/clusters", "/clusters/#{cluster.id}/trees", "/trees/#{tree.id}", "/gateways",
      "/maintenance_records/#{record.id}" ]
  end

  # Слова, чий правий край вийшов за рамку найближчої картки. Обрізане трикрапкою за неї не виходить.
  def escaped
    page.evaluate_script(<<~JS)
      (() => {
        const texts = document.createTreeWalker(document.querySelector("main > .overflow-y-auto"), NodeFilter.SHOW_TEXT)
        const escaped = []
        while (texts.nextNode()) {
          const element = texts.currentNode.parentElement
          const card = element.closest(".border")
          if (!card || !texts.currentNode.data.trim() || element.closest(".sr-only, .truncate, table, .leaflet-container")) continue

          const range = document.createRange()
          range.selectNodeContents(texts.currentNode)
          const over = range.getBoundingClientRect().right - card.getBoundingClientRect().right
          if (over > 1) escaped.push(`${texts.currentNode.data.trim()} +${Math.round(over)}`)
        }
        return escaped
      })()
    JS
  end

  it "тримає слова в їхніх картках — чотирма мовами, від телефона до ноутбука" do
    sign_in_as(user, password: password)

    found = I18n.available_locales.product(pages).flat_map do |locale, path|
      visit_ok "#{path}?locale=#{locale}"
      [ 390, 768, 1024, 1280 ].filter_map do |width|
        page.current_window.resize_to(width, 844)
        "#{locale} #{path}, #{width} px: #{escaped.join(' · ')}" if escaped.any?
      end
    end

    expect(found).to be_empty, "Вийшли з картки:\n#{found.join("\n")}"
  end
end
