# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::SettingsController, type: :request do
  let(:organization) { create(:organization) }
  let(:admin_user) { create(:user, :admin, organization: organization) }
  let(:regular_user) { create(:user, organization: organization) }
  let(:admin_token) { admin_user.generate_token_for(:api_access) }
  let(:regular_token) { regular_user.generate_token_for(:api_access) }
  let(:admin_headers) { { "Authorization" => "Bearer #{admin_token}" } }
  let(:regular_headers) { { "Authorization" => "Bearer #{regular_token}" } }

  describe "GET /settings" do
    it "returns organization settings for admin users" do
      get "/settings", headers: admin_headers, as: :json
      expect(response).to have_http_status(:ok)

      body = response.parsed_body
      expect(body["organization"]["name"]).to eq(organization.name)
      expect(body["organization"]["billing_email"]).to eq(organization.billing_email)
      expect(body["organization"]).to have_key("ai_sensitivity")
      expect(body["organization"]).to have_key("logo_filename")
    end

    it "returns 403 for non-admin users" do
      get "/settings", headers: regular_headers, as: :json
      expect(response).to have_http_status(:forbidden)
    end

    # [UI.9] HTML-близнюк того самого 403, і саме його бракувало класу: дев'ять із
    # дев'яти запитів цього файла йшли `as: :json`, тож гілка, якою ходить БРАУЗЕР,
    # не виконувалась жодного разу — а голий `render_forbidden` `respond_to` не мав,
    # тобто віддавав користувачеві сирий JSON-блоб замість сторінки відмови.
    # [UI.9] Живий HTML-шлях до `render_parameter_missing`: сабміт форми без
    # кореневого ключа. Доти цей рендерер був JSON-only, тобто людина, що надіслала
    # обрізану форму, бачила сирий `{"error":...}`.
    it "віддає браузеру сторінку на форму без обовʼязкового ключа" do
      patch "/settings", headers: admin_headers.merge("Accept" => "text/html"), params: {}

      expect(response).to have_http_status(:bad_request)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include(I18n.t("errors.api.bad_request_title"))
    end

    it "віддає браузеру СТОРІНКУ відмови, а не JSON-блоб" do
      get "/settings", headers: regular_headers.merge("Accept" => "text/html")

      expect(response).to have_http_status(:forbidden)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("<html")
      expect(response.body).to include(I18n.t("errors.api.forbidden_title"))
    end
  end

  describe "PATCH /settings" do
    it "updates organization settings for admin users" do
      patch "/settings",
            headers: admin_headers,
            params: { organization: { name: "New Forest Fund", billing_email: "new@example.org" } },
            as: :json

      expect(response).to have_http_status(:ok)
      organization.reload
      expect(organization.name).to eq("New Forest Fund")
      expect(organization.billing_email).to eq("new@example.org")
    end

    # Довга назва валила б перемикання в цю організацію (`organizations_controller_spec`), тож зупиняє її запис.
    it "відмовляє назві, довшій за дозволену" do
      patch "/settings", headers: admin_headers, params: { organization: { name: "Л" * 1100 } }, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(organization.reload.name.length).to be < 1100
    end

    # Форма й шапка тримають той самий обʼєкт, тож відхилена назва світилась у шапці робочим контекстом — іменем іншого,
    # справжнього клану.
    it "лишає в шапці справжній контекст, коли назву відхилено" do
      super_admin = create(:user, :super_admin, organization: organization)
      taken = create(:organization)

      patch "/settings",
            headers: { "Authorization" => "Bearer #{super_admin.generate_token_for(:api_access)}", "Accept" => "text/html" },
            params: { organization: { name: taken.name } }

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML5(response.body)
      expect(page.at_css("header a[href='/organizations']").text).to include(organization.name)
      expect(page.at_css("input[name='organization[name]']")["value"]).to eq(taken.name) # форма тримає введене
    end

    # [UI.7] Вантаж тут НЕ вигаданий: `Settings::Show` малює «не обрано» як
    # `option(value: "")`, а форма рукописна, тож браузер серіалізує КОЖЕН
    # іменований контрол — отже `organization[locale]=""` їде на дріт при
    # кожному збереженні організації, яка мови не обирала. Доти це давало 422,
    # і сюїта того не бачила: обидві браузерні спеки, що ходять цією формою,
    # пінять або «сабміт є POST» (істина й для 422), або наявність
    # `[role="status"]` (регіон рендериться завжди, навіть порожній).
    it "приймає порожню локаль з форми й зберігає решту полів" do
      patch "/settings",
            headers: admin_headers,
            params: { organization: { name: "Ліс без мови", locale: "" } },
            as: :json

      expect(response).to have_http_status(:ok)
      organization.reload
      # Наслідок, не лише статус: 422 лишив би стару назву.
      expect(organization.name).to eq("Ліс без мови")
      expect(organization.locale).to be_nil
    end

    # [SEC.25] Пін на ПРОВОДКУ flash, а не на компонент.
    #
    # 🔴 Чому саме тут і саме так. `FlashMessages` має власну компонентну спеку, але
    # та конструює компонент напряму — тобто доводить розмітку й нічого не каже про
    # те, чи `render_dashboard` узагалі передає йому `flash` (`04_06 §B.2` #13:
    # fail-closed дефолт `flash: {}` робить негативний пін сліпим до забутої
    # проводки — без даних порожньо в усіх, і приклад лишається зеленим).
    #
    # ⚠️ Тому приклад ПЕРЕХОДИТЬ за редиректом: flash живе в сесії й видно його
    # лише на НАСТУПНОМУ запиті. Перевірка на самій 302-відповіді нічого не
    # доводить — саме так 42 сайти й лишались німими при зелених спеках, що
    # пінили `redirect_to`. Це перший `follow_redirect!` у сюїті.
    # 🔴 Логін ОБОВʼЯЗКОВО cookie-сесією, а не Bearer'ом, і це куплено вакуумним
    # піном: `follow_redirect!` НЕ переносить заголовок `Authorization`, тож із
    # Bearer'ом другий запит прилітає неавтентифікованим → 401 → сторінка логіну в
    # `AuthLayout`. Усі три асерти при цьому проходили чесно — просто про іншу
    # сторінку, — і мутація `render_dashboard` їх не чіпала. Плюс по суті: flash у
    # браузері й живе саме в cookie-сесії, тож Bearer тут — не спрощення, а інший
    # шлях.
    it "показує повідомлення про успіх на сторінці, куди привів редирект" do
      post "/login", params: { email: admin_user.email_address, password: admin_user.password }

      patch "/settings", params: { organization: { name: "Ліс Тіней" } }

      # [UI.7] Ціль названа ДО `follow_redirect!` — той на 302 завжди робить GET, тож
      # після нього оригінальна адреса вже не спостережна.
      expect(response).to redirect_to(settings_path)
      follow_redirect!

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      # Сайдбар доводить, що ми на ДАШБОРДІ, а не на сторінці логіну — саме цю
      # підміну вакуумний пін і не бачив.
      expect(response.body).to include("sidebar-navigation")
      expect(response.body).to include(I18n.t("flash.settings.org_updated"))
      # Саме в polite-регіоні: успіх не сміє перебивати мовлення скрінрідера.
      # ⚠️ Пін ПОЗИЦІЙНИЙ, і це не педантизм: обидва регіони рендеряться завжди,
      # навіть порожні, тож голе `include('id="flash_polite"')` було б істинним
      # для будь-якої дашборд-сторінки — і доти саме таким і було.
      expect(response.body.index(I18n.t("flash.settings.org_updated")))
        .to be > response.body.index('id="flash_polite"')
    end

    # 🔴 [SEC.25] Форма налаштувань id організації не несла: перемкнувшись у сусідній вкладці, super_admin
    # зберігав адресу листів одного клану іншому, і рятувала лише унікальність назви.
    it "refuses a form opened for the organization the operator has since left" do
      beta = create(:organization)
      sign_in_via_form(create(:user, :super_admin, organization: organization), password: "password12345")
      get "/settings"
      fields = Nokogiri::HTML5(response.body).at_css('form[action="/settings"]').css("input[name]:not([type=file])")
                       .to_h { |field| [ field["name"], field["value"] ] }
      post "/organizations/#{beta.id}/switch"

      expect {
        post "/settings", params: fields.merge("organization[name]" => "Інша назва")
      }.not_to change { beta.reload.attributes }

      expect(response).to have_http_status(:conflict)
    end

    # [ARCH.57] На `billing_email` ідуть листи про критичні тривоги, тож «хто й коли змінив» мусить бути видно.
    # У рядку — лише НАЗВИ полів: адреса — персональне, а журнал не переписується.
    describe "the trail in the organization's journal" do
      it "says who changed which fields, never the values" do
        patch "/settings",
              headers: admin_headers,
              params: { organization: { name: organization.name, billing_email: "new@example.org", locale: "" } },
              as: :json

        trail = AuditLog.sole
        expect(trail).to have_attributes(action: "organization_settings_changed", user_id: admin_user.id,
                                         organization_id: organization.id, auditable: organization)
        expect(trail.metadata).to eq("fields" => [ "billing_email" ])
      end

      it "names the logo too" do
        patch "/settings",
              headers: admin_headers,
              params: { organization: { logo: Rack::Test::UploadedFile.new(StringIO.new("fake"), "image/png", original_filename: "l.png") } }

        expect(AuditLog.sole.metadata).to eq("fields" => [ "logo" ])
      end

      it "is not written when nothing changed or nothing was saved" do
        patch "/settings", headers: admin_headers, params: { organization: { name: organization.name } }, as: :json
        patch "/settings", headers: admin_headers, params: { organization: { name: "" } }, as: :json

        expect(AuditLog.count).to eq(0)
      end

      it "stands or falls with the change itself" do
        allow(AuditLog).to receive(:create!).and_raise(ActiveRecord::StatementInvalid, "journal is down")

        patch "/settings", headers: admin_headers, params: { organization: { name: "Без сліду" } }, as: :json

        expect(response).to have_http_status(:internal_server_error)
        expect(organization.reload.name).not_to eq("Без сліду")
      end
    end

    it "updates AI sensitivity" do
      patch "/settings",
            headers: admin_headers,
            params: { organization: { ai_sensitivity: "0.85" } },
            as: :json

      expect(response).to have_http_status(:ok)
      expect(organization.reload.ai_sensitivity).to eq(0.85)
    end

    # Картка контактів каже, куди листи йдуть ЗАРАЗ, тож відхилена адреса читалась на ній чинною. Поле форми лишає введене.
    it "keeps the stored contact on the card when a new one is refused" do
      patch "/settings", headers: admin_headers.merge("Accept" => "text/html"),
                         params: { organization: { billing_email: "зіпсовано" } }

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML5(response.body)
      label = page.css("p").find { |p| p.text == I18n.t("settings.show.vault.billing") }
      expect(label.next_element.text).to eq(organization.billing_email)
      expect(page.at_css('input[name="organization[billing_email]"]')["value"]).to eq("зіпсовано")
    end

    it "returns 403 for non-admin users" do
      patch "/settings",
            headers: regular_headers,
            params: { organization: { name: "Hacked" } },
            as: :json

      expect(response).to have_http_status(:forbidden)
    end
  end

  describe "GET /settings logo_filename" do
    it "returns nil logo_filename when no logo is attached" do
      get "/settings", headers: admin_headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["organization"]["logo_filename"]).to be_nil
    end

    it "returns the attached logo's filename" do
      organization.logo.attach(
        io: StringIO.new("fake-logo-data"),
        filename: "logo.png",
        content_type: "image/png"
      )

      get "/settings", headers: admin_headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["organization"]["logo_filename"]).to eq("logo.png")
    end
  end

  describe "PATCH /settings with logo" do
    it "returns the logo's filename after a successful update" do
      organization.logo.attach(
        io: StringIO.new("fake-logo-data"),
        filename: "logo.png",
        content_type: "image/png"
      )

      patch "/settings",
            headers: admin_headers,
            params: { organization: { name: "Updated Name" } },
            as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["organization"]["logo_filename"]).to eq("logo.png")
    end
  end

  # Поле файлу браузер назад не заповнює: виправлена адреса зберігалась уже без логотипа, і мовчки.
  describe "PATCH /settings with a logo beside a mistyped address" do
    def logo_field_after(**extra)
      patch "/settings", params: { organization: { billing_email: "not-an-address", **extra } },
                         headers: admin_headers.merge("Accept" => "text/html")
      expect(response).to have_http_status(:unprocessable_content)
      Nokogiri::HTML5(response.body).at_css("div:has(> #organization_logo)").text
    end

    it "says the chosen file has to be chosen again, and only when there was one" do
      png = Rack::Test::UploadedFile.new(StringIO.new("png"), "image/png", original_filename: "l.png")

      with_file, without = Prosopite.pause { [ logo_field_after(logo: png), logo_field_after ] }

      expect(with_file).to include("The chosen file was not saved")
      expect(without).not_to include("not saved")
    end
  end

  # [SEC.27] Форма пропонувала SVG, якого модель не приймає, і після відмови друкувала відхилений файл
  # «поточним»: `logo.attached?` істинний і для вкладення, якого не збережено.
  describe "PATCH /settings with a logo the model refuses" do
    let(:svg) { Rack::Test::UploadedFile.new(StringIO.new("<svg/>"), "image/svg+xml", original_filename: "refused.svg") }

    def refuse_svg
      patch "/settings", params: { organization: { logo: svg } }, headers: admin_headers.merge("Accept" => "text/html")
      expect(response).to have_http_status(:unprocessable_content)
    end

    it "does not print the refused file as the current logo" do
      refuse_svg

      expect(response.body).not_to include("refused.svg")
    end

    it "keeps printing the logo that is actually stored" do
      organization.logo.attach(io: StringIO.new("png"), filename: "stored.png", content_type: "image/png")

      refuse_svg

      expect(response.body).to include(I18n.t("settings.show.fields.current_logo", filename: "stored.png"))
      expect(response.body).not_to include("refused.svg")
    end
  end

  describe "PATCH /settings failure" do
    it "returns errors when organization update fails" do
      patch "/settings",
            headers: admin_headers,
            params: { organization: { name: "", billing_email: "invalid" } },
            as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"]).to be_present
    end
  end

  context "with format.html responses" do
    let(:html_headers) do
      { "Authorization" => "Bearer #{admin_token}", "Accept" => "text/html" }
    end

    it "renders HTML for show" do
      get "/settings", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end

    # [SEC.25/TEST.10] Доти статус тут приймався множиною {200, 500} з підставою
    # «компонент може не дорендеритись у тесті, зате шлях виконано». Обидві
    # половини хибні:
    # шлях рендериться стабільно, а твердження, що приймає 500, не може впасти
    # В ПРИНЦИПІ — і саме такі приклади робили невидимим те, що HTML-гілка віддає
    # `200`, який Turbo мовчки викидає.
    it "віддає 422 на невдалій валідації — інакше Turbo викине відповідь" do
      patch "/settings",
            headers: html_headers,
            params: { organization: { name: "", billing_email: "invalid" } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/html")

      # 🔴 [SEC.25] Друга половина того самого дефекту, і вона пережила перший фікс:
      # статус полагодили, а сторінка й далі не казала ЧОМУ — `org.errors` бачила
      # тільки JSON-гілка. Цей приклад був зелений увесь той час, бо питав лише про
      # статус і `media_type`, тобто вакуумний щодо самої причини.
      expect(response.body).to include(I18n.t("errors.api.validation_failed_title"))
      expect(response.body).to include("Billing email is invalid")
    end
  end
end
