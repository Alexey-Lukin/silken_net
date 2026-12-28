# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::ProvisioningController, type: :request do
  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:forester) { create(:user, :forester, organization: organization) }
  let(:api_token) { forester.generate_token_for(:api_access) }
  let(:headers) { { "Authorization" => "Bearer #{api_token}" } }

  let!(:own_cluster) { create(:cluster, organization: organization) }
  let!(:other_cluster) { create(:cluster, organization: other_organization) }
  let(:tree_family) { create(:tree_family) }

  before do
    ActiveRecord::Encryption.configure(
      primary_key: "test-primary-key-that-is-long-enough",
      deterministic_key: "test-deterministic-key-long-enough",
      key_derivation_salt: "test-salt-value-for-derivation-ok"
    )
    allow(HardwareKeyService).to receive(:provision).and_return(SecureRandom.hex(32).upcase)
    silence_broadcasts!(:tree_map)
  end

  describe "POST /provisioning/register" do
    let(:valid_params) do
      {
        provisioning: {
          hardware_uid: "AABBCCDD11223344",
          device_type: "gateway",
          cluster_id: own_cluster.id,
          latitude: 49.4285,
          longitude: 32.0620
        }
      }
    end

    it "rejects registration into another organization's cluster (IDOR)" do
      params = valid_params.deep_merge(provisioning: { cluster_id: other_cluster.id })
      expect {
        post "/provisioning/register", params: params, headers: headers, as: :json
      }.not_to change(Gateway, :count)
      expect(response).to have_http_status(:not_found)
    end

    it "rejects duplicate hardware_uid registration" do
      HardwareKey.create!(
        device_uid: "AABBCCDD11223344",
        aes_key_hex: SecureRandom.hex(32).upcase,
        lorenz_seed_hex: SecureRandom.hex(32).upcase
      )

      post "/provisioning/register", params: valid_params, headers: headers, as: :json

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error"]).to include("already registered")
    end

    # =========================================================================
    # [FW.54 Вісь 2] FW.24-guard знято: суфікс 511CEE01 — легітимна точка
    # DID-простору (firmware більше не емітує магічний fallback; DID = f(UID),
    # колізії ловить DB-unique на trees.did). Регресія: guard не повернувся.
    # =========================================================================
    context "with hardware_uid ending in the retired FW.24 magic" do
      it "provisions normally — no fallback-magic rejection" do
        # Валідний gateway-UID (SNET-Q-[8 HEX]) з суфіксом 511CEE01 — рівно
        # той false-positive, який старий guard хибно відкидав.
        magic_params = valid_params.deep_merge(
          provisioning: { hardware_uid: "SNET-Q-511CEE01" }
        )
        post "/provisioning/register", params: magic_params, headers: headers, as: :json

        expect(response).to have_http_status(:created)
        expect(response.body.to_s).not_to include("fallback")
      end
    end

    context "when registering a new gateway" do
      let(:gateway_params) do
        {
          provisioning: {
            hardware_uid: "SNET-Q-AA11BB22",
            device_type: "gateway",
            cluster_id: own_cluster.id,
            latitude: 49.4285,
            longitude: 32.0620
          }
        }
      end

      it "successfully registers a gateway device" do
        post "/provisioning/register", params: gateway_params, headers: headers, as: :json

        expect(response).to have_http_status(:created)
        body = response.parsed_body
        expect(body["did"]).to eq("SNET-Q-AA11BB22")
        expect(body["key_derivation"]).to eq("hkdf-sha256")
      end

      # [SEC.11] Neither the AES key nor the Lorenz K_seed is ever
      # returned over the network — both are derived independently on
      # firmware via HKDF from PROVISIONING_MASTER_KEY.
      it "never returns aes_key, lorenz_seed, or warning in response [SEC.11]" do
        post "/provisioning/register", params: gateway_params, headers: headers, as: :json

        expect(response).to have_http_status(:created)
        body = response.parsed_body
        expect(body).not_to have_key("aes_key")
        expect(body).not_to have_key("lorenz_seed")
        expect(body).not_to have_key("warning")
      end

      # [SEC.11] HardwareKey persists both AES key and K_seed, derived
      # deterministically from the pinned test PROVISIONING_MASTER_KEY.
      it "persists deterministic K_seed on HardwareKey [SEC.11]" do
        allow(HardwareKeyService).to receive(:provision).and_call_original

        post "/provisioning/register", params: gateway_params, headers: headers, as: :json

        expect(response).to have_http_status(:created)
        body = response.parsed_body
        hw_key = HardwareKey.find_by(device_uid: body["did"])
        expect(hw_key.lorenz_seed_hex).to match(/\A[0-9A-F]{64}\z/)
        expect(hw_key.lorenz_seed_hex).to eq(SilkenNet::SeedDerivation.derive_seed(body["did"]))
        expect(hw_key.binary_lorenz_seed.bytesize).to eq(32)
      end
    end

    context "when registering a new tree" do
      # [FW.54] hardware_uid = 24-hex кремнієвий UID (golden g1 → SNET-80B12004)
      let(:tree_params) do
        {
          provisioning: {
            hardware_uid: "0039002F3138511538323634",
            device_type: "tree",
            cluster_id: own_cluster.id,
            family_id: tree_family.id,
            latitude: 49.4285,
            longitude: 32.0620
          }
        }
      end

      it "реєструє дерево з ДЕРИВОВАНИМ DID (murmur3-fmix32) + кремнієвим паспортом" do
        post "/provisioning/register", params: tree_params, headers: headers, as: :json

        expect(response).to have_http_status(:created)
        body = response.parsed_body
        expect(body["did"]).to eq("SNET-80B12004")
        # [SEC.11] AES key is never returned in the response — firmware
        # derives it independently from PROVISIONING_MASTER_KEY.
        expect(body).not_to have_key("aes_key")

        tree = Tree.find_by!(did: "SNET-80B12004")
        expect(tree.silicon_uid_hex).to eq("0039002F3138511538323634")
      end

      it "відкидає не-24-hex hardware_uid (422, жодних рядків)" do
        bad = tree_params.deep_merge(provisioning: { hardware_uid: "AABB11223344CCDD" })

        expect {
          post "/provisioning/register", params: bad, headers: headers, as: :json
        }.not_to change(Tree, :count)

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["error"]).to include("24 hex")
      end
    end

    context "when ed25519_public_key is provided" do
      let(:ed25519_key_hex) { SecureRandom.hex(32) }
      let(:ed25519_gateway_params) do
        {
          provisioning: {
            hardware_uid: "SNET-Q-ED250001",
            device_type: "gateway",
            cluster_id: own_cluster.id,
            latitude: 49.4285,
            longitude: 32.0620,
            ed25519_public_key: ed25519_key_hex
          }
        }
      end

      before do
        # Allow real provisioning so HardwareKey is created before ed25519 update
        allow(HardwareKeyService).to receive(:provision).and_call_original
      end

      it "stores the Ed25519 public key on the hardware key" do
        post "/provisioning/register", params: ed25519_gateway_params, headers: headers, as: :json

        expect(response).to have_http_status(:created)
        hw_key = HardwareKey.find_by(device_uid: "SNET-Q-ED250001")
        expect(hw_key).to be_present
        expect(hw_key.ed25519_public_key_hex).to eq(ed25519_key_hex)
      end

      # [FW.66 (Б) · S8b] Ключ атестації Королеви — у ланцюг аудиту, від того, хто її зареєстрував.
      it "records the key registration in the audit chain on behalf of the registering user" do
        post "/provisioning/register", params: ed25519_gateway_params, headers: headers, as: :json

        registration = AuditLog.find_by!(action: HardwareKey::ATTESTATION_KEY_AUDIT_ACTION)
        expect(registration.user_id).to eq(forester.id)
        expect(registration.metadata["public_key_hex"]).to eq(ed25519_key_hex.downcase)
      end

      it "refuses a malformed key with 422 naming it, and provisions nothing" do
        bad = ed25519_gateway_params.deep_merge(provisioning: { ed25519_public_key: "zz" })

        expect { post "/provisioning/register", params: bad, headers: headers, as: :json }
          .not_to change { [ Gateway.count, HardwareKey.count, MaintenanceRecord.count ] }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["errors"]).to include(a_string_including("Ed25519"))
      end

      # Дискримінатор: рядок аудиту, що не ліг, — наша поломка, і 422 списала б її на людину.
      it "keeps a failed audit row a 500, not the client's mistake" do
        allow(AuditLog).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(AuditLog.new))

        post "/provisioning/register", params: ed25519_gateway_params, headers: headers, as: :json

        expect(response).to have_http_status(:internal_server_error)
        expect(Gateway.find_by(uid: "SNET-Q-ED250001")).to be_nil
      end

      # Ключ підпису має лише Королева; для дерева він зайвий, як `family_id` для шлюзу.
      it "ignores the key when the node is a tree" do
        post "/provisioning/register", headers: headers, as: :json, params: {
          provisioning: { hardware_uid: "0039002F3138511538323634", device_type: "tree", cluster_id: own_cluster.id,
                          family_id: tree_family.id, latitude: 49.4285, longitude: 32.0620, ed25519_public_key: ed25519_key_hex }
        }

        expect(response).to have_http_status(:created)
        expect(HardwareKey.find_by!(device_uid: "SNET-80B12004").ed25519_public_key_hex).to be_nil
      end
    end

    context "when registering a gateway" do
      it "registers the gateway" do
        gateway_params = {
          provisioning: {
            hardware_uid: "SNET-Q-BB22CC33",
            device_type: "gateway",
            cluster_id: own_cluster.id,
            latitude: 49.4285,
            longitude: 32.0620
          }
        }

        post "/provisioning/register", params: gateway_params, headers: headers, as: :json

        expect(response).to have_http_status(:created)
      end
    end

    # Місце питає лише ця форма, і браузер його вимагав, а сервер — ні: JSON-клієнт діставав вузол без місця.
    [ [ "tree", "0039002F3138511538323634", Tree ], [ "gateway", "SNET-Q-BB22CC33", Gateway ] ].each do |type, uid, model|
      it "refuses a #{type} without its place and writes nothing" do
        node = { hardware_uid: uid, device_type: type, cluster_id: own_cluster.id, family_id: tree_family.id, latitude: 49.4285 }

        expect { post "/provisioning/register", params: { provisioning: node }, headers: headers, as: :json }
          .not_to change { [ model.count, MaintenanceRecord.count ] }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["errors"]).to eq([ "#{model.human_attribute_name(:longitude)} can't be blank" ])
      end
    end

    it "names every refusal at once, not the place first" do
      post "/provisioning/register", headers: headers, as: :json,
                                     params: { provisioning: { hardware_uid: "0039002F3138511538323634", device_type: "tree", cluster_id: own_cluster.id } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"]).to include(/species/i, /latitude/i, /longitude/i)
    end

    context "when device_type is unknown" do
      let(:bad_type_params) do
        {
          provisioning: {
            hardware_uid: "AABBCCDD99887766",
            device_type: "quantum_sensor",
            cluster_id: own_cluster.id,
            latitude: 49.4285,
            longitude: 32.0620
          }
        }
      end

      it "refuses it with 422 naming the type" do
        post "/provisioning/register", params: bad_type_params, headers: headers, as: :json

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["errors"]).to eq([ I18n.t("flash.provisioning.unknown_device_type", type: "quantum_sensor") ])
      end
    end

    # 🔴 Перехоплювач екшена стоїть ПЕРЕД класовою драбиною: доти він зʼїдав типізовані винятки, і людині без
    # організації чи клієнтові без параметра застосунок казав «збій ядра».
    describe "typed refusals reach the class-level ladder" do
      it "answers an actor without an organization with 422 no_organization" do
        platform_admin = create(:user, :super_admin, organization: nil)

        post "/provisioning/register", params: valid_params, as: :json,
                                       headers: { "Authorization" => "Bearer #{platform_admin.generate_token_for(:api_access)}" }

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["code"]).to eq("no_organization")
      end

      it "answers a request without the provisioning key with 400 naming it" do
        post "/provisioning/register", params: {}, headers: headers, as: :json

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["error"]).to include("provisioning")
      end

      it "still answers our own failure with 500 and a greppable line" do
        allow(HardwareKeyService).to receive(:provision).and_raise(StandardError, "boom")
        allow(Rails.logger).to receive(:error)

        post "/provisioning/register", params: valid_params.deep_merge(provisioning: { hardware_uid: "SNET-Q-0000B00B" }),
                                       headers: headers, as: :json

        expect(response).to have_http_status(:internal_server_error)
        expect(Rails.logger).to have_received(:error).with(/\[Provisioning\].*boom/)
      end
    end

    context "when user is not a forester" do
      let(:subscriber) { create(:user, :subscriber, organization: organization) }
      let(:subscriber_token) { subscriber.generate_token_for(:api_access) }
      let(:subscriber_headers) { { "Authorization" => "Bearer #{subscriber_token}" } }

      it "returns forbidden" do
        post "/provisioning/register", params: valid_params, headers: subscriber_headers, as: :json

        expect(response).to have_http_status(:forbidden)
      end
    end

    context "when device fails validation" do
      let(:invalid_gateway_params) do
        {
          provisioning: {
            hardware_uid: "INVALIDUID",
            device_type: "gateway",
            cluster_id: own_cluster.id,
            latitude: 49.4285,
            longitude: 32.0620
          }
        }
      end

      it "returns validation errors" do
        post "/provisioning/register", params: invalid_gateway_params, headers: headers, as: :json

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["errors"]).to be_present
      end
    end
  end

  describe "format.html responses" do
    let(:html_headers) do
      { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }
    end

    # [TEST.10] Доти приклад приймав як успіх і робочу сторінку, і аварію сервера —
    # тобто не міг упасти в принципі, а фразу-виправдання про «шлях усе одно
    # пройдено» скопіювали по файлах. Саме така форма приховала сусідню сторінку
    # завантаження прошивки, яка віддавала аварію й не рендерила форми взагалі.
    it "renders the provisioning form" do
      get "/provisioning/new", headers: html_headers

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("hardware_uid")
    end

    it "renders HTML success after registering a gateway" do
      gateway_params = {
        provisioning: {
          hardware_uid: "SNET-Q-FF99EE88",
          device_type: "gateway",
          cluster_id: own_cluster.id,
          latitude: 49.4285,
          longitude: 32.0620
        }
      }

      post "/provisioning/register", params: gateway_params, headers: html_headers

      # [SEC.25] 🔴 Доти тут стояв `:ok` — і саме він цементував найдорожчу німоту
      # в дереві: успіх провізії рендерився `200` без редиректу, а Turbo такі
      # відповіді на сабміт викидає мовчки. Лісник тиснув «Provision», пристрій
      # створювався, і сторінка не ворушилась. Тепер PRG: 303 на сторінку самого
      # пристрою, де `uid` уже в шапці, і повідомлення у flash.
      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(gateway_path(Gateway.find_by(uid: "SNET-Q-FF99EE88")))
    end

    it "renders HTML errors when device validation fails" do
      invalid_params = {
        provisioning: {
          hardware_uid: "INVALIDUID",
          device_type: "gateway",
          cluster_id: own_cluster.id,
          latitude: 49.4285,
          longitude: 32.0620
        }
      }

      post "/provisioning/register", params: invalid_params, headers: html_headers

      # [SEC.25] 422, не 200 — інакше Turbo викидає відповідь і форма з помилками
      # виглядає для лісника як мертва кнопка.
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.content_type).to include("text/html")
    end

    # Форма, що вертається порожньою, мовчки переставляє списки на перші рядки — і дерево
    # реєструється не в тому секторі й не під тією породою, а правки чи видалення дерева
    # застосунок не має. Тому міряємо ПОВЕРНУТІ значення, а не статус; обрані тут рядки —
    # другі за абеткою, інакше «перший зі списку» збігся б із надісланим.
    describe "повертає введене після відмови" do
      let!(:near_cluster) { create(:cluster, organization: organization, name: "Alfa sector") }
      let!(:chosen_cluster) { create(:cluster, organization: organization, name: "Sigma sector") }
      let!(:near_family) { create(:tree_family, name: "Alder") }
      let!(:chosen_family) { create(:tree_family, name: "Oak") }

      def register_form(**overrides)
        post "/provisioning/register",
             params: { provisioning: { hardware_uid: "00E4AABBCCDD112233445566", device_type: "tree",
                                       cluster_id: chosen_cluster.id, family_id: chosen_family.id,
                                       latitude: "49.4285", longitude: "32.0620" }.merge(overrides) },
             headers: html_headers
        Nokogiri::HTML5(response.body)
      end

      def field_value(page, name) = page.at_css("input[name='provisioning[#{name}]']")["value"]

      def selected_value(page, name)
        page.at_css("select[name='provisioning[#{name}]'] option[selected]")&.[]("value")
      end

      it "після модельної валідації — координата з комою" do
        page = register_form(latitude: "56,95")

        expect(response).to have_http_status(:unprocessable_content)
        expect(field_value(page, "hardware_uid")).to eq("00E4AABBCCDD112233445566")
        expect(field_value(page, "latitude")).to eq("56,95")
        expect(field_value(page, "longitude")).to eq("32.0620")
        expect(selected_value(page, "device_type")).to eq("tree")
        expect(selected_value(page, "cluster_id")).to eq(chosen_cluster.id.to_s)
        expect(selected_value(page, "family_id")).to eq(chosen_family.id.to_s)
      end

      it "у ранній гілці, де пристрою ще не збудовано, — короткий UID" do
        page = register_form(hardware_uid: "NOT24HEX")

        expect(response).to have_http_status(:unprocessable_content)
        expect(field_value(page, "hardware_uid")).to eq("NOT24HEX")
        expect(selected_value(page, "cluster_id")).to eq(chosen_cluster.id.to_s)
        expect(selected_value(page, "family_id")).to eq(chosen_family.id.to_s)
      end

      it "тип вузла не стрибає з Королеви на Солдата" do
        page = register_form(hardware_uid: "INVALIDUID", device_type: "gateway", family_id: "")

        expect(response).to have_http_status(:unprocessable_content)
        expect(selected_value(page, "device_type")).to eq("gateway")
      end

      it "необрана порода Солдата — відмова з поясненням, а не перша зі списку" do
        expect { register_form(family_id: "") }.not_to change(Tree, :count)

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include(Tree.human_attribute_name(:tree_family))
      end
    end

    # [SEC.25 Ф4] Три ранні гілки `#register` віддавали голий JSON. Пін саме на
    # ФОРМУ відповіді, не на статус: статуси не змінювались, тож пін на них лишався
    # б зеленим і на зламаній поверхні. Наявні приклади цих гілок форсують
    # `as: :json` і до HTML-половини сліпі за побудовою.
    it "renders the form, not a JSON blob, when the hardware UID is malformed" do
      post "/provisioning/register",
           params: { provisioning: { hardware_uid: "NOT24HEX", device_type: "tree",
                                     cluster_id: own_cluster.id, tree_family_id: tree_family.id,
                                     latitude: 49.4285, longitude: 32.0620 } },
           headers: html_headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("hardware_uid")
    end

    it "renders the form, not a JSON blob, when the device is already provisioned" do
      # ⚠️ Ключ створюємо ЯВНО: `HardwareKeyService.provision` тут замокано, тож
      # звичайна повторна відправка форми впала б у модельну валідацію (422) і
      # 409-гілки не дістала б узагалі — приклад був би зелений про інший шлях.
      uid = "SNET-Q-AABBCCDD"
      HardwareKey.create!(
        device_uid: uid,
        aes_key_hex: SecureRandom.hex(32).upcase,
        lorenz_seed_hex: SecureRandom.hex(32).upcase
      )

      post "/provisioning/register",
           params: { provisioning: { hardware_uid: uid, device_type: "gateway",
                                     cluster_id: own_cluster.id,
                                     latitude: 49.4285, longitude: 32.0620 } },
           headers: html_headers

      expect(response).to have_http_status(:conflict)
      expect(response.media_type).to eq("text/html")
      # 🔴 [SEC.25] Доти тут стояло `include("hardware_uid")` — рядок, який є в тілі
      # ЗАВЖДИ (це `name` інпута форми), тож пін не вмів упасти й не бачив би, що
      # причина відмови до людини не доїхала. Гілки 409/404 кладуть текст у
      # `@device.errors` вручну, тому саме його й треба міряти.
      expect(response.body).to include(I18n.t("flash.provisioning.uid_taken", uid: uid))
    end

    it "renders the form, not a JSON blob, for a cluster of another organization" do
      post "/provisioning/register",
           params: { provisioning: { hardware_uid: "SNET-Q-11223344", device_type: "gateway",
                                     cluster_id: other_cluster.id,
                                     latitude: 49.4285, longitude: 32.0620 } },
           headers: html_headers

      expect(response).to have_http_status(:not_found)
      expect(response.media_type).to eq("text/html")
      # [SEC.25] Дзеркало сусіда вище: міряємо ПРИЧИНУ, не `name` інпута.
      expect(response.body).to include(I18n.t("errors.api.not_found", model: "Cluster"))
    end
  end
end
