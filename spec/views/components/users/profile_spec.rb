# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Users::Profile do
  # [TEST.12] Реальні незбережені записи, а не `OpenStruct`: мок оголошував
  # `role` рядком і сам вигадував `full_name`/`mfa_enabled?`, тож роле-предикат
  # (`forest_commander?`) у ньому не існував — і рядкове порівняння `role == "admin"`,
  # що казало super_admin'ові «доступ обмежений», сюїта виразити не могла.
  def mock_user(first_name: "Olena", last_name: "Kovalenko",
                email_address: "olena@example.org", role: "admin",
                id: 42, mfa_enabled: true, password_digest: "hashed",
                last_seen_at: 5.minutes.ago, organization_name: "Forest Fund")
    User.new(
      id: id,
      first_name: first_name,
      last_name: last_name,
      email_address: email_address,
      role: role,
      password_digest: password_digest,
      otp_required_for_login: mfa_enabled,
      last_seen_at: last_seen_at,
      organization: organization_name && Organization.new(name: organization_name)
    )
  end

  # Глядач за замовчуванням — сам власник профілю: так рендерить `users#me`, і саме
  # там панель безпеки існує. Чужий погляд — окремий describe нижче.
  def render_component(user:, maintenance_count: 0, current_user: user)
    ApplicationController.renderer.render(
      component_class.new(user: user, current_user: current_user, maintenance_count: maintenance_count),
      layout: false
    )
  end

  let(:user) { mock_user }
  let(:html) { render_component(user: user, maintenance_count: 5) }

  describe "avatar with initial" do
    it "renders the first letter of first_name as avatar" do
      expect(html).to include("O")
    end

    it "renders the user avatar container" do
      expect(html).to include("h-32 w-32")
    end

    it "falls back to the email's first character when first_name is nil" do
      no_name_user = mock_user(first_name: nil)
      no_name_user.email_address = "zed@example.org"
      rendered = render_component(user: no_name_user)
      expect(rendered).to include(">z<")
    end
  end

  describe "full_name display" do
    it "renders the full name" do
      expect(html).to include("Olena Kovalenko")
    end
  end

  describe "email display" do
    it "renders the email address" do
      expect(html).to include("olena@example.org")
    end
  end

  describe "role badge" do
    it "renders the role badge" do
      expect(html).to include("ADMIN")
    end

    it "renders the user ID badge" do
      expect(html).to include("#42")
    end
  end

  describe "maintenance count" do
    it "renders the maintenance record count" do
      expect(html).to include("Records")
      expect(html).to include("5")
    end
  end

  describe "access privileges" do
    it "shows the fallback none-label when the user has no organization" do
      rendered = render_component(user: mock_user(organization_name: nil))
      expect(rendered).to include("None")
    end

    # [UI.10] Екран каже про людину рівно те, що дозволяє гард наказів (`authorize_forester!`): лісник, якому пишуть
    # «обмежений», під час аварії шукав би адміна, хоча «Стоп» від нього проходить.
    it "shows Full command execution to every role the commands gate lets in" do
      %w[forester admin super_admin].each do |role|
        rendered = render_component(user: mock_user(role: role))

        expect(rendered).to include("Full"), "#{role} may execute commands"
        expect(rendered).not_to include("None"), "#{role} may execute commands"
      end
    end

    it "shows no command execution to a subscriber" do
      rendered = render_component(user: mock_user(role: "subscriber"))

      expect(rendered).to include("None")
      expect(rendered).not_to include("Full")
    end
  end

  describe "activity stats" do
    it "shows NEVER SEEN when the user has never been seen" do
      rendered = render_component(user: mock_user(last_seen_at: nil))
      expect(rendered).to include("NEVER SEEN")
    end

    # [UI.10] Мітка називається «Last Sync» — вона питає ЧАС. Доти в комірці
    # стояв ВЕРДИКТ, обчислений як `last_seen_at.present?`, тож акаунт річної
    # давнини лишався «ONLINE» назавжди. Рецидив цієї форми червонить цей пін.
    it "renders when the user was last seen, not a verdict about being online" do
      rendered = render_component(user: mock_user(last_seen_at: 1.year.ago))

      expect(rendered).to include("year")
      expect(rendered).not_to include("ONLINE")
    end

    it "renders a fresh visit as a recent relative time" do
      rendered = render_component(user: mock_user(last_seen_at: 5.minutes.ago))
      expect(rendered).to include("5 minutes ago")
    end
  end

  describe "security status indicators" do
    it "renders Security Status heading" do
      expect(html).to include("Security Status")
    end

    it "renders 2FA/MFA indicator" do
      expect(html).to include("2FA")
    end

    it "shows Active for enabled MFA" do
      expect(html).to include("Active")
    end

    it "shows Disabled for disabled MFA" do
      user_no_mfa = mock_user(mfa_enabled: false)
      html = render_component(user: user_no_mfa)
      expect(html).to include("Disabled")
    end

    it "renders Password indicator" do
      expect(html).to include("Password")
    end

    it "shows Set when password is present" do
      expect(html).to include("Set")
    end

    it "shows Not Set when password_digest is nil" do
      no_pwd = mock_user(password_digest: nil)
      rendered = render_component(user: no_pwd)
      expect(rendered).to include("Not Set")
    end

    # [UI.1 сигнальна хвиля] Крапки індикаторів — токенна пара, не сира палітра
    # (сирий `bg-emerald-500` давав 2.43 у світлій, `bg-red-500` — те саме поле).
    # Ціль — самі ВУЗЛИ по порядку (MFA · пароль): include по документу тут
    # вакуумний, бо при змішаному стані присутні ОБИДВА токени.
    it "signals each indicator with the token pair — strong when on, danger accent when off" do
      rendered = render_component(user: mock_user(mfa_enabled: false))
      dots = Nokogiri::HTML5.fragment(rendered).css("div.h-2.w-2.rounded-full").map { |n| n["class"].to_s }

      expect(dots.length).to eq(2)
      expect(dots[0]).to include("bg-status-danger-accent")   # MFA вимкнено
      expect(dots[0]).not_to include("bg-red-500")
      expect(dots[1]).to include("bg-gaia-primary-strong")    # пароль стоїть
      expect(dots[1]).not_to include("bg-emerald-500")
    end

    it "renders Manage link to account security" do
      expect(html).to include("Manage →")
    end
  end

  # [SEC.36, ⚖️ founder 2026-11-04] `UserPolicy#show` пускає на чужий профіль усю
  # організацію, а MFA і «чи є пароль» — постава, яку людина перевіряє про СЕБЕ.
  # Обидві половини в одному прикладі: поодинці кожна зелена при зламаній парі.
  describe "security posture is shown only on one's own profile" do
    it "renders the panel for the owner and hides it from a colleague" do
      colleague = mock_user(id: 43, first_name: "Taras", email_address: "taras@example.org")
      colleague_view = render_component(user: user, current_user: colleague)

      expect(html).to include("Security Status", "2FA", "Manage →")
      expect(colleague_view).not_to include("Security Status")
      expect(colleague_view).not_to include("2FA")
      expect(colleague_view).not_to include("Manage →")
    end

    it "fails closed when no viewer is passed" do
      rendered = ApplicationController.renderer.render(component_class.new(user: user), layout: false)

      expect(rendered).not_to include("Security Status")
    end
  end
end
