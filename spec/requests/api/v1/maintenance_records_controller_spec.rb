# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
# Гем підвантажує сервіс лише з `storage.yml`, а в тестах там Disk.
require "active_storage/service/mirror_service"

RSpec.describe Api::V1::MaintenanceRecordsController, type: :request do
  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:forester) { create(:user, :forester, organization: organization) }
  let(:api_token) { forester.generate_token_for(:api_access) }
  let(:headers) { { "Authorization" => "Bearer #{api_token}" } }

  let!(:own_cluster) { create(:cluster, organization: organization) }
  let!(:other_cluster) { create(:cluster, organization: other_organization) }
  let(:own_tree) { create(:tree, cluster: own_cluster) }
  let(:other_tree) { create(:tree, cluster: other_cluster) }

  before do
    silence_broadcasts!(:tree_map)
    allow(EcosystemHealingWorker).to receive(:perform_async)
  end

  describe "GET /maintenance_records" do
    let!(:own_record) do
      MaintenanceRecord.create!(
        maintainable: own_tree,
        user: forester,
        action_type: :inspection,
        performed_at: 1.hour.ago,
        notes: "Routine inspection of the node completed successfully."
      )
    end

    let!(:other_record) do
      other_user = create(:user, :forester, organization: other_organization)
      MaintenanceRecord.create!(
        maintainable: other_tree,
        user: other_user,
        action_type: :cleaning,
        performed_at: 2.hours.ago,
        notes: "Cleaned the solar panels and sensors properly."
      )
    end

    it "returns only maintenance records from the user's organization" do
      get "/maintenance_records", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      record_ids = response.parsed_body["data"].map { |r| r["id"] }
      expect(record_ids).to include(own_record.id)
      expect(record_ids).not_to include(other_record.id)
    end

    # Момент візиту вписують до хвилини, тож збіг двох записів — буденність, і сама
    # `performed_at` порядку не тримає.
    it "breaks a tie of the same visit minute by id" do
      moment = 3.hours.ago.beginning_of_minute
      tied = create_list(:maintenance_record, 3, maintainable: own_tree, user: forester, performed_at: moment)

      get "/maintenance_records", headers: headers, as: :json

      expect(response.parsed_body["data"].map { |r| r["id"] }).to eq([ own_record.id, *tied.map(&:id).sort.reverse ])
    end

    it "includes pagination metadata" do
      get "/maintenance_records", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      expect(response.parsed_body).to have_key("pagy")
      expect(response.parsed_body["pagy"]).to include("page", "count", "pages")
      # 🔴 [TEST.12] `limit` тут несучий, а не четвертий ключ для повноти: у Pagy 43
      # `OPTIONS` містить РІВНО `[:limit]`, тож застаріле `items:` не кидає нічого —
      # воно мовчки лишає дефолтні 20 (виміряно: `items: 6` → `limit == 20`).
      # Перелік ключів через `include` цього не бачить за побудовою: він питає про
      # наявність, а підміна міняє ЗНАЧЕННЯ. Саме так три виклики контролера
      # переживали мажорний бамп гема.
      expect(response.parsed_body["pagy"]["limit"]).to eq(50)
    end

    # 🔴 Доти пін був `types.uniq == ["inspection"]` — і тримався БЕЗ фільтра:
    # єдиний свій запис і був інспекцією, а `other_record` (cleaning) прибирав
    # тенант-скоуп. Форма твердження тут ні до чого — доводить лише склад
    # фікстури, тож у неї додано СВІЙ запис, що мусить відпасти.
    it "filters by action_type" do
      own_cleaning = MaintenanceRecord.create!(
        maintainable: own_tree, user: forester, action_type: :cleaning,
        performed_at: 90.minutes.ago, notes: "Cleaned the enclosure and sensor window."
      )

      get "/maintenance_records", params: { action_type: "inspection" },
                                         headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      ids = response.parsed_body["data"].map { |r| r["id"] }
      expect(ids).to include(own_record.id)
      expect(ids).not_to include(own_cleaning.id)
    end

    it "filters by hardware_verified" do
      own_record.update!(hardware_verified: true)
      unverified = MaintenanceRecord.create!(
        maintainable: own_tree, user: forester, action_type: :inspection,
        performed_at: 30.minutes.ago, notes: "Inspection still awaiting hardware verification."
      )

      get "/maintenance_records", params: { verified: "1" },
                                         headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      ids = response.parsed_body["data"].map { |r| r["id"] }
      expect(ids).to include(own_record.id)
      expect(ids).not_to include(unverified.id)
    end

    # Пара «лишається ⊥ відпадає», і обидва записи СВОЇ: `other_record` живе в
    # чужій організації, тож його прибирає тенант-скоуп, а не фільтр — ним
    # фільтр не доведеш (`04_06 §B.2` BP 21).
    it "filters by maintainable_type and maintainable_id" do
      sibling_tree = create(:tree, cluster: own_cluster)
      sibling_record = MaintenanceRecord.create!(
        maintainable: sibling_tree, user: forester, action_type: :inspection,
        performed_at: 1.hour.ago, notes: "Inspection of the neighbouring node completed."
      )

      get "/maintenance_records",
          params: { maintainable_type: "Tree", maintainable_id: own_tree.id },
          headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      ids = response.parsed_body["data"].map { |r| r["id"] }
      expect(ids).to include(own_record.id)
      expect(ids).not_to include(sibling_record.id)
    end

    # [ARCH.92] Сюїта сліпа до зони ЗА ПОБУДОВОЮ: усі фікстури йдуть через
    # `.iso8601`, тобто ЗАВЖДИ несуть `Z`, а браузер шле рядок без суфікса.
    # 🔴 Зсуваємо зону ЗАСТОСУНКУ, не процесу — на CI процес уже UTC, тож пін на
    # ній був би зеленим там і не доводив би нічого.
    it "reads a zone-less filter bound in the APPLICATION zone" do
      # Арифметика тут несуча, бо саме вона робить пін здатним упасти.
      # Зона застосунку Tokyo = UTC+9, тож межа "10:00" означає 01:00 UTC;
      # зона ПРОЦЕСУ (UTC на CI, EEST локально) дала б 10:00 / 07:00 UTC.
      # Запис о 05:00 UTC лежить МІЖ цими прочитаннями: під зоною застосунку
      # він у діапазоні, під зоною процесу — випадає.
      record = MaintenanceRecord.create!(
        maintainable: own_tree, user: forester, action_type: :inspection,
        performed_at: Time.utc(2026, 5, 23, 5, 0, 0),
        notes: "Inspection at 05:00 UTC — between the two readings of the bound."
      )

      Time.use_zone("Asia/Tokyo") do
        get "/maintenance_records",
            params: { from: "2026-05-23T10:00:00", to: "2026-05-24T00:00:00" },
            headers: headers, as: :json

        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["data"].map { |r| r["id"] }).to include(record.id)
      end
    end

    it "accepts a date-only filter bound" do
      # `Time.iso8601` кидав на `2026-05-23` → 400, тобто фільтр за ДНЕМ не працював
      # ніколи, попри те що коментар методу обіцяв протилежне.
      get "/maintenance_records",
          params: { from: 2.days.ago.strftime("%Y-%m-%d") },
          headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["data"].map { |r| r["id"] }).to include(own_record.id)
    end

    it "filters by date range (from/to)" do
      stale_record = MaintenanceRecord.create!(
        maintainable: own_tree, user: forester, action_type: :inspection,
        performed_at: 10.days.ago, notes: "Older inspection well outside the window."
      )

      get "/maintenance_records",
          params: { from: 2.days.ago.iso8601, to: Time.current.iso8601 },
          headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      ids = response.parsed_body["data"].map { |r| r["id"] }
      expect(ids).to include(own_record.id)
      expect(ids).not_to include(stale_record.id)
    end

    # =========================================================================
    # ISO8601 DATE GUARD: an unparseable date used to surface as
    # PG::InvalidDatetimeFormat (HTTP 500). Now it fails fast with 400.
    # =========================================================================
    it "rejects malformed `from` date with 400" do
      get "/maintenance_records",
          params: { from: "yesterday" }, headers: headers, as: :json
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to include("yesterday")
    end

    it "rejects malformed `to` date with 400" do
      get "/maintenance_records",
          params: { to: "next-tuesday" }, headers: headers, as: :json
      expect(response).to have_http_status(:bad_request)
      expect(response.parsed_body["error"]).to include("next-tuesday")
    end
  end

  # [E.20] Тривогу закриває воркер, уже після відповіді, а двох родів він не закриває: тиші папір не спростовує, пожежі,
  # пізнішої за візит, робота не гасила. Хто прочитав «екосистему оновлено», на сторінку тривоги вже не піде, тож кожен
  # приклад звіряє слова з тим, що воркер справді зробив.
  describe "a record that does not close its alert" do
    def attributes(target, alert, **overrides)
      { maintainable_type: target.class.name, maintainable_id: target.id, ews_alert_id: alert.id, action_type: "inspection",
        performed_at: 1.hour.ago.iso8601, notes: "The unit is dead, a new one is on its way.", **overrides }
    end

    def answer_and_outcome(target, alert, **overrides)
      post "/maintenance_records", params: { maintenance_record: attributes(target, alert, **overrides) },
                                   headers: idempotent(headers), as: :json
      EcosystemHealingWorker.new.perform(response.parsed_body.dig("record", "id"))
      [ response.parsed_body["message"], alert.reload.status ]
    end

    let(:silent_tree) { create(:tree, cluster: own_cluster, last_seen_at: 30.hours.ago) }
    let(:summons) do
      EwsAlert.escalate_field_audit!(cluster: own_cluster, tree: silent_tree, message_key: TreeStalenessSweepWorker::SILENCE_MESSAGE_KEY)
    end

    it "says that the summons about a silent tree stays open" do
      expect(answer_and_outcome(silent_tree, summons))
        .to match([ /\AHealing record committed\. The alert stays open: the unit is still silent/, "active" ])
    end

    it "says the same about a silent Queen" do
      queen = create(:gateway, cluster: own_cluster, state: :faulty, last_seen_at: 2.days.ago)
      alert = create(:ews_alert, cluster: own_cluster, tree: nil, severity: :critical, alert_type: :queen_offline,
                                 message_key: "queen_silent", message_params: { uid: queen.uid })

      expect(answer_and_outcome(queen, alert)).to match([ /stays open: the unit is still silent/, "active" ])
    end

    it "says that a fire received after the visit is open" do
      fire = create(:ews_alert, :fire, cluster: own_cluster, tree: own_tree)

      expect(answer_and_outcome(own_tree, fire)).to match([ /The alert is open: the fire was received after this visit/, "active" ])
    end

    it "keeps the usual words when the record does settle it — the tree leaves the fleet, or the alert is about something else" do
      drought = create(:ews_alert, :drought, cluster: own_cluster, tree: silent_tree)

      expect(answer_and_outcome(silent_tree, drought)).to eq([ "Healing record committed. Ecosystem updated.", "resolved" ])
      expect(answer_and_outcome(silent_tree, summons, action_type: "decommissioning"))
        .to eq([ "Healing record committed. Ecosystem updated.", "resolved" ])
    end

    it "keeps them for an alert that a person has already closed, though the tree is still silent" do
      summons.resolve!(user: forester)

      expect(answer_and_outcome(silent_tree, summons)).to eq([ "Healing record committed. Ecosystem updated.", "resolved" ])
    end

    it "says it to the browser, and on an edit that names the alert" do
      sign_in_via_form(forester, password: "password12345")
      post "/maintenance_records", params: { maintenance_record: attributes(silent_tree, summons) }, headers: { "Accept" => "text/html" }
      expect(flash[:success]).to include("The alert stays open")

      record = create(:maintenance_record, user: forester, maintainable: silent_tree, action_type: :inspection)
      patch "/maintenance_records/#{record.id}", params: { maintenance_record: { ews_alert_id: summons.id } }, headers: headers, as: :json
      expect(response.parsed_body["message"]).to match(/\ARecord updated\. The alert stays open/)
    end

    # Перша відповідь загубилась — іншої звістки про лишену тривогу лісник не дістане.
    it "says it again when the same form comes twice" do
      same_form = idempotent(headers)
      2.times { post "/maintenance_records", params: { maintenance_record: attributes(silent_tree, summons) }, headers: same_form, as: :json }

      expect(response.parsed_body["message"]).to match(/\AThis form has already been submitted.+ The alert stays open: the unit is still silent/)
    end

    # Запис тривогу закрив, а правка забрала підставу: воркер відкриває її знову. Він буває й швидшим за відповідь, тож
    # слова мусять бути ті самі в обох порядках.
    { "later than" => false, "quicker than" => true }.each do |order, quicker|
      describe "an edit that takes the closing back, the worker being #{order} the answer" do
        let!(:fire) { create(:ews_alert, :fire, cluster: own_cluster, tree: own_tree, created_at: 3.hours.ago) }
        let!(:record) do
          create(:maintenance_record, user: forester, maintainable: own_tree, ews_alert: fire, action_type: :inspection, performed_at: 1.hour.ago)
            .tap { |filed| EcosystemHealingWorker.new.perform(filed.id) }
        end

        before do
          allow(EcosystemHealingWorker).to receive(:perform_async) { |id| EcosystemHealingWorker.new.perform(id) } if quicker
        end

        def correct(**attributes)
          patch "/maintenance_records/#{record.id}", params: { maintenance_record: attributes }, headers: headers, as: :json
          EcosystemHealingWorker.new.perform(record.id)
          [ response.parsed_body["message"], fire.reload.status ]
        end

        def updated(tail) = "Record updated. #{I18n.t("flash.maintenance.#{tail}")}"

        it "names the fire once the visit turns out to be older" do
          expect(correct(performed_at: 1.day.ago.iso8601)).to eq([ updated("alert_left_open.later_fire"), "active" ])
        end

        # Ціль міняється — і тривогу читає ще валідація, до збереження.
        it "names it also when the edit moves the record to another unit" do
          queen = create(:gateway, cluster: own_cluster)

          expect(correct(performed_at: 1.day.ago.iso8601, maintainable_type: "Gateway", maintainable_id: queen.id))
            .to eq([ updated("alert_left_open.later_fire"), "active" ])
        end

        it "names the alert that the record no longer names" do
          overheat = create(:ews_alert, cluster: own_cluster, tree: own_tree, alert_type: :hardware_fault)

          expect(correct(ews_alert_id: overheat.id)).to eq([ updated("alert_reopened"), "active" ])
          expect(overheat.reload.status).to eq("resolved")
        end

        it "adds nothing while the reason stands, or when a newer alert already says the same" do
          expect(correct(performed_at: 2.hours.ago.iso8601)).to eq([ "Record updated.", "resolved" ])

          create(:ews_alert, :fire, cluster: own_cluster, tree: own_tree)
          expect(correct(performed_at: 1.day.ago.iso8601)).to eq([ "Record updated.", "resolved" ])
        end
      end
    end
  end

  # [ARCH.91] `system_generated` звільняє запис від Evidence Protocol, тож воно
  # є ознакою ПРОВЕНАНСУ, а не полем форми: щойно воно потрапить у permit-список,
  # будь-який лісник зніме з себе вимогу фотодоказів одним ключем у payload'і.
  describe "POST /maintenance_records (Evidence Protocol не обходиться payload'ом)" do
    # [E.20] `create` вимагає від Bearer-клієнта `Idempotency-Key` (400 без нього), тож
    # приклади нижче мусять його нести — інакше вони перестають доводити те, що
    # заявлено їхніми іменами, і мовчки стають тестами на 400.
    let(:idem_headers) { idempotent(headers) }

    let(:params) do
      {
        maintenance_record: {
          maintainable_type: "Tree", maintainable_id: own_tree.id,
          action_type: "installation", performed_at: 1.hour.ago.iso8601,
          notes: "Installed new titanium anchor and LoRa sensor unit on node.",
          system_generated: true
        }
      }
    end

    it "ignores a client-supplied system_generated and still demands photos" do
      expect { post "/maintenance_records", params: params, headers: idem_headers, as: :json }
        .not_to change(MaintenanceRecord, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"].join).to include("required for 'repair' and 'installation'")
    end

    it "persists an installation record as forester-authored, never system-generated" do
      params[:maintenance_record][:action_type] = "inspection"
      post "/maintenance_records", params: params, headers: idem_headers, as: :json

      expect(response).to have_http_status(:created).or have_http_status(:ok)
      expect(MaintenanceRecord.order(:id).last.system_generated).to be false
    end

    # 🔴 [UI.7] Дзеркало гарда вище на сусідній осі: `hardware_verified` — це
    # вердикт ЗАЛІЗА (вузол вийшов в ефір ПІСЛЯ `performed_at`), а не поле автора.
    # Доти ключ стояв у `permit`, тож той самий технік проставляв його і payload'ом,
    # і чекбоксом у формі редагування — предикат `hardware_pulse_confirmed?` стеріг
    # ОДНІ двері з трьох. Пін навмисно REQUEST-рівня: компонентні приклади форми
    # лишаються зеленими й тоді, коли ключ повернуть у `permit`, бо вони міряють
    # розмітку, а не параметри. `permit` спільний для `create` і `update`, тож
    # цей приклад покриває обидва шляхи.
    it "ignores a client-supplied hardware_verified" do
      params[:maintenance_record].delete(:system_generated)
      params[:maintenance_record][:action_type] = "inspection"
      params[:maintenance_record][:hardware_verified] = true

      post "/maintenance_records", params: params, headers: idem_headers, as: :json

      expect(response).to have_http_status(:created).or have_http_status(:ok)
      expect(MaintenanceRecord.order(:id).last.hardware_verified).to be false
    end

    # =========================================================================
    # [UI.18 HARD-gate] Ідемпотентність — передумова offline-черги польового клієнта.
    # Небезпека, заради якої це існує, не «подвійний клік»: клієнт повторює запит,
    # чия ВІДПОВІДЬ загубилась, хоча сервер його вже виконав, — і в журналі ДВА
    # записи про те саме втручання. Браузерна половина — «pressed twice» нижче.
    # =========================================================================
    context "with idempotency key" do
      let(:valid_params) do
        {
          maintenance_record: {
            maintainable_type: "Tree", maintainable_id: own_tree.id,
            action_type: "inspection", performed_at: 1.hour.ago.iso8601,
            notes: "Routine inspection of the node completed successfully."
          }
        }
      end

      it "returns 400 when Idempotency-Key is missing for a JSON request" do
        expect { post "/maintenance_records", params: valid_params, headers: headers, as: :json }
          .not_to change(MaintenanceRecord, :count)

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["error"]).to include("Idempotency-Key")
      end

      # Ні `Accept`, ні тіло клієнта не видають: `*/*` — дефолт curl і fetch, запит axios чи зовсім без
      # `Accept` Rails читає як HTML, а фото їдуть multipart-ом — точнісінько як із форми дашборда.
      { "JSON under */*" => [ :json, "*/*" ],
        "JSON under axios defaults" => [ :json, "application/json, text/plain, */*" ],
        "a multipart form with a photo under */*" => [ :multipart, "*/*" ],
        "a multipart form with a photo under axios defaults" => [ :multipart, "application/json, text/plain, */*" ],
        "a multipart form with a photo and no Accept" => [ :multipart, nil ] }.each do |name, (body, accept)|
        it "demands it from a client that sends #{name}" do
          photo = Rack::Test::UploadedFile.new(StringIO.new("field photo"), "image/jpeg", original_filename: "field.jpg")
          sent = headers.merge("Accept" => accept)
          params = valid_params.deep_merge(maintenance_record: { photos: [ photo ] })
          params, sent = valid_params.to_json, sent.merge("Content-Type" => "application/json") if body == :json

          expect { post "/maintenance_records", params: params, headers: sent }.not_to change(MaintenanceRecord, :count)
          expect(response).to have_http_status(:bad_request)
        end
      end

      # 🔴 Ліхтар периметра: гард НАВМИСНО не накриває дашборд — він ходить сесією, його форма
      # заголовка слати не може, а ключ везе прихованим полем. Без цього прикладу виняток
      # був би недоведеним, і наступний прохід «уніфікував» би гард на всіх, зламавши
      # живу сторінку.
      it "does NOT demand the key from the dashboard, which comes with a session" do
        sign_in_via_form(forester, password: "password12345")

        expect {
          post "/maintenance_records", params: valid_params, headers: { "Accept" => "text/html" }
        }.to change(MaintenanceRecord, :count).by(1)

        expect(response).to have_http_status(:see_other).or have_http_status(:found)
      end

      it "answers a repeat with the record already filed and creates NO second one" do
        key = SecureRandom.uuid

        expect {
          post "/maintenance_records", params: valid_params,
               headers: idempotent(headers, key: key), as: :json
        }.to change(MaintenanceRecord, :count).by(1)

        expect(response).to have_http_status(:created)
        first_id = response.parsed_body["record"]["id"]

        expect {
          post "/maintenance_records", params: valid_params,
               headers: idempotent(headers, key: key), as: :json
        }.not_to change(MaintenanceRecord, :count)

        # 200, а НЕ 201: цим запитом не створено нічого. І не 202 (як у сиблінга
        # `actuators#execute`) — там наказ виконується асинхронно, тут робота вже
        # завершена, тож «Accepted» брехало б про стан.
        expect(response).to have_http_status(:ok)
        expect(response.parsed_body["record"]["id"]).to eq(first_id)
      end

      # 🔴 Найімовірніший повтор: фото ще вантажаться, а звʼязок уже впав. Ключ, який памʼятали лише після
      # відповіді, тут нічого не знав. Повтор закомічується першим, а перше подання приходить на зайняте.
      it "files one record when the repeat lands while the first is still uploading" do
        key = SecureRandom.uuid
        submit = lambda do |client|
          client.post "/maintenance_records", params: valid_params, headers: idempotent(headers, key: key), as: :json
          client.response
        end
        repeat = nil
        uploading = true
        allow_any_instance_of(MaintenanceRecord).to receive(:save_with_evidence).and_wrap_original do |save|
          if uploading
            uploading = false
            repeat = submit.call(open_session)
          end
          save.call
        end

        first = nil
        expect { first = submit.call(self) }.to change(MaintenanceRecord, :count).by(1)

        expect(repeat).to have_http_status(:created)
        expect(first).to have_http_status(:ok)
        expect(first.parsed_body["record"]["id"]).to eq(repeat.parsed_body["record"]["id"])
      end

      # Телефон без мережі довше за добу повторює те, що насправді виконалось.
      it "still knows the key two days later" do
        key = SecureRandom.uuid
        post "/maintenance_records", params: valid_params, headers: idempotent(headers, key: key), as: :json
        travel 2.days do
          expect {
            post "/maintenance_records", params: valid_params, headers: idempotent(headers, key: key), as: :json
          }.not_to change(MaintenanceRecord, :count)
        end
        expect(response).to have_http_status(:ok)
      end

      it "keeps a rejected submission retryable under the same key" do
        key = SecureRandom.uuid
        post "/maintenance_records", params: valid_params.deep_merge(maintenance_record: { notes: "" }),
             headers: idempotent(headers, key: key), as: :json
        expect(response).to have_http_status(:unprocessable_content)
        post "/maintenance_records", params: valid_params, headers: idempotent(headers, key: key), as: :json

        expect(response).to have_http_status(:created)
      end

      it "takes the same key of another forester for another submission" do
        key = SecureRandom.uuid
        colleague = create(:user, :forester, organization: organization)
        post "/maintenance_records", params: valid_params, headers: idempotent(headers, key: key), as: :json
        post "/maintenance_records", params: valid_params, as: :json, headers: idempotent(
          { "Authorization" => "Bearer #{colleague.generate_token_for(:api_access)}" }, key: key
        )

        expect(response).to have_http_status(:created)
        expect(MaintenanceRecord.last.user).to eq(colleague)
      end

      it "creates separate records for different keys" do
        expect {
          post "/maintenance_records", params: valid_params,
               headers: idempotent(headers), as: :json
          post "/maintenance_records", params: valid_params,
               headers: idempotent(headers), as: :json
        }.to change(MaintenanceRecord, :count).by(2)
      end
    end
  end

  # 🔴 Відповідь загубилась, кнопка знову жива, лісник тисне вдруге — і журнал казав про два візити, а
  # видалити зайвий нічим. Поля беруться з HTML форми: ключ мусить народитись у ній, а не в прикладі.
  describe "the browser form pressed twice" do
    let(:html_headers) { { "Accept" => "text/html" } }
    let(:form) do
      get "/maintenance_records/new", headers: html_headers
      opened_form(response.body)
    end

    def opened_form(html)
      Nokogiri::HTML5(html).at_css("form:has(input[type=file])").css("input[type=hidden][name]")
                           .to_h { |field| [ field["name"], field["value"] ] }
    end

    def photo = Rack::Test::UploadedFile.new(StringIO.new("field photo"), "image/jpeg", original_filename: "field.jpg")

    def press(form, **typed)
      visit = { maintainable_type: "Tree", maintainable_id: own_tree.id, action_type: "repair",
                performed_at: 1.hour.ago.iso8601, notes: "Sensor pod reseated after the storm.", photos: [ photo ], **typed }
      post "/maintenance_records", headers: html_headers, params: form.except("maintenance_record[photos][]").merge(maintenance_record: visit)
    end

    before { sign_in_via_form(forester, password: "password12345") }

    it "files one visit, uploads its photo once and shows the record already filed" do
      allow(ActiveStorage::Blob.service).to receive(:upload).and_call_original

      expect {
        press(form)
        press(form)
      }.to change(MaintenanceRecord, :count).by(1)

      expect(response).to redirect_to("/maintenance_records/#{MaintenanceRecord.last.id}")
      expect(flash[:success]).to eq(I18n.t("flash.maintenance.already_filed"))
      expect(ActiveStorage::Blob.service).to have_received(:upload).once
    end

    # Перше натискання могло ще вантажити фото, коли друге відхилили: новий ключ у поверненій формі
    # робив би третє натискання іншим поданням.
    it "gets its own key back with a rejection" do
      press(form, notes: "")

      expect(response).to have_http_status(:unprocessable_content)
      expect(opened_form(response.body)["submission_key"]).to eq(form["submission_key"])
    end

    it "files another visit from another form" do
      press(form)
      get "/maintenance_records/new", headers: html_headers

      expect { press(opened_form(response.body)) }.to change(MaintenanceRecord, :count).by(1)
    end
  end

  # 🔴 Redis відмовив у мить подання: рядок уже закомічено, тож 500 означав би другий запис про ту
  # саму роботу. З фото черг дві — зцілення ставимо ми, аналіз і дзеркало кадру ставить гем.
  #
  # Сервіс — Mirror, як у production (`production_mirror`), а не Disk сюїти: він кладе файл в основне
  # сховище й тут же ставить джобу дзеркала, тож мовчання Redis прилітає ще з ВАНТАЖЕННЯ, до рядка.
  describe "a queue outage does not hide a saved record from the forester" do
    let(:html_headers) { { "Accept" => "text/html" } }

    def photo(name = "f.jpg", bytes = "field photo")
      Rack::Test::UploadedFile.new(StringIO.new(bytes), "image/jpeg", original_filename: name)
    end

    before do
      sign_in_via_form(forester, password: "password12345")
      disk = ActiveStorage::Blob.service
      mirror = ActiveStorage::Service::MirrorService.new(primary: disk, mirrors: [ disk ])
      allow_any_instance_of(ActiveStorage::Blob).to receive(:service).and_return(mirror)
      [ ActiveStorage::MirrorJob, ActiveStorage::AnalyzeJob ].each do |job|
        allow(job).to receive(:perform_later).and_raise(RedisClient::CannotConnectError)
      end
      allow(EcosystemHealingWorker).to receive(:perform_async).and_raise(RedisClient::CannotConnectError)
    end

    it "answers a submitted repair with its page, one record and the healing mark" do
      expect {
        post "/maintenance_records", headers: html_headers, params: {
          maintenance_record: { maintainable_type: "Tree", maintainable_id: own_tree.id, action_type: "repair",
                                performed_at: 1.hour.ago.iso8601, notes: "Sensor pod reseated after the storm.",
                                photos: [ photo("before.jpg", "before"), photo("after.jpg", "after") ] }
        }
      }.to change(MaintenanceRecord, :count).by(1)

      record = MaintenanceRecord.last
      expect(response).to redirect_to("/maintenance_records/#{record.id}")
      expect(record.photos.blobs.map(&:download)).to contain_exactly("before", "after")
      expect(record.healing_pending).to be(true)
    end

    # Дзеркало: рядка ще немає — «збережено» було б брехнею, і лісник мусить подати вдруге.
    it "does not claim success when nothing was written yet" do
      allow_any_instance_of(MaintenanceRecord).to receive(:save_with_evidence).and_raise(RedisClient::CannotConnectError)

      post "/maintenance_records", headers: html_headers, params: {
        maintenance_record: { maintainable_type: "Tree", maintainable_id: own_tree.id, action_type: "inspection",
                              performed_at: 1.hour.ago.iso8601, notes: "Sensor pod reseated after the storm." }
      }

      expect(response).to have_http_status(:internal_server_error)
      expect(MaintenanceRecord.count).to eq(0)
    end

    it "answers an edit the same way" do
      record = create(:maintenance_record, user: forester, maintainable: own_tree)

      patch "/maintenance_records/#{record.id}", headers: html_headers,
            params: { maintenance_record: { notes: "Reworded with the photo attached.", photos: [ photo ] } }

      expect(response).to redirect_to("/maintenance_records/#{record.id}")
      expect(record.reload.notes).to eq("Reworded with the photo attached.")
    end
  end

  # 🔴 Гем вантажить файл ПІСЛЯ коміту рядка, тож збій сховища лишав «Ремонт» із вкладенням без файлу:
  # вимогу фото виконано, замок доказу не дає прибрати порожнечу, а лісник бачить 500 і подає вдруге.
  describe "the photo reaches the storage before the record exists" do
    let(:html_headers) { { "Accept" => "text/html" } }
    let(:service) { ActiveStorage::Blob.service }
    let(:repair) do
      { maintainable_type: "Tree", maintainable_id: own_tree.id, action_type: "repair",
        performed_at: 1.hour.ago.iso8601, notes: "Sensor pod reseated after the storm." }
    end

    def photo(content_type: "image/jpeg")
      Rack::Test::UploadedFile.new(StringIO.new("field photo"), content_type, original_filename: "field.jpg")
    end

    def submit(attributes)
      post "/maintenance_records", params: { maintenance_record: attributes }, headers: html_headers
    end

    before { sign_in_via_form(forester, password: "password12345") }

    it "files no record when the storage is down, and says why" do
      allow(service).to receive(:upload).and_raise(Errno::ECONNREFUSED)

      expect { submit(repair.merge(photos: [ photo ])) }.not_to change(MaintenanceRecord, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(ERB::Util.html_escape(
        I18n.t("activerecord.errors.models.maintenance_record.attributes.photos.storage_unavailable")
      ))
      expect(EcosystemHealingWorker).not_to have_received(:perform_async)
    end

    it "keeps an edited record as it was when the storage is down" do
      record = create(:maintenance_record, user: forester, maintainable: own_tree)
      allow(service).to receive(:upload).and_raise(Errno::ECONNREFUSED)

      patch "/maintenance_records/#{record.id}", headers: html_headers,
            params: { maintenance_record: { notes: "Reworded with the photo attached.", photos: [ photo ] } }

      expect(response).to have_http_status(:unprocessable_content)
      expect(record.reload.photos).to be_empty
      expect(record.notes).not_to eq("Reworded with the photo attached.")
    end

    it "uploads a filed photo once and can read it back" do
      allow(service).to receive(:upload).and_call_original

      submit(repair.merge(photos: [ photo ]))

      expect(service).to have_received(:upload).once
      expect(MaintenanceRecord.last.photos.first.download).to eq("field photo")
    end

    # Штрихкод у «Вартості деталей»: валідації його пропускали, фото вже лежали у сховищі, а INSERT падав —
    # лісник бачив «збій ядра», і нотатки з візиту зникали.
    it "gives the form back when a number does not fit, with everything typed and nothing uploaded" do
      allow(service).to receive(:upload).and_call_original

      expect { submit(repair.merge(photos: [ photo ], parts_cost: "4820012345678")) }.not_to change(MaintenanceRecord, :count)

      expect(response).to have_http_status(:unprocessable_content)
      page = Nokogiri::HTML5(response.body)
      expect(page.at_css("input[name='maintenance_record[parts_cost]']")["aria-invalid"]).to eq("true")
      expect(page.at_css("textarea[name='maintenance_record[notes]']").text).to include(repair[:notes])
      expect(service).not_to have_received(:upload)
    end

    # Порядок несучий: валідації — ПЕРЕД сховищем, інакше туди писали б неперевірені файли [SEC.27].
    it "sends nothing to the storage from a record that does not validate" do
      allow(service).to receive(:upload).and_call_original

      submit(repair.merge(photos: [ photo(content_type: "application/pdf") ]))

      expect(response).to have_http_status(:unprocessable_content)
      expect(service).not_to have_received(:upload)
    end
  end

  describe "PATCH /maintenance_records/:id/verify" do
    # Запис подано в мить візиту: пульс звіряють і з часом роботи, і з часом подання.
    def file_visit(user, notes)
      travel_to(3.hours.ago) do
        MaintenanceRecord.create!(maintainable: own_tree, user: user, action_type: :inspection,
                                  performed_at: Time.current, notes: notes)
      end
    end

    let(:record) { file_visit(forester, "Checking all sensor connectors for corrosion damage.") }

    it "marks the record as hardware_verified when the unit pulsed AFTER the maintenance" do
      # [UI.7] Пульс ПІСЛЯ performed_at — єдиний канал, якого технік не контролює.
      own_tree.update!(last_seen_at: 10.minutes.ago)
      patch "/maintenance_records/#{record.id}/verify",
            headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["hardware_verified"]).to be true
      expect(record.reload.hardware_verified).to be true
    end

    # [UI.7, ⚖️ 2026-08-20] Доти verify був БЕЗУМОВНИЙ — самоатестація другим
    # кліком того самого актора, що вписує GPS руками. Пара нижче — обидві
    # половини guard-гілки; пін на НАСЛІДОК (прапорець не мутував), не лише на
    # статус, і на ТОЧНИЙ ключ `error` (контракт §25a: рядок = guard-гілка).
    it "refuses verification when the unit never pulsed after the maintenance" do
      own_tree.update!(last_seen_at: 4.hours.ago)
      patch "/maintenance_records/#{record.id}/verify",
            headers: headers, as: :json
      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body).to have_key("error")
      expect(response.parsed_body).not_to have_key("errors")
      expect(record.reload.hardware_verified).to be false
    end

    # Час виправили, поки звірка вже тримала старий: пульс, що підтверджував учорашню роботу, про
    # сьогоднішню не каже нічого — а позначка поверталась на щойно виправлений запис.
    it "judges the moment that is in the record now, not the one it had read" do
      own_tree.update!(last_seen_at: 10.minutes.ago)
      allow_any_instance_of(described_class).to receive(:authorize_record_mutation!) do
        Prosopite.pause { MaintenanceRecord.find(record.id).update!(performed_at: 1.minute.ago) }
      end

      patch "/maintenance_records/#{record.id}/verify", headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(record.reload.hardware_verified).to be false
    end

    # 🔴 Останній кадр вузла — до ремонту, а в записі стоїть учора: технік сам переставив поріг, за яким
    # його звіряють, і мертвий вузол діставав «залізо підтвердило».
    it "refuses a dead unit whose visit was dated a day back" do
      own_tree.update!(last_seen_at: 40.minutes.ago)
      post "/maintenance_records", headers: idempotent(headers), as: :json, params: {
        maintenance_record: { maintainable_type: "Tree", maintainable_id: own_tree.id, action_type: "inspection",
                              performed_at: 1.day.ago.iso8601, notes: "Radio module replaced on the node." }
      }
      filed = MaintenanceRecord.find(response.parsed_body["record"]["id"])

      patch "/maintenance_records/#{filed.id}/verify", headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(filed.reload.hardware_verified).to be false
    end

    it "refuses verification over HTML with the reason in the error flash" do
      own_tree.update!(last_seen_at: nil)
      patch "/maintenance_records/#{record.id}/verify",
            headers: headers.except("Accept").merge("Accept" => "text/html")
      expect(response).to redirect_to(maintenance_record_path(record))
      expect(flash[:error]).to eq(I18n.t("flash.maintenance.hardware_pulse_missing", minutes: 65))
      expect(record.reload.hardware_verified).to be false
    end

    it "returns 404 for a record outside the user's organization" do
      other_user = create(:user, :forester, organization: other_organization)
      other_record = MaintenanceRecord.create!(
        maintainable: other_tree,
        user: other_user,
        action_type: :inspection,
        performed_at: 1.hour.ago,
        notes: "External inspection outside the organization boundary."
      )

      patch "/maintenance_records/#{other_record.id}/verify",
            headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end

    # =========================================================================
    # AUTHZ FIX: only the author OR admin+ may verify/update/edit a record.
    # Forester #2 within the same org used to slip through `authorize_forester!`.
    # =========================================================================
    it "forbids verifying another forester's record (same org)" do
      other_forester = create(:user, :forester, organization: organization)
      other_record = MaintenanceRecord.create!(
        maintainable: own_tree,
        user: other_forester,
        action_type: :inspection,
        performed_at: 1.hour.ago,
        notes: "Inspection authored by a different forester in the same org."
      )

      patch "/maintenance_records/#{other_record.id}/verify",
            headers: headers, as: :json
      expect(response).to have_http_status(:forbidden)
      expect(other_record.reload.hardware_verified).to be_falsey
    end

    # [SEC.25] Та сама відмова, але з БРАУЗЕРА. Доти `authorize_record_mutation!`
    # віддавав голий `render_forbidden` (JSON) незалежно від формату, тож форестер
    # діставав на дашборді JSON-блоб замість сторінки. Пін перевіряє САМЕ формат —
    # інакше він був би зеленим і на старій, зламаній поведінці.
    it "відмовляє в HTML-форматі сторінкою, а не JSON-блобом" do
      other_forester = create(:user, :forester, organization: organization)
      other_record = MaintenanceRecord.create!(
        maintainable: own_tree,
        user: other_forester,
        action_type: :inspection,
        performed_at: 1.hour.ago,
        notes: "Inspection authored by a different forester in the same org."
      )

      patch "/maintenance_records/#{other_record.id}/verify",
            headers: headers.merge("Accept" => "text/html")

      expect(response).to redirect_to(maintenance_records_path)
      expect(response.media_type).not_to eq("application/json")
      expect(other_record.reload.hardware_verified).to be_falsey
    end

    it "lets admins override and verify any record in their org" do
      other_record = file_visit(create(:user, :forester, organization: organization),
                                "Routine inspection that needs admin verification override.")

      admin = create(:user, :admin, organization: organization)
      admin_headers = { "Authorization" => "Bearer #{admin.generate_token_for(:api_access)}" }

      # [UI.7] Admin-override минає лише гард АВТОРСТВА — пульс-звірку не минає
      # ніхто: без ефіру після обслуговування «залізне підтвердження» лишилось
      # би самоатестацією, тільки вищої ролі.
      own_tree.update!(last_seen_at: 5.minutes.ago)
      patch "/maintenance_records/#{other_record.id}/verify",
            headers: admin_headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(other_record.reload.hardware_verified).to be true
    end
  end

  describe "DELETE /maintenance_records/:maintenance_record_id/photos/:id" do
    let(:record) do
      MaintenanceRecord.create!(
        maintainable: own_tree,
        user: forester,
        action_type: :inspection,
        performed_at: 1.hour.ago,
        notes: "Routine inspection of the node completed successfully."
      )
    end

    it "purges the photo and returns ok" do
      # Attach a test photo using Active Storage test service
      record.photos.attach(
        io: StringIO.new("fake-image-data"),
        filename: "evidence.jpg",
        content_type: "image/jpeg"
      )
      photo = record.photos.first

      delete "/maintenance_records/#{record.id}/photos/#{photo.id}",
             headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["message"]).to be_present
    end

    # Turbo кладе відповідь у фрейм галереї — він мусить бути і тоді, коли фото вже немає.
    it "lands on a page that still carries the gallery frame when the last photo is gone" do
      record.photos.attach(io: StringIO.new("fake-image-data"), filename: "evidence.jpg", content_type: "image/jpeg")
      html = headers.merge("Accept" => "text/html")

      delete "/maintenance_records/#{record.id}/photos/#{record.photos.first.id}", headers: html
      get response.location, headers: html

      frame = Nokogiri::HTML5(response.body).at_css("turbo-frame#maintenance_photos_#{record.id}")
      expect(frame.text).to include("0 Photos", "No Photos Attached")
    end

    it "returns 404 for a photo on another organization's record" do
      other_user = create(:user, :forester, organization: other_organization)
      other_record = MaintenanceRecord.create!(
        maintainable: other_tree,
        user: other_user,
        action_type: :inspection,
        performed_at: 1.hour.ago,
        notes: "Inspection in a different organizational forest sector."
      )

      delete "/maintenance_records/#{other_record.id}/photos/999",
             headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  # [UI.6] Єдиний приклад у дереві, що рендерить сторінку запису З ФОТО справжнім HTTP.
  # Доти галерея існувала лише в компонентних спеках, а ті `prepend`-ять модуль, який
  # ВИЗНАЧАЄ маршрут-хелпер кнопки видалення — тобто дописують застосунку метод, якого
  # в ньому немає. Через це `NoMethodError` на живому шляху лишався невидимим: спеки
  # перевіряли світ, у якому баг неможливий.
  describe "GET /maintenance_records/:id (HTML, запис із фотодоказом)" do
    let(:record) do
      MaintenanceRecord.create!(
        maintainable: own_tree,
        user: forester,
        action_type: :inspection,
        performed_at: 1.hour.ago,
        notes: "Routine inspection with photographic evidence attached."
      )
    end

    # 🔴 Пін на ПРОВОДКУ актора, і він мусить бути ПОЗИТИВНИЙ. Дефолт `current_user: nil`
    # fail-closed, тож забута проводка ховає кнопки від УСІХ — і негативний приклад
    # («чужому не видно») лишається зеленим на зламаному дроті. Компонентна спека теж
    # безсила: вона конструює компонент повз контролер, тобто проводки не бачить.
    it "проводить актора у сторінку: автор бачить свої мутаційні дії" do
      get "/maintenance_records/#{record.id}",
          headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      expect(response.body).to include(verify_maintenance_record_path(record))
      expect(response.body).to include(edit_maintenance_record_path(record))
    end

    # Найпідступніший сайт проводки: `editable:` тут окремий kwarg із дефолтом `false`,
    # тож без нього автор мовчки втрачав би кнопку видалення на сторінках 2+ після
    # «Load more» — fail-closed бив би саме по тому, хто має право.
    it "проводить право у Turbo-фрейм пагінації фото" do
      record.photos.attach(
        io: StringIO.new("fake-image-data"),
        filename: "evidence.jpg",
        content_type: "image/jpeg"
      )

      get "/maintenance_records/#{record.id}/photos",
          headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      expect(response.body).to match(%r{action="[^"]*/photos/})
    end

    # 🔴 Дзеркало позитивних пінів, і воно НЕ зайве — вони покривають рівно одну мутацію
    # (забутий kwarg), а не клас. Проводка НЕ ТОГО актора — `current_user: @record.user`
    # замість `current_user` — повністю відновлює вихідну вразливість і лишає обидва
    # позитивні приклади зеленими, бо ті дивляться очима автора. Так само `editable: true`
    # літералом у `photos` — рівно той літерал, який цей пакет викорінює з `show.rb`.
    # Тобто позитив стереже ДРІТ, негатив — те, що по дроту їде правильний актор.
    it "не пропонує мутаційних дій іншому форестеру тієї ж організації" do
      other_forester = create(:user, :forester, organization: organization)
      other_token = other_forester.generate_token_for(:api_access)
      record.photos.attach(
        io: StringIO.new("fake-image-data"),
        filename: "evidence.jpg",
        content_type: "image/jpeg"
      )

      get "/maintenance_records/#{record.id}",
          headers: { "Authorization" => "Bearer #{other_token}", "Accept" => "text/html" }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to include(verify_maintenance_record_path(record))
      expect(response.body).not_to include(edit_maintenance_record_path(record))
      expect(response.body).not_to match(%r{action="[^"]*/photos/})
    end

    it "не пропонує видалення у Turbo-фреймі пагінації іншому форестеру" do
      other_forester = create(:user, :forester, organization: organization)
      other_token = other_forester.generate_token_for(:api_access)
      record.photos.attach(
        io: StringIO.new("fake-image-data"),
        filename: "evidence.jpg",
        content_type: "image/jpeg"
      )

      get "/maintenance_records/#{record.id}/photos",
          headers: { "Authorization" => "Bearer #{other_token}", "Accept" => "text/html" }

      expect(response).to have_http_status(:ok)
      expect(response.body).not_to match(%r{action="[^"]*/photos/})
    end

    it "рендерить галерею доказів, а не падає на маршрут-хелпері" do
      record.photos.attach(
        io: StringIO.new("fake-image-data"),
        filename: "evidence.jpg",
        content_type: "image/jpeg"
      )

      get "/maintenance_records/#{record.id}",
          headers: { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
    end
  end

  context "with format.html responses" do
    let(:html_headers) { { "Accept" => "text/html" } }

    let!(:record) do
      MaintenanceRecord.create!(
        maintainable: own_tree,
        user: forester,
        action_type: :inspection,
        performed_at: 1.hour.ago,
        notes: "Routine inspection for HTML format test."
      )
    end

    before { sign_in_via_form(forester, password: "password12345") }

    it "renders HTML for index" do
      get "/maintenance_records", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end

    # [UI.7] Проводка контролера: сторінка знає про КОЖЕН фільтр, який він приймає, — і про
    # той, що кнопки не має.
    %w[action_type=inspection verified=1 pending_attestation=1 from=2026-05-23 to=2026-05-23
       maintainable_type=Tree&maintainable_id=1].each do |query|
      it "передає сторінці активний фільтр «#{query}»" do
        get "/maintenance_records?#{query}", headers: html_headers

        expect(response.body).to include(I18n.t("ui.filter_notice.filtered"))
      end
    end

    # Запит, напис і посилання читають один перелік: чого він не прийняв, те й не фільтрує.
    describe "фільтр, якого перелік не приймає" do
      let!(:cleaning) do
        create(:maintenance_record, maintainable: own_tree, user: forester, action_type: :cleaning,
                                    notes: "Cleaned the capsule window of the node.")
      end

      { "тип цілі без номера" => "maintainable_type=Gateway",
        "масив типів дії" => "action_type[]=inspection",
        "масив замість позначки" => "verified[]=1" }.each do |name, query|
        it "#{name} не звужує список і не каже, що звузив" do
          get "/maintenance_records?#{query}", headers: html_headers

          expect(response.body).to include("/maintenance_records/#{record.id}", "/maintenance_records/#{cleaning.id}")
          expect(response.body).not_to include(I18n.t("ui.filter_notice.filtered"))
        end
      end
    end

    it "повний журнал фільтра не заявляє" do
      get "/maintenance_records", headers: html_headers

      expect(response.body).not_to include(I18n.t("ui.filter_notice.filtered"))
    end

    # Одрук у номері тривоги доти міняв форму на «не знайдено в матриці лісу»: нотатки й
    # координати зникали. Чужа тривога мусить дати ДОСЛІВНО таку саму відповідь — інакше форма
    # каже, які номери існують у чужих організаціях.
    describe "номер тривоги, якої в організації немає" do
      let(:absent_id)   { foreign_id + 1000 }
      let(:foreign_id)  { create(:ews_alert, cluster: other_cluster, tree: other_tree).id }
      let(:field_error) { I18n.t("activerecord.errors.models.maintenance_record.attributes.ews_alert_id.not_found_in_organization") }

      def form_after(method, path, alert_id)
        public_send(method, path, headers: html_headers, params: {
          submission_key: "the same form",
          maintenance_record: {
            maintainable_type: "Tree", maintainable_id: own_tree.id, ews_alert_id: alert_id,
            action_type: "inspection", performed_at: "2026-05-23T10:00", latitude: "49.4285",
            notes: "Bark intact, sensor head reseated on the north side."
          }
        })
        expect(response).to have_http_status(:unprocessable_content)
        Nokogiri::HTML5(response.body)
      end

      it "повертає форму з усім введеним і поміткою біля поля" do
        page = nil
        expect { page = form_after(:post, "/maintenance_records", absent_id) }.not_to change(MaintenanceRecord, :count)

        field = page.at_css("input[name='maintenance_record[ews_alert_id]']")
        expect(field["value"]).to eq(absent_id.to_s)
        expect(page.at_css("##{field['aria-describedby']}").text).to include(field_error)
        expect(page.at_css("textarea[name='maintenance_record[notes]']").text).to include("Bark intact, sensor head reseated")
        expect(page.at_css("input[name='maintenance_record[latitude]']")["value"]).to eq("49.4285")
      end

      # Імʼя поля стає підметом повного речення («Тривога …»), тож українське «не знайдено»
      # з ним не узгоджувалось.
      it "називає помилку українською узгодженим реченням" do
        page = form_after(:post, "/maintenance_records?locale=uk", absent_id)

        expect(page.css("[role='alert']").text).to include("Тривога — номера немає серед тривог")
      end

      it "не відрізняє чужу тривогу від неіснуючої" do
        # Два окремі подання одним рядком детектор читає як N+1 — кожне шукає своє раз.
        absent, foreign = Prosopite.pause do
          [ absent_id, foreign_id ].map do |id|
            page = form_after(:post, "/maintenance_records", id)
            # Лише значення поля: заміна номера по всій сторінці зачепила б і «150.00» за номера 15.
            page.at_css("input[name='maintenance_record[ews_alert_id]']")["value"] = "N"
            page.at_css("main").to_html
          end
        end

        expect(foreign).to eq(absent)
      end

      it "тримає ту саму відповідь і в правці, а запису не міняє" do
        page = form_after(:patch, "/maintenance_records/#{record.id}", absent_id)

        expect(page.text).to include(field_error)
        expect(record.reload).to have_attributes(ews_alert_id: nil, notes: "Routine inspection for HTML format test.")
      end
    end

    # Порожнє місце виконавця читалося б як «ніхто». Свого без імені впізнають за адресою, а чужого (super_admin, що
    # перемкнувся) і стертого за GDPR сторінки звуть невідомим: чужої адреси клієнт бачити не мусить (скіл `backend` #27).
    describe "технік без імені в журналі й на сторінці запису" do
      let(:unknown) { I18n.t("trees.chronicle.templates.maintenance.unknown_technician") }

      def technician_as_shown(author)
        record.update_columns(user_id: author.id)
        get "/maintenance_records", headers: html_headers
        journal = Nokogiri::HTML5(response.body).at_css("tbody tr td").text
        get "/maintenance_records/#{record.id}", headers: html_headers
        label = I18n.t("maintenance.show.metadata.technician")
        [ journal, Nokogiri::HTML5(response.body).at_xpath("//span[. = '#{label}:']/following-sibling::span").text ]
      end

      it "свій — за адресою" do
        colleague = create(:user, :forester, organization: organization, first_name: nil, last_name: nil)

        expect(technician_as_shown(colleague)).to eq([ colleague.email_address ] * 2)
      end

      it "чужий — «Невідомий», а не його адреса" do
        outsider = create(:user, :super_admin, organization: other_organization, first_name: nil, last_name: nil)

        expect(technician_as_shown(outsider)).to eq([ unknown ] * 2)
      end

      it "стертий за GDPR — «Невідомий», а не порожнеча" do
        erased = create(:user, :forester, organization: organization)
        Gdpr::AnonymizeUserService.call(erased)

        expect(technician_as_shown(erased)).to eq([ unknown ] * 2)
      end
    end

    it "renders HTML for show" do
      get "/maintenance_records/#{record.id}", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end

    # Номера рядка бази лісникові не друкує жоден екран, а сусіднє число мовчки ставило роботу сусідньому дереву —
    # і «Демонтаж» знімав би з флоту не те. Чужий номер мусить дати дослівно ту саму відповідь, що й неіснуючий.
    describe "ціль названо номером пристрою" do
      def submit(identifier, method: :post, path: "/maintenance_records")
        public_send(method, path, headers: html_headers, params: {
          submission_key: "the form with #{identifier}",
          maintenance_record: {
            maintainable_identifier: identifier, action_type: "inspection", performed_at: "2026-05-23T10:00",
            notes: "Bark intact, sensor head reseated on the north side."
          }
        })
        Nokogiri::HTML5(response.body)
      end

      def target_field(page) = page.at_css("input[name='maintenance_record[maintainable_identifier]']")

      it "кладе запис на дерево з цим DID і на шлюз із цим UID, хоч як номер набрано" do
        gateway = create(:gateway, cluster: own_cluster)

        targets = Prosopite.pause do
          [ " #{own_tree.did.downcase} ", gateway.uid ].map do |identifier|
            submit(identifier)
            MaintenanceRecord.last.maintainable
          end
        end

        expect(targets).to eq([ own_tree, gateway ])
      end

      it "не відрізняє чужого номера від неіснуючого, а набраного не губить" do
        absent, foreign = Prosopite.pause do
          [ "SNET-0BADF00D", other_tree.did ].map do |did|
            page = submit(did)
            expect(response).to have_http_status(:unprocessable_content)

            field = target_field(page)
            expect(field["value"]).to eq(did)
            expect(page.at_css("##{field['aria-describedby']}").text).to include("no such number")
            # Лише те, чим подання й мусять різнитись: набраний номер і ключ форми.
            field["value"] = page.at_css("input[name=submission_key]")["value"] = "N"
            page.at_css("main").to_html
          end
        end

        expect(foreign).to eq(absent)
        expect(MaintenanceRecord.count).to eq(1)
      end

      it "переставляє запис на названий правкою пристрій, а одрук лишає його де був" do
        second = create(:tree, cluster: own_cluster)
        path = "/maintenance_records/#{record.id}"

        page = Prosopite.pause { submit("SNET-0BADF00D", method: :patch, path: path) }
        expect(response).to have_http_status(:unprocessable_content)
        expect(target_field(page)["value"]).to eq("SNET-0BADF00D")
        expect(record.reload.maintainable).to eq(own_tree)

        Prosopite.pause { submit(second.did, method: :patch, path: path) }
        expect(record.reload.maintainable).to eq(second)
      end

      it "форма називає пристрій із посилання й запису, а чужого не називає" do
        queen, foreign_queen = [ own_cluster, other_cluster ].map { |cluster| create(:gateway, cluster: cluster) }
        link = ->(device) { "/maintenance_records/new?maintainable_type=#{device.class}&maintainable_id=#{device.id}" }
        pages = Prosopite.pause do
          [ link[own_tree], link[queen], "/maintenance_records/#{record.id}/edit", link[other_tree], link[foreign_queen] ].map do |path|
            get path, headers: html_headers
            response.body
          end
        end

        expect(pages.map { |page| target_field(Nokogiri::HTML5(page))["value"] }).to eq([ own_tree.did, queen.uid, own_tree.did, nil, nil ])
        expect(pages.join).not_to include(other_tree.did)
        expect(pages.join).not_to include(foreign_queen.uid)
      end
    end

    it "renders photos pagination page" do
      get "/maintenance_records/#{record.id}/photos", headers: html_headers
      expect(response).to have_http_status(:ok)
    end

    # [TEST.10] Три приклади нижче приймали множину зі `500` під підставою, що
    # Phlex «може не дорендеритись у тесті». Вимір її спростував: сторінки
    # віддають 200/422 і повний HTML. Тому тверджувати треба те, заради чого ця
    # гілка існує ([SEC.25]) — форма доїхала, і причина відмови ВИДНА в ній.
    # ⚠️ Повідомлення валідації екрановані (`can't` → `can&#39;t`), тож рівняння
    # на сирий `full_messages` дає хибний негатив — звідси `CGI.escapeHTML`.
    it "renders the new-record form with the action_type field" do
      get "/maintenance_records/new", headers: html_headers

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("maintenance_record[action_type]")
      expect(response.body).not_to include("Validation Errors")
    end

    # [SEC.27] Round-trip файла: цей multipart — єдиний шлях фото у сховище, тож форма без
    # `enctype` губила б його мовчки — поїхало б саме імʼя. `repair` без фото не зберігається,
    # тобто збережений запис і є доказом, що кадр доїхав.
    it "stores the photo that arrives with the form" do
      get "/maintenance_records/new", headers: html_headers
      form = Nokogiri::HTML5(response.body).at_css("form:has(input[type=file])")
      photo = Rack::Test::UploadedFile.new(StringIO.new("field photo"), "image/jpeg", original_filename: "field.jpg")

      expect(form["enctype"]).to eq("multipart/form-data")
      expect {
        post form["action"], headers: html_headers, params: {
          "maintenance_record[maintainable_type]" => "Tree",
          "maintenance_record[maintainable_id]" => own_tree.id,
          "maintenance_record[action_type]" => "repair",
          "maintenance_record[performed_at]" => 1.hour.ago.iso8601,
          "maintenance_record[notes]" => "Sensor pod reseated after the storm.",
          form.at_css("input[type=file]")["name"] => photo
        }
      }.to change(MaintenanceRecord, :count).by(1)
      expect(MaintenanceRecord.last.photos.blobs.pluck(:filename)).to eq([ "field.jpg" ])
    end

    # Поле файлу браузер назад не заповнює, тож форма верталась уже без кадрів і мовчала: виправлений огляд
    # лягав без доказу, який людина щойно прикріпила.
    describe "форма, відхилена разом із фото" do
      def evidence_after(method, path, photos)
        public_send(method, path, headers: html_headers, params: { maintenance_record: {
          maintainable_identifier: own_tree.did, action_type: "inspection", performed_at: "2026-05-23T10:00",
          notes: "short", photos: photos
        } })
        expect(response).to have_http_status(:unprocessable_content)
        Nokogiri::HTML5(response.body).at_css("#photo_upload_section").text
      end

      def frames(count)
        Array.new(count) { |i| Rack::Test::UploadedFile.new(StringIO.new("frame #{i}"), "image/jpeg", original_filename: "#{i}.jpg") }
      end

      # Порожній рядок браузер шле завжди (приховане поле `multiple`), і фото він не є.
      it "каже, скільки їх треба обрати знову, — і в новому записі, і в правці" do
        lost = Prosopite.pause do
          [ evidence_after(:post, "/maintenance_records", [ "", *frames(2) ]),
            evidence_after(:patch, "/maintenance_records/#{record.id}", [ "", *frames(1) ]) ]
        end

        expect(lost).to match([ include("Chosen photos not saved: 2"), include("Chosen photos not saved: 1") ])
      end

      it "без фото не каже нічого" do
        expect(evidence_after(:post, "/maintenance_records", [ "" ])).not_to include("not saved")
      end
    end

    # [E.20] Round-trip лінка з SOP-панелі тривоги. Компонентна спека доводить, що
    # `Alerts::Show` будує ЦЕЙ query — вона рендерить повз маршрутизатор і повз
    # контролер, тож не бачить, чи параметри взагалі доїжджають у форму. Пін
    # цілиться у ЗНАЧЕННЯ в полі, а не в статус: сторінка віддає 200 і без
    # жодного prefill'у.
    it "prefills the form from the alert link (ews_alert_id + maintainable)" do
      alert = EwsAlert.create!(cluster: own_cluster, tree: own_tree, severity: :critical,
                               alert_type: :field_audit, status: :active,
                               message_key: "chainsaw_detected")

      get "/maintenance_records/new",
          params: { ews_alert_id: alert.id, maintainable_type: "Tree", maintainable_id: own_tree.id },
          headers: html_headers

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("value=\"#{alert.id}\"")
      expect(response.body).to include("value=\"#{own_tree.did}\"")
    end

    it "re-renders the form with visible reasons when create fails" do
      post "/maintenance_records",
           params: { maintenance_record: { maintainable_type: "Tree", maintainable_id: own_tree.id, action_type: nil, performed_at: nil } },
           headers: html_headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("maintenance_record[action_type]")
      expect(response.body).to include(CGI.escapeHTML("can't be blank"))
    end

    it "re-renders the form with visible reasons when update fails" do
      patch "/maintenance_records/#{record.id}",
            params: { maintenance_record: { action_type: nil } },
            headers: html_headers

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.media_type).to eq("text/html")
      expect(response.body).to include("maintenance_record[action_type]")
      expect(response.body).to include(CGI.escapeHTML("can't be blank"))
    end

    # ⚠️ [E.20] Три IDOR-приклади нижче НЕСУТЬ `Idempotency-Key` НАВМИСНО, і знімати
    # його не можна: Bearer-клієнтові без нього `create` віддає 400 РАНІШЕ за IDOR-гард,
    # тож приклад лишився б зеленим, довівши помилку формату замість відмови
    # доступу — тобто пін із назвою про безпеку перестав би стерегти безпеку.
    it "rejects creating a record against another organization's tree (IDOR)" do
      expect {
        post "/maintenance_records", headers: idempotent(headers), as: :json, params: {
          maintenance_record: {
            maintainable_type: "Tree", maintainable_id: other_tree.id,
            action_type: :inspection, performed_at: Time.current
          }
        }
      }.not_to change(MaintenanceRecord, :count)
      expect(response).to have_http_status(:not_found)
    end

    # =========================================================================
    # [SEC IDOR] `maintainable_type` is client-supplied mass-assignment with no
    # inclusion validation at the strong-params layer. A polymorphic type outside
    # {Tree, Gateway} must default-deny (case/else in
    # `verify_maintainable_within_organization!`), not just wrong-org Tree/Gateway.
    # =========================================================================
    it "rejects a maintainable_type outside {Tree, Gateway} (IDOR default-deny)" do
      expect {
        post "/maintenance_records", headers: idempotent(headers), as: :json, params: {
          maintenance_record: {
            maintainable_type: "User", maintainable_id: forester.id,
            action_type: :inspection, performed_at: Time.current
          }
        }
      }.not_to change(MaintenanceRecord, :count)
      expect(response).to have_http_status(:not_found)
    end

    # =========================================================================
    # [SEC IDOR] `ews_alert_id` is client-supplied mass-assignment too — a
    # forester in org A must not be able to silence org B's ews alert by
    # attaching it to a maintenance record on their OWN (org A) tree.
    # =========================================================================
    # Своя організація, але інше дерево: це не чужі права, а хибна цифра — тож 422 із причиною.
    it "refuses to close the fire of a tree nobody visited" do
      burning = create(:tree, cluster: create(:cluster, organization: organization))
      fire = create(:ews_alert, :fire, cluster: burning.cluster, tree: burning)

      expect {
        post "/maintenance_records", headers: idempotent(headers), as: :json, params: {
          maintenance_record: {
            maintainable_type: "Tree", maintainable_id: own_tree.id, ews_alert_id: fire.id,
            action_type: :inspection, performed_at: 1.hour.ago, notes: "Routine inspection of the node."
          }
        }
      }.not_to change(MaintenanceRecord, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"].join).to include("another tree, gateway or cluster")
    end

    it "rejects an ews_alert_id belonging to another organization" do
      foreign_alert = create(:ews_alert, cluster: other_cluster, tree: other_tree)

      expect {
        post "/maintenance_records", headers: idempotent(headers), as: :json, params: {
          maintenance_record: {
            maintainable_type: "Tree", maintainable_id: own_tree.id,
            ews_alert_id: foreign_alert.id,
            action_type: :inspection, performed_at: Time.current
          }
        }
      }.not_to change(MaintenanceRecord, :count)
      expect(response).to have_http_status(:unprocessable_content)
    end
  end

  describe "GET /maintenance_records/:id/edit (HTML)" do
    let(:record) do
      MaintenanceRecord.create!(
        maintainable: own_tree, user: forester, action_type: :inspection,
        performed_at: 1.hour.ago,
        notes: "Routine inspection with photographic evidence attached."
      )
    end

    # [TEST.12] Єдиний приклад у дереві, що ВІДКРИВАЄ сторінку редагування. Компонентна
    # спека рендерить повз роутер і доти ще й підміняла САМ конструктор гема, тож провал
    # міграції на `Pagy::Offset` був невидимий обабіч: форма валила 500 на кожному записі
    # з фото. Пін на ВМІСТ, не на статус — 200 тут був би чесний і марний.
    it "renders the edit page of a record that HAS photos" do
      record.photos.attach(
        io: StringIO.new("fake-image-data"),
        filename: "evidence.jpg",
        content_type: "image/jpeg"
      )

      get "/maintenance_records/#{record.id}/edit", headers: headers

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("evidence.jpg")
    end

    # Форма рахувала розмір обрізаного `limit(6)`, тож казала «6 фото» там, де їх сім, і
    # лісник додавав кадр понад ліміт.
    describe "a record with more photos than one page holds" do
      before do
        record.photos.attach(Array.new(7) do |i|
          { io: StringIO.new("frame #{i}"), filename: "frame-#{i}.jpg", content_type: "image/jpeg" }
        end)
      end

      it "states the real number of photos in the edit form" do
        get "/maintenance_records/#{record.id}/edit", headers: headers

        expect(response.body).to include("7 Photos", "frame-0.jpg", "Load More // 1 remaining")
      end

      it "states it in the form a rejected edit returns, too" do
        patch "/maintenance_records/#{record.id}", params: { maintenance_record: { notes: "" } },
                                                   headers: headers.merge("Accept" => "text/html")

        expect(response).to have_http_status(:unprocessable_content)
        expect(response.body).to include("7 Photos")
      end
    end
  end

# 🔴 [E.20] Двері, які форма `on: :create` НЕ закривала: `#update` пермітить
# `:action_type`, тож запис можна створити як `inspection` (фото не потрібні) і
# ПЕРЕВЕСТИ в biomass.
# ⚠️ Цей блок доти НЕ доводив фото-гейт і сам це оголошував: `biomass_yield_kg`
# не було в permit-списку, тож HTTP-переведення падало на presence ще до питання
# про доказ. Писача додано (E.20, 2026-08-25) — підстава відпала, і приклад
# перецілено: тепер запит несе ОБИДВА поля, тож єдина відмова, яка лишається, і є
# фото-гейтом. Пін на message несучий: без нього приклад лишався б зеленим на
# будь-якій майбутній 422 з іншої причини.
describe "PATCH /maintenance_records/:id — переведення типу в biomass" do
  let!(:plain) do
    MaintenanceRecord.create!(maintainable: own_tree, user: forester, action_type: :inspection,
                              performed_at: 1.hour.ago, notes: "Plain inspection filed without any photo.")
  end

  it "не пропускає переведення через HTTP — і відмовляє САМЕ фото-гейт" do
    patch "/maintenance_records/#{plain.id}",
          params: { maintenance_record: { action_type: "biomass_extraction", biomass_yield_kg: 42.0 } },
          headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(response.parsed_body["errors"].to_s).to include(
      I18n.t("activerecord.errors.models.maintenance_record.attributes.photos.required_for_biomass_claim")
    )
    expect(plain.reload.action_type).to eq("inspection")
  end

  it "пропускає ВЕЛИЧИНУ врожаю в модель — писач у permit живий" do
    biomass = MaintenanceRecord.create!(
      maintainable: own_tree, user: forester, action_type: :biomass_extraction,
      biomass_yield_kg: 10.0, performed_at: 1.hour.ago,
      notes: "Biomass extraction with evidence attached.",
      photos: [ { io: StringIO.new("evidence"), filename: "e.jpg", content_type: "image/jpeg" } ]
    )

    patch "/maintenance_records/#{biomass.id}",
          params: { maintenance_record: { biomass_yield_kg: 77.5 } },
          headers: headers, as: :json

    expect(response).to have_http_status(:ok)
    expect(biomass.reload.biomass_yield_kg).to eq(77.5)
  end
end

# 🔴 Адмін править нотатку в ЧУЖОМУ огляді й хибно обирає «Демонтаж»: за секунди живе дерево ставало
# `removed` без вороття, а журнал казав, що зняв його лісник. Форма правки цього типу й не пропонує.
describe "PATCH /maintenance_records/:id — «Демонтаж» лише новим записом" do
  let(:admin) { create(:user, :admin, organization: organization) }
  let(:admin_headers) { { "Authorization" => "Bearer #{admin.generate_token_for(:api_access)}" } }
  let!(:inspection) do
    MaintenanceRecord.create!(maintainable: own_tree, user: forester, action_type: :inspection,
                              performed_at: 1.hour.ago, notes: "Routine inspection of the node.")
  end

  it "refuses the edit, heals nothing and leaves the tree in the fleet" do
    allow(EcosystemHealingWorker).to receive(:perform_async) { |id| EcosystemHealingWorker.new.perform(id) }

    patch "/maintenance_records/#{inspection.id}",
          params: { maintenance_record: { notes: "Reworded by the admin.", action_type: "decommissioning" } },
          headers: admin_headers, as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(own_tree.reload.status).to eq("active")
    expect(inspection.reload.action_type).to eq("inspection")
  end

  it "does not offer the type on the edit form, and still offers it on the new one" do
    offered = lambda do |path|
      get path, headers: admin_headers.merge("Accept" => "text/html")
      Nokogiri::HTML5(response.body).css("select[name='maintenance_record[action_type]'] option").map { |o| o["value"] }
    end

    expect(offered.call("/maintenance_records/#{inspection.id}/edit")).not_to include("decommissioning")
    expect(offered.call("/maintenance_records/new")).to include("decommissioning")
  end
end

# [SEC.36-B] `update` пермітить ті самі `maintainable_id`/`ews_alert_id`, що й
# `create`, а IDOR-гард доти стояв лише в `create`: `set_record` скоупить ЗАПИС,
# не нову ціль, тож власний запис можна було переприв'язати до чужого дерева
# (→ EcosystemHealingWorker/slashing на чужому) або до чужої тривоги.
describe "PATCH /maintenance_records/:id — переприв'язка до чужого (IDOR)" do
  let!(:plain) do
    MaintenanceRecord.create!(maintainable: own_tree, user: forester, action_type: :inspection,
                              performed_at: 1.hour.ago, notes: "Plain inspection filed without any photo.")
  end

  it "rejects re-pointing the record at another organization's tree" do
    patch "/maintenance_records/#{plain.id}",
          params: { maintenance_record: { maintainable_type: "Tree", maintainable_id: other_tree.id } },
          headers: headers, as: :json

    expect(response).to have_http_status(:not_found)
    expect(plain.reload.maintainable).to eq(own_tree)
  end

  it "rejects attaching another organization's ews alert" do
    foreign_alert = create(:ews_alert, cluster: other_cluster, tree: other_tree)

    patch "/maintenance_records/#{plain.id}",
          params: { maintenance_record: { ews_alert_id: foreign_alert.id } },
          headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(plain.reload.ews_alert_id).to be_nil
  end

  # Тип поза {Tree, Gateway} відсікається ДО БД: доти неіснуючий id під чужим
  # типом давав 422, існуючий — 404, тобто відповідь була оракулом існування
  # рядка в чужій таблиці. Сусідній пін у `create` (існуючий User) тримає 404 —
  # цей тримає 404 на НЕІСНУЮЧОМУ, і лише разом вони доводять, що різниці немає.
  it "answers 404 for a foreign type whether or not the row exists (no existence oracle)" do
    expect {
      post "/maintenance_records", headers: idempotent(headers), as: :json, params: {
        maintenance_record: {
          maintainable_type: "User", maintainable_id: User.maximum(:id).to_i + 1_000_000,
          action_type: :inspection, performed_at: Time.current
        }
      }
    }.not_to change(MaintenanceRecord, :count)
    expect(response).to have_http_status(:not_found)
  end
end

# [E.20] Черга «чекає засвідчення» — поверхня, з якої лісник бачить заявки, що ЩЕ
# можна врятувати підписом. Доти такої вибірки не існувало ніде, і провал тракту
# адресував лише ops-а числом у DeadSet.
describe "GET /maintenance_records?pending_attestation=1" do
  let!(:pending_claim) do
    MaintenanceRecord.create!(
      maintainable: own_tree, user: forester, action_type: :biomass_extraction,
      biomass_yield_kg: 12.0, performed_at: 2.hours.ago,
      notes: "Biomass extraction awaiting an independent signature.",
      photos: [ { io: StringIO.new("e"), filename: "e.jpg", content_type: "image/jpeg" } ]
    )
  end
  let!(:plain) do
    MaintenanceRecord.create!(maintainable: own_tree, user: forester, action_type: :inspection,
                              performed_at: 3.hours.ago, notes: "Ordinary inspection of the node.")
  end

  it "звужує реєстр до незасвідчених заявок на біомасу" do
    get "/maintenance_records", params: { pending_attestation: "1" }, headers: headers, as: :json

    expect(response).to have_http_status(:ok)
    ids = response.parsed_body["data"].map { |r| r["id"] }
    expect(ids).to include(pending_claim.id)
    expect(ids).not_to include(plain.id)
  end

  # Негативна половина: без параметра реєстр лишається повним — інакше фільтр
  # тихо став би дефолтом, і решта журналу зникла б з очей.
  it "лишає реєстр повним без параметра" do
    get "/maintenance_records", headers: headers, as: :json

    ids = response.parsed_body["data"].map { |r| r["id"] }
    expect(ids).to include(pending_claim.id, plain.id)
  end

  # [E.20] Блупринт доти не віддавав ЖОДНОГО паспортного чи атестаційного поля,
  # тож інтегратор був сліпий рівно там само, де UI.
  it "віддає стан заявки і в списку, і на картці" do
    get "/maintenance_records", headers: headers, as: :json
    row = response.parsed_body["data"].find { |r| r["id"] == pending_claim.id }
    expect(row["biomass_claim_state"]).to eq("awaiting_attestation")
    expect(row).to have_key("attested_at")

    get "/maintenance_records/#{pending_claim.id}", headers: headers, as: :json
    body = response.parsed_body
    expect(body["biomass_claim_state"]).to eq("awaiting_attestation")
    expect(body["biomass_yield_kg"].to_f).to eq(12.0)
  end
end

# [E.20] Замок доказу: `guard_evidence_purge!` читає `evidence_locked?`, а не
# `evidence_backed?` — інакше фото, обовʼязкове на вході заявки на біомасу,
# знімалося б наступним кліком (`purge_later`, незворотно).
describe "DELETE фотодоказу на biomass-записі" do
  let!(:biomass) do
    rec = MaintenanceRecord.new(maintainable: own_tree, user: forester,
                                action_type: :biomass_extraction, biomass_yield_kg: 42.0,
                                performed_at: 1.hour.ago, notes: "Biomass extraction with evidence attached.")
    # Фото ПЕРЕД `save`: із 2026-08-24 запис без доказу не створюється взагалі.
    rec.photos.attach(io: StringIO.new("evidence"), filename: "e.jpg", content_type: "image/jpeg")
    rec.save!
    rec
  end

  it "не дає знищити доказ заявки, що йде в зовнішній реєстр" do
    photo_id = biomass.photos.first.id

    delete "/maintenance_records/#{biomass.id}/photos/#{photo_id}", headers: headers, as: :json

    expect(response).to have_http_status(:unprocessable_content)
    expect(biomass.reload.photos.count).to eq(1)
  end
end

  # [E.20] «Атестатор ≠ бенефіціар». ⛔ Екшен свідомо ПОЗА
  # `authorize_record_mutation!`: той пускає АВТОРА або admin+, тобто рівно того,
  # кого тут треба відсікти — гард, скопійований із сусіда, легалізував би самозвіт.
  describe "PATCH /maintenance_records/:id/attest" do
    let(:auditor) { create(:user, :forester, organization: organization) }
    let(:auditor_headers) { { "Authorization" => "Bearer #{auditor.generate_token_for(:api_access)}" } }
    let!(:record) do
      MaintenanceRecord.create!(maintainable: own_tree, user: forester, action_type: :inspection,
                                performed_at: 1.hour.ago, notes: "Routine inspection for attestation test.")
    end

    # Версія змісту, яку клієнт щойно прочитав — без неї підпису не ставлять.
    def seen = { content_version: record.reload.content_version }

    it "lets a second pair of eyes vouch for the record" do
      patch "/maintenance_records/#{record.id}/attest", params: seen, headers: auditor_headers, as: :json

      expect(response).to have_http_status(:ok)
      expect(record.reload.attestor).to eq(auditor)
      expect(record.attested_at).to be_present
    end

    it "refuses self-attestation with 403" do
      patch "/maintenance_records/#{record.id}/attest", params: seen, headers: headers, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(record.reload).not_to be_attested
    end

    # 🔴 [E.20] Смерть дерева оголошують ДВОЄ. Адмін має право правити чужий запис — і доти сам же
    # його засвідчував: огляд лісника ставав заявкою на біомасу, а дерево мертвим, однією рукою.
    describe "a person who edited the testimony is not its second pair of eyes" do
      let(:admin) { create(:user, :admin, organization: organization) }
      let(:admin_headers) { { "Authorization" => "Bearer #{admin.generate_token_for(:api_access)}" } }
      let!(:record) do
        MaintenanceRecord.create!(
          maintainable: own_tree, user: forester, action_type: :inspection, performed_at: 1.hour.ago,
          notes: "Inspection with a photo, filed by the forester.",
          photos: [ { io: StringIO.new("evidence"), filename: "e.jpg", content_type: "image/jpeg" } ]
        )
      end

      def edit(attributes, as_headers)
        patch "/maintenance_records/#{record.id}", params: { maintenance_record: attributes },
                                                   headers: as_headers, as: :json
        expect(response).to have_http_status(:ok)
      end

      def attest_as_admin
        patch "/maintenance_records/#{record.id}/attest", params: seen, headers: admin_headers, as: :json
      end

      it "does not let the admin turn an inspection into a biomass claim and sign it" do
        edit({ action_type: "biomass_extraction", biomass_yield_kg: 50 }, admin_headers)
        attest_as_admin

        expect(response).to have_http_status(:forbidden)
        expect(own_tree.reload.status).to eq("active")
        expect(record.reload).not_to be_attested
      end

      # «Останній редактор» цього не ловив би: після адміна запис торкнувся автор.
      it "remembers the admin even after the author edits again" do
        edit({ notes: "Reworded by the administrator of the org." }, admin_headers)
        edit({ notes: "Reworded back by the forester himself." }, headers)
        attest_as_admin

        expect(response).to have_http_status(:forbidden)
      end

      it "counts an added and a removed photo as an edit too" do
        blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("late"), filename: "late.jpg",
                                                      content_type: "image/jpeg")
        edit({ photos: [ blob.signed_id ] }, admin_headers)
        expect(record.reload.edited_by_ids).to eq([ admin.id ])

        second_admin = create(:user, :admin, organization: organization)
        delete "/maintenance_records/#{record.id}/photos/#{record.photos.first.id}",
               headers: { "Authorization" => "Bearer #{second_admin.generate_token_for(:api_access)}" }, as: :json
        expect(record.reload.edited_by_ids).to contain_exactly(admin.id, second_admin.id)
      end

      it "hides the attest button from the editor, as it does from the author" do
        html = admin_headers.merge("Accept" => "text/html")
        get "/maintenance_records/#{record.id}", headers: html
        expect(response.body).to include("/maintenance_records/#{record.id}/attest")

        edit({ notes: "Reworded by the administrator of the org." }, admin_headers)
        get "/maintenance_records/#{record.id}", headers: html
        expect(response.body).not_to include("/maintenance_records/#{record.id}/attest")
      end

      # Кому підписувати, а кому ні, тримала лише модель: засвідчувач не бачив, що зміст писав ще й
      # адмін, а в адміна кнопка просто зникала.
      it "names the editor to the auditor, on the page and in JSON" do
        edit({ notes: "Reworded by the administrator of the org." }, admin_headers)

        get "/maintenance_records/#{record.id}", headers: auditor_headers.merge("Accept" => "text/html")
        row = Nokogiri::HTML5(response.body).xpath("//span[starts-with(., '#{I18n.t('maintenance.show.metadata.edited_by')}')]/..")
        expect(row.text).to include(admin.full_name)

        get "/maintenance_records/#{record.id}", headers: auditor_headers, as: :json
        expect(response.parsed_body["edited_by"].map { |u| u["full_name"] }).to eq([ admin.full_name ])
      end

      it "never prints the address of a nameless editor from another organization" do
        outsider = create(:user, :super_admin, organization: other_organization, first_name: nil, last_name: nil)
        record.update_columns(edited_by_ids: [ outsider.id ])

        get "/maintenance_records/#{record.id}", headers: auditor_headers.merge("Accept" => "text/html")
        label = I18n.t("maintenance.show.metadata.edited_by")

        expect(Nokogiri::HTML5(response.body).at_xpath("//span[starts-with(., '#{label}')]/following-sibling::span").text).to eq("Unknown")
        expect(response.body).not_to include(outsider.email_address)
      end

      it "tells the editor why the attest button is gone, and warns before the edit" do
        html = admin_headers.merge("Accept" => "text/html")
        warning = ERB::Util.html_escape(I18n.t("maintenance.form.foreign_record_warning"))
        reason = ERB::Util.html_escape(I18n.t("maintenance.show.header.edited_by_you"))

        get "/maintenance_records/#{record.id}/edit", headers: html
        expect(response.body).to include(warning)
        get "/maintenance_records/#{record.id}/edit", headers: headers.merge("Accept" => "text/html")
        expect(response.body).not_to include(warning)

        edit({ notes: "Reworded by the administrator of the org." }, admin_headers)
        get "/maintenance_records/#{record.id}", headers: html
        expect(response.body).to include(reason)
        get "/maintenance_records/#{record.id}", headers: auditor_headers.merge("Accept" => "text/html")
        expect(response.body).not_to include(reason)
      end

      # Дзеркало: `verify` змісту не торкається (свідчить залізо), порожня правка — теж.
      it "leaves the admin eligible after a verify and after an edit that changed nothing" do
        record.update_columns(performed_at: 3.hours.ago, updated_at: 3.hours.ago)
        own_tree.update!(last_seen_at: 1.minute.ago)
        patch "/maintenance_records/#{record.id}/verify", headers: admin_headers, as: :json
        expect(record.reload.hardware_verified).to be(true)
        edit({ notes: record.notes }, admin_headers)
        attest_as_admin

        expect(response).to have_http_status(:ok)
      end
    end

    # 🔴 [E.20] Підпис лягає на те, що засвідчувач БАЧИВ. Поля беруться з HTML його сторінки — інакше
    # приклад червонів би через відсутній параметр, а не через підміну змісту.
    describe "the signature covers the content the auditor saw" do
      let(:html) { auditor_headers.merge("Accept" => "text/html") }
      let(:neighbour) { create(:tree, cluster: own_cluster) }
      let!(:claim) do
        MaintenanceRecord.create!(
          maintainable: own_tree, user: forester, action_type: :biomass_extraction, biomass_yield_kg: 12.0,
          performed_at: 2.hours.ago, notes: "Biomass extraction awaiting an independent signature.",
          photos: [ { io: StringIO.new("evidence"), filename: "e.jpg", content_type: "image/jpeg" } ]
        )
      end

      def attest_form_fields
        get "/maintenance_records/#{claim.id}", headers: html
        form = Nokogiri::HTML5(response.body).at_css("form[action='/maintenance_records/#{claim.id}/attest']")
        form.css("input[name]").to_h { |input| [ input["name"], input["value"] ] }
      end

      it "refuses a claim retargeted to another tree after the page was opened" do
        fields = attest_form_fields
        patch "/maintenance_records/#{claim.id}", params: { maintenance_record: { maintainable_id: neighbour.id } },
                                                  headers: headers, as: :json
        patch "/maintenance_records/#{claim.id}/attest", params: fields, headers: html

        expect(neighbour.reload.status).to eq("active")
        expect(claim.reload).not_to be_attested
        expect(response).to redirect_to("/maintenance_records/#{claim.id}")
        expect(flash[:error]).to eq(I18n.t("flash.maintenance.content_changed"))
      end

      it "signs when nothing changed since the page was opened" do
        patch "/maintenance_records/#{claim.id}/attest", params: attest_form_fields, headers: html

        expect(claim.reload.attestor).to eq(auditor)
        expect(own_tree.reload.status).to eq("deceased")
      end

      it "gives a JSON client the version to send back, 409 on a stale one and 400 without it" do
        get "/maintenance_records/#{claim.id}", headers: auditor_headers, as: :json
        seen = response.parsed_body["content_version"]
        claim.update!(notes: "Reworded after the auditor had read the record.")

        patch "/maintenance_records/#{claim.id}/attest", params: { content_version: seen },
                                                         headers: auditor_headers, as: :json
        expect(response).to have_http_status(:conflict)
        expect(response.parsed_body["error"]).to eq(I18n.t("flash.maintenance.content_changed"))

        patch "/maintenance_records/#{claim.id}/attest", headers: auditor_headers, as: :json
        expect(response).to have_http_status(:bad_request)
        expect(claim.reload).not_to be_attested
      end
    end

    # Асоціативний скоуп `set_record` — чужий запис не матеріалізується взагалі.
    it "does not reach a record outside the acting organization" do
      other_user = create(:user, :forester, organization: other_organization)
      foreign = MaintenanceRecord.create!(maintainable: other_tree, user: other_user, action_type: :inspection,
                                          performed_at: 1.hour.ago, notes: "Foreign org record for isolation test.")

      patch "/maintenance_records/#{foreign.id}/attest", headers: auditor_headers, as: :json

      expect(response).to have_http_status(:not_found)
      expect(foreign.reload).not_to be_attested
    end

    # 🔴 [SEC.37] Застаріла вкладка: кнопку ховає сторінка, а вона на Turbo не
    # підписана — тож відмову мусить дати сервер, і саме 409: права є, бракує стану.
    it "refuses a second attester with 409 and keeps the first signature" do
      # Фікстурне засвідчення — поза детектором N+1: валідатор фото питає вкладення на
      # кожен save, і два save-и з одного рядка моделі він читає як N+1. Запит — під ним.
      Prosopite.pause { record.attest!(auditor) }
      second = create(:user, :forester, organization: organization)

      patch "/maintenance_records/#{record.id}/attest", params: seen,
            headers: { "Authorization" => "Bearer #{second.generate_token_for(:api_access)}" }, as: :json

      expect(response).to have_http_status(:conflict)
      expect(response.parsed_body["error"]).to eq(I18n.t("flash.maintenance.already_attested"))
      expect(record.reload.attestor).to eq(auditor)
    end

    # 🔒 [SEC.37, ⚖️ founder 2026-10-24] Після підпису запис незмінний — помилку
    # виправляє новий запис. Пін REQUEST-рівня: двері правки — `update`, не модель.
    it "refuses editing the record once it is attested" do
      Prosopite.pause { record.attest!(auditor) }

      patch "/maintenance_records/#{record.id}",
            params: { maintenance_record: { notes: "Rewritten after the signature was given." } },
            headers: headers, as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(record.reload.notes).to eq("Routine inspection for attestation test.")
    end

    it "refuses a photo added through the edit form once the record is attested" do
      Prosopite.pause { record.attest!(auditor) }
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("late"), filename: "late.jpg",
                                                    content_type: "image/jpeg")

      patch "/maintenance_records/#{record.id}",
            params: { maintenance_record: { photos: [ "", blob.signed_id ] } },
            headers: headers.merge("Accept" => "text/html")

      expect(response).to have_http_status(:unprocessable_content)
      expect(record.reload.photos).to be_empty
    end

    it "does not open the edit form of an attested record" do
      Prosopite.pause { record.attest!(auditor) }

      get "/maintenance_records/#{record.id}/edit", headers: headers.merge("Accept" => "text/html")

      expect(response).to redirect_to("/maintenance_records/#{record.id}")
    end

    # Увесь контролер стоїть за `authorize_forester!`, тож subscriber не засвідчує.
    it "does not let an subscriber attest" do
      subscriber = create(:user, :subscriber, organization: organization)
      subscriber_headers = { "Authorization" => "Bearer #{subscriber.generate_token_for(:api_access)}" }

      patch "/maintenance_records/#{record.id}/attest", headers: subscriber_headers, as: :json

      expect(response).to have_http_status(:forbidden)
      expect(record.reload).not_to be_attested
    end
  end

# [SEC.37] Форма правки шле прихований порожній `photos[]` (`file_field multiple:` за
# `load_defaults 8.1`), а присвоєння `has_many_attached` ЗАМІНЮЄ набір цілком — тож
# збереження правки стирало фото, а з файлом замінювало старі кадри, повз
# `guard_evidence_purge!` і повз слід в `AuditLog`, який пише лише кнопка «×».
describe "PATCH /maintenance_records/:id — фото при правці форми (HTML)" do
  let(:html_headers) { headers.merge("Accept" => "text/html") }
  let!(:inspection) do
    MaintenanceRecord.create!(
      maintainable: own_tree, user: forester, action_type: :inspection,
      performed_at: 1.hour.ago, notes: "Inspection with one photo attached.",
      photos: [ { io: StringIO.new("before"), filename: "before.jpg", content_type: "image/jpeg" } ]
    )
  end

  it "правка без файлів лишає наявні фото" do
    patch "/maintenance_records/#{inspection.id}",
          params: { maintenance_record: { notes: "Inspection notes corrected by the author.", photos: [ "" ] } },
          headers: html_headers

    expect(response).to have_http_status(:see_other)
    expect(inspection.reload.photos.blobs.pluck(:filename)).to eq([ "before.jpg" ])
  end

  it "правка з файлом ДОДАЄ кадр, а не замінює наявний" do
    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("after"), filename: "after.jpg",
                                                  content_type: "image/jpeg")

    patch "/maintenance_records/#{inspection.id}",
          params: { maintenance_record: { notes: "Inspection notes corrected by the author.",
                                          photos: [ "", blob.signed_id ] } },
          headers: html_headers

    expect(response).to have_http_status(:see_other)
    expect(inspection.reload.photos.blobs.pluck(:filename)).to contain_exactly("before.jpg", "after.jpg")
  end

  # 🔴 Відповідь загубилась, лісник тисне «Оновити» вдруге: ті самі кадри лягали ще раз і зʼїдали ліміт, а
  # з ремонту, монтажу й біомаси зайвий уже не зняти.
  describe "та сама правка з тими самими файлами вдруге" do
    def frame(bytes, name) = Rack::Test::UploadedFile.new(StringIO.new(bytes), "image/jpeg", original_filename: name)

    def add_frames(client, *frames)
      client.patch "/maintenance_records/#{inspection.id}", headers: html_headers,
                   params: { maintenance_record: { photos: frames } }
      client.response
    end

    def filenames = inspection.reload.photos.blobs.order(:id).pluck(:filename)

    # Що прийняло сховище. Файлу, про який база не знає, не знайде вже ніхто, а в ньому GPS техніка.
    def uploaded_keys
      keys = []
      allow(ActiveStorage::Blob.service).to receive(:upload).and_wrap_original do |upload, key, *args, **options|
        keys << key
        upload.call(key, *args, **options)
      end
      yield
      keys
    end

    it "дописує кожен кадр один раз, а новий поруч із ним — теж" do
      add_frames(self, frame("after", "after.jpg"), frame("detail", "detail.jpg"))
      keys = uploaded_keys do
        expect(add_frames(self, frame("after", "after.jpg"), frame("late", "late.jpg"))).to have_http_status(:see_other)
      end

      expect(filenames).to eq(%w[before.jpg after.jpg detail.jpg late.jpg])
      expect(keys).to eq([ ActiveStorage::Blob.find_by!(filename: "late.jpg").key ])
    end

    # Адмін надіслав наявний кадр і нічого не змінив — засвідчити запис він іще може.
    it "самих повторів не вантажить і в редактори за них не записує" do
      admin = create(:user, :admin, organization: organization)
      keys = uploaded_keys do
        patch "/maintenance_records/#{inspection.id}", params: { maintenance_record: { photos: [ frame("before", "before.jpg") ] } },
              headers: { "Authorization" => "Bearer #{admin.generate_token_for(:api_access)}", "Accept" => "text/html" }
      end

      expect(response).to have_http_status(:see_other)
      expect(keys).to be_empty
      expect(inspection.reload.testified_by?(admin)).to be(false)
    end

    # Перший запит ще вантажить — у базі його кадрів немає, звірка до збереження їх не бачить.
    it "не дописує їх і тоді, коли перша правка доїхала посеред другої" do
      uploading = true
      allow_any_instance_of(MaintenanceRecord).to receive(:save_with_evidence).and_wrap_original do |save|
        if uploading
          uploading = false
          add_frames(open_session, frame("after", "after.jpg"))
        end
        save.call
      end

      add_frames(self, frame("after", "after.jpg"))

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.body).to include(I18n.t("activerecord.errors.models.maintenance_record.attributes.base.changed_meanwhile"))
      expect(filenames).to eq(%w[before.jpg after.jpg])
    end
  end
end
end
