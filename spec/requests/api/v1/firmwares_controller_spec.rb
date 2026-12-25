# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::FirmwaresController, type: :request do
  let(:organization) { create(:organization) }
  let(:admin) { create(:user, :admin, organization: organization) }
  let(:super_admin) { create(:user, :super_admin, organization: organization) }
  let(:api_token) { admin.generate_token_for(:api_access) }
  let(:headers) { { "Authorization" => "Bearer #{api_token}" } }

  describe "POST /firmwares/:id/deploy" do
    let!(:firmware) do
      create(:bio_contract_firmware, version: "2.0.0")
    end
    let(:cluster) { create(:cluster, organization: organization) }
    # ⚖️ [FW.66 S4] Ера Королеви читається з її пульсу; без пульсу диспетчер відмовляє.
    let!(:gateway) { create(:gateway, cluster: cluster).tap { |gw| create(:gateway_telemetry_log, gateway: gw) } }

    it "rejects a contract of the other wire era with 422 and names the reason" do
      ccm = create(:bio_contract_firmware, version: "2.1.0", wire_era: "ccm")

      post "/firmwares/#{ccm.id}/deploy", params: { cluster_id: cluster.id }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to eq(I18n.t("flash.firmwares.deployment_era_mismatch"))
      expect(response.parsed_body["skipped_clusters"].sole["reason"]).to eq("wire_era_mismatch")
      expect(gateway.reload.pending_firmware_id).to be_nil
    end


    it "targets the gateway via pending_firmware_id (FW.60 poll-тракт, без push-enqueue)" do
      post "/firmwares/#{firmware.id}/deploy",
           params: { cluster_id: cluster.id, canary_percentage: 5 }, headers: headers, as: :json

      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body["canary_percentage"]).to eq(5)
      expect(response.parsed_body["dispatched_gateways"]).to eq(1)
      expect(gateway.reload.pending_firmware_id).to eq(firmware.id)
    end

    # [ARCH.57] Наказ незворотний (версію для кластера спалено) і накриває ліс — журнал мусить казати, хто його дав.
    it "writes into the organization's journal who ordered the campaign and how far it reached" do
      post "/firmwares/#{firmware.id}/deploy",
           params: { cluster_id: cluster.id, canary_percentage: 50 }, headers: headers, as: :json

      trail = AuditLog.sole
      expect(trail).to have_attributes(action: "firmware_deploy_ordered", user_id: admin.id,
                                       organization_id: organization.id, auditable: firmware)
      expect(trail.metadata).to eq("firmware_version" => "2.0.0", "canary_percentage" => 50,
                                   "cluster_ids" => [ cluster.id ], "gateways" => 1)
    end

    it "defaults canary_percentage to 100 when not specified" do
      post "/firmwares/#{firmware.id}/deploy",
           headers: headers, as: :json

      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body["canary_percentage"]).to eq(100)
    end

    [ "five", 200, 0, 5.5, [ 5 ] ].each do |share|
      it "refuses the canary share #{share.inspect} instead of deploying to somebody" do
        post "/firmwares/#{firmware.id}/deploy", params: { canary_percentage: share }, headers: headers, as: :json

        expect(response).to have_http_status(:bad_request)
        expect(gateway.reload.pending_firmware_id).to be_nil
      end
    end

    # =========================================================================
    # ANTI-ROLLBACK (SEC.20 Rails-half): firmware.id must STRICTLY exceed the
    # cluster hiwater — the Rails mirror of the Soldier Flash-KV 0x15 invariant.
    # =========================================================================
    it "rejects a stale deploy with 422 and enqueues nothing" do
      cluster.update!(ota_version_hiwater: firmware.id)

      post "/firmwares/#{firmware.id}/deploy",
           params: { cluster_id: cluster.id }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("anti-rollback")
      expect(response.parsed_body["skipped_clusters"].sole["reason"]).to eq("rollback")
    end

    it "rejects a deploy with no eligible gateways with 422" do
      gateway.update!(state: :maintenance)

      post "/firmwares/#{firmware.id}/deploy",
           params: { cluster_id: cluster.id }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["skipped_clusters"].sole["reason"]).to eq("no_gateways")
    end

    it "mixed whole-forest rejection carries BOTH skip reasons; stale message wins the headline" do
      cluster.update!(ota_version_hiwater: firmware.id) # rollback-skip
      empty_cluster = create(:cluster, organization: organization) # no_gateways-skip

      post "/firmwares/#{firmware.id}/deploy", headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to include("anti-rollback")
      reasons = response.parsed_body["skipped_clusters"].to_h { |sc| [ sc["id"], sc["reason"] ] }
      expect(reasons).to eq(cluster.id => "rollback", empty_cluster.id => "no_gateways")
    end

    # Саму Королеву OTA не оновлює: прошивку з її типом бродкаст роздав би деревам.
    it "refuses a firmware that is not for the Soldiers and says why" do
      queen_firmware = create(:bio_contract_firmware, :for_gateway)

      post "/firmwares/#{queen_firmware.id}/deploy", params: { cluster_id: cluster.id }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to eq(I18n.t("flash.firmwares.deployment_not_for_every_soldier"))
      expect(response.parsed_body["skipped_clusters"].sole["reason"]).to eq("not_for_every_soldier")
      expect(gateway.reload.pending_firmware_id).to be_nil
    end

    it "refuses a firmware no swarm can assemble and names the ceiling" do
      oversized = create(:bio_contract_firmware, version: "3.0.0", bytecode_payload: "01" * 9_000)

      post "/firmwares/#{oversized.id}/deploy", params: { cluster_id: cluster.id }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to eq(I18n.t("flash.firmwares.deployment_oversized"))
      expect(response.parsed_body["skipped_clusters"].sole["reason"]).to eq("oversized_firmware")
    end

    # Вада не в прошивці: новий запис тут не поможе, і порада мусить казати про ключ сервера.
    it "names the server's key when the boards were flashed under another master" do
      board = create(:tree, cluster: cluster)
      HardwareKeyService.provision(board, master_key: "the station's own master")
      create(:provisioning_session, device_uid: board.did, state: "completed", completed_at: Time.current)

      post "/firmwares/#{firmware.id}/deploy", params: { cluster_id: cluster.id }, headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["error"]).to eq(I18n.t("flash.firmwares.deployment_foreign_master_key"))
      expect(response.parsed_body["skipped_clusters"].sole["reason"]).to eq("foreign_master_key")
    end

    # =========================================================================
    # INPUT GUARDS: the guards live in the controller (params + authz);
    # the dispatcher re-scopes tenancy as belt-and-suspenders.
    # =========================================================================
    it "rejects unknown target_type with 400 and does not enqueue" do
      post "/firmwares/#{firmware.id}/deploy",
           params: { target_type: "Quantum" }, headers: headers, as: :json

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to include("Tree", "Gateway")
    end

    it "rejects target_type contradicting the firmware hardware type with 400" do
      post "/firmwares/#{firmware.id}/deploy",
           params: { target_type: "Gateway", cluster_id: cluster.id }, headers: headers, as: :json

      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to include("Tree")
    end

    it "accepts a matching target_type and reports the cluster target" do
      post "/firmwares/#{firmware.id}/deploy",
           params: { target_type: "Tree", cluster_id: cluster.id, canary_percentage: 25 },
           headers: headers, as: :json

      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body["dispatched_gateways"]).to eq(1)
      expect(gateway.reload.pending_firmware_id).to eq(firmware.id)
    end

    it "rejects cluster_id from another organization with 404" do
      other_org = create(:organization)
      other_cluster = create(:cluster, organization: other_org)

      post "/firmwares/#{firmware.id}/deploy",
           params: { cluster_id: other_cluster.id }, headers: headers, as: :json

      expect(response).to have_http_status(:not_found)
    end
  end

  # ⚖️ [ARCH.61, founder 2026-09-05] Каталог прошивок спільний для всіх організацій, а `admin` — роль однієї:
  # завантажене ним бачив і міг розгорнути адмін будь-якої іншої. Розгортання — дія у власному лісі — його.
  describe "who may feed the shared catalogue" do
    let(:upload) { { firmware: { version: "6.6.6", bytecode_payload: "DEADBEEF", wire_era: "ecb" } } }

    it "refuses an organization admin at both doors, and nothing lands in the catalogue" do
      expect { post "/firmwares", params: upload, headers: headers, as: :json }.not_to change(BioContractFirmware, :count)
      expect(response).to have_http_status(:forbidden)

      get "/firmwares/new", headers: headers.merge("Accept" => "text/html")
      expect(response).to have_http_status(:forbidden)
    end

    it "shows the upload link to super_admin only, on the same page the admin reads" do
      get "/firmwares", headers: { "Authorization" => "Bearer #{super_admin.generate_token_for(:api_access)}",
                                   "Accept" => "text/html" }
      expect(response.body).to include(%(href="/firmwares/new"))

      get "/firmwares", headers: headers.merge("Accept" => "text/html")
      expect(response.body).to include(I18n.t("firmwares.index.registry_title"))
      expect(response.body).not_to include(%(href="/firmwares/new"))
    end

    # Відмову розгортання й тривогу про обірване оновлення читає адмін організації, а новий запис прошивки кладе вже не він:
    # порада «завантажте» вела б його у 403. Ключ сервера звіряє теж не він.
    it "tells the organization admin who uploads the replacement, in every locale" do
      texts = %w[flash.firmwares.deployment_left_out flash.firmwares.deployment_not_for_every_soldier
                 flash.firmwares.deployment_rejected_stale flash.firmwares.deployment_foreign_master_key
                 alerts.messages.queen_ota_stuck]
      silent = I18n.available_locales.product(texts).reject do |locale, key|
        I18n.t(key, locale: locale).downcase.include?(I18n.t("users.roles.super_admin", locale: locale).downcase)
      end

      expect(silent).to be_empty
    end
  end

  describe "GET /firmwares (index)" do
    let!(:firmware) do
      create(:bio_contract_firmware, version: "3.0.0")
    end

    it "returns firmware list as JSON" do
      get "/firmwares", headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"]).to be_an(Array)
    end

    # Верхній рядок читається як найновіший, і наказ дають саме з нього. Текстом «1.10.0» менша за «1.9.0».
    it "puts the firmware uploaded last on top, whatever its version string says" do
      %w[1.9.0 1.10.0].each { |version| create(:bio_contract_firmware, version: version) }

      get "/firmwares", headers: headers, as: :json

      expect(response.parsed_body["data"].pluck("version")).to eq(%w[1.10.0 1.9.0 3.0.0])
    end

    # [SEC.36] Каталог прошивок — платформний, а лічильник пристроїв на версії —
    # ні: `deployment_count` рахував дерева й шлюзи ВСІХ тенантів, і адмін
    # організації читав у JSON чужий парк, якого не показує жодна сторінка
    # (HTML друкує інвентар лише своєї організації). Рівність МНОЖИНИ ключів, а не
    # «немає `deployment_count`»: так почервоніє й будь-який інший агрегат.
    it "carries no device count from other tenants in the firmware list" do
      create(:tree, cluster: create(:cluster, organization: create(:organization)), firmware_version: firmware.version)

      get "/firmwares", headers: headers, as: :json

      row = response.parsed_body["data"].find { |f| f["id"] == firmware.id }
      expect(row.keys).to match_array(%w[id version target_hardware_type wire_era created_at binary_sha256])
    end

    it "renders HTML dashboard for firmware index" do
      get "/firmwares", headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end

    # Секція «Active Evolutions» рендерить `turbo_stream_from "ota_channel_{uid}"` —
    # єдиний стрім застосунку, чиє імʼя НЕ несе org-токена, тобто безпечний лише
    # транзитивно: рівно настільки, наскільки `@active_ota_gateways` скоуплений.
    # Досі жодна request-спека цієї гілки не проходила — приклади не створювали
    # ані `updating`, ані затаргеченого шлюзу, тож секція не рендерилась узагалі
    # і скидання префікса `org.` лишалось би зеленим.
    # ⚠️ Форма піна — РІВНІСТЬ МНОЖИНИ, не «містить свій»: імʼя без org-токена
    # означає, що дефект виглядає як ЗАЙВИЙ стрім на сторінці, а не як
    # відсутній свій. Тому потрібен і чужий шлюз у тому ж стані.
    context "when OTA campaigns are live" do
      let(:own_gateway) { create(:gateway, cluster: create(:cluster, organization: organization), state: :updating) }
      let(:foreign_gateway) do
        create(:gateway, cluster: create(:cluster, organization: create(:organization)), state: :updating)
      end

      it "subscribes only to the viewer's OWN gateways' OTA channels" do
        own_gateway
        foreign_gateway

        get "/firmwares", headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

        streams = response.body.scan(/signed-stream-name="([^"]+)"/).flatten
                          .map { |name| Turbo::StreamsChannel.verified_stream_name(name) }
        expect(streams).to eq([ "ota_channel_#{own_gateway.uid}" ])
      end
    end

    # 🔴 [ARCH.83, присуд founder 2026-08-13] Каталог образів тенанта не має за
    # побудовою, а сторінка кликала `acting_organization!` заради самої лише панелі
    # інвентаря — тож платформений адмін (обидва сіджені super_admin створюються без
    # організації) не бачив реєстру прошивок узагалі. Приклади вище цього не ловили:
    # усі будують актора З організацією, тобто ходять входом, якого перший вхід не дає.
    context "when the super_admin has not adopted a tenant yet" do
      let(:platform_admin) { create(:user, :super_admin, organization: nil) }
      let(:platform_headers) { { "Authorization" => "Bearer #{platform_admin.generate_token_for(:api_access)}" } }

      it "віддає глобальний каталог образів, а не 422 «немає організації»" do
        get "/firmwares", headers: platform_headers, as: :json

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["data"].map { |f| f["version"] }).to include("3.0.0")
      end

      # ⚠️ Панель інвентаря org-скоуплена, тож без контексту вона НЕВИМІРЯНА, а не
      # порожня: `{}` надрукував би тиху нульову статистику по кожній версії — рівно
      # клас [ARCH.84]. Пін цілиться в текст стану, бо саме він розрізняє два світи.
      it "показує панель інвентаря як невиміряну, не як нульову" do
        get "/firmwares", headers: { "Authorization" => "Bearer #{platform_admin.generate_token_for(:api_access)}",
                                     "Accept" => "text/html" }

        expect(response).to have_http_status(:ok)
        expect(response.body).to include(I18n.t("firmwares.index.inventory_no_context"))
        expect(response.body).not_to include(I18n.t("firmwares.index.queens"))
      end

      # ⊥ Межа присуду: `#inventory` віддає ВИКЛЮЧНО org-скоуплені дані, тобто ресурс
      # тенантний — на нього діє інша, теж ратифікована політика (однакове 422), і
      # знімати банг там було б помилкою. Цей приклад стереже саме межу.
      it "лишає суто тенантний #inventory за 422 — банг там правильний" do
        get "/firmwares/inventory", headers: platform_headers, as: :json

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["code"]).to eq("no_organization")
      end
    end
  end

  describe "GET /firmwares/new" do
    let(:api_token) { super_admin.generate_token_for(:api_access) }

    # 🔴 Доти цей приклад приймав як успіх і 200, і 500 — і саме це ховало те, що
    # сторінка віддавала рівно 500 і не рендерила форми ВЗАГАЛІ: `form_with(model:)`
    # виводив неіснуючий `bio_contract_firmwares_path`. Тобто завантажити прошивку
    # через UI було неможливо, а сюїта лишалась зеленою [SEC.25 / TEST.10].
    it "рендерить сторінку із ЖИВОЮ формою, що цілить у правильний маршрут" do
      get "/firmwares/new", headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include('action="/firmwares"')
      # Скоуп параметрів мусить збігтися з `params.require(:firmware)` у контролері —
      # дефолтний вивів би `bio_contract_firmware[...]`.
      expect(response.body).to include('name="firmware[version]"')
    end
  end

  describe "POST /firmwares (create)" do
    let(:api_token) { super_admin.generate_token_for(:api_access) }

    # 🔴 Round-trip форма⟷контролер: склад полів зішкрібається з ЖИВОЇ розмітки, а не
    # друкується тут. Рукописний список пінив би те, що надрукував автор, і рівно цей
    # дрейф прожив непоміченим: форма слала `firmware[target_hardware]` і
    # `firmware[notes]` — колонок під них НЕМАЄ, тож мас-присвоєння кидало
    # `ActiveModel::UnknownAttributeError`, і кожен сабміт віддавав 500.
    # Рендер при цьому справний і мовчить: `form_with` виставляє
    # `allow_method_names_outside_object`, тож читання неіснуючого поля дає nil —
    # тому компонентна спека на реальній моделі лишалась зеленою.
    it "форма переживає власний сабміт: кожне поле, яке вона рендерить, контролер приймає" do
      html_headers = { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      get "/firmwares/new", headers: html_headers
      rendered_fields = response.body.scan(/name="firmware\[([a-z_]+)\]"/).flatten.uniq
      # Пін на РОЗМІР множини: зішкрібання, що не знайшло нічого, зробило б приклад
      # вакуумним — порожній payload проходить будь-яким контролером.
      expect(rendered_fields).to include("version", "target_hardware_type", "wire_era")

      known = {
        "version" => "7.7.7",
        "target_hardware_type" => BioContractFirmware::HARDWARE_TYPES.first,
        "wire_era" => "ccm",
        "binary_file" => Rack::Test::UploadedFile.new(
          StringIO.new("\xDE\xAD".b), "application/octet-stream", true, original_filename: "fw.bin"
        )
      }
      post "/firmwares",
           params: { firmware: rendered_fields.index_with { |f| known.fetch(f, "") } },
           headers: html_headers

      expect(response).to redirect_to(firmwares_path)
      saved = BioContractFirmware.find_by(version: "7.7.7")
      expect(saved&.target_hardware_type).to eq(BioContractFirmware::HARDWARE_TYPES.first)
      expect(saved&.wire_era).to eq("ccm")
    end

    # Версія теж їде в повідомленні, тобто в cookie: задовга зберігала рядок і віддавала 500 замість сторінки.
    it "відмовляє версії, що не вмістилась би в cookie, і вміщає найдовшу дозволену" do
      html_headers = { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }
      upload = ->(version) do
        post "/firmwares", params: { firmware: { version: version, bytecode_payload: "DEADBEEF", wire_era: "ecb" } }, headers: html_headers
      end

      expect { upload.call("1.#{"0" * 4000}") }.not_to change(BioContractFirmware, :count)
      expect(response).to have_http_status(:unprocessable_content)

      longest = BioContractFirmware.validators_on(:version).filter_map { |validator| validator.options[:maximum] }.sole
      upload.call("9" * longest)
      expect(response).to redirect_to(firmwares_path)
    end

    # Дзеркало round-trip'а з боку API: застарілий клієнт шле ключі, яких на моделі
    # немає. Доти вони стояли в `permit`, тобто летіли в мас-присвоєння й валили
    # сервер; тепер strong-params відкидає їх мовчки, і 500 неможливий незалежно від
    # того, що надішле клієнт.
    it "ключ, якого модель не має, більше не валить сервер" do
      post "/firmwares",
           params: { firmware: { version: "8.8.8", bytecode_payload: "DEADBEEF", wire_era: "ecb",
                                 target_hardware: "stm32_l0", notes: "легасі-клієнт" } },
           headers: headers, as: :json

      expect(response).to have_http_status(:created)
    end

    # ⚖️ [FW.66 S4] Ера — властивість байткоду, дефолту немає: без неї контракт не народжується.
    it "refuses a contract that does not name its wire era" do
      post "/firmwares", params: { firmware: { version: "4.0.1", bytecode_payload: "DEADBEEF" } },
                         headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(BioContractFirmware.find_by(version: "4.0.1")).to be_nil
    end

    it "creates firmware successfully as JSON" do
      post "/firmwares",
           params: { firmware: { version: "4.0.0", bytecode_payload: "DEADBEEF", wire_era: "ecb" } },
           headers: headers, as: :json
      expect(response).to have_http_status(:created)
      # Відповідь не повертає завантажений байткод: голий `@firmware` серіалізує
      # ВСІ колонки, тобто відсилав би його назад клієнтові цілком.
      expect(response.parsed_body["firmware"]).not_to have_key("bytecode_payload")
    end

    # Каталог спільний, тож слід іде в системний ланцюг, а не в журнал однієї організації.
    it "writes into the system journal who uploaded the contract" do
      post "/firmwares",
           params: { firmware: { version: "4.0.2", bytecode_payload: "DEADBEEF", wire_era: "ecb" } },
           headers: headers, as: :json

      expect(AuditLog.sole).to have_attributes(action: "firmware_uploaded", user_id: super_admin.id, organization_id: nil,
                                               auditable: BioContractFirmware.find_by!(version: "4.0.2"))
    end

    # 🔴 Доти приймалось 200 або 500 — множина, що навіть не містила 422, який ця
    # гілка мала б віддавати після фіксу SEC.25. Тобто приклад був зелений САМЕ
    # тому, що шлях падав. Фраза-підстава про «Phlex may not render» ховала
    # реальний `NoMethodError` на неіснуючому маршрут-хелпері [TEST.10].
    it "повертає форму з 422 і ПОКАЗУЄ причину відмови" do
      post "/firmwares",
           params: { firmware: { version: "", bytecode_payload: "" } },
           headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/html")
      # Пін на СПОЖИВАЧА помилок, не лише на статус: форма роками поверталась без
      # жодного пояснення, бо `errors` нікуди не рендерились.
      expect(response.body).to include(I18n.t("errors.api.validation_failed_title"))
    end

    # 🔴 Межа форми — межа моделі. Доти форма пускала 20 МБ, а модель приймає 256 КБ: усе між ними читалось у
    # пам'ять і йшло на перевірку HEX, тож один файл не того формату міг покласти процес разом із сусідами.
    def binary(bytes)
      Rack::Test::UploadedFile.new(StringIO.new("\x00" * bytes), "application/octet-stream", true, original_filename: "fw.bin")
    end

    it "refuses a file the model would refuse without reading it into memory" do
      expect_any_instance_of(ActionDispatch::Http::UploadedFile).not_to receive(:read)

      post "/firmwares", params: { firmware: { version: "9.9.9", wire_era: "ecb", binary_file: binary(256.kilobytes + 1) } },
                         headers: headers.merge("Accept" => "application/json")

      expect(response).to have_http_status(:unprocessable_content)
      # Літерал, а не вираз із константи: переведене в мегабайти, те саме число друкувалось би як «0».
      expect(response.parsed_body["error"]).to include("256 KB")
    end

    it "accepts a file of exactly the largest size the model takes" do
      post "/firmwares", params: { firmware: { version: "9.9.8", wire_era: "ecb", binary_file: binary(256.kilobytes) } },
                         headers: headers.merge("Accept" => "application/json")

      expect(response).to have_http_status(:created)
    end

    it "завеликий бінар віддає браузерові форму з поясненням, а не JSON-блоб" do
      post "/firmwares", params: { firmware: { version: "9.9.9", binary_file: binary(256.kilobytes + 1) } },
                         headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("256 KB")
    end

    # Прямий `bytecode_payload` минає файл, тож його межу тримає сама модель.
    it "rejects an oversized bytecode_payload with the model's own limit" do
      post "/firmwares",
           params: { firmware: { version: "9.9.9", wire_era: "ecb", bytecode_payload: "AA" * (256.kilobytes + 1) } },
           headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"]).to contain_exactly(a_string_including(512.kilobytes.to_s))
    end
  end

  describe "POST /firmwares/:id/deploy (HTML format)" do
    let!(:firmware) do
      create(:bio_contract_firmware, version: "5.0.0")
    end
    let(:cluster) { create(:cluster, organization: organization) }


    it "redirects with a notice on successful HTML deploy (the UI one-click path)" do
      gw = create(:gateway, cluster: cluster).tap { |queen| create(:gateway_telemetry_log, gateway: queen) }

      post "/firmwares/#{firmware.id}/deploy",
           headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      # [UI.7] Ціль тут ОДНАКОВА в обох гілках, тож дискримінатором лишається ключ
      # flash (`pending` ⊥ `error`) — але адресу все одно називаємо: доти обидва
      # приклади приймали «якийсь 3xx у будь-яку адресу».
      expect(response).to redirect_to(firmwares_path)
      # `pending`, не `success`: на момент показу жоден пристрій ще нічого не
      # отримав — наказ лише поставлено в чергу, і сам текст ключа це й каже.
      expect(flash[:pending]).to be_present
      expect(flash[:error]).to be_blank
      expect(gw.reload.pending_firmware_id).to eq(firmware.id)
    end

    it "redirects with an alert when nothing was dispatched" do
      post "/firmwares/#{firmware.id}/deploy",
           headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      expect(response).to redirect_to(firmwares_path)
      expect(flash[:error]).to be_present
      expect(flash[:pending]).to be_blank
    end

    # 🔴 [SEC.25] Контекст super_admin-а живе в cookie, спільному для всіх вкладок, а кнопка розгортає на ВЕСЬ ліс
    # і кластера не називає: натиснута на сторінці одного клану, вона шила інший і палила там версію назавжди.
    # Поля — з живої розмітки: пінити вигадані означало б не бачити, що їх форма не шле.
    describe "from a page left open in another tab" do
      let(:beta) { create(:organization) }
      let(:beta_cluster) { create(:cluster, organization: beta) }
      let!(:queens) do
        [ cluster, beta_cluster ].map { |c| create(:gateway, cluster: c).tap { |q| create(:gateway_telemetry_log, gateway: q) } }
      end

      def deploy_form
        get "/firmwares"
        form = Nokogiri::HTML5(response.body).at_css(%(form[action="/firmwares/#{firmware.id}/deploy"]))
        [ form["action"], form.css("input[name]").to_h { |field| [ field["name"], field["value"] ] } ]
      end

      def pending = Gateway.where(id: queens).order(:id).pluck(:pending_firmware_id)

      before { sign_in_via_form(super_admin, password: "password12345") }

      it "refuses to deploy into the organization the operator has switched to meanwhile" do
        action, fields = deploy_form
        post "/organizations/#{beta.id}/switch"

        post action, params: fields

        expect(response).to have_http_status(:conflict)
        expect(response.body).to include(CGI.escapeHTML(beta.name))
        expect(pending).to eq([ nil, nil ])
        expect(beta_cluster.reload.ota_version_hiwater).to eq(0)

        post action, params: fields, as: :json
        expect(response).to have_http_status(:conflict)
        expect(response.parsed_body["code"]).to eq("context_changed")
      end

      it "deploys from the page of the organization the operator has switched to" do
        post "/organizations/#{beta.id}/switch"
        action, fields = deploy_form

        post action, params: fields

        expect(response).to redirect_to(firmwares_path)
        expect(pending).to eq([ nil, firmware.id ])
      end
    end

    # Кнопка /firmwares `cluster_id` не передає, тож частковий успіх — штатний випадок: без переліку пропущених
    # кампанія, що минула пів лісу, читалась повною.
    it "names the clusters a partial campaign skipped, and why" do
      create(:gateway, cluster: cluster).tap { |queen| create(:gateway_telemetry_log, gateway: queen) }
      bare = create(:cluster, organization: organization)

      post "/firmwares/#{firmware.id}/deploy",
           headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      expect(flash[:pending]).to include("#{bare.name} (#{I18n.t('flash.firmwares.skip_reasons.no_gateways')})")
      expect(flash[:pending]).not_to include(cluster.name)
    end

    # Несправна в мить кампанії Королева випадала з неї мовчки, а версію для її кластера вже спалено: оператор читав
    # «Королеви заберуть», і дерева, що чують лише її, лишались на старому контракті.
    it "names the Queens the campaign left behind, on the page and in JSON" do
      create(:gateway, cluster: cluster).tap { |queen| create(:gateway_telemetry_log, gateway: queen) }
      faulty = create(:gateway, cluster: cluster, state: :faulty)

      post "/firmwares/#{firmware.id}/deploy",
           headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }
      expect(flash[:pending]).to include("#{faulty.uid} (#{I18n.t('ui.status.faulty')})")

      post "/firmwares/#{create(:bio_contract_firmware).id}/deploy", headers: headers, as: :json
      expect(response.parsed_body["skipped_gateways"])
        .to eq([ { "uid" => faulty.uid, "cluster_id" => cluster.id, "reason" => "faulty" } ])
    end

    # [SEC.20] Перемкнуті зі старішої версії — окремим рядком: «отримали наказ» не каже, що попередній скасовано.
    it "names apart the Queens it takes over from an older version, on the page and in JSON" do
      busy = create(:gateway, cluster: cluster, pending_firmware_id: firmware.id)
      free = create(:gateway, cluster: cluster)
      [ busy, free ].each { |queen| create(:gateway_telemetry_log, gateway: queen) }

      post "/firmwares/#{create(:bio_contract_firmware).id}/deploy",
           headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }
      expect(flash[:pending]).to include(I18n.t("flash.firmwares.deployment_retargeted", list: busy.uid))

      free.reload.update!(pending_firmware_id: nil)
      post "/firmwares/#{create(:bio_contract_firmware).id}/deploy", headers: headers, as: :json
      expect(response.parsed_body).to include("dispatched_gateways" => 2, "retargeted_gateways" => [ busy.uid ])
    end

    it "says nothing about skipped clusters when there are none" do
      create(:gateway, cluster: cluster).tap { |queen| create(:gateway_telemetry_log, gateway: queen) }

      post "/firmwares/#{firmware.id}/deploy",
           headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      expect(flash[:pending]).to eq(I18n.t("flash.firmwares.deployment_dispatched", version: "5.0.0"))
    end

    # Flash їде в cookie-сесії (межа 4 КБ), а назва кластера довжини не має: без стискання перелік давав би
    # `CookieOverflow` — 500 замість сторінки, хоча кампанію вже розіслано. Найгірший випадок: справжня сесія,
    # кирилиця, найдовша з причин і всі три переліки одразу.
    it "keeps all three long lists inside the session cookie" do
      service = Ota::DeploymentDispatcherService
      longest = I18n.t("flash.firmwares.skip_reasons", locale: :uk).max_by { |_, text| text.bytesize }.first
      uids = Array.new(8) { |i| format("SNET-Q-%08X", i) }
      allow(service).to receive(:call).and_return(service::Result.new(
        dispatched_gateways: 8, retargeted_gateways: uids,
        skipped_clusters: uids.each_index.map { |i| service::SkippedCluster.new(i, "#{i} #{'Черкаський бір ' * 20}", longest) },
        skipped_gateways: uids.map { |uid| service::SkippedGateway.new(uid, cluster.id, "no_address") }
      ))
      admin.update!(locale: "uk")
      sign_in_via_form(admin, password: "password12345")

      post "/firmwares/#{firmware.id}/deploy", params: { organization_id: organization.id }

      expect(response).to redirect_to(firmwares_path)
      expect(flash[:pending].scan(I18n.t("flash.firmwares.deployment_skipped_more", number: 4, locale: :uk)).size).to eq(3)
      expect(response.headers["set-cookie"].to_s.bytesize).to be < 4096
    end

    it "has a label for every reason the dispatcher can give, in every locale" do
      reasons = Rails.root.join("app/services/ota/deployment_dispatcher_service.rb").read
                     .scan(/SkippedCluster\.new\([^)]*, "(\w+)"\)|return "(\w+)"/).flatten.compact

      expect(reasons).to include("rollback", "no_gateways", "oversized_firmware", "wire_era_mismatch", "no_era_pulse",
                                 "not_for_every_soldier", "foreign_master_key")
      missing = I18n.available_locales.product(reasons).reject { |l, r| I18n.exists?("flash.firmwares.skip_reasons.#{r}", l) }
      expect(missing).to be_empty
    end
  end
end
