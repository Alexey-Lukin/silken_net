# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "sentry/test_helper"

RSpec.describe Api::V1::M2mAuthController, type: :request do
  let(:organization) { create(:organization) }
  let!(:admin_user) { create(:user, :admin, organization: organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:gateway) { create(:gateway, cluster: cluster) }

  let(:keypair) { Ed25519Crypto::SigningService.generate_keypair }
  let(:seed_hex) { keypair[:seed_hex] }
  let(:public_key_hex) { keypair[:public_key_hex] }

  let!(:hardware_key) do
    HardwareKey.create!(
      device_uid: gateway.uid,
      aes_key_hex: SecureRandom.hex(32).upcase,
      lorenz_seed_hex: SecureRandom.hex(32).upcase,
      ed25519_public_key_hex: public_key_hex
    )
  end

  before do
    ActiveRecord::Encryption.configure(
      primary_key: "test-primary-key-that-is-long-enough",
      deterministic_key: "test-deterministic-key-long-enough",
      key_derivation_salt: "test-salt-value-for-derivation-ok"
    )
  end

  describe "POST /auth/m2m_token" do
    let(:timestamp) { Time.current.iso8601 }
    let(:message) { "#{gateway.uid}:#{timestamp}" }
    let(:signature) { Ed25519Crypto::SigningService.sign(seed_hex, message) }

    context "with valid Ed25519 signature" do
      it "issues an M2M token" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature },
             as: :json

        expect(response).to have_http_status(:created)
        body = response.parsed_body
        expect(body["token"]).to be_present
        expect(body["device_uid"]).to eq(gateway.uid)
        expect(body["token_type"]).to eq("Bearer")
      end
    end

    context "with invalid signature" do
      it "returns 401 unauthorized" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: "a" * 128 },
             as: :json

        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["error"]).to eq(I18n.t("m2m_auth.invalid_signature"))
      end
    end

    # [ARCH.92] Прошивка може надіслати ISO без суфікса зони, і голий `Time.iso8601`
    # прочитав би його в зоні ПРОЦЕСУ — тобто чесний шлюз діставав би 401 через
    # середовище хоста, а не через свій підпис. 🔴 Зсуваємо зону ЗАСТОСУНКУ: зона
    # процесу на CI вже UTC, тож пін на ній був би там зеленим.
    context "with a zone-less timestamp" do
      let(:naive_timestamp) { Time.current.utc.strftime("%Y-%m-%dT%H:%M:%S") }
      let(:naive_message) { "#{gateway.uid}:#{naive_timestamp}" }
      let(:naive_signature) { Ed25519Crypto::SigningService.sign(seed_hex, naive_message) }

      it "reads it in the application zone and issues a token" do
        Time.use_zone("UTC") do
          post "/api/v1/auth/m2m_token",
               params: { did: gateway.uid, timestamp: naive_timestamp, signature: naive_signature },
               as: :json

          # Голий `Time.iso8601` на не-UTC хості зсунув би момент на офсет і вибив
          # його з вікна ±5 хв → 401 замість токена.
          expect(response).to have_http_status(:created)
        end
      end
    end

    context "with a date-only timestamp" do
      let(:date_only) { Time.current.strftime("%Y-%m-%d") }
      let(:date_message) { "#{gateway.uid}:#{date_only}" }
      let(:date_signature) { Ed25519Crypto::SigningService.sign(seed_hex, date_message) }

      it "rejects it as malformed, not as expired" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: date_only, signature: date_signature },
             as: :json

        # `Time.zone.iso8601` прийняв би дату як північ, і відмова виродилась би в
        # 401 «прострочений» — клієнт шукав би розсинхрон годинника замість формату.
        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["error"]).to eq(I18n.t("m2m_auth.invalid_timestamp"))
      end
    end

    context "with expired timestamp" do
      let(:old_timestamp) { 10.minutes.ago.iso8601 }
      let(:old_message) { "#{gateway.uid}:#{old_timestamp}" }
      let(:old_signature) { Ed25519Crypto::SigningService.sign(seed_hex, old_message) }

      it "returns 401 unauthorized" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: old_timestamp, signature: old_signature },
             as: :json

        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["error"]).to eq(I18n.t("m2m_auth.timestamp_expired"))
      end
    end

    context "with unknown device" do
      it "returns 404 not found" do
        post "/api/v1/auth/m2m_token",
             params: { did: "SNET-Q-UNKNOWN00", timestamp: timestamp, signature: signature },
             as: :json

        expect(response).to have_http_status(:not_found)
      end
    end

    context "with device without Ed25519 key" do
      before { hardware_key.update_columns(ed25519_public_key_hex: nil) }

      it "returns 422 unprocessable" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature },
             as: :json

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["error"]).to eq(I18n.t("m2m_auth.no_public_key"))
      end
    end

    context "with malformed timestamp" do
      it "returns 400 bad request" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: "not-a-date", signature: signature },
             as: :json

        expect(response).to have_http_status(:bad_request)
      end
    end

    context "with malformed hex signature (SigningError)" do
      it "returns 401 instead of 500" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: "not-hex-!!!" },
             as: :json

        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["error"]).to eq(I18n.t("m2m_auth.invalid_signature_format"))
      end
    end

    # Поле не рядком — помилка клієнта, а не збій: розбір часу й `pack` чужого типу не приймають.
    [ [ :timestamp, [ "2026-05-23T14:00:00Z" ], :bad_request, "m2m_auth.invalid_timestamp" ],
      [ :signature, [ "ab" ], :unauthorized, "m2m_auth.invalid_signature_format" ],
      [ :signature, 5, :unauthorized, "m2m_auth.invalid_signature_format" ] ].each do |field, value, status, message|
      it "names #{field} when it comes as #{value.class.name.downcase}" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature }.merge(field => value),
             as: :json

        expect(response).to have_http_status(status)
        expect(response.parsed_body["error"]).to eq(I18n.t(message))
      end
    end

    context "with M2M replay attack prevention" do
      it "rejects duplicate M2M auth with same signature" do
        # First request — succeeds
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature },
             as: :json
        expect(response).to have_http_status(:created)

        # Replay — same DID, timestamp, signature
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature },
             as: :json
        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["error"]).to eq(I18n.t("m2m_auth.replay_detected"))
      end

      # 🔴 [SEC.43] Hex не розрізняє регістру, а дайджест рядка — розрізняє: доки nonce рахувався від
      # hex-рядка, той самий підпис великими літерами був «свіжим» і діставав ще один токен.
      it "rejects the same signature replayed in another hex case" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature },
             as: :json
        expect(response).to have_http_status(:created)

        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature.upcase },
             as: :json
        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["error"]).to eq(I18n.t("m2m_auth.replay_detected"))
      end

      it "allows new auth with different timestamp and signature" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature },
             as: :json
        expect(response).to have_http_status(:created)

        # New timestamp generates a different signature
        new_timestamp = (Time.current + 1.second).iso8601
        new_message = "#{gateway.uid}:#{new_timestamp}"
        new_signature = Ed25519Crypto::SigningService.sign(seed_hex, new_message)

        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: new_timestamp, signature: new_signature },
             as: :json
        expect(response).to have_http_status(:created)
      end
    end

    context "when Redis is unavailable (S6.1 graceful degradation)" do
      before do
        # Simulate Redis being completely unavailable
        allow(Kredis).to receive(:redis).and_raise(Redis::BaseConnectionError, "Connection refused")
      end

      it "falls back to DB-based nonce and issues token successfully" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature },
             as: :json

        expect(response).to have_http_status(:created)
        expect(response.parsed_body["token"]).to be_present
        expect(response.parsed_body["device_uid"]).to eq(gateway.uid)
      end

      it "stamps the time that sn-alert-m2m-nonce-fallback reads" do
        freeze_time do
          post "/api/v1/auth/m2m_token",
               params: { did: gateway.uid, timestamp: timestamp, signature: signature },
               as: :json

          expect(SilkenNet::Metrics::M2M_NONCE_FALLBACK_TIMESTAMP.get).to eq(Time.current.to_i)
        end
      end

      # 🔴 [SEC.39, ⚖️ founder 2026-10-24] Упав і Postgres-фолбек — відмова 503 з поясненням,
      # а не «replay»: доти збій бази кешу відхилявся як повтор підпису.
      it "refuses with 503 when the Postgres fallback is down too — not as a replay" do
        allow(ReplayNonce).to receive(:claim!).and_raise(ActiveRecord::ConnectionNotEstablished)

        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature },
             as: :json

        expect(response).to have_http_status(:service_unavailable)
        expect(response.parsed_body["error"]).to eq(I18n.t("m2m_auth.nonce_store_unavailable"))
      end

      # 🔴 503 не йде через обробник 500, тож без власного звіту пропущену міграцію знав би лише лог хоста, а токена не
      # діставав би жоден шлюз. Подію ловить тестовий транспорт — чому не стаб, каже `sentry_report_spec`.
      describe "звіт людині" do
        include Sentry::TestHelper

        before do
          Prosopite.pause if defined?(Prosopite) # той самий запит тричі — предмет прикладу, а не N+1
          SilkenNet::SentryReport::REPORTED_AT.clear
          setup_sentry_test
        end

        after do
          teardown_sentry_test
          Prosopite.resume if defined?(Prosopite)
        end

        around do |example|
          client = Sentry.get_current_client
          example.run
          Sentry.get_main_hub.bind_client(client)
          Sentry.clone_hub_to_current_thread # запит лишає нитці копію з тестовим клієнтом
        end

        it "каже раз, що жоден шлюз не дістане токена" do
          allow(ReplayNonce).to receive(:claim!).and_raise(ActiveRecord::StatementInvalid, "PG::UndefinedTable: replay_nonces")

          3.times do
            post "/api/v1/auth/m2m_token", params: { did: gateway.uid, timestamp: timestamp, signature: signature }, as: :json
          end

          expect(response).to have_http_status(:service_unavailable)
          expect(extract_sentry_exceptions(sentry_events.sole).map(&:type)).to include("ActiveRecord::StatementInvalid")
        end
      end

      it "still blocks replay attacks via DB fallback" do
        # First request — succeeds via DB fallback
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature },
             as: :json
        expect(response).to have_http_status(:created)

        # Replay — same signature, should be blocked by DB nonce
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature },
             as: :json
        expect(response).to have_http_status(:unauthorized)
        expect(response.parsed_body["error"]).to eq(I18n.t("m2m_auth.replay_detected"))
      end

      it "allows different signatures during Redis outage" do
        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: timestamp, signature: signature },
             as: :json
        expect(response).to have_http_status(:created)

        new_timestamp = (Time.current + 1.second).iso8601
        new_message = "#{gateway.uid}:#{new_timestamp}"
        new_signature = Ed25519Crypto::SigningService.sign(seed_hex, new_message)

        post "/api/v1/auth/m2m_token",
             params: { did: gateway.uid, timestamp: new_timestamp, signature: new_signature },
             as: :json
        expect(response).to have_http_status(:created)
      end
    end

    it "does not require Bearer token authentication" do
      post "/api/v1/auth/m2m_token",
           params: { did: gateway.uid, timestamp: timestamp, signature: signature },
           as: :json

      expect(response).not_to have_http_status(:unauthorized)
    end

    context "when device is not linked to an organization" do
      it "returns 422 when device has no organization in hierarchy" do
        orphan_uid = "SNET-ORPHAN-0001"
        HardwareKey.create!(
          device_uid: orphan_uid,
          aes_key_hex: SecureRandom.hex(32).upcase,
      lorenz_seed_hex: SecureRandom.hex(32).upcase,
          ed25519_public_key_hex: public_key_hex
        )
        ts = Time.current.iso8601
        sig = Ed25519Crypto::SigningService.sign(seed_hex, "#{orphan_uid}:#{ts}")

        post "/api/v1/auth/m2m_token",
             params: { did: orphan_uid, timestamp: ts, signature: sig },
             as: :json

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["error"]).to eq(I18n.t("m2m_auth.device_no_organization"))
      end
    end

    context "when organization has no users" do
      it "returns 422 when organization has no users for token issuance" do
        empty_org = create(:organization)
        empty_cluster = create(:cluster, organization: empty_org)
        empty_gw = create(:gateway, cluster: empty_cluster)
        HardwareKey.create!(
          device_uid: empty_gw.uid,
          aes_key_hex: SecureRandom.hex(32).upcase,
      lorenz_seed_hex: SecureRandom.hex(32).upcase,
          ed25519_public_key_hex: public_key_hex
        )
        ts = Time.current.iso8601
        sig = Ed25519Crypto::SigningService.sign(seed_hex, "#{empty_gw.uid}:#{ts}")

        post "/api/v1/auth/m2m_token",
             params: { did: empty_gw.uid, timestamp: ts, signature: sig },
             as: :json

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.parsed_body["error"]).to eq(I18n.t("m2m_auth.no_users_in_organization"))
      end
    end
  end

  describe "POST /auth/m2m_token/refresh" do
    context "with valid Bearer token" do
      it "issues a new token" do
        token = admin_user.generate_token_for(:api_access)

        post "/api/v1/auth/m2m_token/refresh",
             headers: { "Authorization" => "Bearer #{token}" },
             as: :json

        expect(response).to have_http_status(:created)
        body = response.parsed_body
        expect(body["token"]).to be_present
        expect(body["token"]).not_to eq(token)
        expect(body["token_type"]).to eq("Bearer")
        expect(body["expires_in"]).to eq("30 days")
        expect(body["refreshed_at"]).to be_present
      end
    end

    context "with expired or invalid token" do
      it "returns 401 unauthorized" do
        post "/api/v1/auth/m2m_token/refresh",
             headers: { "Authorization" => "Bearer invalid_token_here" },
             as: :json

        expect(response).to have_http_status(:unauthorized)
      end
    end

    # `User belongs_to :organization, optional: true` — a refresh caller without
    # an organization (e.g. a bot/system account) must not 500 on the log line.
    context "when current_user has no organization" do
      it "still issues a new token" do
        orgless_user = create(:user, organization: nil)
        token = orgless_user.generate_token_for(:api_access)

        post "/api/v1/auth/m2m_token/refresh",
             headers: { "Authorization" => "Bearer #{token}" },
             as: :json

        expect(response).to have_http_status(:created)
        expect(response.parsed_body["token"]).to be_present
      end
    end

    context "without Bearer token" do
      it "returns 401 unauthorized" do
        post "/api/v1/auth/m2m_token/refresh", as: :json

        expect(response).to have_http_status(:unauthorized)
      end
    end

    context "when new token is used for authentication" do
      # ⚠️ Токен тут ЛЮДСЬКИЙ (`:api_access`, взятий з моделі), і саме тому
      # приклад лишається позитивним: людина, що рефрешиться, зберігає свій
      # scope. Машинна дзеркальна половина — у блоці [SEC.16] нижче.
      it "can be used for subsequent API requests" do
        original_token = admin_user.generate_token_for(:api_access)

        post "/api/v1/auth/m2m_token/refresh",
             headers: { "Authorization" => "Bearer #{original_token}" },
             as: :json

        expect(response).to have_http_status(:created)
        new_token = response.parsed_body["token"]

        # Verify the new token works for an authenticated endpoint
        get "/users/me",
            headers: { "Authorization" => "Bearer #{new_token}" },
            as: :json

        expect(response).not_to have_http_status(:unauthorized)
      end
    end
  end

  # =========================================================================
  # [SEC.16] SCOPE ВИДАНОГО ТОКЕНА
  # =========================================================================
  # 🔴 Це та вісь, якої в файлі не існувало ЗОВСІМ, і саме тому «M2M-токен =
  # повний org-admin scope» прожив від аудиту §04 до сьогодні: у всій
  # `describe "POST /auth/m2m_token"` значення `response.parsed_body["token"]`
  # перевірялось лише на `be_present` — воно НІКОЛИ не клалось в `Authorization`
  # і не било наступний запит. Тобто клас, який дав крос-тенантний
  # account-takeover, стояв без жодного regression-ловця.
  #
  # ⚠️ **Токен береться з ВІДПОВІДІ ендпоінта, ніколи з моделі.** Сусідні
  # refresh-приклади роблять `admin_user.generate_token_for(:api_access)`
  # напряму — тобто обходять машинну видачу й лишились би зеленими, навіть якби
  # `m2m_auth#create` роздавав admin-токени далі. Пін, що не проходить через
  # реальну видачу, тут вакуумний за побудовою.
  describe "the scope of an issued M2M token [SEC.16]" do
    let(:timestamp) { Time.current.iso8601 }
    let(:signature) { Ed25519Crypto::SigningService.sign(seed_hex, "#{gateway.uid}:#{timestamp}") }

    def issue_machine_token!
      post "/api/v1/auth/m2m_token",
           params: { did: gateway.uid, timestamp: timestamp, signature: signature },
           as: :json
      expect(response).to have_http_status(:created)
      response.parsed_body["token"]
    end

    it "is refused on a human admin endpoint" do
      get "/users/me", headers: { "Authorization" => "Bearer #{issue_machine_token!}" }, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(response.parsed_body["code"]).to eq("m2m_scope")
    end

    # 403, не 401, і це не стилістика: токен ВАЛІДНИЙ, просто не для цих дверей.
    # На 401 прошивка пішла б крутити Ed25519-цикл перевидачі проти дверей, які
    # їй не відчиняться ніколи.
    it "answers 403 (valid token, wrong door), never 401" do
      get "/users/me", headers: { "Authorization" => "Bearer #{issue_machine_token!}" }, as: :json

      expect(response).not_to have_http_status(:unauthorized)
    end

    it "still reaches the telemetry uplink it exists for" do
      token = issue_machine_token!

      post "/api/v1/gateways/#{gateway.id}/telemetry",
           headers: { "Authorization" => "Bearer #{token}" },
           params: { payload_hex: "00" },
           as: :json

      # Тіло може бути відхилене валідацією — важливо, що SCOPE пропустив:
      # 403 тут означав би, що allowlist ріже власний машинний шлях.
      expect(response).not_to have_http_status(:forbidden)
    end

    # Організація без адміністратора: токен видано на читача, але це токен Королеви —
    # роль людини, на яку його записано, її дверей не зачиняє.
    context "when the organization has no admin, only a subscriber" do
      let!(:admin_user) { create(:user, :subscriber, organization: organization) }

      it "still reaches the telemetry uplink" do
        post "/api/v1/gateways/#{gateway.id}/telemetry",
             headers: { "Authorization" => "Bearer #{issue_machine_token!}" },
             params: { payload: "AABBCCDD11223344" },
             as: :json

        expect(response).to have_http_status(:accepted)
      end
    end

    # 🔴 Найдорожчий приклад блоку: без нього звуження живе рівно один
    # refresh-цикл. Машина приходить у `refresh` (він у її allowlist'і) — і якби
    # той видавав `:api_access`, вона САМА СЕБЕ підвищила б до повного scope.
    it "cannot escalate itself through refresh" do
      token = issue_machine_token!

      post "/api/v1/auth/m2m_token/refresh",
           headers: { "Authorization" => "Bearer #{token}" },
           as: :json

      expect(response).to have_http_status(:created)
      refreshed = response.parsed_body["token"]

      get "/users/me", headers: { "Authorization" => "Bearer #{refreshed}" }, as: :json
      expect(response).to have_http_status(:forbidden)
    end

    it "does not resolve as a human :api_access token at all" do
      expect(User.find_by_token_for(:api_access, issue_machine_token!)).to be_nil
    end

    # Дзеркало: звуження не сміє зачепити людей. Без цього прикладу «нуль
    # порушень» означало б і «нуль доступу» — гейт, що ріже всіх, теж зелений.
    it "leaves a human admin token untouched" do
      get "/users/me",
          headers: { "Authorization" => "Bearer #{admin_user.generate_token_for(:api_access)}" },
          as: :json

      expect(response).not_to have_http_status(:forbidden)
    end
  end
end
