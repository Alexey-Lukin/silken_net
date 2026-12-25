# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Кожна дія, яка щось міняє, × вхід за cookie × увімкнений захист (`04_03 §1.3а`). `config/environments/test.rb` захист
# вимикає, тож зняте `protect_from_forgery` на новому контролері решта сюїти не бачить; структуру (на яких діях немає
# гарда) судить `browser_contour_json_spec`, а тут — справжній запит із тілом, від якого дія справді спрацювала б.
RSpec.describe "Матриця: жодна дія не спрацьовує за самим cookie", type: :request do
  include RouteMatrix

  # Гард стоїть раніше за вибір формату, тож двох, які малюють відмову, досить.
  let(:writes) { RouteMatrix.routes.reject(&:read?).product(%w[html json]) }
  # Кожен запит відкочено, тож база до нього та сама.
  let(:untouched) { rows }

  before do
    prepare_matrix
    build_world(own, heard_by: own.uid)
  end

  around do |example|
    original = ActionController::Base.allow_forgery_protection
    example.run
  ensure
    ActionController::Base.allow_forgery_protection = original
  end

  # Відмову малюють по-різному (`/locale` живе під іншим коренем), тож ознака спільна: без токена — 422, а з токеном
  # відповідь ІНША. Де захист знято, токен нічого не міняє.
  it "без токена сторінки дію відмовлено, і база незмінна" do
    cookie = entry_inside(own)
    protect(true)
    page = with_page_token(cookie)

    open = writes.filter_map { |route, format|
      bare, full = act(route, format, as: page.except(:headers)), act(route, format, as: page)
      route.action unless bare.status == 422 && bare.rows == untouched && bare.comparable != full.comparable
    }

    # Вебхук і видача токена машині: свій доказ у кожному запиті, cookie там не діє. Підстави — у реєстрі.
    machine = BrowserContourRegistry::MACHINE_ENTRIES.flat_map { |name, entry|
      controller = name.constantize
      actions = entry[:unguarded] == :all ? controller.action_methods : entry[:unguarded]
      actions.map { |action| "#{controller.controller_name}##{action}" }
    }
    expect(open.uniq).to match_array(machine)
  end

  # Обхід дається за заголовок, а не за чинність токена, — тож дія не сміє після нього впасти на вхід за cookie. Судить
  # відповідь, а не лише слід: перевидача токена в базі нічого не лишає.
  it "нечинний Bearer поруч із cookie захисту не знімає" do
    cookie = entry_inside(own)
    protect(true)

    open = writes.filter_map { |route, format|
      answer = act(route, format, as: { **cookie, headers: { "Authorization" => "Bearer stale" } })
      route.action unless answer.status == 401 && answer.rows == untouched
    }

    # Входу тут не питають: доказ — у самому запиті, а мови без токена сторінки не перемкнути (422).
    without_login = %w[sessions#create mfa_challenges#create passwords#create passwords#update helium_sos#create m2m_auth#create locales#update]
    expect(open.uniq).to match_array(without_login), "розійшлось: #{((open - without_login) | (without_login - open)).join(", ")}"
  end

  it "чинному Bearer токен сторінки не потрібен" do
    bearer = { headers: { "Authorization" => "Bearer #{User.role_admin.sole.generate_token_for(:api_access)}", "Idempotency-Key" => "matrix" } }
    guarded, unguarded = [ true, false ].map { |protection|
      protect(protection)
      writes.to_h { |route, format| [ "#{route.action} [#{format}]", act(route, format, as: bearer).status ] }
    }

    # Мову перемикає лише браузер: `/locale` успадковує `ApplicationController`, де обходу немає.
    expect(guarded.reject { |action, status| status == unguarded[action] }.keys)
      .to contain_exactly("locales#update [html]", "locales#update [json]")
  end

  # Читання CSRF не стереже нічим, тож писати воно не сміє.
  it "жодне читання не пише в базу" do
    cookie = entry_inside(own)

    wrote = RouteMatrix.routes.select(&:read?).product(formats.keys).filter_map { |route, format|
      written = act(route, format, as: cookie).rows - untouched
      "#{route} [#{format}] записала #{written.first[0, 90]}" if written.any?
    }

    expect(wrote).to be_empty, wrote.join("\n")
  end

  # Вмонтований застосунок боронить себе сам: без `Sec-Fetch-Site: same-origin` не пише нічого.
  it "панель Sidekiq не слухає чужої сторінки" do
    entry_inside(own)

    statuses = [ {}, { "Sec-Fetch-Site" => "cross-site" }, { "Sec-Fetch-Site" => "same-origin" } ].map { |headers|
      post("/sidekiq/retries/all/delete", headers:)
      response.status
    }
    expect(statuses).to eq([ 403, 403, 302 ])
  end

  def protect(enabled) = ActionController::Base.allow_forgery_protection = enabled

  # Дія зі СВОЇМ номером і тілом, з яким вона справді спрацьовує.
  def act(route, format, as:) = ask(route, route.segments.map { own.number }, format:, as:, params: valid_params(route.action))

  def with_page_token(as)
    reset!
    cookies[session_cookie] = as[:cookie]
    get "/dashboard"
    { cookie: cookies[session_cookie], headers: { "X-CSRF-Token" => Nokogiri::HTML5(response.body).at_css("meta[name=csrf-token]")["content"] } }
  end
end
