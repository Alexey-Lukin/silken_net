# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [S6.21] Запасні коди показують рівно раз — і сервер цю обіцянку тримає, а «Назад» до сервера не йде: Turbo малює сторінку
# зі свого знімка. Request-спека бачить лише повторний запит, тож пін мусить стояти тут.
RSpec.describe "Запасні коди: «Назад» їх не вертає", :js do
  let(:password) { "recovery-codes-once-1" }
  let!(:user) { create(:user, :forester, organization: create(:organization), password: password) }

  it "лишає сторінку без кодів, щойно з неї пішли" do
    sign_in_as(user, password: password)
    visit_ok "/account_security"
    click_button I18n.t("account_security.show.mfa.enable_button")
    expect(page).to have_field("otp_code")
    fill_in "current_password", with: password
    fill_in "otp_code", with: ROTP::TOTP.new(user.reload.otp_secret).now
    click_button I18n.t("account_security.mfa_setup.activate")

    expect(page).to have_text(:all, I18n.t("account_security.recovery_codes.heading"))
    codes = user.reload.parsed_recovery_codes
    codes.each { |code| expect(page).to have_text(code) }

    # Чекаємо ВМІСТУ, а не адреси: адресу Turbo міняє раніше, ніж малює сторінку, і «Назад» до знімка пішов би на сервер.
    click_link I18n.t("account_security.recovery_codes.done")
    expect(page).to have_button(I18n.t("account_security.show.mfa.disable_button"))
    page.go_back

    expect(page).to have_current_path("/account_security/mfa_recovery_codes")
    codes.each { |code| expect(page).to have_no_text(code) }
  end
end
