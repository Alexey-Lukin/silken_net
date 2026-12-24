# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# [SEC.16] Cookie сесії їде лише з відповіддю, що сесію ЗМІНИЛА. Вхід тут саме cookie: Bearer сесії не несе.
RSpec.describe "Сховище сесії", type: :request do
  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:password) { "password12345" }
  let(:user) { create(:user, :super_admin, organization: organization, password: password) }

  def session_cookies
    Array(response.headers["set-cookie"]).grep(/\A#{Rails.application.config.session_options[:key]}=/)
  end

  # Сторінка стартувала до `change`, а дійшла після: браузер кладе її cookie поверх нового.
  def with_late_page(path)
    get path
    expect(response).to have_http_status(:ok)
    late = session_cookies
    yield
    late.each { |raw| cookies.merge(raw) }
  end

  before { sign_in_via_form(user, password: password) }

  describe "сторінка, що дійшла пізніше" do
    before { get "/dashboard" } # забирає вітання — далі сесія стоїть на місці

    it "не повертає попередньої організації після перемикання" do
      with_late_page("/organizations") { post "/organizations/#{other_organization.id}/switch" }

      get "/settings", as: :json

      expect(response.parsed_body.dig("organization", "name")).to eq(other_organization.name)
    end

    it "не повертає входу після «Вийти»" do
      with_late_page("/dashboard") { delete "/logout" }

      get "/dashboard"

      expect(response).to have_http_status(:unauthorized)
    end
  end

  # 🔴 CSRF-токен і flash лягають у сесію вже ПІСЛЯ екшена, а test.rb захист вимикає — тож порівняння, зроблене зарано,
  # лишило б сюїту зеленою, а в проді не впустило б нікого.
  it "видає cookie сторінці входу, і форма з неї приймається" do
    reset!
    original = ActionController::Base.allow_forgery_protection
    ActionController::Base.allow_forgery_protection = true

    get "/login"
    token = Nokogiri::HTML5(response.body).at_css("meta[name=csrf-token]")["content"]
    post "/login", params: { email: user.email_address, password: password, authenticity_token: token }

    expect(response).to redirect_to(dashboard_index_path)
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  it "дає GET-у витратити повідомлення: воно живе одну сторінку" do
    greeting = I18n.t("flash.sessions.neural_link_established")

    get "/dashboard"
    expect(response.body).to include(greeting)
    get "/dashboard"
    expect(response.body).not_to include(greeting)
  end

  it "подовжує строк раз на добу, тож той, хто лише читає, лишається у вході" do
    get "/dashboard"
    get "/dashboard"
    expect(session_cookies).to be_empty

    travel 1.day + 1.minute do
      get "/dashboard"
      expect(session_cookies).not_to be_empty
      get "/dashboard"
      expect(session_cookies).to be_empty
    end

    travel 14.days + 1.hour do
      get "/dashboard"
      expect(response).to have_http_status(:ok)
    end
  end
end
