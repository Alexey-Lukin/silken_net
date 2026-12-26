# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Downlink::PendingQueueService do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:gateway) { create(:gateway, cluster: cluster, state: :idle) }
  let!(:key_record) { create(:hardware_key, device_uid: gateway.uid) }

  before { Rails.cache.clear }

  def decrypt_inner(envelope, key: key_record.binary_key)
    cipher = OpenSSL::Cipher.new("aes-256-cbc").decrypt
    cipher.key = key
    cipher.iv = envelope.byteslice(0, 16)
    cipher.padding = 0
    plain = cipher.update(envelope.byteslice(16, envelope.bytesize)) + cipher.final
    expect(plain.getbyte(0)).to eq(0x9C) # time-sync конверт завжди перший
    plain.byteslice(5, plain.bytesize)
  end

  def poll(query = {})
    described_class.poll_reply(gateway: gateway, query: query)
  end

  describe "порожня черга" do
    it "віддає time-only конверт (32 Б): кожен poll = RTC-sync Королеви" do
      envelope = poll

      expect(envelope.bytesize).to eq(32)
      expect(decrypt_inner(envelope).bytes).to all(eq(0))
    end

    it "без KEYC → nil (CoapGate відповість 4.04, Queen не почне decrypt)" do
      key_record.destroy!

      expect(poll).to be_nil
    end

    it "шифрує СТАРИМ ключем у Dual-Key Grace (Королева ще не підтвердила ротацію)" do
      key_record.update!(previous_aes_key_hex: "ee" * 32)

      envelope = poll

      expect { decrypt_inner(envelope, key: key_record.binary_previous_key) }.not_to raise_error
    end
  end

  describe "CMD (найпріоритетніший)" do
    let(:actuator) { create(:actuator, gateway: gateway) }
    let!(:command) { create(:actuator_command, actuator: actuator) }

    def echo(token) = poll({ "cmd" => token })

    # Рядки одного кроку ERS ділять `created_at`, тож порядок видачі в межах кроку тримає
    # лише id-tie-break `ActuatorCommand.by_priority` — і черга мусить ним користуватись.
    # Id задано НАВСПАК порядку вставки: інакше seq scan віддав би порядок id задарма.
    it "видає нічию за created_at у порядку id" do
      now = Time.current
      create(:actuator_command, actuator: actuator, priority: :high, created_at: now, id: 900_002)
      first = create(:actuator_command, actuator: actuator, priority: :high, created_at: now, id: 900_001)

      expect(decrypt_inner(poll)).to include(first.idempotency_token)
    end

    it "видає CMD-рядок у форматі воркера — dispatch! сам по собі НЕ просуває lifecycle далі" do
      inner = decrypt_inner(poll)

      expected = "CMD:#{command.command_payload}:#{command.duration_seconds}:" \
                 "#{command.actuator_id}:#{command.idempotency_token}"
      expect(inner.byteslice(0, expected.bytesize)).to eq(expected)

      command.reload
      expect(command.status).to eq("sent")
      expect(actuator.reload.state).to eq("idle")
      expect(ResetActuatorStateWorker.jobs).to be_empty
    end

    # [FW.63] Сама діра, яку пункт закриває: раніше 2.05 губилась і команда
    # зникала назавжди з брехливим "confirmed" слідом. Тепер втрачена відповідь
    # просто повторює той самий конверт: Королева його ще не бачила, а повтор уже
    # виконаного гасить Cmd_Dedup_Check — до її ребуту (docs/03_02 §6).
    it "без echo той самий конверт re-serve'иться (втрачена 2.05 не губить CMD назавжди)" do
      first_inner = decrypt_inner(poll)
      second_inner = decrypt_inner(poll)

      expect(first_inner).to eq(second_inner)
      expect(command.reload.status).to eq("sent")
    end

    # [FW.60] Контракт локатора Королеви (`firmware/queen/cmd_token.h`): токен — ОСТАННЄ
    # поле конверта, і після "CMD:" стоять рівно три роздільники, бо ACTION двокрапки
    # не несе (`ActuatorCommand::ALLOWED_PAYLOAD_FORMAT`). Пін на Rails-боці — щоб
    # майбутня зміна формату payload не повернула зсув поля токена мовчки.
    it "токен стоїть ОСТАННІМ полем, а після CMD: рівно три роздільники" do
      inner = decrypt_inner(poll)
      text = inner.byteslice(0, inner.index("\x00") || inner.bytesize)
      fields = text.split(":")

      expect(fields.first).to eq("CMD")
      expect(fields.last).to eq(command.idempotency_token)
      expect(fields.size).to eq(5)
    end

    it "echo (?cmd=token) завершує lifecycle: acknowledged + actuator active + Reset заплановано" do
      decrypt_inner(poll)

      decrypt_inner(echo(command.idempotency_token))

      command.reload
      expect(command.status).to eq("acknowledged")
      expect(actuator.reload.state).to eq("active")
      expect(ResetActuatorStateWorker.jobs.sole["args"]).to eq([ command.id ])
    end

    it "echo просуває чергу: НАСТУПНА команда видається лише ПІСЛЯ acknowledge першої" do
      second = create(:actuator_command, actuator: actuator)

      expect(decrypt_inner(poll)).to include(command.idempotency_token)  # перша, :sent
      expect(decrypt_inner(poll)).to include(command.idempotency_token)  # без echo — та сама

      decrypt_inner(echo(command.idempotency_token))                    # тепер acknowledged

      expect(decrypt_inner(poll)).to include(second.idempotency_token)   # тепер друга
    end

    it "echo без ЖОДНОЇ .status_sent-команди на цей токен — безпечний no-op" do
      decrypt_inner(poll) # command → :sent, але з ІНШИМ токеном

      expect { decrypt_inner(echo(SecureRandom.uuid)) }.not_to raise_error
      expect(command.reload.status).to eq("sent")
    end

    it "echo НЕ акноледжить команду ІНШОГО gateway за збігом токена (scope по gateway_id)" do
      foreign = create(:actuator_command, actuator: create(:actuator, gateway: create(:gateway, cluster: cluster)))

      decrypt_inner(echo(foreign.idempotency_token))

      expect(foreign.reload.status).to eq("issued")
    end

    it "повторний echo вже-acknowledged токена — ідемпотентний no-op (Reset НЕ переозброюється вдруге)" do
      decrypt_inner(poll)
      decrypt_inner(echo(command.idempotency_token))
      ResetActuatorStateWorker.jobs.clear

      expect { decrypt_inner(echo(command.idempotency_token)) }.not_to raise_error
      expect(ResetActuatorStateWorker.jobs).to be_empty
    end

    # 🔴 [ARCH.75] Гілка не косметична: голий `mark_active!` на вже активному
    # актуаторі кидає `AASM::InvalidTransition`, а тут ми в синхронному
    # reply-шляху coap-демона — виняток лишив би `reply` непризначеним, тож
    # poll помер би БЕЗ ВІДПОВІДІ разом із ratchet, OTA-hint і time-sync.
    # Подовження/override на активний пристрій — легальний потік, і саме він
    # найімовірніший під час пожежі. [FW.63] Guard тепер стоїть на ECHO-кроці,
    # не на dispatch! — dispatch! actuator взагалі не чіпає.
    it "друга команда на ВЖЕ активний актуатор echo'иться без AASM::InvalidTransition" do
      actuator.update!(state: :active)
      decrypt_inner(poll)

      expect { decrypt_inner(echo(command.idempotency_token)) }.not_to raise_error
      expect(command.reload.status).to eq("acknowledged")
      expect(actuator.reload.state).to eq("active")
    end

    # Пристрій, що стоїть, STOP дістає буденно: сторож безпеки сам ставить `idle` тією ж транзакцією, що кладе STOP.
    it "echo of a STOP leaves an idle actuator idle and never claims an activation" do
      stop = create(:actuator_command, actuator: actuator, command_payload: "STOP", duration_seconds: 1)
      decrypt_inner(poll)

      decrypt_inner(echo(stop.idempotency_token))

      expect(actuator.reload).to have_attributes(state: "idle", last_activated_at: nil)
      ResetActuatorStateWorker.drain
      expect(stop.reload.status).to eq("confirmed")
    end

    # Обидва записи echo-кроку — одна транзакція: RecordInvalid на acknowledge! не сміє
    # лишити актуатор `active` без підтвердженого наказу — у свіпа безпеки для такого
    # немає вікна. Тривалість понад протокольну стелю робить перехід невалідним чесно.
    it "RecordInvalid на acknowledge! відкочує й активацію актуатора" do
      decrypt_inner(poll)
      command.update_columns(duration_seconds: ActuatorCommand::MAX_DURATION_S + 1)

      decrypt_inner(echo(command.idempotency_token))

      expect(actuator.reload.state).to eq("idle")
      expect(command.reload.status).not_to eq("acknowledged")
    end

    # [FW.63] Стара версія цього тесту доводила регрес acknowledged→sent, бо
    # dispatch!+mark_active!+acknowledge! колись писались ТРЬОМА викликами в
    # одній транзакції build-часу. dispatch! тепер єдиний одиночний запис —
    # той клас гонки зник разом із причиною. Ризик 2-writes (mark_active! +
    # acknowledge!) переїхав в observe_delivered_command! (ECHO-крок); тут
    # лишається дешевший, але реальний доказ: stale-копія команди, завантажена
    # ДО echo, все одно безпечна (AASM save! пише без WHERE на старий стан).
    it "застаріла копія команди на ECHO-кроці не кидає й не регресує статус (LEAVE)" do
      decrypt_inner(poll)
      stale_copy = ActuatorCommand.find(command.id)

      decrypt_inner(echo(command.idempotency_token))
      expect(command.reload.status).to eq("acknowledged")

      expect(stale_copy.may_acknowledge?).to be(true) # локально й досі :sent
      expect { stale_copy.acknowledge! }.not_to raise_error
      expect(command.reload.status).to eq("acknowledged") # той самий термінальний стан, без регресу
    end

    it "протермінована команда фейлиться і пропускається (не блокує чергу)" do
      command.update_columns(expires_at: 1.minute.ago)

      inner = decrypt_inner(poll)

      expect(inner.bytes).to all(eq(0))
      expect(command.reload.status).to eq("failed")
    end

    it "CMD понад стелю конверта Queen фейлиться гучно, не тихо ріжеться" do
      # command_payload text — валідацію обходимо update_columns, як робив би
      # майбутній ширший формат; стеля = MAX_ENVELOPE_BYTES (560).
      command.update_columns(command_payload: "A" * 600)

      inner = decrypt_inner(poll)

      expect(inner.bytes).to all(eq(0))
      expect(command.reload.status).to eq("failed")
      expect(command.error_message).to include("стелю")
    end

    it "чужа команда (інший gateway) не видається" do
      command.update!(actuator: create(:actuator, gateway: create(:gateway, cluster: cluster)))

      expect(decrypt_inner(poll).bytes).to all(eq(0))
    end

    # 🔴 [ARCH.75] Найгостріший клас, знайдений виміром: `EmergencyResponseService`
    # пише `insert_all` (валідації обходить) і до ARCH.75 різав тривалість за
    # власною константою 3600, не за `actuator.max_active_duration_s` (тепер
    # `can_sustain?` відсіює актуатор ДО запису) — а сіди везуть
    # клапан зі стелею 300 і сирену зі 120. Тоді КОЖЕН AASM-перехід такого
    # наказу б'ється об валідацію, включно з TTL-прибиранням. Демон виняток
    # ЛОВИТЬ (`rescue StandardError`), але `reply` лишається непризначеним —
    # `socket.send` не відбувається: poll назавжди без відповіді, разом із ним
    # мертві ratchet, OTA-hint і time-sync шлюза.
    describe "наказ, який неможливо зберегти" do
      let(:capped) { create(:actuator, gateway: gateway, max_active_duration_s: 60) }

      before do
        ActuatorCommand.insert_all([ {
          actuator_id: capped.id, command_payload: "OPEN_VALVE", duration_seconds: 3600,
          status: ActuatorCommand.statuses[:issued], priority: ActuatorCommand.priorities[:high],
          idempotency_token: SecureRandom.uuid, expires_at: 15.minutes.from_now,
          created_at: Time.current, updated_at: Time.current
        } ])
      end

      it "не валить poll — конверт віддається" do
        expect { poll }.not_to raise_error
      end

      it "виносить невалідний наказ із черги як failed із причиною — і каже про це його сторінці" do
        allow(Turbo::StreamsChannel).to receive(:broadcast_refresh_to)

        poll

        bad = capped.commands.sole
        expect(bad.reload.status).to eq("failed")
        expect(bad.error_message).to include("не проходить власну валідацію")
        expect(Turbo::StreamsChannel).to have_received(:broadcast_refresh_to).with([ capped, :commands ])
      end

      it "не блокує видачу ВАЛІДНОГО наказу того ж шлюза" do
        expect(decrypt_inner(poll)).to include("CMD:#{command.command_payload}")
      end

      # [FW.63] Невалідний АКТУАТОР (mark_active!) більше НЕ може зʼявитись тут:
      # actuator_command_payload пише лише dispatch! (сама команда). Сценарій
      # «хворий актуатор» переїхав нижче, у контекст echo — саме там тепер
      # відбувається mark_active!.
      it "протермінований невалідний наказ теж виноситься (fail! інакше б'ється об ту саму валідацію)" do
        capped.commands.sole.update_columns(expires_at: 1.minute.ago)

        expect { poll }.not_to raise_error
        expect(capped.commands.sole.reload.status).to eq("failed")
      end
    end

    # [FW.63] Невдале підтвердження луною. Луна вже ДОВЕЛА доставку, тож лишити наказ
    # `:sent` означає видавати його наново на КОЖНОМУ poll'і (`may_dispatch?` = false —
    # ревалідації немає), а Королева дедупить і знову несе той самий токен: голова черги
    # з'їдає кожен слот кожного флашу, і решта наказів шлюзу голодує до його TTL.
    # Наказ виноситься з черги, а причина називає СПРАВЖНЬОГО винуватця — інакше хворий
    # актуатор записувався б провиною наказу.
    describe "echo, чиє підтвердження не проходить валідацію" do
      let(:neighbour) { create(:actuator, gateway: gateway) }

      it "оператор знизив стелю актуатора між видачею й луною: наказ виноситься, черга йде далі" do
        waiting = create(:actuator_command, actuator: neighbour, priority: :low)
        decrypt_inner(poll)
        actuator.update_columns(max_active_duration_s: command.duration_seconds - 1)

        expect { decrypt_inner(echo(command.idempotency_token)) }.not_to raise_error

        expect(command.reload.status).to eq("failed")
        expect(command.error_message).to include("Луна підтвердила доставку", "наказ не проходить")
        expect(ResetActuatorStateWorker.jobs).to be_empty
        expect(decrypt_inner(poll)).to include(waiting.idempotency_token)
      end

      # [FW.63 · ⚖️ делеговано 2026-09-28] Людський слід винесеного EWS-наказу: без нього
      # людина бачила б лише бейдж, а хворий запис мовчки з'їдав би кожен наступний наказ.
      # Ключ під наявним типом (не новий тип), дедуп — per-event, як у протухання.
      it "EWS-наказ, отриманий шлюзом, але не записаний, лишає алерт «отримано, не записано»" do
        fire = create(:ews_alert, :fire, cluster: cluster, tree: create(:tree, cluster: cluster))
        ews = create(:actuator_command, :high_priority, actuator: neighbour, ews_alert: fire)
        expect(decrypt_inner(poll)).to include(ews.idempotency_token) # :high видається першим → :sent
        neighbour.update_columns(max_active_duration_s: ews.duration_seconds - 1)

        expect { decrypt_inner(echo(ews.idempotency_token)) }
          .to change { EwsAlert.alert_type_emergency_response_undeliverable.where(message_key: "emergency_response_unrecorded").count }.by(1)

        trail = EwsAlert.where(message_key: "emergency_response_unrecorded").sole
        expect(trail.message_params).to include("actuator_id" => neighbour.id, "ews_alert_id" => fire.id)
        expect(ews.reload.status).to eq("failed")
      end

      it "наказ оператора (без EWS-тривоги) такого алерту не лишає — його свідок бачить бейдж" do
        decrypt_inner(poll)
        actuator.update_columns(max_active_duration_s: command.duration_seconds - 1)

        expect { decrypt_inner(echo(command.idempotency_token)) }
          .not_to change { EwsAlert.where(message_key: "emergency_response_unrecorded").count }
      end

      it "невалідний АКТУАТОР: наказ виноситься, а причина називає актуатор, не наказ" do
        sick = create(:actuator, gateway: gateway)
        good = create(:actuator_command, actuator: sick, duration_seconds: 30, priority: :high)
        expect(decrypt_inner(poll)).to include(good.idempotency_token) # :high видається першим → :sent
        sick.update_columns(name: nil)

        expect { decrypt_inner(echo(good.idempotency_token)) }.not_to raise_error

        expect(good.reload.status).to eq("failed")
        expect(good.error_message).to include("Луна підтвердила доставку", "актуатор")
        expect(good.error_message).not_to include("наказ не проходить")
        expect(sick.reload.state).to eq("idle")
        expect(decrypt_inner(poll)).to include(command.idempotency_token) # черга не голодує
      end

      # Слід пишеться асинхронно й лише з актором: без `oracle_executioner` гілка мовчки
      # скіпнула б запис, і нуль джоб означав би «не дійшли», а не «не пишемо».
      it "лишає слід переходу sent → failed із причиною луни" do
        create(:user, :super_admin, email_address: User::ORACLE_EXECUTIONER_EMAIL)
        decrypt_inner(poll)
        actuator.update_columns(max_active_duration_s: command.duration_seconds - 1)
        AuditLogWorker.jobs.clear

        decrypt_inner(echo(command.idempotency_token))

        trail = AuditLogWorker.jobs.map { |job| job["args"].first }
                              .find { |attrs| attrs["action"] == "actuator_to_failed" }
        expect(trail["metadata"]).to include("from" => "sent", "to" => "failed",
                                             "reason" => "echo_unpersistable")
      end

      # `from` — стан у БД до виносу, а не вивід із шляху: невалідний `:sent`, що протух
      # без луни, фейлиться на TTL-гілці, і слід мусить казати `sent`, не `issued`.
      it "слід невалідного :sent, протухлого без луни, починається з sent" do
        create(:user, :super_admin, email_address: User::ORACLE_EXECUTIONER_EMAIL)
        decrypt_inner(poll)
        actuator.update_columns(max_active_duration_s: command.duration_seconds - 1)
        command.update_columns(expires_at: 1.minute.ago)
        AuditLogWorker.jobs.clear

        decrypt_inner(poll)

        trail = AuditLogWorker.jobs.map { |job| job["args"].first }
                              .find { |attrs| attrs["action"] == "actuator_to_failed" }
        expect(trail["metadata"]).to include("from" => "sent", "reason" => "unpersistable")
      end
    end
  end

  describe "0x9E ratchet (gated FW.17)" do
    # Дерево, яке чули, — як його пише продакшн: grace закривають кадри живого вузла.
    let!(:tree) { create(:tree, cluster: cluster, last_seen_at: 1.hour.ago) }
    let!(:tree_key) do
      create(:hardware_key, :for_tree, tree: tree, key_version: 3,
             previous_aes_key_hex: "cd" * 16, downlink_frame_counter: 7)
    end

    it "мовчить, поки FW17-гейт зачинений (той самий guard, що воркер)" do
      allow(HardwareKeyService).to receive(:ratchet_dispatch_enabled?).and_return(false)

      expect(decrypt_inner(poll).bytes).to all(eq(0))
    end

    # [FW.17 · 03_05 §2.5] Кадр — адресний CCM під ПОПЕРЕДНІМ ключем: вузол у grace
    # ще тримає саме його. Очікуваний кадр збирається незалежно, прямо примітивом —
    # виклик того самого CommandFrame тут був би тавтологією.
    it "derivable з Dual-Key Grace: незавершена ротація → 0x9E(key_version) під попереднім ключем" do
      allow(HardwareKeyService).to receive(:ratchet_dispatch_enabled?).and_return(true)

      inner = decrypt_inner(poll)

      expected = Cryptography::LoraCcm.encrypt_downlink(
        key: [ "cd" * 16 ].pack("H*"), opcode: 0x9E,
        did_bytes: [ Cryptography::KeyRatchet.did_to_u32(tree.did) ].pack("N"),
        dlfc: 7, body: [ 3 ].pack("v")
      )
      expect(inner.byteslice(0, expected.bytesize)).to eq(expected)
    end

    it "мовчить про grace без виданого DLFC — Солдат DLFC 0 не прийме, а виняток глушив би кластер" do
      allow(HardwareKeyService).to receive(:ratchet_dispatch_enabled?).and_return(true)
      tree_key.update!(downlink_frame_counter: 0)

      expect(decrypt_inner(poll).bytes).to all(eq(0))
    end

    # 🔴 Третій стан, і він НЕ дорівнює жодному з двох вище: гейт ВІДЧИНЕНО, а
    # джерела ротації в кластері немає. Різниця не академічна — «мовчить, бо
    # заборонено» і «мовчить, бо нема з чого вивести» ведуть до протилежних дій
    # оператора, а на дроті вони невідрізнимі (обидва = нулі в конверті). Доти
    # виконувалась лише перша гілка, тож регресія, що почала б віддавати 0x9E з
    # НЕротованого ключа (напр. знятий `where.not(previous_aes_key_hex: nil)`),
    # проходила б зеленою: Солдат дістав би наказ ратчетитись у версію, якої
    # ніхто не роздавав.
    # [FW.17] Grace після re-provision (версія 0, нова епоха — 03_05 §3.8) закриває MIC, а
    # не 0x9E; `CommandFrame.rotate_key` з версії 0 кадру не будує, і без фільтра версії цей grace валив би
    # poll-деривацію всього кластера, щойно гейт ратчета відчинять.
    it "мовчить про grace після re-provision — версія 0 не є ротацією" do
      allow(HardwareKeyService).to receive(:ratchet_dispatch_enabled?).and_return(true)
      tree_key.update!(key_version: 0, epoch: 1)

      expect(decrypt_inner(poll).bytes).to all(eq(0))
    end

    it "мовчить, коли гейт ВІДЧИНЕНО, але незавершеної ротації в кластері немає" do
      allow(HardwareKeyService).to receive(:ratchet_dispatch_enabled?).and_return(true)
      tree_key.update!(previous_aes_key_hex: nil)

      expect(decrypt_inner(poll).bytes).to all(eq(0))
    end

    # [FW.17] Межа живучості: Королева стріляє `0x9E` лише в почутий DID, тож grace
    # мовчазного дерева кадру не дає — ні тому, кого не чули довше за поріг тиші, ні
    # тому, кого не чули ніколи.
    it "мовчить про grace дерева, якого не чули довше за поріг тиші або не чули ніколи" do
      allow(HardwareKeyService).to receive(:ratchet_dispatch_enabled?).and_return(true)

      tree.update_column(:last_seen_at, (Tree::SILENCE_THRESHOLD + 1.hour).ago)
      expect(decrypt_inner(poll).bytes).to all(eq(0))

      tree.update_column(:last_seen_at, nil)
      expect(decrypt_inner(poll).bytes).to all(eq(0))
    end

    it "мертвий Солдат із давнішим grace сходинку не тримає — живе дерево кластера дістає свій 0x9E" do
      allow(HardwareKeyService).to receive(:ratchet_dispatch_enabled?).and_return(true)
      dead = create(:tree, cluster: cluster, last_seen_at: 3.days.ago)
      create(:hardware_key, :for_tree, tree: dead, key_version: 2,
             previous_aes_key_hex: "ab" * 16, downlink_frame_counter: 5)
        .update_column(:updated_at, 2.days.ago) # найстаріший grace — доти саме він займав сходинку

      inner = decrypt_inner(poll)

      expected = Cryptography::LoraCcm.encrypt_downlink(
        key: [ "cd" * 16 ].pack("H*"), opcode: 0x9E,
        did_bytes: [ Cryptography::KeyRatchet.did_to_u32(tree.did) ].pack("N"),
        dlfc: 7, body: [ 3 ].pack("v")
      )
      expect(inner.byteslice(0, expected.bytesize)).to eq(expected)
    end
  end

  describe "OTA-hint + chunk-server" do
    let(:firmware) { create(:bio_contract_firmware, bytecode_payload: "AB" * 64) }

    # Писач-диспетчер пакує при таргетингу (coap сам не пакує — Ota::PackageStore).
    before do
      gateway.update!(pending_firmware_id: firmware.id)
      Ota::PackageStore.warm!(firmware, cluster.id)
    end

    it "hint [0x9F][fw_id:4][total:2] + state=:updating з ota_started_at (ARCH.59-якір)" do
      inner = decrypt_inner(poll)

      expect(inner.getbyte(0)).to eq(0x9F)
      fw_id, total = inner.byteslice(1, 6).unpack("Nn")
      expect(fw_id).to eq(firmware.id)
      expect(total).to be > 0
      expect(gateway.reload.state).to eq("updating")
      expect(gateway.ota_started_at).to be_present
    end

    # Hint кампанії не затримує стан, а стан не сміє минути свого виходу: `faulty` знімає свіп разом із тривогою
    # (ланцюг цілком — `gateway_staleness_sweep_worker_spec`), `maintenance` — людина.
    %i[faulty maintenance].each do |state|
      it "видає hint і шлюзу в #{state}, але стану не переписує" do
        gateway.update!(state: state)

        expect(decrypt_inner(poll).getbyte(0)).to eq(0x9F)
        expect(gateway.reload.state).to eq(state.to_s)
      end
    end

    # [ARCH.59] Якір міряє вік КАМПАНІЇ, не вік передачі: його ставить диспетчер
    # при таргетингу, і перший hint НЕ сміє його обнулити. Інакше шлюз, що поллить
    # рідко, щоразу отримував би свіжий годинник — і кампанія, яка провисіла добу
    # без анонсу, діставала б повне вікно заново.
    it "зберігає якір диспетчера — перший hint його НЕ перезаписує" do
      dispatched_at = 3.hours.ago
      gateway.update!(ota_started_at: dispatched_at)

      poll

      expect(gateway.reload.ota_started_at).to be_within(1.second).of(dispatched_at)
    end

    it "CMD пріоритетніший за OTA-hint" do
      actuator = create(:actuator, gateway: gateway)
      create(:actuator_command, actuator: actuator)

      expect(decrypt_inner(poll).byteslice(0, 4)).to eq("CMD:")
    end

    it "chunk-server віддає чанк за (v, ch) і nil поза межами/на чужу версію" do
      packages = OtaPackagerService.prepare(
        firmware, chunk_size: OtaChunkable::CHUNK_SIZE, cluster_id: cluster.id
      )[:packages].to_a

      fetched = described_class.ota_chunk_reply(
        gateway: gateway, query: { "v" => firmware.id.to_s, "ch" => "0" }
      )
      expect(decrypt_inner(fetched).byteslice(0, packages[0].bytesize)).to eq(packages[0])

      expect(described_class.ota_chunk_reply(
        gateway: gateway, query: { "v" => firmware.id.to_s, "ch" => packages.size.to_s }
      )).to be_nil
      expect(described_class.ota_chunk_reply(
        gateway: gateway, query: { "v" => (firmware.id + 99).to_s, "ch" => "0" }
      )).to be_nil
    end

    # [FW.60] Метрику OTA_CHUNKS_SENT_TOTAL пише лише цей тракт: видані чанки, не запити.
    it "лічить виданий чанк у OTA_CHUNKS_SENT_TOTAL і мовчить на відхиленому запиті" do
      metric = SilkenNet::Metrics::OTA_CHUNKS_SENT_TOTAL
      labels = { firmware_version: firmware.version.to_s }
      before_val = metric.get(labels: labels)

      described_class.ota_chunk_reply(gateway: gateway, query: { "v" => firmware.id.to_s, "ch" => "0" })
      expect(metric.get(labels: labels) - before_val).to eq(1)

      described_class.ota_chunk_reply(gateway: gateway, query: { "v" => (firmware.id + 99).to_s, "ch" => "0" })
      expect(metric.get(labels: labels) - before_val).to eq(1)
    end

    # 🔴 Гард «без KEYC → nil» мав пін лише на ОДНОМУ з двох входів (`poll_reply`,
    # див. «порожня черга»), а chunk-сервер — окрема точка входу CoapGate й окремий
    # `return nil unless encryption_key`. Дзеркало наполовину: зняття гарда саме тут
    # лишалось зеленим, а ціна — конверт, зашифрований НЕ тим ключем (або виняток
    # усередині синхронного reply-шляху демона), тобто шлюз без провізії тягнув би
    # чанки прошивки замість чесної 4.04.
    it "chunk-сервер теж fail-closed без KEYC — гард стоїть на ОБОХ входах" do
      key_record.destroy!

      expect(described_class.ota_chunk_reply(
        gateway: gateway, query: { "v" => firmware.id.to_s, "ch" => "0" }
      )).to be_nil
    end

    # 🔴 [ARCH.75] Єдиний шлях цього файла, який не виконувався ЖОДНОГО разу —
    # виміряно coverage'ом, не оком (решта негативних гілок уже доведена сусідами
    # вище). Backstop стоїть на ВЖЕ ЗАШИФРОВАНОМУ конверті, і досяжний він лише
    # звідси: `oversized?(inner)` питається на CMD-сходинці, а чанк іде в `envelope`
    # без жодної перевірки розміру — тобто підняття `OtaChunkable::CHUNK_SIZE`
    # детонувало б саме тут. Вироджуємось у time-only (Королева лишається з живим
    # RTC-sync), а не шлемо конверт, який вона мовчки відкине ще до decrypt.
    it "чанк понад стелю конверта вироджується в time-only, а не їде на мовчазне відкидання" do
      stub_const("#{described_class}::MAX_ENVELOPE_BYTES", 40)

      fetched = described_class.ota_chunk_reply(
        gateway: gateway, query: { "v" => firmware.id.to_s, "ch" => "0" }
      )

      expect(fetched.bytesize).to eq(32)
      expect(decrypt_inner(fetched).bytes).to all(eq(0))
    end

    it "спостережене підтвердження: fw=<pending> глушить кампанію і ставить версію" do
      decrypt_inner(poll) # hint → updating

      poll({ "fw" => firmware.id.to_s })

      gateway.reload
      expect(gateway.pending_firmware_id).to be_nil
      expect(gateway.state).to eq("idle")
      expect(gateway.firmware_version).to eq(firmware.version)
    end

    it "fw=0 (ребут Королеви) НЕ глушить кампанію — hint повторюється (idempotent re-fetch)" do
      2.times { expect(decrypt_inner(poll({ "fw" => "0" })).getbyte(0)).to eq(0x9F) }

      expect(gateway.reload.pending_firmware_id).to eq(firmware.id)
    end

    # [FW.60 case 5, тріаж `04_06 §B.4` 2026-09-09] Точна пара, яку `GatewayStalenessSweepWorker`
    # називає «unannounced» [ARCH.59]: `pending_firmware_id` присутній, а СТАН
    # НЕ `:updating`. Тест вище доводить ІНШУ половину пари — `fw=` приходить,
    # поки шлюз УЖЕ `:updating` (нормальний, анонсований шлях). Тут — інверсія:
    # шлюз лишається в СТОРОННЬОМУ стані, а `fw=` тим не менш підтверджує
    # доставку. `observe_delivered_firmware!` не питає СТАН у своєму гарді
    # (`return unless pending_id && delivered_id >= pending_id`), тож завершує
    # бухгалтерію незалежно від нього — а ternary `@gateway.updating? ? :idle :
    # @gateway.state` МУСИТЬ зберегти чужий стан, не силоміць повернути шлюз в
    # :idle (той стан йому не належить — це не ВІН поставив :updating).
    it "на межі 'unannounced' (pending присутній, стан НЕ updating) не форсує :idle" do
      gateway.update!(state: :active, ota_started_at: 2.hours.ago)

      poll({ "fw" => firmware.id.to_s })

      gateway.reload
      expect(gateway.pending_firmware_id).to be_nil
      expect(gateway.firmware_version).to eq(firmware.version)
      expect(gateway.state).to eq("active") # НЕ форсовано :idle — шлюз не був НАШИМ updating
    end
  end

  # 🔴 [FW.68] Кампанія живе лише в RAM Королеви, а дерева збирають її тижнями: мовчання сервера після ребуту посеред
  # роздачі лишило б на старому контракті всіх, хто ще не зібрав. Кампанію видає справжній диспетчер, ребут приносить
  # пульс, як у тракті, а кожен poll, як у демона, читає рядок шлюзу наново.
  describe "Королева ребутнулась посеред роздачі" do
    let(:firmware) { create(:bio_contract_firmware, bytecode_payload: "AB" * 64) }

    before { pulse(uptime: 5000, ago: 1.hour) } # живе давно; ера — звідси ж, без пульсу диспетчер відмовить

    def pulse(uptime:, ago: 0.seconds, flags: 0)
      GatewayTelemetryWorker.new.perform(gateway.uid, { "uptime_min" => uptime, "cifo_fill" => 0, "flags" => flags },
                                         ago.ago.utc.iso8601(6))
    end

    def dispatch!(version)
      Ota::DeploymentDispatcherService.call(firmware: version, organization: organization,
                                            actor: create(:user, organization: organization))
    end

    def says(fw) = decrypt_inner(described_class.poll_reply(gateway: Gateway.find(gateway.id), query: { "fw" => fw.to_s }))

    def deliver!(version)
      dispatch!(version)
      says(version.id)
      expect(gateway.reload).to have_attributes(pending_firmware_id: nil, firmware_version: version.version)
    end

    it "після доставки й ребуту знову дістає hint тієї самої кампанії, а chunk-сервер — її пакунки" do
      deliver!(firmware)
      pulse(uptime: 0)

      expect(says(0).unpack("CN")).to eq([ 0x9F, firmware.id ])
      chunk = described_class.ota_chunk_reply(gateway: Gateway.find(gateway.id), query: { "v" => firmware.id.to_s, "ch" => "0" })
      expect(decrypt_inner(chunk).getbyte(0)).to eq(0x99)
    end

    it "зібрала вдруге — кампанія знову закрита" do
      deliver!(firmware)
      pulse(uptime: 0)
      says(0)
      expect(gateway.reload).to have_attributes(pending_firmware_id: firmware.id, state: "updating", firmware_version: nil)

      says(firmware.id)
      expect(gateway.reload).to have_attributes(pending_firmware_id: nil, state: "idle", firmware_version: firmware.version)
    end

    # 🔴 [SEC.20] Диспетчер — інший процес: доки поллиться рядок, прочитаний тут раніше, він міг уже перецілити Королеву на
    # новішу версію. Закриття старої без звірки стерло б нову мовчки: версію кластера спалено, цілі немає, сторож не бачить.
    it "луна старої кампанії не стирає новішої, яку диспетчер видав тим часом, і той самий poll уже несе її hint" do
      dispatch!(firmware)
      read_before = Gateway.find(gateway.id)
      newer = create(:bio_contract_firmware, bytecode_payload: "CD" * 64)
      expect(dispatch!(newer).retargeted_gateways).to eq([ gateway.uid ])

      reply = described_class.poll_reply(gateway: read_before, query: { "fw" => firmware.id.to_s })

      expect(gateway.reload).to have_attributes(pending_firmware_id: newer.id, ota_started_at: be_present, state: "updating")
      expect(decrypt_inner(reply).unpack("CN")).to eq([ 0x9F, newer.id ])
    end

    # `fw=0` каже й повтор перехопленого poll-а, і Королева, чий ключ підпису після перешивки розійшовся з реєстром:
    # поллити вона може, а пульсу від неї немає — її останній лишився від минулого життя.
    it "сам `fw=0`, без пульсу нового життя, доставленої кампанії не відкриває" do
      deliver!(firmware)
      pulse(uptime: 5060)

      expect { says(0) }.not_to(change { gateway.reload.attributes.except("last_poll_at") })
    end

    it "Королеві, що кампанії не несла, нічого не починає" do
      cluster.update_column(:ota_version_hiwater, firmware.id) # канарка дісталась сусідці
      pulse(uptime: 0)

      expect(says(0).bytes).to all(eq(0))
      expect(gateway.reload.pending_firmware_id).to be_nil
    end

    it "старішої за чинну в кластері не повертає" do
      deliver!(firmware)
      cluster.update_column(:ota_version_hiwater, create(:bio_contract_firmware).id)
      pulse(uptime: 0)

      expect(says(0).bytes).to all(eq(0))
    end

    # Тривога сторожа каже людині «кампанію знято, цієї версії не повторити» — і машина не сміє цього скасувати. Королева
    # тут по повернену кампанію так і не прийшла: вік їй лічить якір, поставлений поверненням.
    it "кампанії, яку зняв сторож ARCH.59, наступний ребут не повертає" do
      deliver!(firmware)
      pulse(uptime: 0)

      travel(GatewayStalenessSweepWorker::OTA_STUCK_MARGIN + 1.minute) do
        GatewayStalenessSweepWorker.new.perform
        expect(EwsAlert.where(message_key: "queen_ota_stuck").count).to eq(1)
        pulse(uptime: 0)

        expect(says(0).bytes).to all(eq(0))
        expect(gateway.reload.pending_firmware_id).to be_nil
      end
    end

    # ⚖️ [FW.66 S4 (б)] «Жодного OTA в кластер посеред cutover'а»: перешивка Королеви під іншу еру — теж ребут. Запізнілий
    # пульс попереднього життя, оброблений після нового, ери їй не вертає.
    it "контракту чужої ери не повертає, хоч у якому порядку оброблено пульси" do
      deliver!(firmware)
      pulse(uptime: 0, flags: GatewayTelemetryLog::HFLAG_CCM_ERA)
      expect(gateway.reload.pending_firmware_id).to be_nil

      pulse(uptime: 0, ago: 30.minutes)
      expect(gateway.reload.pending_firmware_id).to be_nil
    end

    # Диспетчер — інший процес: наказ, що ліг між читанням рядка й записом, старшою кампанією не перетирається.
    it "не перетирає новішої кампанії, яку диспетчер поклав тієї ж миті" do
      deliver!(firmware)
      already_read = Gateway.find(gateway.id).tap(&:cluster)
      dispatch!(newer = create(:bio_contract_firmware, bytecode_payload: "CD" * 64))

      described_class.recall_delivered_firmware!(already_read)

      expect(gateway.reload.pending_firmware_id).to eq(newer.id)
    end
  end

  # [FW.60 case 4, тріаж `04_06 §B.4` 2026-09-09] `gateways.pending_firmware_id` — голий
  # bigint без FK (structure.sql). Виміряно: `app/`+`lib/` не мають ЖОДНОГО
  # `destroy`/`delete`/`delete_all` на BioContractFirmware, а `resources
  # :firmwares` не оголошує `:destroy` — застосунок сьогодні НЕ ВМІЄ видалити
  # прошивку кодовим шляхом. Але це НЕ той самий клас, що дві мертві гілки з
  # цього ж тріажу (мертві ЗА ПОБУДОВОЮ, незалежно від дій людини): модель не
  # несе `before_destroy`-guard, тож оператор у `rails console` може стерти
  # рядок будь-якої миті — «нема кодового шляху сьогодні» ⊥ «неможливо
  # структурно». LEAVE (financial-safety-defensive, `04_06 §B.4`): фолбеки
  # лишаються, а dangling-стан тут пінюється прямим записом ID, що не
  # резолвиться, — наслідок для ORM той самий, що після реального видалення.
  describe "dangling pending_firmware_id (прошивку видалено/id ніколи не існував)" do
    let(:dangling_id) { 999_999_999 }

    before { gateway.update!(pending_firmware_id: dangling_id, ota_started_at: 1.hour.ago) }

    it "hint мовчить (packages nil) — драбина віддає нижчу сходинку, не падає" do
      expect { poll }.not_to raise_error
      expect(decrypt_inner(poll).bytes).to all(eq(0))
      expect(gateway.reload.state).to eq("idle")
    end

    it "observe_delivered_firmware! на dangling id падає на ІСНУЮЧУ версію шлюза, не крашиться" do
      gateway.update!(firmware_version: "1.2.3-existing")

      expect { poll({ "fw" => dangling_id.to_s }) }.not_to raise_error

      gateway.reload
      expect(gateway.pending_firmware_id).to be_nil
      expect(gateway.firmware_version).to eq("1.2.3-existing")
    end

    it "chunk-сервер на dangling id віддає 4.04 (nil), не крашиться" do
      expect(described_class.ota_chunk_reply(
        gateway: gateway, query: { "v" => dangling_id.to_s, "ch" => "0" }
      )).to be_nil
    end
  end

  describe "[SEC.20] Turbo-прогрес кампанії (живий producer бара)" do
    let(:firmware) { create(:bio_contract_firmware, bytecode_payload: "AB" * 64) }

    before do
      gateway.update!(pending_firmware_id: firmware.id)
      Ota::PackageStore.warm!(firmware, cluster.id)
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    end

    it "hint мовить старт 0% TRANSMITTING у персональний канал шлюзу" do
      poll

      expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(
        "ota_channel_#{gateway.uid}",
        hash_including(target: "ota_progress_#{gateway.uid}",
                       html: include(">TRANSMITTING<").and(include("width: 0%")))
      )
    end

    it "chunk-fetch мовить прогрес (ch+1 із total)" do
      total = OtaPackagerService.prepare(
        firmware, chunk_size: OtaChunkable::CHUNK_SIZE, cluster_id: cluster.id
      )[:packages].to_a.size

      described_class.ota_chunk_reply(gateway: gateway, query: { "v" => firmware.id.to_s, "ch" => "0" })

      expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(
        "ota_channel_#{gateway.uid}",
        hash_including(html: include("CHUNK: 1 / #{total}"))
      )
    end

    it "fw=-підтвердження мовить COMPLETE 100% (total невідомий — без ділення на нуль)" do
      gateway.update!(state: :updating, ota_started_at: Time.current)

      poll({ "fw" => firmware.id.to_s })

      expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).with(
        "ota_channel_#{gateway.uid}",
        hash_including(html: include(">COMPLETE<").and(include("width: 100%")))
      )
    end

    it "відхилений chunk-запит (чужа версія) НЕ мовить" do
      described_class.ota_chunk_reply(
        gateway: gateway, query: { "v" => (firmware.id + 99).to_s, "ch" => "0" }
      )

      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_replace_to)
    end

    it "0% мовиться лише на ПЕРШОМУ hint'і — re-hint не пиляє бар назад (Queen тримає курсор)" do
      2.times { poll }

      expect(Turbo::StreamsChannel).to have_received(:broadcast_replace_to).once
    end

    it "збій Turbo-транспорту не вбиває конверт (rescue-ізоляція: UI-декорація ≠ доставка)" do
      allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
        .and_raise(StandardError, "cable down")

      expect(decrypt_inner(poll).getbyte(0)).to eq(0x9F)

      fetched = described_class.ota_chunk_reply(
        gateway: gateway, query: { "v" => firmware.id.to_s, "ch" => "0" }
      )
      expect(fetched).not_to be_nil
    end
  end

  # [FW.60 · SEC.22] coap-процес master-key не має, тож пакунки лише ЧИТАЄ:
  # пакує писач (`Ota::PackageStore` — диспетчер і OTA-сторож). Доти coap пакував
  # сам, і на anchor-coap кожна кампанія була темною за побудовою, а
  # SecurityError-ізоляція робила це тихим.
  describe "[FW.60 · SEC.22] coap лише читає OTA-пакунки — не пакує ніколи" do
    let(:firmware) { create(:bio_contract_firmware, bytecode_payload: "AB" * 64) }

    before { gateway.update!(pending_firmware_id: firmware.id) }

    it "прогріту кампанію віддає без жодного master-key у процесі" do
      Ota::PackageStore.warm!(firmware, cluster.id)
      allow(OtaSealKeyService).to receive(:signing_key_for)
        .and_raise(SecurityError, "PROVISIONING_MASTER_KEY ENV is required")

      expect(decrypt_inner(poll).getbyte(0)).to eq(0x9F)
      expect(described_class.ota_chunk_reply(
        gateway: gateway, query: { "v" => firmware.id.to_s, "ch" => "0" }
      )).not_to be_nil
    end

    it "холодну — fail-closed (hint пропущено, chunk 4.04) і пакувати навіть не пробує" do
      allow(OtaPackagerService).to receive(:prepare).and_call_original

      expect(decrypt_inner(poll).bytes).to all(eq(0))
      expect(described_class.ota_chunk_reply(
        gateway: gateway, query: { "v" => firmware.id.to_s, "ch" => "0" }
      )).to be_nil
      expect(OtaPackagerService).not_to have_received(:prepare)
    end
  end

  # [FW.64] Фактичне протухання аварійного наказу — не-дія, що свідчить про себе алертом.
  describe "протермінований аварійний наказ [FW.64]" do
    let(:actuator) { create(:actuator, gateway: gateway) }
    let(:fire) { fire!(3.hours.ago) }

    def fire!(since, at: cluster) = create(:ews_alert, :fire, cluster: at, tree: create(:tree, cluster: at), created_at: since)

    def expired_alerts = EwsAlert.alert_type_emergency_response_undeliverable
                                 .where(message_key: "emergency_response_expired")

    def expire!(cmd) = cmd.update_columns(created_at: 2.hours.ago, expires_at: 1.minute.ago)

    it "лишає критичний алерт із вікном релевантності, а не лише бейдж" do
      expire!(create(:actuator_command, :high_priority, :with_ttl, actuator: actuator, ews_alert: fire))

      expect { poll }.to change(expired_alerts, :count).by(1)
      expect(expired_alerts.sole.message_params).to include("actuator_id" => actuator.id, "relevance_min" => 119)
    end

    # Факт протухання — про ПОДІЮ: стоячий алерт першої пожежі не сміє глушити другу.
    it "reports each fire's expiry on the same actuator separately" do
      second_fire = fire!(3.hours.ago)
      expire!(create(:actuator_command, :high_priority, :with_ttl, actuator: actuator, ews_alert: fire))
      expire!(create(:actuator_command, :high_priority, :with_ttl, actuator: actuator, ews_alert: second_fire))

      expect { poll }.to change(expired_alerts, :count).by(2)
      expect(expired_alerts.map { _1.message_params["ews_alert_id"] }).to contain_exactly(fire.id, second_fire.id)
    end

    # Наказ, що вже пішов у poll-відповідь (`:sent`), але echo не приніс, протухає з ІНШИМ
    # фактом: видачу було, доставку не підтверджено — «не дочекався видачі» брехало б.
    it "про виданий, але не підтверджений наказ пише «не підтверджено», а не «не видано»" do
      command = create(:actuator_command, :high_priority, :with_ttl, actuator: actuator, ews_alert: fire)
      command.dispatch!
      expire!(command)
      unconfirmed = EwsAlert.alert_type_emergency_response_undeliverable
                            .where(message_key: "emergency_response_unconfirmed")

      expect { poll }.to change(unconfirmed, :count).by(1)
      expect(expired_alerts).to be_empty
    end

    # Одне з двох речень замість обох сховало б або годину, яка могла й політись, або ті, яких точно не буде.
    it "says both what may have run and what never left, when one device's whole step expires" do
      issued, *waiting = Array.new(3) { create(:actuator_command, :high_priority, :with_ttl, actuator: actuator, ews_alert: fire) }
      issued.dispatch!
      [ issued, *waiting ].each { expire!(_1) }

      poll

      expect(EwsAlert.alert_type_emergency_response_undeliverable.pluck(:message_key))
        .to contain_exactly("emergency_response_unconfirmed", "emergency_response_expired")
    end

    # Королева приходить по накази, коли їхнє вікно вже минуло, а пожежу погасили без неї. Чи про це казати, вирішує одне:
    # чи горіло ще тоді, коли відповідь мала прийти.
    describe "коли пожежу вже закрито" do
      let(:started) { 3.hours.ago }
      let(:overdue) { started + described_class::WORST_CASE_POLL_INTERVAL_S } # найпізніше, коли Королева мусила прийти
      let(:fire) { fire!(started) }

      def order!(window, since: started, **attrs)
        create(:actuator_command, :high_priority, :with_ttl, actuator: actuator, ews_alert: fire)
          .tap { |order| order.update_columns(created_at: since, expires_at: since + window, **attrs) }
      end

      def close!(alert, at:) = alert.update_columns(status: EwsAlert.statuses[:resolved], resolved_at: at)

      it "мовчить про сирену, якщо закрили раніше, ніж минуло її вікно, — лишається бейдж наказу" do
        siren_order = order!(15.minutes)
        close!(fire, at: started + 5.minutes)

        expect { poll }.not_to change(EwsAlert, :count)
        expect(siren_order.reload).to have_attributes(status: "failed", error_message: a_string_including("TTL"))
      end

      it "каже про сирену, що промовчала, поки горіло" do
        order!(15.minutes)
        close!(fire, at: started + 20.minutes)

        expect { poll }.to change(expired_alerts, :count).by(1)
      end

      it "мовчить про клапан, якщо погасили раніше, ніж Королева мусила прийти" do
        order!(2.hours)
        close!(fire, at: overdue - 1.minute)

        expect { poll }.not_to change(EwsAlert, :count)
      end

      # Відповіді чекали, а її не було: наказ видано, луни немає, і гасили руками.
      it "каже про клапан без жодного підтвердження, якщо горіло довше" do
        order!(2.hours, status: ActuatorCommand.statuses[:sent], sent_at: overdue)
        close!(fire, at: overdue + 1.minute)

        expect { poll }.to change(EwsAlert.where(message_key: "emergency_response_unconfirmed"), :count).by(1)
      end

      it "мовчить про хвіст серії, чий початок луна підтвердила" do
        order!(2.hours, status: ActuatorCommand.statuses[:acknowledged], executed_at: overdue)
        order!(2.hours)
        close!(fire, at: overdue + 1.minute)

        expect { poll }.not_to change(EwsAlert, :count)
      end

      describe "а це новий вогонь у рядку старої тривоги" do
        let(:fire) { fire!(started - 1.day) }

        it "луни на минулий вогонь за відповідь не рахує" do
          order!(2.hours, since: started - 1.day, status: ActuatorCommand.statuses[:acknowledged], executed_at: started - 23.hours)
          order!(2.hours)
          close!(fire, at: overdue + 1.minute)

          expect { poll }.to change(expired_alerts, :count).by(1)
        end
      end

      # Крок на всіх, хто горить, один, а несе він лише перше дерево: пізніше його тільки подовжило.
      it "каже, доки в кластері горить хоч одне дерево" do
        order!(170.minutes)
        close!(fire, at: started + 5.minutes)
        fire!(overdue + 1.minute)

        expect { poll }.to change(expired_alerts, :count).by(1)
      end

      it "новий вогонь, що спалахнув уже після вікна, листа про закритий не вертає" do
        order!(15.minutes)
        close!(fire, at: started + 5.minutes)
        fire!(started + 50.minutes)

        expect { poll }.not_to change(EwsAlert, :count)
      end

      it "чужої пожежі й іншого роду тривоги за неї не рахує" do
        order!(15.minutes)
        fire!(started, at: create(:cluster, organization: cluster.organization))
        create(:ews_alert, :drought, cluster: cluster, tree: create(:tree, cluster: cluster), created_at: started)
        close!(fire, at: started + 5.minutes)

        expect { poll }.not_to change(EwsAlert, :count)
      end
    end

    # Без гарда `ews_alert` алерта теж не було б — писач ковтає NoMethodError своїм rescue, —
    # тож пін стоїть на тиші ЛОГУ: інакше кожне протухання наказу оператора писало б «помилку».
    it "мовчить для наказу оператора — там протухання показує бейдж, і цього досить" do
      expire!(create(:actuator_command, :high_priority, :with_ttl, actuator: actuator))
      allow(Rails.logger).to receive(:error).and_call_original

      expect { poll }.not_to change(EwsAlert, :count)
      expect(Rails.logger).not_to have_received(:error)
    end

    # Тракт coap-демона синхронний: збій алерта (Redis у after_create_commit) не сміє
    # забрати відповідь poll'у — Королева мусить отримати наступний наказ або time-only.
    it "віддає відповідь poll'у, навіть коли алерт створити не вдалось" do
      expire!(create(:actuator_command, :high_priority, :with_ttl, actuator: actuator, ews_alert: fire))
      allow(EwsAlert).to receive(:create!).and_raise(Redis::CannotConnectError)

      expect(decrypt_inner(poll).bytes).to all(eq(0))
      expect(EwsAlert).to have_received(:create!)
    end
  end

  # [FW.64] `WORST_CASE_POLL_INTERVAL_S` — дзеркало прошивки, і з ARCH.75 воно жило без
  # носія: зміна таймера Королеви лишила б платформу судити доставність за старим каденсом.
  # ⚠️ Пін тримає ТАЙМЕРНУ половину інтервалу; тривалість самого флашу (poll живе всередині
  # нього) — друга константа й друга спека, нижче.
  it "WORST_CASE_POLL_INTERVAL_S = FLUSH_INTERVAL_MS + FLUSH_JITTER_MAX_MS прошивки Королеви" do
    expect(described_class::WORST_CASE_POLL_INTERVAL_S * 1000)
      .to eq(queen_define("FLUSH_INTERVAL_MS") + queen_define("FLUSH_JITTER_MAX_MS"))
  end

  # [FW.64] Найдовший флаш = сума бюджетів усіх його розмов із модемом. Піднятий бюджет, зайва
  # спроба чи ще одна команда воріт розтягують його мовчки, а на цій константі стоять запас
  # сирени й вікно живості `Gateway.liveness_window_for`.
  it "FLUSH_SESSION_BUDGET_S вміщує найдовший флаш прошивки Королеви" do
    main_c = Rails.root.join("firmware/queen/main.c").read
    commands = main_c.scan(/AT_LIMITS_LOCAL\(HAL_GetTick\(\), (\d+)u\)/).flatten.map(&:to_i)
    conversations = main_c.scan("AT_LIMITS_NET(HAL_GetTick())").size
    # Арифметика нижче знає саме цю форму: CSQ і ворота; мережа й подія — по разу, батч · poll · OTA — циклами.
    expect([ commands.size, conversations ]).to eq([ 2, 5 ])
    # [FW.2] Батчів у флаші кілька, а спроби на них спільні: лічені на кожен батч, вони множили б суму на число батчів.
    # Тож лічбу заводять перед циклом батчів, і більше її не присвоює ніхто.
    expect(main_c).to match(/uint8_t attempts = 0;\s+do \{/)
    expect(main_c.scan(/\battempts\s*=(?!=)/).size).to eq(1)
    expect(main_c).to include("for (; *attempts < COAP_MAX_RETRIES")

    loops = %w[COAP_MAX_RETRIES QUEEN_POLL_MAX_PER_FLUSH QUEEN_OTA_FETCH_PER_FLUSH].sum { |name| queen_define(name) }
    longest_ms = (commands.sum * queen_define("AT_INIT_BUDGET_MS", "firmware/queen/sim7070_coap.h")) +
                 ((2 + loops) * queen_define("COAP_CONV_BUDGET_MS", "firmware/queen/sim7070_coap.h"))

    expect(longest_ms).to be <= described_class::FLUSH_SESSION_BUDGET_S * 1000
  end

  def queen_define(name, path = "firmware/queen/main.c")
    Rails.root.join(path).read[/^#define\s+#{name}\s+(\d+)u?\b/, 1]&.to_i || raise("#{name} не знайдено у #{path}")
  end
end
