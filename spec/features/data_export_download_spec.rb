# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [SEC.18] Відповідь на це посилання — файл, а не сторінка. Нижче браузера не видно, що Turbo тягне його двічі: спершу сам,
# потім викидає й просить браузер.
RSpec.describe "Експорт власних даних у справжньому браузері", :js do
  let(:password) { "data-export-download-1" }
  let!(:user) { create(:user, :forester, organization: create(:organization), password: password) }

  before do
    sign_in_as(user, password: password)
    visit_ok "/account_security"
  end

  def press_export = click_link(I18n.t("account_security.show.data_export.button"))

  it "збирає дані один раз і не лишає сторінку «завантажуватись»" do
    allow(Gdpr::DataExportService).to receive(:call).and_call_original

    press_export
    sleep 1 # смуга Turbo зʼявляється за пів секунди

    expect(Gdpr::DataExportService).to have_received(:call).once
    expect(page.evaluate_script("!!document.querySelector('.turbo-progress-bar, [aria-busy]')")).to be(false)
    expect(page).to have_current_path("/account_security")
  end

  it "веде на вхід, коли сесія протухла" do
    user.update!(password: "data-export-download-2")

    press_export

    expect(page).to have_css("input[type=password][name=password]")
    expect(page).to have_css("form[action='/login']")
  end
end
