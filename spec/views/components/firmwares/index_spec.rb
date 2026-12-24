# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Firmwares::Index do
  # 🔴 [TEST.12] Мок подавав `target_hardware`/`checksum`, а компонент читає
  # `target_hardware_type`/`binary_sha256` — `OpenStruct` мовчки віддавав `nil` на
  # обидва, тож ці дві колонки могли рендеритись порожніми вічно (пінилися лише їхні
  # ЗАГОЛОВКИ). `build_stubbed`, а не `.new`: рядок читається роут-хелпером
  # `deploy_firmware_path`, тобто потребує `id`, і `created_at` для `strftime`.
  def mock_firmware(id: 1, version: "1.4.2", target_hardware_type: "Tree",
                    binary_sha256: "abcdef1234567890AABB", created_at: Time.zone.local(2024, 3, 15, 10, 30))
    build_stubbed(:bio_contract_firmware, id: id, version: version,
                  target_hardware_type: target_hardware_type,
                  binary_sha256: binary_sha256, created_at: created_at)
  end

  def mock_inventory_stats
    {
      gateways: { "2.1.0" => 5, "2.0.0" => 3 },
      trees: { "1.4.2" => 100, "1.3.0" => 50 }
    }
  end

  describe "rendering" do
    let(:firmwares) { [ mock_firmware(id: 1), mock_firmware(id: 2, version: "1.3.0") ] }
    let(:html) { render_component(firmwares: firmwares, inventory_stats: mock_inventory_stats, pagy: mock_pagy(count: 2, last: 1)) }


    it "displays the inventory summary heading" do
      expect(html).to include("Forest Inventory (Version Distribution)")
    end

    it "displays the firmware registry heading" do
      expect(html).to include("Available Binary Evolutions")
    end

    # Каталог спільний: `new`/`create` — лише super_admin. Без актора посилання немає ні в кого.
    it "renders the upload link for super_admin and hides it by default" do
      platform = render_component(firmwares: firmwares, inventory_stats: mock_inventory_stats,
                                  pagy: mock_pagy(count: 2, last: 1), current_user: build_stubbed(:user, :super_admin))

      expect(platform).to include("+ Inject New Code")
      expect(html).not_to include("+ Inject New Code")
    end

    it "renders table column headers" do
      expect(html).to include("Version")
      expect(html).to include("Target Hardware")
      expect(html).to include("Checksum (SHA-256)")
      expect(html).to include("Uploaded")
      expect(html).to include("Command")
    end

    it "renders firmware version" do
      expect(html).to include("v1.4.2")
    end

    # Пін цілить у САМІ комірки: `include("Tree")` по всьому документу проходив би
    # через заголовок «Soldiers (Trees)» і був би зелений за будь-якої поведінки.
    it "рендерить ЗНАЧЕННЯ цільового заліза й контрольної суми, а не лише їхні заголовки" do
      cells = Nokogiri::HTML5.fragment(html).css("tbody tr td").map { |td| td.text.strip }
      expect(cells).to include("Tree")
      expect(cells).to include("abcdef1234567890")
    end

    # Кнопка розгортає на весь ліс організації, тож підтвердження називає саме її; без організації наказ
    # адресата не має — і кнопки немає.
    it "renders the deploy button of an organization and names it in the confirmation" do
      organization = build_stubbed(:organization, name: "Клан Альфа")
      rendered = render_component(firmwares: [ mock_firmware ], inventory_stats: mock_inventory_stats,
                                  pagy: mock_pagy(last: 1), organization: organization)
      form = Nokogiri::HTML5.fragment(rendered).at_css("form")

      expect(form.at_css("button").text).to include("Order Evolution →")
      expect(form.at_css("button")["data-turbo-confirm"]).to include("v1.4.2", "Клан Альфа")
      expect(form.at_css('input[name="organization_id"]')["value"]).to eq(organization.id.to_s)
      expect(html).not_to include("Order Evolution →")
    end

    # Таку прошивку диспетчер відхилить завжди, тож кнопка вела б просто у відмову. Ні породи, ні стелі збирання рядок не
    # показує — тому на місці кнопки стоїть причина.
    { "for the Queen herself" => [ { target_hardware_type: "Gateway" }, "not_for_every_soldier" ],
      "for hardware nobody named" => [ { target_hardware_type: nil }, "not_for_every_soldier" ],
      "for a single species" => [ { tree_family_id: 7 }, "not_for_every_soldier" ],
      "above the assembly ceiling" => [ { bytecode_payload: "01" * 800 }, "oversized_firmware" ] }.each do |which, (attrs, reason)|
      it "gives the reason instead of the deploy button to a firmware #{which}" do
        rendered = render_component(firmwares: [ build_stubbed(:bio_contract_firmware, **attrs) ], inventory_stats: mock_inventory_stats,
                                    pagy: mock_pagy(last: 1), organization: build_stubbed(:organization))
        command = Nokogiri::HTML5.fragment(rendered).css("tbody td").last

        expect(command.at_css("form")).to be_nil
        expect(command.text.strip).to eq(I18n.t("flash.firmwares.skip_reasons.#{reason}"))
      end
    end

    # Прошивка, завантажена без бінара (лише `bytecode_payload`), хеша не має —
    # доти цю гілку покривав мок, що НЕ оголошував поля взагалі й тому віддавав nil.
    it "displays N/A when binary_sha256 is missing" do
      rendered = render_component(firmwares: [ mock_firmware(binary_sha256: nil) ],
                                  inventory_stats: mock_inventory_stats, pagy: mock_pagy(count: 1, last: 1))
      expect(rendered).to include("N/A")
    end

    it "displays a truncated binary_sha256 when present" do
      fw = mock_firmware(id: 3)
      fw.binary_sha256 = "0123456789abcdef0123456789abcdef"
      rendered = render_component(firmwares: [ fw ], inventory_stats: mock_inventory_stats, pagy: mock_pagy(count: 1, last: 1))
      expect(rendered).to include("0123456789abcdef")
    end
  end

  describe "inventory stats" do
    let(:html) { render_component(firmwares: [], inventory_stats: mock_inventory_stats, pagy: mock_pagy(count: 0, last: 1)) }

    it "displays Queens (Gateways) section" do
      expect(html).to include("Queens (Gateways)")
    end

    it "displays Soldiers (Trees) section" do
      expect(html).to include("Soldiers (Trees)")
    end

    # Колонку шлюзу пише лише доставка контракту СОЛДАТІВ (`observe_delivered_firmware!`), тож «версія Королеви»
    # казала б, що OTA перепрошила її саму.
    it "names the Queens column the contract they received, not their own firmware" do
      expect(html).to include("Contract delivered to Queens (Gateways)")
    end

    # Писача `trees.firmware_version` немає: NULL — невимір, а надруковане «v0.0.0» читалось версією цілого лісу.
    it "prints units without a report as not measured, never as v0.0.0" do
      rendered = render_component(firmwares: [], inventory_stats: { gateways: { nil => 2 }, trees: { nil => 500 } },
                                  pagy: mock_pagy(count: 0, last: 1))

      expect(rendered).not_to include("v0.0.0")
      expect(rendered.scan(I18n.t("ui.measurement.not_measured")).size).to eq(2)
    end

    it "displays version counts with units label" do
      expect(html).to include("units")
    end

    it "displays gateway version stats" do
      expect(html).to include("v2.1.0")
      expect(html).to include("5 units")
    end

    it "displays tree version stats" do
      expect(html).to include("v1.4.2")
      expect(html).to include("100 units")
    end
  end

  describe "active OTA evolutions (SEC.20)" do
    def mock_ota_gateway(uid: "SNET-Q-01", updating: true)
      gw = OpenStruct.new(uid: uid)
      gw.define_singleton_method(:updating?) { updating }
      gw
    end

    it "does not render the section without active campaigns" do
      html = render_component(firmwares: [], inventory_stats: mock_inventory_stats, pagy: mock_pagy(count: 0, last: 1))
      expect(html).not_to include("Active Evolutions")
    end

    it "renders subscription + progress bar per updating gateway" do
      html = render_component(
        firmwares: [], inventory_stats: mock_inventory_stats, pagy: mock_pagy(count: 0, last: 1),
        active_ota_gateways: [ mock_ota_gateway(uid: "SNET-Q-01") ]
      )
      expect(html).to include("Active Evolutions // Live OTA")
      expect(html).to include("turbo-cable-stream-source")
      expect(html).to include("ota_progress_SNET-Q-01")
      expect(html).to include("TRANSMITTING")
    end

    it "renders PENDING for a targeted gateway that has not polled yet" do
      html = render_component(
        firmwares: [], inventory_stats: mock_inventory_stats, pagy: mock_pagy(count: 0, last: 1),
        active_ota_gateways: [ mock_ota_gateway(uid: "SNET-Q-02", updating: false) ]
      )
      expect(html).to include("PENDING")
    end
  end

  describe "accessibility" do
    let(:html) do
      render_component(firmwares: [ mock_firmware ], inventory_stats: mock_inventory_stats, pagy: mock_pagy(last: 1),
                       current_user: build_stubbed(:user, :super_admin))
    end

    it "renders table with role=table" do
      expect(html).to include('role="table"')
    end

    # [UI.20] Видимий текст іменує посилання (WCAG 2.5.3) — без `aria-label`, що його перекривав.
    it "names the upload link by its visible text — no aria-label overrides it" do
      link = Nokogiri::HTML.fragment(html).css("a").find { |a| a.text.include?("Inject New Code") }
      expect(link["aria-label"]).to be_nil
    end

    it "includes focus-visible ring styling" do
      expect(html).to include("focus-visible:ring-2")
    end
  end

  describe "best practices compliance" do
    let(:html) { render_component(firmwares: [ mock_firmware ], inventory_stats: mock_inventory_stats, pagy: mock_pagy(last: 1)) }

    it "uses text-tiny for typography" do
      expect(html).to include("text-tiny")
    end

    it "uses text-mini for small labels" do
      expect(html).to include("text-mini")
    end

    it "uses tracking-widest for uppercase labels" do
      expect(html).to include("tracking-widest")
    end
  end
end
