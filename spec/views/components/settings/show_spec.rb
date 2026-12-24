# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Settings::Show do
  # [SEC.25] Контролер передає сюди справжню `Organization` — ту саму, чиї
  # `errors` він щойно наповнив невдалим `update`.
  # [TEST.12] Тепер це реальний незбережений запис, і конверсія знімає дві
  # вигадки. Адреса доти мала 12 символів при `ETH_ADDRESS_FORMAT` на 42 —
  # значення, недосяжне для будь-якого записаного рядка, і саме через його
  # довжину скорочення у сховищі особистості не спрацьовувало НІКОЛИ.
  # Чутливість — `numeric`, тож її форму тепер видно з сюїти.
  def build_org(name: "Forest Org", billing_email: "billing@org.org",
                ai_sensitivity: 0.7,
                id: 1, created_at: 2.years.ago, updated_at: 1.hour.ago,
                logo_attached: false, error_messages: [])
    org = Organization.new(
      name: name,
      billing_email: billing_email,
      ai_sensitivity: ai_sensitivity,
      id: id,
      created_at: created_at,
      updated_at: updated_at
    )
    org.clear_changes_information # контролер передає запис із бази, тож ці поля — збережені
    error_messages.each { |m| org.errors.add(:base, m) }
    # Збережене вкладення — асоціація `logo_attachment`; на незбереженій організації вона в базу не ходить.
    if logo_attached
      org.logo_attachment = ActiveStorage::Attachment.new(name: "logo", blob: ActiveStorage::Blob.new(filename: "logo.png"))
    end
    org.changes_applied # наче прочитано з бази: картка контактів друкує збережене, а не введене
    org
  end

  def render_component(organization:)
    ApplicationController.renderer.render(
      component_class.new(organization: organization),
      layout: false
    )
  end

  let(:org) { build_org }
  let(:html) { render_component(organization: org) }

  describe "settings form" do
    # 🔴 [UI.3] Пін парсить розмітку, а не шукає рядок: сусідні приклади пінять текст
    # мітки й імена полів, тобто голий `<label>` без `for` лишався б зеленим, поки
    # скрінрідер поля не називає (WCAG 1.3.1). ⚠️ Селект локалі `for` мав ще доти —
    # тобто форма була напів-звʼязана, і саме така асиметрія найтихіша.
    it "associates every label with a real form control" do
      doc = Nokogiri::HTML5.fragment(html)

      expect(doc.css("label")).not_to be_empty, "no labels rendered — the pin would be vacuous"
      expect(LabelAssociation.orphan_labels(doc).map { |l| l.text.strip }).to be_empty
    end

    it "renders the Configuration heading" do
      expect(html).to include("Configuration")
    end

    it "renders the form action to settings_path" do
      expect(html).to include("/settings")
    end

    it "renders a PATCH form via hidden method" do
      expect(html).to include('value="patch"')
    end
  end

  describe "name field" do
    it "renders the organization name input" do
      expect(html).to include('name="organization[name]"')
    end

    it "pre-fills the current name" do
      expect(html).to include("Forest Org")
    end
  end

  describe "billing email field" do
    it "renders the billing email input" do
      expect(html).to include('name="organization[billing_email]"')
    end

    it "pre-fills the current billing email" do
      expect(html).to include("billing@org.org")
    end

    it "renders the input without a pre-filled value when billing_email is nil" do
      org = build_org(billing_email: nil)
      rendered = render_component(organization: org)
      expect(rendered).to include('name="organization[billing_email]"')
    end
  end

  # ⊕ [DOC-T.131 · W1] Поле адреси організації знято разом із `crypto_public_address`.
  describe "crypto address field" do
    it "renders no crypto public address input (W1)" do
      expect(html).not_to include('name="organization[crypto_public_address]"')
    end

    # Пін вище стеріг ПОЛЕ, а підзаголовок сторінки ще обіцяв «crypto address» і «alert thresholds»
    # (порогів тривоги у формі не було й до W1) — шапка пережила свіп тіла. Тримає відсутність обох.
    it "does not promise a crypto address or alert thresholds in the subtitle (W1)" do
      expect(html).not_to include("crypto address")
      expect(html).not_to include("alert thresholds")
    end
  end

  describe "logo upload" do
    it "renders the Organization Logo field" do
      expect(html).to include("Organization Logo")
    end

    # Перелік типів — той самий, що у валідації: форма, яка пропонує інше, веде людину просто у відмову.
    it "offers exactly the file types the model accepts" do
      input = Nokogiri::HTML5.fragment(html).at_css('input[name="organization[logo]"]')
      validator = Organization.validators_on(:logo).find { |v| v.is_a?(ActiveStorageValidations::ContentTypeValidator) }

      expect(input["accept"].split(",")).to match_array(validator.options[:in])
    end

    it "renders a file input for the logo" do
      expect(html).to include('name="organization[logo]"')
    end
  end

  describe "identity vault section" do
    # ⊕ [DOC-T.131 · W1] Заголовок «On-Chain Identity Vault» пережив зняття поля
    # адреси — під ним лишився один billing-контакт.
    it "renders the Contacts heading, not an on-chain claim (W1)" do
      expect(html).to include("Contacts")
      expect(html).not_to include("On-Chain")
    end

    # Доти цей приклад був вакуумний: ту саму адресу друкує поле форми вище,
    # тож він лишався зеленим і зі знесеним сховищем. Цілимо у ВУЗОЛ під міткою.
    it "renders billing contact in the vault" do
      # [UI.1 08-20] Пін їде за міграцією домену: сирий gray-400 → токен.
      expect(html).to include(%(<p class="text-compact text-gaia-text-subtle">billing@org.org</p>))
    end
  end

  describe "update button" do
    it "renders the Update Settings button" do
      expect(html).to include("Update Settings")
    end
  end

  describe "AI sensitivity field" do
    it "renders ai_sensitivity field" do
      expect(html).to include('name="organization[ai_sensitivity]"')
    end

    # Колонка `numeric`, тобто модель віддає BigDecimal — доти сюїта пінила лише
    # ІМʼЯ поля, тож питання «що оператор бачить у полі» з неї неможливо було поставити.
    it "pre-fills the AI sensitivity with the value the operator will see" do
      expect(html).to include('value="0.7"')
    end
  end

  describe "system metadata" do
    # Секція не мала жодного прикладу, хоча друкує ідентифікатор організації
    # і дві дати у власних форматах.
    it "renders the organization id and both timestamps" do
      expect(html).to include("System Metadata")
      expect(html).to include(">1<")
      expect(html).to include(org.created_at.strftime("%d.%m.%Y"))
      expect(html).to include(org.updated_at.strftime("%d.%m.%y // %H:%M UTC"))
    end
  end

  describe "logo attached" do
    it "renders current logo filename when attached" do
      org = build_org(logo_attached: true)
      html = render_component(organization: org)
      expect(html).to include("Current: logo.png")
    end

    it "does not render current logo filename when not attached" do
      expect(html).not_to include("Current:")
    end
  end
end
