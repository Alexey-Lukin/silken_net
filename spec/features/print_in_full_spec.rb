# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [UI.1] Друк із браузера — єдиний шлях на папір: PDF-звіту в дереві немає. Друкуємо по-справжньому (`Page.printToPDF`):
# емуляція `print` відкритої сторінки не перестилює, а текст CSS про зрізаний аркуш мовчить (`theme_shaft_spec`).
RSpec.describe "Друк сторінки", :js do
  let(:password) { "print-in-full-1" }
  let!(:admin) { create(:user, :admin, organization: create(:organization), password: password) }

  # PDF несе посилання кожного надрукованого рядка — за ними й видно, що дійшло до паперу.
  it "кладе на папір увесь журнал, а не перший екран" do
    logs = create_list(:audit_log, 30, user: admin)
    sign_in_as(admin, password: password)
    visit_ok "/audit_logs"

    paper = page.driver.browser.pdf(format: :A4, encoding: :binary)

    expect(paper.scan(%r{/audit_logs/(\d+)}).flatten.map(&:to_i).uniq).to match_array(logs.map(&:id))
  end
end
