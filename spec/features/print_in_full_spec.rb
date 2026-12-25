# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [UI.1] Друк із браузера — єдиний шлях на папір: PDF-звіту в дереві немає. Друкуємо по-справжньому (`Page.printToPDF`):
# емуляція `print` відкритої сторінки не перестилює, а текст CSS про зрізаний аркуш мовчить (`theme_shaft_spec`).
RSpec.describe "Друк сторінки", :js do
  let(:password) { "print-in-full-1" }
  let!(:admin) { create(:user, :admin, organization: create(:organization), password: password) }

  def printed(path)
    sign_in_as(admin, password: password)
    visit_ok path
    page.driver.browser.pdf(format: :A4, encoding: :binary)
  end

  # PDF несе посилання кожного надрукованого рядка — за ними й видно, що дійшло до паперу.
  def rows_on(paper, path) = paper.scan(%r{#{path}/(\d+)}).flatten.map(&:to_i).uniq

  it "кладе на папір увесь журнал, а не перший екран" do
    logs = create_list(:audit_log, 30, user: admin)

    expect(rows_on(printed("/audit_logs"), "/audit_logs")).to match_array(logs.map(&:id))
  end

  # Аркуш вужчий за поріг, нижче якого рядок на екрані стає карткою, а карток на нього лягає лише чотири.
  it "друкує список рядками, а не картками" do
    cluster = create(:cluster, organization: admin.organization)
    alerts = Array.new(6) { create(:ews_alert, :fire, cluster: cluster, tree: create(:tree, cluster: cluster)) }

    paper = printed("/alerts")

    expect(rows_on(paper, "/alerts")).to match_array(alerts.map(&:id))
    expect(paper.scan(%r{/Type\s*/Page\b(?!s)}).size).to eq(1)
  end

  it "не зрізає правого краю широкої таблиці" do
    tree = create(:tree, cluster: create(:cluster, organization: admin.organization))
    record = create(:maintenance_record, maintainable: tree, user: admin)

    expect(rows_on(printed("/maintenance_records"), "/maintenance_records")).to eq([ record.id ])
  end
end
