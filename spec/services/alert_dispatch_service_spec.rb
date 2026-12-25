# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe AlertDispatchService, type: :service do
  let(:family) { create(:tree_family) }
  let(:cluster) { create(:cluster) }
  let(:tree) { create(:tree, cluster: cluster, tree_family: family) }

  before do
    allow(AlertNotificationWorker).to receive(:perform_async)
    allow(EmergencyResponseService).to receive_messages(call: nil, unfinished?: false)
    silence_broadcasts!(:alert_notify)
    allow(SilkenNet::Attractor).to receive(:homeostatic?).and_return(true)
  end

  describe "defensive nil / defined?-guards" do
    def base_log(**overrides)
      instance_double(TelemetryLog, {
        tree: tree, bio_status_vm_error?: false, firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 3500, temperature_c: 25,
        bio_status_anomaly?: false, panic?: false, bio_status_stress?: false,
        z_value: 20.0
      }.merge(overrides))
    end

    it "uses a zero temperature offset when the tree has no device_calibration" do
      tree.device_calibration&.destroy
      log = base_log(tree: tree.reload)

      expect { described_class.analyze_and_trigger!(log) }.not_to raise_error
    end

    it "skips EmergencyResponseService when the constant is undefined (defined?-guard else)" do
      hide_const("EmergencyResponseService")

      expect { described_class.analyze_and_trigger!(base_log(bio_status_vm_error?: true)) }
        .to change(EwsAlert, :count).by(1)
    end
  end

  # ⚖️ [FW.59, 2026-10-10 — врізка під AlertDispatchService у 04_02] Причина ребуту Солдата —
  # СТАН, що повторюється кожним кадром, тож firmware_fault лише на ПЕРЕХОДІ в причину-збій
  # відносно попереднього доїхалого кадру того ж дерева. Рядки справжні: перехід читає БД.
  describe "soldier reset cause (FW.59 — transition, not frame)" do
    # Причину несе лише CCM-кадр, і попередника йому дає номер (тут — росте щохвилини); ECB-рядок (`nil`) — ні того, ні того.
    def frame(cause, at:, on: tree, fc: 10_000 - ((Time.current - at) / 1.minute).round, **fields)
      return create(:telemetry_log, tree: on, created_at: at) if cause.nil?

      create(:telemetry_log, :ccm_leaf, tree: on, fc: fc, reset_cause: cause, created_at: at, **fields)
    end

    def soldier_reset_alerts = EwsAlert.where(message_key: "soldier_reset_fault")

    it "raises firmware_fault when the previous frame carried a different cause" do
      frame(:power_on, at: 2.hours.ago)
      log = frame(:iwdg, at: 1.hour.ago)

      expect { described_class.analyze_and_trigger!(log) }.to change(soldier_reset_alerts, :count).by(1)
      expect(soldier_reset_alerts.last).to have_attributes(alert_type: "firmware_fault", severity: "critical")
      I18n.with_locale(:en) { expect(soldier_reset_alerts.last.message).to include("iwdg", log.tree.did.to_s) }
    end

    it "stays silent while the same fault cause repeats frame after frame" do
      frame(:iwdg, at: 2.hours.ago)
      log = frame(:iwdg, at: 1.hour.ago)

      expect { described_class.analyze_and_trigger!(log) }.not_to change(EwsAlert, :count)
    end

    it "reads the first fault frame after an ECB predecessor (no field) as a transition" do
      frame(nil, at: 2.hours.ago)
      log = frame(:hardfault, at: 1.hour.ago)

      expect { described_class.analyze_and_trigger!(log) }.to change(soldier_reset_alerts, :count).by(1)
    end

    it "does not alert on a change into a non-fault cause" do
      frame(:iwdg, at: 2.hours.ago)
      log = frame(:software, at: 1.hour.ago)

      expect { described_class.analyze_and_trigger!(log) }.not_to change(EwsAlert, :count)
    end

    # Перехід одноразовий, а тиша й дедуп `firmware_fault` спільні з vm_error — тому гілка
    # переходу йде ПЕРШОЮ: OTA, що валить і mruby, і C-код, мусить дати саме reset-алерт.
    it "reports the transition even when the same frame also carries vm_error" do
      frame(:power_on, at: 2.hours.ago)
      log = frame(:hardfault, at: 1.hour.ago, bio_status: :vm_error)

      expect { described_class.analyze_and_trigger!(log) }.to change(soldier_reset_alerts, :count).by(1)
    end

    it "finds a predecessor older than the closed window (repeat stays silent)" do
      frame(:iwdg, at: (TelemetryLog::PREVIOUS_FRAME_WINDOW + 1.day).ago)
      log = frame(:iwdg, at: 1.hour.ago)

      expect { described_class.analyze_and_trigger!(log) }.not_to change(EwsAlert, :count)
    end

    # Нова епоха ключа лічить спочатку, тож ближчий номер буває з попередньої — а то інше життя вузла.
    it "looks for the predecessor inside the key epoch, whatever number the previous one had reached" do
      [ [ 0, 10, :iwdg, 3 ], [ 1, 9, :power_on, 2 ] ].each do |key_epoch, fc, cause, hours|
        travel_to(hours.hours.ago) { CcmReplayWindow.admit!(device_uid: tree.did, key_epoch:, frame_counter: fc) }
        frame(cause, at: hours.hours.ago + 1.second, fc: fc)
      end
      log = frame(:iwdg, at: 1.hour.ago, fc: 11)

      expect { described_class.analyze_and_trigger!(log) }.to change(soldier_reset_alerts, :count).by(1)
    end

    it "judges the transition against this tree's frames only, and only earlier ones" do
      frame(:iwdg, at: 2.hours.ago, on: create(:tree, cluster: cluster, tree_family: family))
      log = frame(:iwdg, at: 1.hour.ago)
      frame(:iwdg, at: 10.minutes.ago) # пізніший кадр того ж дерева попередником не є

      expect { described_class.analyze_and_trigger!(log) }.to change(soldier_reset_alerts, :count).by(1)
    end
  end

  # [SEC.20] Reverted-біт wire fw-report = термінальний відкат на baseline:
  # окремий тип firmware_reverted (ops-дія «re-issue версією > спаленої»),
  # НЕ транзієнтний firmware_fault і тим паче не A-сет.
  describe "firmware_reverted (SEC.20 baseline-revert)" do
    def reverted_log(**overrides)
      instance_double(TelemetryLog, {
        tree: tree, bio_status_vm_error?: false, firmware_report_reverted?: true, reset_fault?: false,
        firmware_report_contract_id: 42,
        voltage_mv: 3500, temperature_c: 25,
        bio_status_anomaly?: false, panic?: false, bio_status_stress?: false,
        z_value: 20.0
      }.merge(overrides))
    end

    it "raises firmware_reverted with the burned contract id in the message" do
      expect {
        described_class.analyze_and_trigger!(reverted_log)
      }.to change(EwsAlert, :count).by(1)

      alert = EwsAlert.last
      expect(alert.alert_type).to eq("firmware_reverted")
      expect(alert.severity).to eq("critical")
      expect(alert.message_key).to eq("firmware_reverted")
      I18n.with_locale(:uk) { expect(alert.message).to include("ВІДКАТ ПРОШИВКИ").and include("42") }
    end

    # [FW.65] На CCM дріт несе лише id7: голий залишок («2» замість 130) штовхав би оператора
    # на re-issue, який anti-rollback вузла відкине — тож алерт мусить назвати його залишком.
    it "names a CCM burned version as a residue mod 128, not as the version itself" do
      described_class.analyze_and_trigger!(reverted_log(firmware_report_contract_id: 2),
                                           fw_report_id_mask: TelemetryLog::FW_REPORT_CCM_ID_MASK)

      I18n.with_locale(:uk) { expect(EwsAlert.last.message).to include("OTA-версія 2 (mod 128) спалена") }
    end

    it "does not raise firmware_reverted for a healthy frame (bit clear)" do
      expect {
        described_class.analyze_and_trigger!(reverted_log(firmware_report_reverted?: false))
      }.not_to change(EwsAlert, :count)
    end
  end

  # [SLASH-1 P0] Wire status=3 = BIO_STATUS_VM_ERROR (софт-збій), НЕ tamper:
  # firmware_fault (ops-тріаж), НІКОЛИ tamper-тип.
  describe "firmware fault vs low-voltage logic" do
    it "raises firmware_fault (NOT a tamper type) for a vm_error frame" do
      log = instance_double(TelemetryLog,
        tree: tree,
        bio_status_vm_error?: true,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 3500,
        temperature_c: 25,
        bio_status_anomaly?: false,
        panic?: false,
        bio_status_stress?: false,
        z_value: 20.0
      )

      expect {
        described_class.analyze_and_trigger!(log)
      }.to change(EwsAlert, :count).by(1)

      alert = EwsAlert.last
      expect(alert.alert_type).to eq("firmware_fault")
      expect(alert.severity).to eq("critical")
      expect(alert.message_key).to eq("firmware_fault")
      I18n.with_locale(:uk) { expect(alert.message).to include("ЗБІЙ ПРОШИВКИ") }
    end

    it "continues fire analysis after a vm_error (sensor half of the frame is real)" do
      log = instance_double(TelemetryLog,
        tree: tree,
        bio_status_vm_error?: true,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 3500,
        temperature_c: 80,
        bio_status_anomaly?: false,
        panic?: false,
        bio_status_stress?: false,
        z_value: 20.0
      )

      expect {
        described_class.analyze_and_trigger!(log)
      }.to change(EwsAlert, :count).by(2)

      alert_types = EwsAlert.last(2).map(&:alert_type)
      expect(alert_types).to include("firmware_fault")
      expect(alert_types).to include("fire_detected")
    end

    # ⛔ [FW.50 · ARCH.99] Поле напруги — мВ VDDA, шини MCU, і вердикту «втрата живлення» з нього
    # немає: нижче ~1.8 В досяжний лише нуль відмови АЦП. Вогонь судиться далі.
    it "infers no power loss from the supply field — fire alone fires" do
      log = instance_double(TelemetryLog,
        tree: tree,
        bio_status_vm_error?: false,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 50,
        temperature_c: 80,
        bio_status_anomaly?: false,
        panic?: false,
        bio_status_stress?: false,
        z_value: 20.0
      )

      expect {
        described_class.analyze_and_trigger!(log)
      }.to change(EwsAlert, :count).by(1)

      expect(EwsAlert.last.alert_type).to eq("fire_detected")
    end
  end

  # [HW.30 ⚖️ 2026-09-29] Пʼєзо з Солдата зрізано: у PANIC_FLAG немає писача, а anomaly —
  # вердикт, виведений із Z, і E.64 його забороняє. Обидві половини колишньої гілки
  # пилки мовчать; `chainsaw_detected` лишився типом без писача.
  describe "anomaly / panic frames after the piezo cut [HW.30]" do
    it "raises NO alert for a Z-anomaly frame without heat (E.64: no Z-derived verdict)" do
      log = instance_double(TelemetryLog,
        tree: tree,
        bio_status_vm_error?: false,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 3300,
        temperature_c: 25,
        bio_status_anomaly?: true,
        panic?: false,
        bio_status_stress?: false
      )

      expect {
        described_class.analyze_and_trigger!(log)
      }.not_to change(EwsAlert, :count)
    end

    it "keeps thermal breach as fire_detected even when anomaly flag is set" do
      log = instance_double(TelemetryLog,
        tree: tree,
        bio_status_vm_error?: false,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 3300,
        temperature_c: 80,
        bio_status_anomaly?: true
      )

      expect {
        described_class.analyze_and_trigger!(log)
      }.to change(EwsAlert, :count).by(1)

      expect(EwsAlert.last.alert_type).to eq("fire_detected")
    end

    # Форма РЕАЛЬНОГО panic-кадру (`Trigger_Emergency_LoRa_TX`: status=homeostasis +
    # PANIC_FLAG + vcap=0): розпакувальник пише його з NULL-сенсорами [ARCH.102], і саме
    # з NULL кадр мусить пройти гард вогню без винятку. Пін — «жодного алерту», тобто
    # накриває й `hardware_fault`, і будь-який
    # тип, який хтось колись повісить на цей кадр (backend #56: пін на ОДИН тип вакуумний).
    it "raises NO alert for a panic frame — it has no Soldier writer since HW.30 — and says so in the log" do
      allow(Rails.logger).to receive(:warn).and_call_original
      log = instance_double(TelemetryLog,
        tree: tree,
        bio_status_vm_error?: false,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: nil,        # panic-кадр нічого не міряв — NULL, не legacy-нуль
        temperature_c: nil,
        bio_status_anomaly?: false,
        panic?: true,
        bio_status_stress?: false
      )

      expect {
        described_class.analyze_and_trigger!(log)
      }.not_to change(EwsAlert, :count)
      expect(Rails.logger).to have_received(:warn).with(/\[HW\.30\] #{tree.did}: panic-кадр/)
    end
  end

# ⊕ [DOC-T.131 · W1] Інвалідацію кешу прогнозу емісії організації знято разом із прогнозом.

# ⛔ [E.64 ⚖️ 2026-09-05, варіант A] Серверна Z-гілка ЗНЯТА, і цей приклад —
# її НОСІЙ: він доводить, що недосяжність тепер у КОДІ, а не лише в присуді.
# Доти тут стояв дзеркальний приклад, який вимагав `attractor_destabilised` на
# `homeostatic? == false` — тобто пінив саме той Z-похідний вердикт про
# здоровʼя, який заперечує «Z = DCI-only» (`05_05 §8.1`).
describe "attractor homeostasis check [E.64: Z більше НЕ судить здоровʼя]" do
  it "не піднімає алерт, навіть коли Z поза родинною смугою" do
    allow(SilkenNet::Attractor).to receive(:homeostatic?).and_return(false)

    log = instance_double(TelemetryLog,
      tree: tree,
      bio_status_vm_error?: false,
      firmware_report_reverted?: false, reset_fault?: false,
      voltage_mv: 3500,
      temperature_c: 25,
      bio_status_anomaly?: false,
      panic?: false,
      bio_status_stress?: false,
      z_value: 99.0
    )

    expect {
      described_class.analyze_and_trigger!(log)
    }.not_to change(EwsAlert, :count)
  end

  # [FW.66 (Б)] І пристрійного status-гейта посухи більше немає: stress — статус із z
  # нашого `K_seed` (`03_04 §5.3`). Пін — «жодного алерту», а не «не той тип» (backend #56).
  it "не піднімає алерт і тоді, коли ПРИСТРІЙ каже stress" do
    log = instance_double(TelemetryLog,
      tree: tree,
      bio_status_vm_error?: false,
      firmware_report_reverted?: false, reset_fault?: false,
      voltage_mv: 3500,
      temperature_c: 25,
      bio_status_anomaly?: false,
      panic?: false,
      bio_status_stress?: true,
      z_value: 1.0
    )

    expect {
      described_class.analyze_and_trigger!(log)
    }.not_to change(EwsAlert, :count)
  end
end

  describe "adaptive thresholds" do
    let(:family_custom) { create(:tree_family, fire_resistance_rating: 80) }
    let(:tree_custom) { create(:tree, cluster: cluster, tree_family: family_custom) }

    it "uses family fire_resistance_rating when cluster has no custom threshold" do
      log = instance_double(TelemetryLog,
        tree: tree_custom,
        bio_status_vm_error?: false,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 3500,
        temperature_c: 70,  # above default 60 but below family's 80
        bio_status_anomaly?: false,
        panic?: false,
        bio_status_stress?: false,
        z_value: 20.0
      )

      expect {
        described_class.analyze_and_trigger!(log)
      }.not_to change(EwsAlert, :count)
    end

    it "triggers fire alert when temperature reaches family's custom threshold" do
      log = instance_double(TelemetryLog,
        tree: tree_custom,
        bio_status_vm_error?: false,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 3500,
        temperature_c: 80,  # exactly at family's fire_resistance_rating
        bio_status_anomaly?: false,
        panic?: false,
        bio_status_stress?: false,
        z_value: 20.0
      )

      expect {
        described_class.analyze_and_trigger!(log)
      }.to change(EwsAlert, :count).by(1)

      expect(EwsAlert.last.alert_type).to eq("fire_detected")
    end

    it "uses cluster custom_fire_threshold over family rating when available" do
      cluster.update!(custom_fire_threshold: 90)

      log = instance_double(TelemetryLog,
        tree: tree_custom,
        bio_status_vm_error?: false,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 3500,
        temperature_c: 85,  # above family's 80 but below cluster's 90
        bio_status_anomaly?: false,
        panic?: false,
        bio_status_stress?: false,
        z_value: 20.0
      )

      expect {
        described_class.analyze_and_trigger!(log)
      }.not_to change(EwsAlert, :count)
    end
  end

  describe "silence key behavior" do
    it "prevents duplicate alerts of same type within 5 minutes" do
      log = instance_double(TelemetryLog,
        tree: tree,
        bio_status_vm_error?: false,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 3500,
        temperature_c: 95,
        bio_status_anomaly?: false,
        panic?: false,
        bio_status_stress?: false,
        z_value: 20.0
      )

      expect {
        described_class.analyze_and_trigger!(log)
      }.to change(EwsAlert, :count).by(1)

      # Same alert type should be silenced
      expect {
        described_class.analyze_and_trigger!(log)
      }.not_to change(EwsAlert, :count)
    end
  end

  # 🔴 ДЕДУП ⊥ ПОМИЛКА. Тиша — лише швидкий шлях: «один активний алерт типу на вузол»
  # тримає uniqueness (`[tree_id, status]` + частковий unique-index). Кадр СТАНУ, що
  # прийшов після тиші при ще активному алерті (reverted щоциклу, дерево, що горить), —
  # дубль, а не збій. Доти `create!` кидав `RecordInvalid` на КОЖНОМУ такому кадрі, тиша
  # не поновлювалась, а виняток виносив із розпакувальника кредит закоміченого рядка.
  describe "active duplicate past the silence window (dedup ⊥ error)" do
    let(:silence_key) { "ews_silence:#{tree.id}:firmware_reverted" }
    let(:active_reverted) { tree.ews_alerts.status_active.alert_type_firmware_reverted }

    def reverted_frame(**overrides)
      instance_double(TelemetryLog, {
        tree: tree, bio_status_vm_error?: false, firmware_report_reverted?: true, reset_fault?: false,
        firmware_report_contract_id: 42, voltage_mv: 3500, temperature_c: 25,
        panic?: false, bio_status_stress?: false
      }.merge(overrides))
    end

    # Приклад приходить ПІСЛЯ тиші, поки алерт досі активний (`resolve!` зняв би тишу
    # сам). Лампа всередині: без неї пін був би зеленим і в межах вікна.
    def past_the_silence
      travel(6.minutes) do
        expect(Rails.cache.exist?(silence_key)).to be(false)
        yield
      end
    end

    before { described_class.analyze_and_trigger!(reverted_frame) }

    it "is a no-op: no raise, still one active alert, silence re-armed" do
      past_the_silence do
        expect { described_class.analyze_and_trigger!(reverted_frame) }.not_to raise_error

        expect(active_reverted.count).to eq(1)
        expect(Rails.cache.exist?(silence_key)).to be(true)
      end
      expect(EmergencyResponseService).to have_received(:call).once # дубль відповіді не перезапускає
    end

    # TOCTOU через індекс: переможець закомітився між валідаційним SELECT'ом і INSERT'ом —
    # емулює зняття `perform_validations`, прийом прецеденту `escalate_field_audit!`.
    it "treats a lost race at the unique index (RecordNotUnique) as the same no-op" do
      allow_any_instance_of(EwsAlert).to receive(:perform_validations).and_return(true)

      past_the_silence do
        expect { described_class.analyze_and_trigger!(reverted_frame) }.not_to raise_error

        expect(active_reverted.count).to eq(1)
        expect(Rails.cache.exist?(silence_key)).to be(true)
      end
    end

    # SAVEPOINT несучий саме тому, що `RecordNotUnique` тут КОВТАЄТЬСЯ: без нього програна
    # гонка всередині чужої відкритої транзакції отруїла б її (дзеркало прецедента).
    it "does not poison an enclosing transaction when it swallows the index race" do
      allow_any_instance_of(EwsAlert).to receive(:perform_validations).and_return(true)

      past_the_silence do
        sibling = nil
        ActiveRecord::Base.transaction do
          sibling = create(:ews_alert, cluster: cluster, alert_type: :fire_detected, severity: :critical)
          described_class.analyze_and_trigger!(reverted_frame)
        end

        expect(sibling.reload).to be_persisted
      end
    end

    # ДРУГИЙ КІНЕЦЬ ДИСКРИМІНАТОРА (форма прецеденту): невалідність, що НЕ є `:taken`, —
    # справжній баг; летить гучно й тип НЕ глушить.
    it "re-raises a validation failure that is not the dedup and leaves the type unsilenced" do
      invalid = EwsAlert.new
      invalid.errors.add(:message_key, :blank)
      allow(EwsAlert).to receive(:create!).and_raise(ActiveRecord::RecordInvalid.new(invalid))

      past_the_silence do
        expect { described_class.analyze_and_trigger!(reverted_frame) }.to raise_error(ActiveRecord::RecordInvalid)
        expect(Rails.cache.exist?(silence_key)).to be(false)
      end
    end

    # Гілка reverted раннього `return` не має за дизайном (стан прошивки ⊥ вогонь): до
    # пожежі кадр не доходив лише через виняток дубля — стан прошивки глушив вогонь.
    it "still reaches the fire branch while a stale firmware_reverted is active" do
      past_the_silence do
        expect { described_class.analyze_and_trigger!(reverted_frame(temperature_c: 80)) }
          .to change { tree.ews_alerts.status_active.alert_type_fire_detected.count }.from(0).to(1)

        expect(active_reverted.count).to eq(1)
      end
    end
  end

  # Стан прошивки повторюється кожним кадром, доки її не замінять: закриту людиною тривогу вертав би наступний — листом
  # на кожне дерево кластера, що відкотився.
  describe "a firmware state whose alert a person has closed" do
    let(:forester) { create(:user, :forester) }

    def frame(**overrides)
      instance_double(TelemetryLog, {
        tree: tree, bio_status_vm_error?: false, firmware_report_reverted?: false, reset_fault?: false,
        firmware_report_contract_id: 42, voltage_mv: 3500, temperature_c: 25, panic?: false, bio_status_stress?: false
      }.merge(overrides))
    end

    { "firmware_reverted" => :firmware_report_reverted?, "firmware_fault" => :bio_status_vm_error? }.each do |key, flag|
      it "keeps quiet about #{key} for a day, then reminds" do
        alerts = tree.ews_alerts.where(message_key: key)
        described_class.analyze_and_trigger!(frame(flag => true))
        alerts.sole.resolve!(user: forester)

        expect { described_class.analyze_and_trigger!(frame(flag => true)) }.not_to change(alerts, :count)

        alerts.sole.update!(resolved_at: 25.hours.ago)
        expect { described_class.analyze_and_trigger!(frame(flag => true)) }.to change(alerts, :count).by(1)
      end
    end

    it "speaks at once about another version burned the same day" do
      described_class.analyze_and_trigger!(frame(firmware_report_reverted?: true))
      tree.ews_alerts.sole.resolve!(user: forester)

      expect { described_class.analyze_and_trigger!(frame(firmware_report_reverted?: true, firmware_report_contract_id: 43)) }
        .to change { tree.ews_alerts.status_active.count }.by(1)
    end

    it "says nothing about a neighbour's tree" do
      described_class.analyze_and_trigger!(frame(firmware_report_reverted?: true))
      tree.ews_alerts.sole.resolve!(user: forester)
      neighbour = create(:tree, cluster: cluster, tree_family: family)

      expect { described_class.analyze_and_trigger!(frame(tree: neighbour, firmware_report_reverted?: true)) }
        .to change(neighbour.ews_alerts, :count).by(1)
    end
  end

  # 🔴 Дедуп міряє СТАН, а пожежа — подія: тривога, яку взяли й не закрили місяць тому, ковтала новий вогонь на тому ж
  # дереві — ні листа, ні сирени. Рядки справжні: чи вогонь новий, судять кадри з БД.
  describe "a new fire on a tree whose old fire alert is still open" do
    let!(:old_fire) do
      create(:ews_alert, :fire, cluster: cluster, tree: tree, created_at: 30.days.ago, notification_pending: false)
    end

    before { restore_broadcasts!(:alert_notify) } # після `let!`: стара тривога власного сповіщення тут не ставить

    def frame(celsius, at: Time.current) = create(:telemetry_log, tree: tree, temperature_c: celsius, created_at: at)

    it "repeats the protocol and the notification, and the open alert now tells about the new crossing" do
      frame(20, at: 1.hour.ago)

      expect { described_class.analyze_and_trigger!(frame(78)) }.not_to change(EwsAlert, :count)

      expect(EmergencyResponseService).to have_received(:call).with(old_fire).once
      expect(AlertNotificationWorker).to have_received(:perform_async).with(old_fire.id).once
      expect(old_fire.reload).to have_attributes(status: "active", message_key: "fire_recurred")
      I18n.with_locale(:en) { expect(old_fire.message).to include("78", Time.current.in_time_zone(old_fire.cluster.time_zone).strftime("%d.%m.%y")) }
    end

    # Протокол і тут кличуть — добрати кроки, яких за цей вогонь ще не зроблено; зроблених він не повторює
    # (`emergency_response_flow_spec`). Листа й нового оголошення немає.
    it "treats continuous burning as the same fire" do
      old_fire.update_columns(created_at: 3.hours.ago)
      frame(78, at: 1.hour.ago)

      described_class.analyze_and_trigger!(frame(80))

      expect(AlertNotificationWorker).not_to have_received(:perform_async)
      expect(EmergencyResponseService).to have_received(:call).with(old_fire, since: be_within(2.seconds).of(Time.current)).once
      expect(old_fire.reload.message_key).to eq("fire_detected")
    end

    # Кадр без вимірюваної температури (сентинел, паніка) вогню не гасить: суддя — останній ВИМІРЯНИЙ.
    it "looks past a frame that did not measure the temperature" do
      old_fire.update_columns(created_at: 3.hours.ago)
      frame(78, at: 2.hours.ago)
      frame(nil, at: 1.hour.ago)

      described_class.analyze_and_trigger!(frame(80))

      expect(old_fire.reload.message_key).to eq("fire_detected")
      expect(AlertNotificationWorker).not_to have_received(:perform_async)
    end

    it "calls again when nothing was measured recently — silence is not proof of the same fire" do
      frame(78, at: 5.days.ago)

      described_class.analyze_and_trigger!(frame(80))

      expect(EmergencyResponseService).to have_received(:call).with(old_fire).once
    end

    # 🔴 Новий вогонь мав ОДНУ спробу: блимнула база на самому перетині — і наступний кадр був уже «гарячим після
    # гарячого». Судимо стан від останнього оголошення, тож не сказане повторить перший же гарячий кадр.
    describe "when the crossing itself could not be announced" do
      before { frame(20, at: 1.hour.ago) }

      def next_hot_frame
        travel(1.minute) { described_class.analyze_and_trigger!(frame(81, at: Time.current)) } # збій тиші типу не ставить
      end

      it "announces it on the next hot frame after the database blinked on the record" do
        blinking = true
        allow_any_instance_of(EwsAlert).to receive(:update!).and_wrap_original do |original, *args, **attrs|
          blinking ? raise(ActiveRecord::ConnectionNotEstablished, "blink") : original.call(*args, **attrs)
        end
        expect { described_class.analyze_and_trigger!(frame(78)) }.to raise_error(ActiveRecord::ConnectionNotEstablished)

        blinking = false
        next_hot_frame

        expect(old_fire.reload.message_key).to eq("fire_recurred")
        expect(AlertNotificationWorker).to have_received(:perform_async).with(old_fire.id).once
      end

      # Рядок уже каже про новий вогонь, а сирени ще не замовлено: її просить наступний гарячий кадр, лист — свіп.
      it "asks for the siren again when the protocol itself fell, and leaves the letter to the sweep" do
        calls = 0
        allow(EmergencyResponseService).to receive(:call) { raise "protocol down" if (calls += 1) == 1 }
        expect { described_class.analyze_and_trigger!(frame(78)) }.to raise_error("protocol down")
        expect(old_fire.reload).to have_attributes(message_key: "fire_recurred", notification_pending: true)

        next_hot_frame

        expect(calls).to eq(2)
        expect(old_fire.reload.message_key).to eq("fire_recurred")
      end
    end

    it "does not repeat a fire it has already announced, however late its cold frame is" do
      frame(20, at: 1.hour.ago)
      described_class.analyze_and_trigger!(frame(78), received_at: 3.hours.ago) # прийнято раніше за холодний рядок

      travel(6.minutes) { described_class.analyze_and_trigger!(frame(81, at: Time.current)) }

      expect(AlertNotificationWorker).to have_received(:perform_async).once
    end

    # Після відмови бази батчі лягають не за порядком: холодний кадр, прийнятий ДО вогню, лягає після нього — і читався
    # перервою. Другий лист, а лісника, що вже взяв тривогу, знято.
    it "does not take a cold frame received before the fire for its interruption" do
      heat_at = 40.minutes.ago.change(usec: 0)
      old_fire.update_columns(created_at: 30.minutes.ago, message_params: { crossed_at: heat_at.utc.iso8601 })
      cold_received = lambda do |moment|
        sha = QattEnvelope.record!(envelope: SecureRandom.bytes(100), gateway: create(:gateway, cluster: cluster),
                                   public_key_hex: "ab" * 32, received_at: moment)
        create(:telemetry_log, tree: tree, temperature_c: 20, created_at: 20.minutes.ago, qatt_envelope_sha256: sha)
      end

      cold_received[heat_at - 1.hour]
      described_class.analyze_and_trigger!(frame(81))
      expect(old_fire.reload.message_key).to eq("fire_detected")

      cold_received[heat_at + 1.minute] # ліхтар: такий самий кадр, прийнятий ПІСЛЯ початку вогню, — перерва
      travel(6.minutes) { described_class.analyze_and_trigger!(frame(82, at: Time.current)) }
      expect(old_fire.reload.message_key).to eq("fire_recurred")
    end

    # Людина закрила тривогу між відмовою дубля й нашим читанням: добирати нічого, наступний кадр відкриє нову.
    it "leaves alone a fire that was closed a moment ago" do
      old_fire.resolve!
      allow(EwsAlert).to receive(:create!).and_raise(ActiveRecord::RecordNotUnique, "дубль")

      described_class.analyze_and_trigger!(frame(80))

      expect(EmergencyResponseService).not_to have_received(:call)
      expect(old_fire.reload.status).to eq("resolved")

      allow(EwsAlert).to receive(:create!).and_call_original
      expect { described_class.analyze_and_trigger!(frame(81)) }.to change { tree.ews_alerts.status_active.count }.from(0).to(1)
    end

    # Липневу тривогу взяв один, а горить у серпні: колеги бачили б чужого виконавця, а `claim!` діставав би 409.
    it "takes the old assignee off — the new fire has not been claimed by anyone" do
      july = create(:user, :forester, organization: cluster.organization)
      old_fire.claim!(july)
      frame(20, at: 1.hour.ago)

      described_class.analyze_and_trigger!(frame(78))

      expect(old_fire.reload).to have_attributes(assigned_to_id: nil, assigned_at: nil)
      expect(old_fire.claim!(create(:user, :forester, organization: cluster.organization))).to be(true)
    end

    # Протокол важить більше за лист: відмова Redis сирени не забирає, а мітка лишає лист свіпові.
    it "issues the protocol even when Redis refuses the notification, and leaves the letter to the sweep" do
      frame(20, at: 1.hour.ago)
      allow(AlertNotificationWorker).to receive(:perform_async).and_raise(RedisClient::CannotConnectError, "redis down")

      expect { described_class.analyze_and_trigger!(frame(78)) }.to raise_error(RedisClient::CannotConnectError)

      expect(EmergencyResponseService).to have_received(:call).with(old_fire).once
      expect(old_fire.reload.notification_pending).to be(true)
    end
  end

  # 🔴 Батч, що перечекав відмову бази, датував вогонь часом обробки: лист казав «07:05» замість «02:30», а протокол
  # лічив від того своє вікно. Час події — прийом.
  describe "when the frame waited for the database" do
    let(:received_at) { Time.current.change(usec: 0) - 4.hours }

    def hot_frame = create(:telemetry_log, tree: tree, temperature_c: 78)

    it "dates a first fire by the moment its batch was received" do
      described_class.analyze_and_trigger!(hot_frame, received_at: received_at)

      expect(tree.ews_alerts.alert_type_fire_detected.sole.occurred_at).to eq(received_at)
    end

    it "dates a recurring fire the same way" do
      old_fire = create(:ews_alert, :fire, cluster: cluster, tree: tree, created_at: 30.days.ago)

      described_class.analyze_and_trigger!(hot_frame, received_at: received_at)

      expect(old_fire.reload).to have_attributes(message_key: "fire_recurred", occurred_at: received_at)
    end

    it "hands the protocol an alert that already knows that moment" do
      seen = nil
      allow(EmergencyResponseService).to receive(:call) { |alert| seen = alert.occurred_at }

      described_class.analyze_and_trigger!(hot_frame, received_at: received_at)

      expect(seen).to eq(received_at)
    end
  end

  # 🔴 [ARCH.59 лік 3 · ARCH.75] Колбеки алерту біжать ПІСЛЯ його коміту, і постановка сповіщення йде в Redis. Її збій
  # виносив виняток повз аварійну відповідь, а наступний кадр — уже дубль: сирену й клапан не замовляв ніхто,
  # доки тривогу не закриє людина. Лист дожене `AlertNotificationSweepWorker`, відповіді не доганяв ніхто.
  describe "an alert committed while Redis refuses its notification" do
    let(:gateway) { create(:gateway, :online, cluster: cluster) }
    let(:active_fire) { tree.ews_alerts.status_active.alert_type_fire_detected }

    before do
      create(:actuator, :fire_siren, gateway: gateway, state: :idle)
      restore_broadcasts!(:alert_notify)
      allow(AlertNotificationWorker).to receive(:perform_async).and_raise(RedisClient::CannotConnectError, "redis down")
      allow(EmergencyResponseService).to receive(:call).and_call_original
      allow(SilkenNet::SentryReport).to receive(:capture)
    end

    it "still issues the siren command and reports the failed notification" do
      log = create(:telemetry_log, tree: tree, temperature_c: 95)

      expect { described_class.analyze_and_trigger!(log) }.to change(ActuatorCommand, :count).by(1)

      expect(ActuatorCommand.last).to have_attributes(command_payload: "ACTIVATE_SIREN", ews_alert: active_fire.sole)
      expect(active_fire.sole.notification_pending).to be(true) # мітка для свіпу
      expect(SilkenNet::SentryReport).to have_received(:capture)
        .with(an_instance_of(RedisClient::CannotConnectError), extra: { did: tree.did })
    end

    # Стан прошивки не сміє глушити вогонь — і винятком теж: гілка пожежі стоїть за ним у тому ж кадрі.
    it "still reaches the fire branch when the firmware alert before it lost its notification" do
      reverted = TelemetryLog::FW_REPORT_SEMANTIC_BIT | TelemetryLog::FW_REPORT_REVERTED_BIT | 5
      log = create(:telemetry_log, tree: tree, temperature_c: 95, firmware_version_id: reverted)

      expect { described_class.analyze_and_trigger!(log) }.to change(ActuatorCommand, :count).by(1)
      expect(active_fire.count).to eq(1)
    end

    # Другий кінець дискримінатора: рядка немає — тривоги немає, і збій летить гучно.
    it "re-raises when the alert itself never landed" do
      allow(EwsAlert).to receive(:create!).and_raise(ActiveRecord::ConnectionFailed, "server closed the connection")
      log = create(:telemetry_log, tree: tree, temperature_c: 95)

      expect { described_class.analyze_and_trigger!(log) }.to raise_error(ActiveRecord::ConnectionFailed)
      expect(EmergencyResponseService).not_to have_received(:call)
    end
  end

  # 🔴 `persisted?` коміту не доводить: обрив зʼєднання рівно на COMMIT лишає його істинним, бо Rails мітить транзакцію
  # невалідною й стану запису не відкочує. Тривога, якої в базі немає, ставила б власний тип на тишу, і наступний
  # гарячий кадр гинув би мовчки. Без транзакційних фікстур — під ними COMMIT підмінено на SAVEPOINT.
  describe "a connection that dies on the COMMIT of the alert" do
    self.use_transactional_tests = false

    # Гард `rails_helper` вимагає порожньої бази на старті сюїти, тож приклад прибирає за собою все.
    after do
      conn = ActiveRecord::Base.connection
      children = conn.select_values("SELECT inhrelid::regclass::text FROM pg_inherits")
      tables = conn.tables - children - %w[spatial_ref_sys ar_internal_metadata schema_migrations]
      conn.execute("TRUNCATE #{tables.map { conn.quote_table_name(_1) }.join(', ')} CASCADE")
    end

    # Вбиваємо власний бекенд з ІНШОГО зʼєднання пулу; другий аргумент — чекати, доки він справді помре.
    def sever_connection!
      pid = ActiveRecord::Base.connection.select_value("SELECT pg_backend_pid()")
      Thread.new do
        ActiveRecord::Base.connection_pool.with_connection { _1.select_value("SELECT pg_terminate_backend(#{pid}, 5000)") }
      end.value
    end

    it "re-raises, leaves the type unsilenced, and the next hot frame still raises the alarm" do
      log = create(:telemetry_log, tree: tree, temperature_c: 95)
      severed = false
      allow(EwsAlert).to receive(:create!).and_wrap_original do |create, *args, **attrs, &block|
        create.call(*args, **attrs, &block).tap { severed ||= sever_connection! }
      end

      expect { described_class.analyze_and_trigger!(log) }.to raise_error(ActiveRecord::ConnectionFailed)
      expect(severed).to be(true) # ліхтар: зʼєднання справді вбито між INSERT і COMMIT
      expect(EwsAlert.count).to eq(0)
      expect(Rails.cache.exist?("ews_silence:#{tree.id}:fire_detected")).to be(false)
      expect(EmergencyResponseService).not_to have_received(:call)

      expect { described_class.analyze_and_trigger!(log) }.to change(EwsAlert, :count).by(1)
      expect(EmergencyResponseService).to have_received(:call).once
    end
  end

  describe "rate limiting (SEC.10)" do
    it "suppresses critical alerts after MAX_ALERTS_PER_DID_PER_WINDOW" do
      target_tree = create(:tree, cluster: cluster, tree_family: family)

      # Pre-populate the rate counter to simulate 5 prior critical alerts
      time_bucket = Time.current.to_i / AlertDispatchService::DID_RATE_LIMIT_WINDOW.to_i
      rate_key = "ews_did_rate:#{target_tree.did}:#{time_bucket}"
      Rails.cache.write(rate_key, AlertDispatchService::MAX_ALERTS_PER_DID_PER_WINDOW,
                        expires_in: AlertDispatchService::DID_RATE_LIMIT_WINDOW * 2)

      # This alert should be suppressed by rate limiting
      log = instance_double(TelemetryLog,
        tree: target_tree,
        bio_status_vm_error?: true,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 3500,
        temperature_c: 25,
        bio_status_anomaly?: false,
        panic?: false,
        bio_status_stress?: false,
        z_value: 20.0
      )
      expect {
        described_class.analyze_and_trigger!(log)
      }.not_to change(EwsAlert, :count)
    end
  end

  # Пін «жодного алерту», а не «не той тип» (backend #56): значення — 0, рівно те, що
  # прошивка пише на відмові АЦП, — найгостріший вхід для вердикту з поля напруги.
  describe "supply field is never a verdict [FW.50 · ARCH.99]" do
    it "raises nothing on the ADC-failure zero with a normal temperature" do
      log = instance_double(TelemetryLog,
        tree: tree,
        bio_status_vm_error?: false,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 0,
        temperature_c: 25,
        bio_status_anomaly?: false,
        panic?: false,
        bio_status_stress?: false,
        z_value: 20.0
      )

      expect {
        described_class.analyze_and_trigger!(log)
      }.not_to change(EwsAlert, :count)
    end
  end

  describe "EmergencyResponseService integration" do
    it "calls EmergencyResponseService with the created alert" do
      log = instance_double(TelemetryLog,
        tree: tree,
        bio_status_vm_error?: true,
        firmware_report_reverted?: false, reset_fault?: false,
        voltage_mv: 3500,
        temperature_c: 25,
        bio_status_anomaly?: false,
        panic?: false,
        bio_status_stress?: false,
        z_value: 20.0
      )

      described_class.analyze_and_trigger!(log)

      expect(EmergencyResponseService).to have_received(:call).with(kind_of(EwsAlert))
    end
  end

  describe ".create_fraud_alert!" do
    before do
      allow(Rails).to receive(:cache).and_return(ActiveSupport::Cache::MemoryStore.new)
    end

    it "creates a critical fraud alert for the tree" do
      expect {
        described_class.create_fraud_alert!(tree, Date.new(2026, 3, 14))
      }.to change(EwsAlert, :count).by(1)

      alert = EwsAlert.last
      expect(alert.severity).to eq("critical")
      # [SLASH-1] Тип і КЛЮЧ описують СПОСТЕРЕЖЕННЯ (розбіжність), не вердикт: канон
      # 05_05 §6 відмовляє самостійній divergence у статусі доведеного шахрайства й
      # виносить її в Кат-C. Ключ перейменовано 2026-09-22 (⚖️ делеговано) — доти він
      # друкував «ФРОД» на операторському екрані й віддавав це слово в API.
      expect(alert.alert_type).to eq("telemetry_divergence")
      expect(alert.message_key).to eq("telemetry_divergence_detected")
      I18n.with_locale(:uk) do
        expect(alert.message).to include("РОЗБІЖНІСТЬ").and include("2026-03-14")
        expect(alert.message).not_to include("ФРОД")
      end
      expect(alert.tree).to eq(tree)
    end

    # Історичні рядки несуть СТАРИЙ ключ, а рендер читає його з даних: без запису в
    # локалях `EwsAlert#message` упав би на `humanize`-фолбек, тобто знову «Fraud …».
    it "legacy-ключ історичного рядка рендериться чесно в кожній локалі" do
      alert = create(:ews_alert, cluster: tree.cluster, tree: tree, severity: :critical,
                                 alert_type: :telemetry_divergence,
                                 message_key: "fraud_telemetry_detected",
                                 message_params: { target_date: "2026-03-14" })

      %i[en uk lt lv].each do |locale|
        I18n.with_locale(locale) do
          expect(alert.message).to include("DCI").and include("2026-03-14")
          expect(alert.message).not_to match(/FRAUD:|Fraud telemetry|fraudulent|ФРОД:|фрод-телеметр|SUKČIAVIMAS:|apgaulinga|KRĀPŠANA:|krāpnieciska/)
        end
      end
    end

    it "is silenced by cache on second call within 30 minutes" do
      described_class.create_fraud_alert!(tree, Date.new(2026, 3, 14))

      expect {
        described_class.create_fraud_alert!(tree, Date.new(2026, 3, 15))
      }.not_to change(EwsAlert, :count)
    end

    it "dispatches notifications via EwsAlert after_create_commit callback" do
      # [A-1 FIX]: Notification тепер відбувається через after_create_commit :dispatch_notifications!
      # замість явного AlertNotificationWorker.perform_async в сервісі.
      # Дозволяємо колбеку виконатися для перевірки повного ланцюга.
      restore_broadcasts!(:alert_notify)

      described_class.create_fraud_alert!(tree, "Fraud detected")

      expect(AlertNotificationWorker).to have_received(:perform_async).with(kind_of(Integer))
    end
  end
end
