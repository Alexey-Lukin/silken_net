# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Api::V1::ActuatorsController, type: :request do
  let(:organization) { create(:organization) }
  let(:other_organization) { create(:organization) }
  let(:user) { create(:user, :forester, organization: organization) }
  let(:api_token) { user.generate_token_for(:api_access) }
  let(:headers) { { "Authorization" => "Bearer #{api_token}" } }

  let(:own_cluster) { create(:cluster, organization: organization) }
  let(:other_cluster) { create(:cluster, organization: other_organization) }
  let(:own_gateway) { create(:gateway, :online, cluster: own_cluster) }
  let(:other_gateway) { create(:gateway, :online, cluster: other_cluster) }
  let!(:own_actuator) { create(:actuator, gateway: own_gateway) }
  let!(:other_actuator) { create(:actuator, gateway: other_gateway) }

  describe "GET /clusters/:cluster_id/actuators" do
    it "returns actuators for the user's organization cluster" do
      get "/clusters/#{own_cluster.id}/actuators", headers: headers, as: :json
      expect(response).to have_http_status(:ok)

      ids = response.parsed_body["data"].map { |a| a["id"] }
      expect(ids).to include(own_actuator.id)
    end

    # Оновлення рядка (стан, остання дія) пересуває його на диску; порядок від цього не
    # сміє залежати, інакше актуатор випадає між сторінками.
    it "keeps a stable order after a row is rewritten" do
      others = Array.new(2) { create(:actuator, gateway: own_gateway) }
      own_actuator.update_columns(state: :active)

      get "/clusters/#{own_cluster.id}/actuators", headers: headers, as: :json

      expect(response.parsed_body["data"].map { |a| a["id"] }).to eq([ own_actuator.id, *others.map(&:id) ])
    end

    # [SEC.37] Зону картка бере в ділянки через шлюз — сторінка мусить її дати.
    it "renders the last activation in the site zone" do
      own_cluster.update!(time_zone: "Europe/Kyiv")
      own_actuator.update_columns(last_activated_at: Time.utc(2026, 12, 23, 22, 5))

      get "/clusters/#{own_cluster.id}/actuators", headers: headers.merge("Accept" => "text/html")

      expect(response).to have_http_status(:ok)
      expect(response.body).to include("24.12.26 // 00:05 EET")
    end

    it "returns 404 for a cluster from another organization" do
      get "/clusters/#{other_cluster.id}/actuators", headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end
  end

  describe "GET /actuators/:id" do
    it "returns an actuator belonging to the user's organization" do
      get "/actuators/#{own_actuator.id}", headers: headers, as: :json
      expect(response).to have_http_status(:ok)
      expect(response.parsed_body["actuator"]["id"]).to eq(own_actuator.id)
    end

    it "returns 404 for an actuator from another organization" do
      get "/actuators/#{other_actuator.id}", headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end

    # [SEC.36 2026-09-06] Ключ `history` доти віддавав СИРІ моделі — усі 17 колонок
    # `actuator_commands`, включно з `idempotency_token`, який сусідній екшен
    # `command_status` того ж контролера свідомо НЕ пускає. Пін тримає рівно цю
    # асиметрію: контракт для моделі вже був ратифікований, а `show` його не взяв.
    # ⚠️ Позитивна половина обовʼязкова — інакше приклад зелений на порожній історії.
    it "omits the idempotency token from the command history it serves" do
      command = create(:actuator_command, actuator: own_actuator)

      get "/actuators/#{own_actuator.id}", headers: headers, as: :json

      row = response.parsed_body["history"].first
      expect(row["id"]).to eq(command.id)
      expect(row).to include("status", "command_payload", "expires_at")
      expect(row.keys).not_to include("idempotency_token", "ews_alert_id", "organization_id")
    end

    # Зрізаний журнал читався б як повний: двадцять наказів під заголовком і жодного слова про решту.
    it "says how many commands the log does not show, on the page and in JSON" do
      Prosopite.pause { create_list(:actuator_command, 21, actuator: own_actuator, status: :confirmed) }

      get "/actuators/#{own_actuator.id}", headers: headers.merge("Accept" => "text/html")
      expect(response.body).to include("20 of 21 shown")

      get "/actuators/#{own_actuator.id}", headers: headers, as: :json
      expect(response.parsed_body["history"].size).to eq(20)
      expect(response.parsed_body["history_total"]).to eq(21)
    end

    # [SEC.36 ⚖️ founder 2026-09-07] Сестра піна вище на ДРУГОМУ ключі того ж
    # `render json:`. Доти `actuator:` віддавав СИРУ модель — усі одинадцять
    # колонок, — і власний коментар екшена це оголошував: контракту для `Actuator`
    # не існувало ніде, тож звуження було ПРИСУДОМ, не застосуванням. Присуд
    # ухвалено: стеля = рівно те, що друкує `Actuators::Card` HTML-гілки.
    # ⚠️ Обидві половини несучі: позитивна доводить, що екран не збіднів,
    # негативна — що поверхня звузилась. Поодинці кожна зелена при зламаній парі.
    it "віддає рівно той перелік полів, який друкує сторінка — і нічого понад" do
      get "/actuators/#{own_actuator.id}", headers: headers, as: :json

      actuator = response.parsed_body["actuator"]
      aggregate_failures do
        expect(actuator).to include(
          "id", "name", "device_type", "state", "endpoint",
          "max_active_duration_s", "estimated_mj_per_action", "last_activated_at"
        )
        # ⊕ Сторінка показує `uid` шлюзу, не його FK — дзеркалимо екран.
        expect(actuator["gateway_uid"]).to eq(own_gateway.uid)
        expect(actuator.keys).not_to include("created_at", "updated_at", "gateway_id")
      end
    end
  end

  # [ARCH.75 · ARCH.109] Шлюз несправний за тишею, але далі поллить — наказ він забере. Окремо від блоку нижче свідомо:
  # той глушить `dispatch_to_edge!`, а предмет тут — що наказ цей крок ПЕРЕЖИВАЄ, а не гасне «Актуатор недоступний».
  describe "POST /actuators/:id/execute behind a silent faulty gateway that still polls" do
    it "accepts the command and leaves it queued for the next poll" do
      own_gateway.update_columns(state: Gateway.states.fetch("faulty"), last_seen_at: 3.hours.ago, last_poll_at: 5.minutes.ago)

      post "/actuators/#{own_actuator.id}/execute",
           params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
           headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json

      expect(response).to have_http_status(:accepted)
      expect(own_actuator.commands.sole).to be_status_issued
    end
  end

  describe "POST /actuators/:id/execute" do
    before do
      silence_side_effects!(:actuator_dispatch)
    end

    # 🔴 [UI.14] Пін на ЖИВИЙ вхід, і саме його бракувало роками. Кожен приклад
    # нижче подає власний рукописний літерал ВЕЛИКИМИ (`OPEN_VALVE`, `STOP`) —
    # тобто сюїта ходила входом, якого UI не виробляв ЖОДНОГО разу, поки картка
    # слала `open`/`close` і кожен клік по пожежному клапану давав 500. Тут
    # вантаж береться з розмітки, яку віддає САМА сторінка, тож приклад
    # червоніє на будь-якому майбутньому розходженні UI ⟷ модель, а не лише
    # на регістрі. Компонентна спека це половину не закриває: вона рендерить
    # повз маршрутизатор (`04_06 §B.2` BP #14).
    it "accepts the whole payload the actuator page actually renders" do
      sign_in_via_form(user, password: "password12345")
      get "/actuators/#{own_actuator.id}"
      expect(response).to have_http_status(:ok)

      # Береться ВЕСЬ query кнопки, не одне поле: саме неповнота вантажу й була
      # другою ногою дефекту (`duration_seconds` не слався зовсім, а модель
      # вимагає його `presence: true` → `create!` → 500). Пін на самий
      # `action_payload` її б не побачив.
      query = CGI.unescapeHTML(response.body[%r{/actuators/#{own_actuator.id}/execute\?([^"']+)}, 1].to_s)
      params = Rack::Utils.parse_nested_query(query)

      # Ліхтар: без нього приклад лишався б зеленим на сторінці ЗОВСІМ без кнопки.
      expect(params).to include("action_payload")

      post "/actuators/#{own_actuator.id}/execute", params: params

      expect(response).to have_http_status(:see_other)
      expect(own_actuator.commands.reload.last.command_payload).to eq(params["action_payload"])
    end

    it "creates and returns a command for the actuator" do
      post "/actuators/#{own_actuator.id}/execute",
           params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
           headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json

      expect(response).to have_http_status(:accepted)
      expect(response.parsed_body["command_id"]).to be_present
    end

    # [DOC-T.127] Відмова ВАЛІДАЦІЇ — 422, не 500. `create!` ніс `RecordInvalid` у
    # `rescue_from StandardError`, тож API-клієнт без `duration_seconds` чи з тривалістю
    # понад ліміт актуатора діставав 500 — а `04_03` сам каже, що `RecordInvalid`, який
    # долетів до бази, є пропущеним гардом. Ключ — `errors` (масив, гілка валідації), не
    # `error` (рядок, guard-гілки вище): гоча `backend` #25a, тож обидва ключі пінимо.
    it "rejects a command without duration_seconds with 422 and creates nothing" do
      expect do
        post "/actuators/#{own_actuator.id}/execute",
             params: { action_payload: "OPEN_VALVE" },
             headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json
      end.not_to change(ActuatorCommand, :count)

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"]).to be_an(Array).and(be_present)
      expect(response.parsed_body).not_to have_key("error")
    end

    # Ліміт звужено на САМОМУ актуаторі: фабрика ставить його рівним загальній стелі
    # `MAX_DURATION_S`, і тоді приклад судив би `numericality`, а не safety envelope.
    it "rejects a duration beyond the actuator's own safety envelope with 422" do
      own_actuator.update!(max_active_duration_s: 60)

      post "/actuators/#{own_actuator.id}/execute",
           params: { action_payload: "OPEN_VALVE", duration_seconds: 61 },
           headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json

      expect(response).to have_http_status(:unprocessable_content)
      expect(response.parsed_body["errors"].join).to include("60")
    end

    it "returns conflict when actuator already has pending command" do
      silence_side_effects!(:actuator_dispatch)
      own_actuator.commands.create!(
        user: user,
        command_payload: "TEST",
        duration_seconds: 10,
        status: :issued
      )

      post "/actuators/#{own_actuator.id}/execute",
           params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
           headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json

      expect(response).to have_http_status(:conflict)
    end

    # [SEC.25 Ф4] Той самий 409, але з браузера — і саме цей шлях буденний:
    # `button_to` в картці не дебаунситься жодним Stimulus, а звичайний клік не
    # несе `Idempotency-Key`, тож 400-гард його не перехоплює. Пін на ФОРМУ:
    # статус не змінювався, тож пін на нього лишався б зеленим і на блобі.
    it "redirects instead of blobbing JSON when the browser double-submits" do
      sign_in_via_form(user, password: "password12345")
      silence_side_effects!(:actuator_dispatch)
      own_actuator.commands.create!(
        user: user, command_payload: "TEST", duration_seconds: 10, status: :issued
      )

      post "/actuators/#{own_actuator.id}/execute",
           params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
           headers: { "Accept" => "text/html" }

      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(actuator_path(own_actuator))
      # Без цього рядка `error:` можна зняти — статус і ціль не змінились би.
      expect(flash[:error]).to be_present
      expect(response.media_type).not_to eq("application/json")
    end

    # 🔴 [SEC.25] Дзеркало приклада вище з боку УСПІХУ — саме його й бракувало.
    # Гілка відмови відповідала браузеру, а успішна оголошувала лише json і
    # turbo_stream, тож клік без JS не матчив жодного формату й давав 500 ПІСЛЯ
    # того, як наказ уже створено. Пін на форму + на КАТЕГОРІЮ: `pending`, бо
    # команда тут лише поставлена в чергу, а не виконана.
    it "відповідає редиректом, коли браузер шле звичайний text/html" do
      sign_in_via_form(user, password: "password12345")
      get "/actuators/#{own_actuator.id}" # сторінка, з якої тиснуть; вона ж показує плашку входу
      silence_side_effects!(:actuator_dispatch)

      expect {
        post "/actuators/#{own_actuator.id}/execute",
             params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
             headers: { "Accept" => "text/html" }
      }.to change(ActuatorCommand, :count).by(1)

      expect(response).to have_http_status(:see_other)
      expect(response).to redirect_to(actuator_path(own_actuator))
      expect(response.media_type).not_to eq("application/json")
      # Категорія несуча: `success` стверджував би виконання, якого ще не було.
      expect(flash[:pending]).to be_present
      expect(flash[:success]).to be_blank
    end

    # [ARCH.58] Протермінований наказ матеріалізує свій кінець лише при
    # poll-видачі, тож на мертвому шлюзі він лежить у `.pending` вічно — і без
    # `live_pending` тримав би 409 для всіх нових наказів назавжди. Сам TTL цього
    # НЕ лікує: гард його просто не бачив.
    it "протермінований наказ більше не тримає 409" do
      cmd = own_actuator.commands.create!(
        user: user, command_payload: "OPEN_VALVE", duration_seconds: 10,
        status: :issued, expires_at: 5.minutes.from_now
      )
      cmd.update_columns(expires_at: 1.minute.ago)

      post "/actuators/#{own_actuator.id}/execute",
           params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
           headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json

      expect(response).to have_http_status(:accepted)
    end

    # [ARCH.75, ⚖️ founder 2026-10-24] Межа шлюза — та сама, що в ERS, і відмова ДО запису:
    # доти `create!` проходив, людина читала «поставлено в чергу», а наказ за шлюзом на
    # обслуговуванні лежав без доставки (за несправним — його знімав прибиральник).
    { maintenance: "flash.actuators.gateway_maintenance", faulty: "flash.actuators.gateway_faulty" }.each do |state, key|
      it "refuses an ordinary command behind a gateway in #{state}" do
        own_gateway.update_columns(state: Gateway.states.fetch(state.to_s))

        expect {
          post "/actuators/#{own_actuator.id}/execute",
               params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
               headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json
        }.not_to change(ActuatorCommand, :count)

        expect(response).to have_http_status(:conflict)
        expect(response.parsed_body["error"]).to eq(I18n.t(key))
      end
    end

    # ⛔ [ARCH.58 ⊥ ARCH.75] Override межу шлюза МИНАЄ свідомо: його створення гасить
    # чергу, тож відмова лишила б живим OPEN, що чекає повернення шлюзу з обслуговування.
    it "lets an override STOP through a gateway under maintenance — and it cancels the queued OPEN" do
      queued = own_actuator.commands.create!(user: user, command_payload: "OPEN_VALVE",
                                             duration_seconds: 10, status: :issued)
      own_gateway.update_columns(state: Gateway.states.fetch("maintenance"))

      post "/actuators/#{own_actuator.id}/execute",
           params: { action_payload: "STOP", duration_seconds: 1 },
           headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json

      expect(response).to have_http_status(:accepted)
      expect(queued.reload.status).not_to eq("issued")
    end

    it "accepts a command behind a gateway that is updating firmware" do
      own_gateway.update_columns(state: Gateway.states.fetch("updating"))

      post "/actuators/#{own_actuator.id}/execute",
           params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
           headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json

      expect(response).to have_http_status(:accepted)
    end

    # [ARCH.58] In-flight гард НЕ сміє блокувати аварійну зупинку: інакше
    # оператор не може подати STOP саме тоді, коли в черзі щось є — тобто в
    # єдиному сценарії, заради якого override існує. Модельний виняток
    # (`dispatch_to_edge!`) без цього лишався б недосяжним із API.
    it "override-STOP проходить попри pending-наказ у черзі" do
      own_actuator.commands.create!(
        user: user, command_payload: "OPEN_VALVE", duration_seconds: 10, status: :issued
      )

      post "/actuators/#{own_actuator.id}/execute",
           params: { action_payload: "STOP", duration_seconds: 1 },
           headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json

      expect(response).to have_http_status(:accepted)
      expect(ActuatorCommand.find(response.parsed_body["command_id"]).priority).to eq("override")
    end

    # [FW.60] `STOP:5` більше не override: форму `ACTION:value` знято (двокрапка зсувала
    # Королеві поле токена), тож зіпсований STOP не обходить in-flight гард — 409 і
    # жодного запису, замість «прийнято» з наказом, який модель відкинула б.
    it "STOP з аргументом (STOP:5) НЕ обходить in-flight гард — 409, запис не створюється" do
      own_actuator.commands.create!(
        user: user, command_payload: "OPEN_VALVE", duration_seconds: 10, status: :issued
      )

      expect {
        post "/actuators/#{own_actuator.id}/execute",
             params: { action_payload: "STOP:5", duration_seconds: 1 },
             headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json
      }.not_to change(ActuatorCommand, :count)

      expect(response).to have_http_status(:conflict)
    end

    context "with idempotency key" do
      it "returns 400 when Idempotency-Key header is missing for JSON requests" do
        post "/actuators/#{own_actuator.id}/execute",
             params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
             headers: headers, as: :json

        expect(response).to have_http_status(:bad_request)
        expect(response.parsed_body["error"]).to include("Idempotency-Key")
      end

      # Клієнта впізнавали за `Accept` і тілом, а curl, fetch і axios їх не звужують: наказ без ключа
      # виконувався, і повтор після його завершення рушив би залізо вдруге.
      [ :json, :form ].product([ "*/*", "application/json, text/plain, */*", nil ]).each do |body, accept|
        it "demands the key from a client that sends #{body} under Accept #{accept.inspect}" do
          params, sent = { action_payload: "OPEN_VALVE", duration_seconds: 30 }, headers.merge("Accept" => accept)
          params, sent = params.to_json, sent.merge("Content-Type" => "application/json") if body == :json

          expect { post "/actuators/#{own_actuator.id}/execute", params: params, headers: sent }
            .not_to change(ActuatorCommand, :count)

          expect(response).to have_http_status(:bad_request)
        end
      end

      it "returns cached response on duplicate request with same Idempotency-Key" do
        idempotency_key = SecureRandom.uuid

        post "/actuators/#{own_actuator.id}/execute",
             params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
             headers: headers.merge("Idempotency-Key" => idempotency_key), as: :json

        expect(response).to have_http_status(:accepted)
        first_command_id = response.parsed_body["command_id"]

        # Simulate rack.response_finished callbacks with the real Rack SPEC arity —
        # Puma invokes them after flush as (env, status, headers, error).
        Array(request.env["rack.response_finished"]).each { |cb| cb.call(request.env, response.status, response.headers, nil) }

        # Retry with same Idempotency-Key — should return cached response
        post "/actuators/#{own_actuator.id}/execute",
             params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
             headers: headers.merge("Idempotency-Key" => idempotency_key), as: :json

        expect(response).to have_http_status(:accepted)
        expect(response.parsed_body["command_id"]).to eq(first_command_id)
      end

      # Ключ вимагали від кожного, а памʼятали лише в JSON-гілці: запит axios Rails читає як HTML, тож повтор
      # після виконання наказу рушив би залізо вдруге — попри ключ.
      it "remembers the key of a client whose Accept Rails reads as HTML, too" do
        order = { action_payload: "OPEN_VALVE", duration_seconds: 30 }
        sent = headers.merge("Idempotency-Key" => SecureRandom.uuid, "Accept" => "application/json, text/plain, */*")

        post "/actuators/#{own_actuator.id}/execute", params: order, headers: sent
        Array(request.env["rack.response_finished"]).each { |cb| cb.call(request.env, response.status, response.headers, nil) }
        own_actuator.commands.update_all(status: :confirmed) # виконано — 409 уже не стримує

        expect { post "/actuators/#{own_actuator.id}/execute", params: order, headers: sent }
          .not_to change(ActuatorCommand, :count)
        expect(response).to have_http_status(:accepted)
        expect(response.parsed_body["command_id"]).to eq(own_actuator.commands.sole.id)
      end

      it "writes idempotency cache via rack.response_finished callback" do
        idempotency_key = SecureRandom.uuid
        cache_key = "idempotency:actuator:#{own_actuator.id}:#{Digest::SHA256.hexdigest(idempotency_key)}"

        post "/actuators/#{own_actuator.id}/execute",
             params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
             headers: headers.merge("Idempotency-Key" => idempotency_key), as: :json

        expect(response).to have_http_status(:accepted)

        # In test env, rack.response_finished callbacks are collected but not
        # automatically invoked. Execute them manually with the real Rack SPEC
        # arity (env, status, headers, error) — the exact call Puma makes.
        callbacks = request.env["rack.response_finished"]
        expect(callbacks).to be_present

        callbacks.each { |cb| cb.call(request.env, response.status, response.headers, nil) }

        cached = Rails.cache.read(cache_key)
        expect(cached).to be_present
        expect(cached[:command_id]).to eq(response.parsed_body["command_id"])
        expect(cached[:status]).to eq("accepted")
      end

      it "creates separate commands for different Idempotency-Keys" do
        post "/actuators/#{own_actuator.id}/execute",
             params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
             headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json

        expect(response).to have_http_status(:accepted)
        first_id = response.parsed_body["command_id"]

        # Clear the pending command so second request doesn't get conflict
        own_actuator.commands.update_all(status: :delivered)

        post "/actuators/#{own_actuator.id}/execute",
             params: { action_payload: "CLOSE_VALVE", duration_seconds: 15 },
             headers: headers.merge("Idempotency-Key" => SecureRandom.uuid), as: :json

        expect(response).to have_http_status(:accepted)
        expect(response.parsed_body["command_id"]).not_to eq(first_id)
      end
    end
  end

  context "with format.html responses" do
    let(:html_headers) do
      { "Authorization" => "Bearer #{api_token}", "Accept" => "text/html" }
    end

    it "renders HTML for actuator index" do
      get "/clusters/#{own_cluster.id}/actuators", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end

    it "renders HTML for actuator show" do
      get "/actuators/#{own_actuator.id}", headers: html_headers
      expect(response).to have_http_status(:ok)
      expect(response.content_type).to include("text/html")
    end
  end

  describe "GET /actuator_commands/:id" do
    let(:own_command) do
      silence_side_effects!(:actuator_dispatch)
      own_actuator.commands.create!(
        user: user,
        command_payload: "OPEN_VALVE",
        duration_seconds: 30,
        status: :issued
      )
    end

    let(:other_command) do
      silence_side_effects!(:actuator_dispatch)
      other_actuator.commands.create!(
        user: create(:user, :forester, organization: other_organization),
        command_payload: "OPEN_VALVE",
        duration_seconds: 30,
        status: :issued
      )
    end

    it "returns the command status when the actuator belongs to the user's org" do
      get "/actuator_commands/#{own_command.id}", headers: headers, as: :json

      expect(response).to have_http_status(:ok)
      body = response.parsed_body
      expect(body["id"]).to eq(own_command.id)
      expect(body["actuator_id"]).to eq(own_actuator.id)
      expect(body["status"]).to eq("issued")
      expect(body).to have_key("command_payload")
      expect(body).to have_key("issued_at")
    end

    it "returns 404 for a command from another organization" do
      get "/actuator_commands/#{other_command.id}", headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "returns 404 for an unknown command id" do
      get "/actuator_commands/9999999", headers: headers, as: :json
      expect(response).to have_http_status(:not_found)
    end

    it "requires forester role" do
      subscriber = create(:user, organization: organization, role: :subscriber)
      token = subscriber.generate_token_for(:api_access)
      get "/actuator_commands/#{own_command.id}",
          headers: { "Authorization" => "Bearer #{token}" }, as: :json
      expect(response).to have_http_status(:forbidden)
    end

    # [I18N.2 · клас 2] HTML-гілки тут не існувало взагалі — запит із
    # `Accept: text/html` (а саме такий шле `<turbo-frame src=...>`) падав у
    # `UnknownFormat`. Це друга половина контракту: броадкаст несе locale-вільну
    # заглушку, і саме цей ендпоінт віддає кожному глядачеві фрагмент ЙОГО мовою.
    describe "html branch (turbo-frame pull)" do
      # Без `src`, бо self-referencing src Turbo не зациклює, а ГАСИТЬ: пише
      # `references itself` у консоль і лишає фрейм порожнім. Симптом тихий.
      it "renders the frame WITHOUT src" do
        get "/actuator_commands/#{own_command.id}", headers: headers

        expect(response).to have_http_status(:ok)
        expect(response.body).to include("command_status_frame_#{own_command.id}")
        expect(response.body).not_to include("src=")
      end

      it "renders the badge in the VIEWER's locale, not the producer's" do
        get "/actuator_commands/#{own_command.id}?locale=uk", headers: headers

        expect(response.body).to include("видано")
      end

      # Той самий org-scope, що й у JSON-гілці: обидві їдуть через `set_command`.
      it "keeps the tenant guard on the html branch too" do
        get "/actuator_commands/#{other_command.id}", headers: headers

        expect(response).to have_http_status(:not_found)
      end
    end
  end

  context "with turbo_stream format" do
    before do
      sign_in_via_form(user, password: "password12345")
      silence_side_effects!(:actuator_dispatch)
    end

    # 🔴 Тут статус приймався множиною {200, 202, 406, 500} під скопійованою
    # підставою «Phlex-компонент може не дорендеритись у тестовому середовищі,
    # зате шлях виконано». Твердження, що приймає 500, не може впасти в принципі
    # — і сама підстава виявилась ХИБНОЮ: виміряно, шлях стабільно віддає 200 з
    # `text/vnd.turbo-stream.html`. Тобто це був coverage-заради-coverage.
    # ⚠️ Підстава переказана, а НЕ процитована дослівно: англійський літерал у
    # прозі і копіюється в наступний файл, і тримає його грепо-позитивним, тобто
    # засліплює рівно ту перевірку, якою цей клас себе й міряє ([TEST.10]).
    #
    # 🧱 І заразом тут пінується інваріант ОСІ target-id, яку в асинхронному
    # тракті не тримає жоден гейт (`00_07` UI.4): у синхронній відповіді обидві
    # половини пари приїжджають РАЗОМ, тож їхню згоду можна порівняти самою
    # відповіддю, без машинерії. Саме розходження цих двох рядків дало три
    # історичні баги цієї осі, і `actuator_{id}` — вижила половина третього.
    it "renders a turbo_stream whose target matches the id it actually renders" do
      post "/actuators/#{own_actuator.id}/execute",
           params: { action_payload: "OPEN_VALVE", duration_seconds: 30 },
           headers: { "Accept" => "text/vnd.turbo-stream.html" }

      expect(response).to have_http_status(:ok)
      expect(response.media_type).to eq("text/vnd.turbo-stream.html")

      target = response.body[/<turbo-stream[^>]*\btarget="([^"]+)"/, 1]
      expect(target).to eq("actuator_#{own_actuator.id}")
      expect(response.body).to include(%(id="#{target}"))
    end

    # Протокол реагування може поставити новий наказ за хвилину після зупинки — кнопка мусить
    # пережити власне натискання, інакше другий STOP можливий лише після перезавантаження.
    it "лишає «Аварійну зупинку» на картці після першого STOP" do
      post "/actuators/#{own_actuator.id}/execute",
           params: { action_payload: "STOP", duration_seconds: 1 },
           headers: { "Accept" => "text/vnd.turbo-stream.html" }

      form = Nokogiri::HTML.fragment(response.body[%r{<template>(.*)</template>}m, 1]).at_css("form")
      expect(form["action"]).to eq("/actuators/#{own_actuator.id}/execute?action_payload=STOP&duration_seconds=1")
    end
  end
end
