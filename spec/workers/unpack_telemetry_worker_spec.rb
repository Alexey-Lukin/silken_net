# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe UnpackTelemetryWorker, type: :worker do
  let(:cluster) { create(:cluster) }
  let(:gateway) { create(:gateway, cluster: cluster, ip_address: "10.0.0.1") }
  let(:key_record) { create(:hardware_key, device_uid: gateway.uid) }

  before do
    key_record # Ensure key exists
    # 🔴 [UI.16] Стаб мусить віддавати ЗВЕДЕННЯ, і це не церемонія: з 2026-09-06
    # `broadcast_to_matrix` кличеться ПІСЛЯ розпакування й годується його поверненням.
    # Голий `receive(:call)` віддавав би `nil`, броадкаст падав би в `rescue`, і
    # приклади про скоуп стріму були б зелені на порожній множині — тобто вимірювали б
    # мок замість тракту (той самий клас, що вже коштував нам TEST.12).
    allow(TelemetryUnpackerService).to receive(:call).and_return(
      TelemetryUnpackerService::Summary.new(records: 1, committed: 1,
                                            statuses: { homeostasis: 1 }, panics: 0)
    )
    allow(Turbo::StreamsChannel).to receive(:broadcast_prepend_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_remove_to)
    allow(ActionCable.server).to receive(:broadcast)
  end

  # [TEST.16] Зашифрований payload — ОДИН дім, `TelemetryChunkHelper`.
  # Локальна копія тут пропускала `cipher.padding = 0` (PKCS#7 увімкнено за
  # замовчуванням), тобто виробляла байти, яких пристрій не шле ніколи.
  def encrypt_payload(data, key) = encrypt_queen_batch(data, key: key)

  # [TEST.16] Ліхтар на САМУ фікстуру. Доти цей клас був німим за побудовою:
  # хибна форма (PKCS#7 замість `padding = 0`) дописує зайвий блок `16 × \x10`,
  # а `bytesize % 16` при цьому НЕ змінюється — тобто residue-дискримінатор
  # QATT сліпий, а споживач у цьому файлі заглушений. Єдине, що робить
  # регресію червоною, — пін на ДОВЖИНУ конверта.
  describe "фікстура конверта Королеви (wire-fidelity)" do
    it "does not append a PKCS#7 block — ciphertext matches the zero-padded plaintext" do
      key       = SecureRandom.bytes(32)
      plaintext = "A" * 21 # один 21-байтовий чанк, як на дроті
      padded    = plaintext.bytesize + ((16 - (plaintext.bytesize % 16)) % 16)

      envelope = encrypt_payload(plaintext, key)

      expect(envelope.bytesize - 16).to eq(padded) # −16 = IV
    end
  end

  describe "#perform" do
    it "decrypts payload with current key and forwards to TelemetryUnpackerService" do
      raw_data = "TELEMETRY_BATCH_DATA_TEST_1234"
      encrypted = encrypt_payload(raw_data, key_record.binary_key)
      encoded = Base64.strict_encode64(encrypted)

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      # [ARCH.41] `received_at:` присутній у контракті виклику; тут воркер кличуть
      # напряму без мітки, тож він чесно `nil` = «прийом зараз» (bench/HIL-форма).
      expect(TelemetryUnpackerService).to have_received(:call)
        .with(anything, gateway.id, gateway_attested: false, qatt_envelope_sha256: nil, received_at: nil)
    end

    # 🔴 [ARCH.41] Мітка прийому — єдина величина тракту, що не рухається між
    # Sidekiq-спробами. Обидві гілки її парсера мусять бути пінованими, і
    # особливо друга: вона ТИХО деградує до «прийом = зараз», тобто відновлює
    # рівно той дефект, проти якого аргумент і введено.
    context "when [ARCH.41] job несе мітку прийому" do
      let(:encoded) { Base64.strict_encode64(encrypt_payload("RX_TS", key_record.binary_key)) }

      it "прокидає розпарсену мітку в сервіс" do
        described_class.new.perform(encoded, "10.0.0.1", gateway.uid, "2026-08-20T23:59:30Z")

        expect(TelemetryUnpackerService).to have_received(:call)
          .with(anything, gateway.id,
                gateway_attested: false, qatt_envelope_sha256: nil, received_at: Time.utc(2026, 8, 20, 23, 59, 30))
      end

      # ⚠️ Крива мітка НЕ сміє коштувати пакета: цей воркер веде до
      # `wallet.credit!`, тож обмін названий — точність доби програє доставці.
      # Пін стереже саме обмін: `nil` (а не raise) і гучний лог.
      it "невалідний рядок → nil + попередження, батч НЕ втрачено" do
        allow(Rails.logger).to receive(:warn)

        described_class.new.perform(encoded, "10.0.0.1", gateway.uid, "не-дата")

        expect(TelemetryUnpackerService).to have_received(:call)
          .with(anything, gateway.id, gateway_attested: false, qatt_envelope_sha256: nil, received_at: nil)
        expect(Rails.logger).to have_received(:warn).with(/ARCH\.41.*Невалідний received_at/)
      end
    end

    it "updates gateway IP via mark_seen!" do
      raw_data = "TELEMETRY_DATA"
      encrypted = encrypt_payload(raw_data, key_record.binary_key)
      encoded = Base64.strict_encode64(encrypted)

      described_class.new.perform(encoded, "10.0.0.99", gateway.uid)

      gateway.reload
      expect(gateway.ip_address).to eq("10.0.0.99")
    end

    # Пін на СКОУП, не на факт виклику: до цієї правки тут стояв голий
    # `"telemetry_stream"`, і саме він робив стрічку крос-тенантною —
    # кожен автентифікований глядач діставав payload і IP чужих Королев.
    it "broadcasts into the owning organization's stream, not a global one" do
      raw_data = "BROADCAST_TEST"
      encrypted = encrypt_payload(raw_data, key_record.binary_key)
      encoded = Base64.strict_encode64(encrypted)
      expected = "telemetry_stream_org_#{gateway.cluster.organization_id}" \
                 "_e#{gateway.cluster.organization.stream_epoch}"

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(Turbo::StreamsChannel).to have_received(:broadcast_prepend_to).with(expected, anything)
      expect(Turbo::StreamsChannel).to have_received(:broadcast_remove_to).with(expected, anything)
      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_prepend_to).with("telemetry_stream", anything)
    end

    # [ARCH.59] Рядок друкує абсолютний час, а батч, дотиснутий після відмови бази, приїхав тоді, коли його прийняли.
    it "dates the live-feed row by the reception, not by the processing" do
      received = 5.hours.ago.utc.change(usec: 0)
      allow(Telemetry::BatchSummary).to receive(:new).and_call_original

      described_class.new.perform(Base64.strict_encode64(encrypt_payload("LATE_BATCH", key_record.binary_key)), "10.0.0.1",
                                  gateway.uid, received.iso8601)

      expect(Telemetry::BatchSummary).to have_received(:new).with(hash_including(timestamp: received))
    end

    # 🔴 [UI.4] Найдорожча вісь цього воркера, і доти вона не мала піна взагалі.
    #
    # ⚠️ **ПІДСТАВА ЗМІНИЛАСЬ 2026-09-06 [UI.16], а приклади лишились — і це присуд,
    # не інерція.** Доти `broadcast_to_matrix` стояв у `perform` ПЕРЕД
    # `TelemetryUnpackerService`, а зовнішній `rescue StandardError` виняток не ковтає —
    # він ПЕРЕКИДАЄ його заради Sidekiq-retry; тобто стабільно падаючий броадкаст робив
    # батч таким, що НІКОЛИ не розпакується (dead set, черга №1). Тепер трансляція йде
    # ПІСЛЯ розпакування, тож той hazard знято СТРУКТУРНО й перший приклад нижче більше
    # не про «дані вціліли» — вони вціліли за побудовою. Він тепер про те, що збій
    # кабелю не перекидається в Sidekiq-retry й не пере-обробляє УЖЕ закомічений
    # конверт. ⛔ Тому `rescue` не знімати: без нього повертається пере-обробка.
    context "when the live-feed broadcast fails [UI.4]" do
      before do
        allow(Turbo::StreamsChannel)
          .to receive(:broadcast_prepend_to)
          .and_raise(StandardError, "solid cable down")
      end

      it "still unpacks the batch — UI decoration must not cost the envelope" do
        raw_data = "TELEMETRY_SURVIVES_DEAD_CABLE"
        encoded = Base64.strict_encode64(encrypt_payload(raw_data, key_record.binary_key))

        expect { described_class.new.perform(encoded, "10.0.0.1", gateway.uid) }.not_to raise_error

        expect(TelemetryUnpackerService).to have_received(:call)
          .with(anything, gateway.id, gateway_attested: false, qatt_envelope_sha256: nil, received_at: nil)
      end

      # Ізоляція мусить бути ЧУТНОЮ: мовчазний `rescue` тут перетворив би
      # зламану стрічку на «фічу, якої ніхто не помітив».
      it "says so in the log instead of failing silently" do
        allow(Rails.logger).to receive(:warn)
        encoded = Base64.strict_encode64(encrypt_payload("X", key_record.binary_key))

        described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

        expect(Rails.logger).to have_received(:warn).with(/\[UI\.4\] broadcast_to_matrix/)
      end
    end

    # «Краще без live-стрічки, ніж у глобальний ефір» — але ЗБЕРЕЖЕННЯ мусить
    # тривати. Без другого асершна перенесення гарду в `perform` тихо з'їло б
    # телеметрію осиротілих кластерів, а приклад лишився б зеленим.
    it "stays silent rather than going global when the cluster has no organization" do
      gateway.cluster.update_columns(organization_id: nil)
      encoded = Base64.strict_encode64(encrypt_payload("ORPHAN", key_record.binary_key))

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(Turbo::StreamsChannel).not_to have_received(:broadcast_prepend_to)
      expect(TelemetryUnpackerService).to have_received(:call)
    end


    # Новий KEYC доїжджає до Королеви лише фізичним re-provision (SEC.3), тож у
    # grace-вікні вона шле на ПОПЕРЕДНЬОМУ — і саме ним батч мусить розшифруватись.
    context "when the Queen is inside a Dual-Key Grace window" do
      let(:old_key) { key_record.binary_key.dup }

      before do
        old_key
        key_record.update!(previous_aes_key_hex: key_record.aes_key_hex,
                           aes_key_hex: SecureRandom.hex(32).upcase)
      end

      it "decrypts the batch with the key the Queen still holds and hands the unpacker THAT plaintext" do
        plaintext = "OLD_KEY_BATCH_16" * 2 # кратно блоку — без нульового хвоста
        encoded = Base64.strict_encode64(encrypt_payload(plaintext, old_key))

        described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

        expect(TelemetryUnpackerService).to have_received(:call)
          .with(plaintext, gateway.id, gateway_attested: false, qatt_envelope_sha256: nil, received_at: nil)
      end

      it "never closes the grace from an uplink — the re-provision session does" do
        encoded = Base64.strict_encode64(encrypt_payload("X" * 32, old_key))

        described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

        expect(key_record.reload.previous_aes_key_hex).to be_present
      end
    end

    context "when gateway identification" do
      it "finds gateway by UID (priority)" do
        raw_data = "TEST"
        encrypted = encrypt_payload(raw_data, key_record.binary_key)
        encoded = Base64.strict_encode64(encrypted)

        described_class.new.perform(encoded, "different.ip.1.1", gateway.uid)

        expect(TelemetryUnpackerService).to have_received(:call)
      end

      # 🔴 Адреса — вихід CGNAT, роутер стенда чи анкер у запасному режимі, спільні для багатьох Королев. Приписаний за
      # нею батч читається чужим ключем: чергового ведуть до здорової Королеви, а справжньої причини («такого шлюзу в
      # реєстрі немає») не каже ніхто.
      it "never charges a batch to the neighbour behind the same address" do
        encoded = Base64.strict_encode64(encrypt_payload("TEST", key_record.binary_key))
        metric = SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL

        expect do
          described_class.new.perform(encoded, gateway.ip_address, "UNPROV-1234ABCD")
          described_class.new.perform(encoded, gateway.ip_address, nil)
        end.to change { metric.get(labels: { status: "unknown_device" }) }.by(2)
        expect(TelemetryUnpackerService).not_to have_received(:call)
      end

      # Демон на анкері — окремий образ: старший за перевірку форми, він кладе в чергу UID просто з датаграми. Нульового
      # байта Postgres не приймає, і джоба з ним падала б у повторах 16 годин — на кожну чужу датаграму.
      it "takes a UID no Queen can carry for a stranger instead of retrying it" do
        encoded = Base64.strict_encode64(encrypt_payload("TEST", key_record.binary_key))
        metric = SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL

        expect { described_class.new.perform(encoded, "10.0.0.1", "SNET\u0000Q") }
          .to change { metric.get(labels: { status: "unknown_device" }) }.by(1)
      end

      it "returns early for unknown source" do
        encoded = Base64.strict_encode64("garbage" * 10)

        described_class.new.perform(encoded, "unknown.ip.0.0", "UNKNOWN-UID")

        expect(TelemetryUnpackerService).not_to have_received(:call)
      end
    end

    # Королева такий батч уже стерла за 2.04, тож кожна відмова — під міткою, а не лише рядком у лозі: інакше панель
    # показує прийнятих більше, ніж оброблених, і не каже чому.
    describe "a batch from a registered Queen that cannot be decrypted" do
      def undecryptable = SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL.get(labels: { status: "decrypt_error" })

      # Коротший за два блоки AES — і битий Base64, якого наші відправники не шлють.
      it "is counted when its bytes are broken" do
        [ Base64.strict_encode64("\x00" * 16), "not-valid-base64!!!" ].each do |encoded|
          expect { described_class.new.perform(encoded, "10.0.0.1", gateway.uid) }.to change { undecryptable }.by(1)
        end
        expect(TelemetryUnpackerService).not_to have_received(:call)
      end

      it "is counted when the registry holds no key for her" do
        encoded = Base64.strict_encode64(encrypt_payload("TEST", key_record.binary_key))
        key_record.destroy!

        expect { described_class.new.perform(encoded, "10.0.0.1", gateway.uid) }.to change { undecryptable }.by(1)
        expect(TelemetryUnpackerService).not_to have_received(:call)
      end
    end

    # Наша помилка — не «бита датаграма»: проковтнута, вона губила б батч, якого Королева вже не тримає.
    it "retries our own ArgumentError instead of passing it off as a corrupt payload" do
      allow(TelemetryUnpackerService).to receive(:call).and_raise(ArgumentError, "'x' is not a valid status")

      expect { described_class.new.perform(Base64.strict_encode64(encrypt_payload("TEST", key_record.binary_key)), "10.0.0.1", gateway.uid) }
        .to raise_error(ArgumentError)
    end

    it "re-raises unexpected errors for Sidekiq retry" do
      allow(Gateway).to receive(:find_by).and_raise(StandardError, "DB error")

      expect {
        raw_data = "TEST"
        encrypted = encrypt_payload(raw_data, key_record.binary_key)
        encoded = Base64.strict_encode64(encrypted)
        described_class.new.perform(encoded, "10.0.0.1", gateway.uid)
      }.to raise_error(StandardError, "DB error")
    end
  end

  # Підстава, чому uplink не сміє підтверджувати ключ Королеви: AES-256-CBC із
  # `padding = 0` (форма прошивки) чужим ключем НЕ падає, а віддає сміття тієї ж
  # довжини. Червоніє першим, якщо канал стане AEAD, — тоді підставу переміряти.
  describe "why an uplink cannot confirm a key" do
    it "decrypts a batch under a foreign key into garbage without any error" do
      plaintext = "A" * 32
      envelope  = encrypt_payload(plaintext, SecureRandom.bytes(32))

      garbage = described_class.new.send(:decrypt_aes, envelope, SecureRandom.bytes(32))

      expect(garbage).to be_a(String)
      expect(garbage.bytesize).to eq(plaintext.bytesize)
      expect(garbage).not_to eq(plaintext)
    end
  end

  describe "decrypt_aes error handling" do
    it "returns nil when payload is too short" do
      worker = described_class.new
      result = worker.send(:decrypt_aes, "\x00" * 16, "\x00" * 32)
      expect(result).to be_nil
    end

    it "returns nil when ciphertext is not block-aligned" do
      worker = described_class.new
      result = worker.send(:decrypt_aes, "\x00" * 33, "\x00" * 32)
      expect(result).to be_nil
    end

    it "rescues StandardError and returns nil" do
      worker = described_class.new

      allow(OpenSSL::Cipher).to receive(:new).and_raise(StandardError, "unexpected")
      result = worker.send(:decrypt_aes, "\x00" * 64, "\x00" * 32)
      expect(result).to be_nil
    end

    it "rescues OpenSSL::Cipher::CipherError and returns nil" do
      worker = described_class.new
      cipher_mock = instance_double(OpenSSL::Cipher)
      allow(OpenSSL::Cipher).to receive(:new).and_return(cipher_mock)
      allow(cipher_mock).to receive(:decrypt)
      allow(cipher_mock).to receive(:key=)
      allow(cipher_mock).to receive(:iv=)
      allow(cipher_mock).to receive(:padding=)
      allow(cipher_mock).to receive(:update).and_raise(OpenSSL::Cipher::CipherError, "bad decrypt")

      result = worker.send(:decrypt_aes, "\x00" * 64, "\x00" * 32)
      expect(result).to be_nil
    end
  end

  # -----------------------------------------------------------------------
  # SENTRY CONTEXT TAGGING
  # -----------------------------------------------------------------------
  describe "Sentry context" do
    it "sets gateway_uid tag via Sentry.set_tags" do
      raw_data = "SENTRY_TEST"
      encrypted = encrypt_payload(raw_data, key_record.binary_key)
      encoded = Base64.strict_encode64(encrypted)

      allow(Sentry).to receive(:set_tags).with(gateway_uid: gateway.uid)

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(Sentry).to have_received(:set_tags).with(gateway_uid: gateway.uid)
    end

    it "sets 'unknown' tag when gateway_uid is nil" do
      raw_data = "SENTRY_TEST"
      encrypted = encrypt_payload(raw_data, key_record.binary_key)
      encoded = Base64.strict_encode64(encrypted)

      allow(Sentry).to receive(:set_tags).with(gateway_uid: "unknown")

      described_class.new.perform(encoded, gateway.ip_address, nil)

      expect(Sentry).to have_received(:set_tags).with(gateway_uid: "unknown")
    end
  end

  # -----------------------------------------------------------------------
  # BROADCAST_RAW_HEX FORMAT
  # -----------------------------------------------------------------------

  # -----------------------------------------------------------------------
  # GATEWAY MARK_SEEN! IP UPDATE
  # -----------------------------------------------------------------------
  describe "gateway.mark_seen! IP update" do
    it "updates gateway IP when sender IP differs" do
      raw_data = "IP_UPDATE_TEST"
      encrypted = encrypt_payload(raw_data, key_record.binary_key)
      encoded = Base64.strict_encode64(encrypted)

      described_class.new.perform(encoded, "192.168.50.50", gateway.uid)

      gateway.reload
      expect(gateway.ip_address).to eq("192.168.50.50")
    end

    it "updates gateway last_seen_at" do
      raw_data = "SEEN_TEST"
      encrypted = encrypt_payload(raw_data, key_record.binary_key)
      encoded = Base64.strict_encode64(encrypted)

      gateway.update_column(:last_seen_at, 1.day.ago)

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      gateway.reload
      expect(gateway.last_seen_at).to be_within(5.seconds).of(Time.current)
    end

    # Штамп часу вже ліг разом із першим рядком, тут — лише IP: заради нього батч, що вже в базі, повторювати не можна,
    # ECB подвоїв би рядки. CCM повтор переживе — кадри відкине вікно, тож там збій летить, як і летів.
    it "does not repeat a written ECB batch when the IP write fails, and does repeat a CCM one" do
      encoded = Base64.strict_encode64(encrypt_payload("IP_WRITE_FAILS", key_record.binary_key))
      allow_any_instance_of(Gateway).to receive(:heard!).and_raise(ActiveRecord::ConnectionFailed, "server closed the connection")

      expect { described_class.new.perform(encoded, "10.0.0.9", gateway.uid) }.not_to raise_error

      ENV["TELEMETRY_CCM_ENABLED"] = "true" # cleanup: глобальний ENV-snapshot у rails_helper
      expect { described_class.new.perform(encoded, "10.0.0.9", gateway.uid) }.to raise_error(ActiveRecord::ConnectionFailed)
    end

    # [ARCH.59 лік 2] Живість — моментом ПРИЙОМУ (job-аргумент), не виконання джоби: інакше
    # беклог черги «оживляв» шлюз заднім числом.
    it "stamps last_seen_at with the receive moment, not the job's execution time" do
      encoded = Base64.strict_encode64(encrypt_payload("SEEN_AT_RECEIVE", key_record.binary_key))
      received = 4.minutes.ago.utc.change(usec: 0)
      gateway.update_column(:last_seen_at, 1.day.ago)

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid, received.iso8601)

      expect(gateway.reload.last_seen_at).to be_within(1.second).of(received)
    end

    # 🔴 [ARCH.109 · UI.7] Живість — канал-ДОКАЗ: нею гасне `queen_offline` і сходиться «залізо підтвердило».
    # Доти штамп стояв ДО розшифрування й підпису, тож три байти від будь-кого «оживляли» мертву Королеву.
    context "when nothing proves the packet came from this Queen" do
      let(:silent_since) { 1.day.ago.change(usec: 0) }

      before { gateway.update_column(:last_seen_at, silent_since) }

      it "neither stamps liveness nor rewrites the IP for undecryptable garbage" do
        described_class.new.perform("AAAA", "203.0.113.7", gateway.uid)

        expect(gateway.reload).to have_attributes(last_seen_at: silent_since, ip_address: "10.0.0.1")
      end

      it "does the same for an unsigned batch that left no row behind" do
        allow(TelemetryUnpackerService).to receive(:call)
          .and_return(TelemetryUnpackerService::Summary.new(records: 2, committed: 0, statuses: {}, panics: 0))
        encoded = Base64.strict_encode64(encrypt_payload("FOREIGN_KEY_NOISE", key_record.binary_key))

        described_class.new.perform(encoded, "203.0.113.7", gateway.uid)

        expect(gateway.reload).to have_attributes(last_seen_at: silent_since, ip_address: "10.0.0.1")
      end
    end
  end

  # -----------------------------------------------------------------------
  # SIDEKIQ OPTIONS
  # -----------------------------------------------------------------------
  describe "sidekiq configuration" do
    it "uses uplink queue" do
      expect(described_class.get_sidekiq_options["queue"]).to eq("uplink")
    end

    # 🔴 [ARCH.59, ⚖️ 2026-08-21] Пін на ВІДСУТНІСТЬ, і він несучий: без нього
    # присуд оборотний одним рядком, який виглядатиме як відновлення забутої
    # опції. Дроп протухлої джоби губить рядок `telemetry_logs` (кадр свідчення і
    # його бали для листа якоря). OSS-Sidekiq опцію не читає, а Pro, що відкидав би
    # таку джобу без сліду (у батчі — як success), не купуємо (⚖️ 2026-12-17) — тож
    # пін дивиться на ОГОЛОШЕННЯ. Він не дубль загального піна ключів без механізму
    # (`spec/quality/sidekiq_oss_options_spec.rb`): якщо ліцензію колись перерішать,
    # той відпустить опцію, а присуд 08-21 тут — ні.
    it "declares no expires_in — a stale telemetry job must never be dropped silently" do
      expect(described_class.get_sidekiq_options).not_to have_key("expires_in")
    end
  end

  # -----------------------------------------------------------------------
  # S2.4: Prometheus metric COAP_PACKETS_RECEIVED_TOTAL
  # -----------------------------------------------------------------------
  describe "Prometheus metrics (S2.4)" do
    it "increments COAP_PACKETS_RECEIVED_TOTAL with status success on full processing" do
      raw_data = "TELEMETRY_BATCH_DATA_TEST_1234"
      encrypted = encrypt_payload(raw_data, key_record.binary_key)
      encoded = Base64.strict_encode64(encrypted)

      metric = SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL
      before_val = metric.get(labels: { status: "success" })

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(metric.get(labels: { status: "success" })).to eq(before_val + 1.0)
    end

    it "increments COAP_PACKETS_RECEIVED_TOTAL with status unknown_device for unknown source" do
      encoded = Base64.strict_encode64("garbage" * 10)

      metric = SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL
      before_val = metric.get(labels: { status: "unknown_device" })

      described_class.new.perform(encoded, "unknown.ip.0.0", "UNKNOWN-UID")

      expect(metric.get(labels: { status: "unknown_device" })).to eq(before_val + 1.0)
    end

    it "increments COAP_PACKETS_RECEIVED_TOTAL with status decrypt_error on decryption failure" do
      # Payload too short for valid AES-CBC (need at least 2 blocks = 32 bytes)
      encoded = Base64.strict_encode64("\x00" * 16)

      metric = SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL
      before_val = metric.get(labels: { status: "decrypt_error" })

      described_class.new.perform(encoded, "10.0.0.1", gateway.uid)

      expect(metric.get(labels: { status: "decrypt_error" })).to eq(before_val + 1.0)
    end

    it "does not increment success metric for unknown devices" do
      encoded = Base64.strict_encode64("garbage" * 10)

      metric = SilkenNet::Metrics::COAP_PACKETS_RECEIVED_TOTAL
      before_val = metric.get(labels: { status: "success" })

      described_class.new.perform(encoded, "unknown.ip.0.0", "UNKNOWN-UID")

      expect(metric.get(labels: { status: "success" })).to eq(before_val)
    end
  end
end
