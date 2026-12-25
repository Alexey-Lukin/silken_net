# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [SEC.3] Factory Flashing — orchestrator wiring all sub-services.
#
# Public entry-point invoked by Rake tasks (lib/tasks/factory.rake) once a
# `ProvisioningSession` has been pre-created and approved by a supervisor.
# Responsibilities (in execution order):
#
#   1. Fetch master key (MasterKeySource) and refuse to proceed if the
#      WeakKeyDetector flags it or it is not the one the fleet was made with
#      (#guard_fleet_master!); the fetched key is then threaded into
#      every HKDF derivation below (SEC.3 DI — so a non-ENV adapter is
#      honoured, not bypassed).
#   2. Materialize the HardwareKey row through HardwareKeyService.build
#      (the row's HKDF — same derivation firmware will run; KEYB and the epoch
#      KEYL come from HardwareKeyService too, the seed from SeedDerivation,
#      the OTA-seal pubkey from OtaSealKeyService — no fourth path). A dry-run
#      derives the same and writes no row.
#   3. Generate the STM32CubeProgrammer command sequence (CommandBuilder).
#   4. For Гілка B — also emit the ATCA write-zone transcript.
#   5. Execute (dry-run or live subprocess via Executor).
#   6. Persist AuditLog + MaintenanceRecord through AuditTrail.
#   7. Move the session AASM to :completed (or :failed on raise).
#
# A live run holds the board's lock from the first read to the last DB write
# (#with_device_lock): two sessions of one board would flash the same key. The
# approval is claimed in its own COMMITTED transaction right before the first
# irreversible command (#claim!) — a dry-run, a missing CLI or a wrong board spend
# nothing. After it everything runs inside one ActiveRecord::Base.transaction, so a
# downstream failure rolls back the HardwareKey + audit rows together and rolled-back
# rows never enter the audit chain; the failure leaves a row of its own (#record_failure!).
# The chip does not roll back. A tree key whose Flash write was launched is written
# to the DB after the rollback (#keep_flashed_tree_key!), and a run that died without
# a verdict stays :active until the board's next session closes it and pays for its
# epoch (#close_dead_runs!) — so the next run never reuses a key the chip may hold.
module FactoryFlashing
  class Session
    Outcome = Struct.new(
      :session, :device, :hardware_key, :transcript, :se_transcript, :audit_log,
      keyword_init: true
    )

    # Raised when the prerequisites (session state, device, master key) are not met.
    class PreflightError < StandardError; end

    # [FW.54] Live wrong-board guard: кремнієвий паспорт плати на джизі
    # не збігається з деревом сесії — жоден -w32 не виконується.
    class WrongBoardError < StandardError; end

    def self.run(session:, device: nil, executor: nil, master_key_source: MasterKeySource.default,
                 reflash_ack: ENV["REFLASH_ACK"], new_master_ack: ENV["NEW_MASTER_ACK"],
                 epoch_floor: ENV["EPOCH_FLOOR"], probe_sn: ENV["STLINK_SN"])
      new(
        session: session,
        device: device,
        executor: executor || Executor.new,
        master_key_source: master_key_source,
        reflash_ack: reflash_ack,
        new_master_ack: new_master_ack,
        epoch_floor: epoch_floor,
        probe_sn: probe_sn
      ).run
    end

    def self.device_lock_key(device_uid)
      Zlib.crc32("silkennet:factory_flashing:#{device_uid}")
    end

    def initialize(session:, device:, executor:, master_key_source:, reflash_ack: nil, new_master_ack: nil,
                   epoch_floor: nil, probe_sn: nil)
      @session = session
      @device = device || locate_device!
      @executor = executor
      @master_key_source = master_key_source
      @reflash_ack = reflash_ack
      @new_master_ack = new_master_ack
      @epoch_floor = Integer(epoch_floor.presence || 0)
      @probe_sn = probe_sn
    end

    def run
      preflight!
      return plan if @executor.dry_run?

      with_device_lock do |lock|
        # Сигнал приймає лише очікування на CLI (Executor), а все, що пише в базу, дороблюється до
        # кінця: другий Ctrl-C влучав якраз у запис про перший, і ключ чипа до бази не доходив.
        Thread.handle_interrupt(SignalException => :never) do
          close_dead_runs! # до плати: закриттю вона не потрібна, а чип під RDP L1 на читання відповідає помилкою
          read_board!
          lock.verify!
          claim!
          flash_claimed_board
        end
      end
    end

    private

    # Dry-run плати не торкається, тож ні замка, ні заявки: схвалення лишається живому прогонові.
    def plan
      read_board!
      flash_board
    end

    # Одна плата — один прогін, хоч би скільки сесій на неї схвалено: друга читала б ту саму епоху
    # й шила б той самий KEYL. Замок сесійний, не рядковий: він тримає разом заявку, прошивку, відкат
    # і запис після нього, рядка дерева чи Королеви не блокує (телеметрія пише туди далі), а з мертвим
    # процесом його знімає сам Postgres. Відмова — ДО заявки, тож схвалення другої сесії ціле.
    def with_device_lock(&)
      busy = PreflightError.new("плату #{@session.device_uid} зараз шиє інший прогін — дочекайся його кінця (якщо " \
                                "його компʼютер згас, замок спаде сам за півтори хвилини); схвалення цієї сесії не витрачено")
      SessionAdvisoryLock.hold(self.class.device_lock_key(@session.device_uid), busy: busy, &)
    end

    # Читання, не запис: паспорт плати й перше слово сторінки ключів. Усе, що відмовляє тут (немає CLI
    # чи зонда, чужа плата, невпізнана Королева), схвалення не витрачає.
    # [FW.54] Wrong-board guard — ПЕРЕД будь-якою деривацією й записом.
    def read_board!
      @executor.run(CommandBuilder.preflight_commands(probe_sn: @probe_sn))
      verify_silicon_uid!
      guard_unverified_reflash!
    end

    # [FW.17] Замок плати в наших руках, тож її `active`-сесії — прогони, що обірвались без підсумку
    # (SIGKILL, живлення хоста, база, що впала). Їхній KEYL міг лягти на чип, і кожен коштує епоху:
    # інакше ми прошили б ТОЙ САМИЙ ключ зі скинутим якорем FC — повтор нонса CCM (03_05 §3.8).
    def close_dead_runs!
      ProvisioningSession.active.where(device_uid: @session.device_uid).find_each do |dead|
        dead.with_lock do
          ensure_hardware_key if @device.is_a?(Tree)
          record_failure!(dead, closed_by_session_id: @session.id)
          dead.fail_with!("прогін обірвано без підсумку; закрито сесією ##{@session.id}")
        end
      end
    end

    def record_failure!(run, transcript: nil, **cause)
      AuditTrail.new(session: run, device: @device, transcript: transcript,
                     hardware_key: HardwareKey.find_by(device_uid: run.device_uid)).record_failure!(**cause)
    end

    # Одне схвалення — один прогін. Сесію забирають окремою закоміченою транзакцією рівно перед першою
    # незворотною командою, тож відкат прошивки схвалення не повертає.
    def claim!
      @session.with_lock do
        ensure_startable!
        @session.start!
      end
    end

    def ensure_startable!
      return if @session.may_start?

      way_out = case @session.state
      when "pending" then "спершу rake factory:approve"
      when "active"  then "переконайся, що її прогін не живий; далі нова сесія (rake factory:flash), обірвану вона закриє"
      when "completed" then "плату вже прошито, перешивати її не треба"
      else "схвалення діє на один прогін, далі нова сесія (rake factory:flash)"
      end
      raise PreflightError, "session must be supervisor_approved (got #{@session.state}) — #{way_out}"
    end

    def flash_claimed_board
      flash_board
    rescue StandardError, SignalException => e # Ctrl-C, закрите вікно (SIGHUP), kill — теж провал
      capture_failure(e)
      raise
    end

    def flash_board
      ActiveRecord::Base.transaction do
        hw_key = ensure_hardware_key
        se_transcript = run_secure_element_if_needed
        @executor.run(build_commands(hw_key))
        confirm_gateway_key_delivery!(hw_key)
        register_gateway_voice!(hw_key)
        audit = AuditTrail.new(
          session:      @session,
          device:       @device,
          hardware_key: hw_key,
          transcript:   @executor.results,
          key_epoch:    @flash_key_epoch
        ).record!
        @session.complete! unless @executor.dry_run?

        Outcome.new(
          session:          @session,
          device:           @device,
          hardware_key:     hw_key,
          transcript:       @executor.results,
          se_transcript: se_transcript,
          audit_log:        audit.audit_log
        )
      end
    end

    # Усе, що можна знати без плати. Відмова тут нічого не пише: сесія лишається схваленою, і після
    # виправлення (master key, стан дерева) її запускають знову.
    def preflight!
      ensure_startable!
      raise PreflightError, "device #{@session.device_uid} not found" if @device.nil?
      TreeResolver.guard_reprovision!(@device) # між схваленням і прогоном дерево могли зняти
      # Surface UnavailableError / NotImplementedError early so we never enter
      # the transaction with a missing or rejected master key. The result is
      # retained and threaded into every derivation below — the point of the
      # adapter (SEC.3 DI): vault-sourced keys must actually feed HKDF.
      @master_key = @master_key_source.fetch_master_key
      guard_fleet_master!
    end

    # Під чужим майстром плата дійшла б до «completed» і не чула б ні Королеви, ні OTA, а перешита Королева
    # оглухла б для всього кластера. Ротацію майстра оголошують на пристрій, як `REFLASH_ACK`: забуте в ENV
    # оголошення сусідньої плати не пустить.
    def guard_fleet_master!
      return if @new_master_ack == @session.device_uid

      witness = MasterKeySource.foreign_witness(Tree.all, master_key: @master_key)
      return if witness.nil?

      raise PreflightError,
            "майстер-ключ станції — не той, під яким прошито #{witness}: плата під ним не чула б ні Королеви, " \
            "ні OTA. Звір PROVISIONING_MASTER_KEY зі сховищем; справжню ротацію (06_04 §5.8) оголоси: " \
            "NEW_MASTER_ACK=#{@session.device_uid}"
    end

    def locate_device!
      Tree.find_by(did: @session.device_uid) || Gateway.find_by(uid: @session.device_uid)
    end

    def ensure_hardware_key
      # Під локом рядка: ротація, закомічена між читанням і записом, лишила б новій епосі свою версію ратчета.
      existing = HardwareKey.lock.find_by(device_uid: @session.device_uid)
      # [FW.17] Свіжий журнал Flash-KV — на КОЖНОМУ провіжні дерева, першому теж
      # (⚖️ founder 2026-09-29, 03_06 §5): плата, що вже бувала на стенді, несе
      # чужий журнал — вціліла версія ратчета 0x13 оглушила б вузол на K0, а DLFC
      # 0x12 = N глушив би команди нового рядка, доки лічильник Rails не переросте N.
      @kv_journal_words = FlashKvImage.words(ota_hiwater: @device.cluster&.ota_version_hiwater.to_i) if @device.is_a?(Tree)
      # Королева: re-flash і є доставкою ротованого KEYC (SEC.3) — ключ як є.
      return existing || provision_first_key unless @device.is_a?(Tree)
      # Без рядка епоха 0 — але після відкату бази чип міг уже жити під її коренем: з підлогою йдемо далі.
      return provision_first_key if existing.nil? && @epoch_floor.zero?

      reprovision_tree_key!(existing || provision_first_key)
    end

    # HardwareKeyService.build raises if the master key is blank (тут
    # @master_key — уже провалідований адаптером; SEC.11 hard cutover).
    # План рядка не пише: той описував би чип, якого ще не прошито, і перша жива
    # прошивка читалась би повторною — епохою 1 з попереднім ключем, якого не було ніде.
    def provision_first_key
      HardwareKeyService.build(@device, master_key: @master_key).tap { |key| key.save! unless @executor.dry_run? }
    end

    # [FW.17] Re-provision дерева = нова ЕПОХА ключа (⚖️ founder 2026-09-28,
    # 03_05 §3.8): стан ратчета живе у двох домах (корінь у KEYL, версія у журналі
    # `0x13`), і лише новий корінь K0_e + свіжий журнал (без версії) узгоджує їх
    # обидва за будь-якої долі старого журналу. Новий ключ дає й новий простір
    # нонсів CCM (межу FC `0x14` стерто разом із журналом), і корінь, не
    # виводжуваний зі злитого K_v, — тобто це ж і відновлення після компрометації.
    # Старий ключ іде в grace до першого MIC новим (TelemetryUnpackerService).
    # K_seed передеривовується ПОТОЧНИМ master (⚖️ founder 2026-09-29, 03_06 §5):
    # під незмінним master це той самий сід, під новим — рівно лік компрометації,
    # який обіцяє ранбук 06_04 §5.8 A.3; без цього LSED лишався б старим сідом.
    # Dry-run лише ПЛАНУЄ: піднята в БД епоха без прошитого чипа оглушила б вузол.
    # `EPOCH_FLOOR` — DR (06_06 §5.8): відкат бази забув епоху, яку чип уже тримає, а деривація детермінована,
    # тож «наступна» за рядком дала б той самий KEYL. Grace за стрибок не несемо: `previous_key_epoch` рахує
    # попередній ключ рівно епохою нижче, і старий кадр ліг би в чуже вікно анти-повтору.
    def reprovision_tree_key!(key)
      epoch = [ key.epoch + 1, @epoch_floor ].max
      @flash_aes_key_hex = HardwareKeyService.derive_lora_key(@session.device_uid, epoch: epoch, master_key: @master_key)
      @flash_lorenz_seed_hex = SilkenNet::SeedDerivation.derive_seed(@session.device_uid, master_key: @master_key)
      @flash_key_epoch = epoch
      return key if @executor.dry_run?

      # DLFC → 0 тією ж транзакцією: свіжий журнал запису 0x12 не несе, а нова
      # епоха ключа робить повтор нонса неможливим (03_05 §2.5).
      key.update!(epoch: epoch, key_version: 0, aes_key_hex: @flash_aes_key_hex,
                  previous_aes_key_hex: (key.aes_key_hex if epoch == key.epoch + 1), downlink_frame_counter: 0,
                  lorenz_seed_hex: @flash_lorenz_seed_hex, rotated_at: Time.current)
      key
    end

    # [FW.17] Провал ПІСЛЯ запису KEYL: чип уже живе під коренем нової епохи, а транзакція її відкотила —
    # повтор узяв би ту саму епоху, тобто ТОЙ САМИЙ ключ зі скинутим якорем FC (повтор нонса CCM,
    # 03_05 §3.8). Тож у БД лягає те, що пішло на чип: з тієї самої епохи й master деривація дає той
    # самий ключ, а повтор бере вже наступну. Код виходу `-w32` байдужий, досить запуску: CLI звіряє
    # після запису, і ні «mismatch», ні сигнал посеред команди не кажуть, що KEYL не ліг. Якщо й цей
    # запис не вдався, сесія лишається `active`, і за епоху платить наступна (#close_dead_runs!).
    def keep_flashed_tree_key!
      return if @executor.dry_run? || !@device.is_a?(Tree)
      return if @executor.results.none? { |r| r.command.include?(" -w32 #{CommandBuilder::FLASH_KEY_ADDR} ") }

      ensure_hardware_key
    end

    # Залитий поточний KEYC і є доставкою ротованого ключа Королеві (SEC.3 —
    # іншого каналу нема), тож Dual-Key Grace шлюзу закривається ТУТ, а не
    # uplink'ом: CBC без MAC ключа не підтверджує (HardwareKey#coap_binary_key).
    # Dry-run нічого не залив. Дерево не чіпаємо: його grace закриває MIC.
    def confirm_gateway_key_delivery!(hw_key)
      return if @executor.dry_run? || !@device.is_a?(Gateway)

      hw_key.clear_grace_period!
    end

    def build_commands(hw_key)
      CommandBuilder.new(
        session:          @session,
        device:           @device,
        aes_key_hex:      @flash_aes_key_hex || hw_key.aes_key_hex,
        lorenz_seed_hex:  @flash_lorenz_seed_hex || hw_key.lorenz_seed_hex,
        ota_seal_pub_hex: tree_ota_seal_pub,
        ed25519_seed_hex: gateway_voice_seed(hw_key),
        bcast_key_hex:    cluster_broadcast_key,
        probe_sn:         @probe_sn,
        kv_journal_words: @kv_journal_words
      ).flash_commands
    end

    # [FW.54] Live wrong-board guard. Порівнюємо сирі UID (не деривовані
    # DID) — ловить навіть теоретичну DID-колізію двох чипів. Skip: dry-run
    # (заліза нема) та пристрої без паспорта (Gateway, legacy-Tree — нові
    # Tree-потоки rake вже не пускає без UID). Парс-відмова = теж відмова
    # записом: якщо мали що звіряти і не змогли — не пишемо наосліп.
    def verify_silicon_uid!
      return if @executor.dry_run?
      return unless identity_verifiable?

      stdout = @executor.results.last&.stdout
      words  = UidReadout.words(stdout)
      if words.nil?
        raise WrongBoardError,
              "UID-read не розпарсився — запис заборонено (bench: звір формат " \
              "`-r32`-виводу, RUNBOOK 1.3): #{UidReadout.line(stdout) || 'рядка 0x1FFF7590 у виводі немає'}"
      end

      board_uid = UidReadout.uid_hex(words)
      return if board_uid == @device.silicon_uid_hex

      raise WrongBoardError,
            "На джизі чип #{board_uid} (DID #{SilkenNet::DidDerivation.wire_did(*words)}), " \
            "сесія для #{@session.device_uid} (#{@device.silicon_uid_hex}) — " \
            "чужа плата, жоден -w32 не виконано"
    end

    # Паспорт є лише в дерева з прив'язаним кремнієм: legacy-дерева конвеєр не впізнає,
    # а Королеву — за іменем, яке на ній (нижче).
    def identity_verifiable?
      @device.is_a?(Tree) && @device.silicon_uid_hex.present?
    end

    # `-e` сторінок ключів незворотний, а чужа Королева на джизі втратила б свої ключі й отримала б наші. Плату без
    # паспорта називає ім'я, яке завод сам пише на стор. 127: своя шиється, чужа — ні, і оголошення її не відчиняє, бо
    # воно про цей пристрій, а на джизі інший. Безіменну вже прошиту (або нечитану — fail-closed) стираємо лише за
    # оголошенням саме цього пристрою — та сама форма, що набране «RDP2» у 01_option_bytes.sh; чиста його не потребує.
    def guard_unverified_reflash!
      return if @executor.dry_run? || identity_verifiable?

      stdout = @executor.results.last&.stdout
      name = UidReadout.queen_uid(stdout)
      return if name == @session.device_uid

      if name
        raise WrongBoardError, "На джизі Королева #{name}, сесія для #{@session.device_uid} — чужа плата, " \
                               "жоден -w32 не виконано, і REFLASH_ACK її не відчиняє"
      end

      word = UidReadout.key_page_word(stdout)
      return if word == 0xFFFFFFFF || @reflash_ack == @session.device_uid

      seen = word ? format("0x%08X", word) : "не прочитано"
      raise WrongBoardError,
            "Плата на джизі вже несе ключі (перше слово стор. 124: #{seen}), а ні паспорта, ні імені, " \
            "щоб її впізнати, немає — стирання незворотне; перепрошити саме " \
            "#{@session.device_uid}: REFLASH_ACK=#{@session.device_uid}"
    end

    # ⚖️ [FW.23, founder 2026-10-05/06] Публічний Ed25519-ключ печатки OTA кластера —
    # обидві гілки пишуть його у Protected Flash 0x0803E800, бо печатку перевіряє MCU.
    # Приватний ключ вузла не покидає бекенд: витягнутий вузол більше не підписує
    # контракт для кластера, як доти симетричний K_ota.
    def tree_ota_seal_pub
      return nil unless @device.is_a?(Tree)
      OtaSealKeyService.public_key_hex_for(@device.cluster_id, master_key: @master_key)
    end

    # [FW.2 гейт (в)] Cluster control-plane ключ (KEYB) — ОБИДВА типи:
    # Tree отримує його в KEYB-слот, Gateway — у свій KEYL (Королева живе
    # ним як єдиним LoRa-ключем). Той самий salt-домен, що ключ печатки OTA.
    def cluster_broadcast_key
      HardwareKeyService.derive_broadcast_key(@device.cluster_id, master_key: @master_key)
    end

    # [L1 QATT] Сім'я голосу Королеви (Gateway, Гілка A). КРИТИЧНО: НЕ
    # HKDF-від-master — інакше backend-compromise міг би вивести сім'ю і
    # підробити підпис, тобто L1 не захищав би від того, від чого заявлений
    # (канон: 05_02 ladder). Генерується тут (фабричний хост) на кожен flash;
    # у БД персиститься ЛИШЕ pubkey (AuditTrail сирих байтів не пише — 03_06 §5),
    # сама сім'я живе тільки у транскрипті процесу → Protected Flash.
    # Re-flash → нова сім'я → pubkey ротується разом із нею (коректно).
    # SE у Королеви немає за жодної гілки (SecureElementProvisioner — лише Tree),
    # тож Гілка B для неї = Гілка A повністю: без цього Gilka-B Королева мовчки
    # лишалась на L0 (⚖️ делеговано 2026-09-27, 00_07 SE050-MIGRATION).
    # Dry-run нічого не прошиває, тож і pubkey не чіпає: інакше план підміняв би
    # L1-ідентичність справжньої Королеви сім'єю, якої немає на жодному чипі.
    def gateway_voice_seed(hw_key)
      return nil unless @device.is_a?(Gateway)

      seed_hex = SecureRandom.hex(32)
      @gateway_voice_pub_hex = Ed25519Crypto::SigningService.public_key_from_seed(seed_hex) unless @executor.dry_run?
      seed_hex
    end

    # ⚖️ [FW.66 (Б) · S8b] Ключ реєструється ПІСЛЯ прошивки: до неї жоден чип його не тримає, а запис
    # аудиту бере advisory-лок ланцюга організації — тримати його крізь фізичну прошивку означало б
    # блокувати весь аудит організації на час `@executor.run`. Транзакція та сама, тож збій прошивки
    # відкочує й реєстрацію. Актор — оператор станції, як і в `factory_flash`.
    def register_gateway_voice!(hw_key)
      return unless @gateway_voice_pub_hex

      hw_key.register_attestation_key!(@gateway_voice_pub_hex, user_id: @session.operator_id)
    end

    def run_secure_element_if_needed
      return nil unless @session.gilka == "B"
      return nil unless @device.is_a?(Tree)

      SecureElementProvisioner.new(session: @session, ota_seal_pub_hex: tree_ota_seal_pub).provision
    end

    # Сюди доходить лише процес, що забрав сесію (#claim!), та стан однаково судить РЯДОК: виняток
    # після коміту (збій сповіщення) застає вже `completed`, і тоді ні провалу, ні другого підйому
    # епохи. `reload` окремо — відкочений `complete!` лишає на інстансі незбережені зміни, а такий
    # запис `with_lock` брати відмовляється.
    def capture_failure(error)
      reason = "#{error.class}: #{error.message}".truncate(1000)
      @session.reload.with_lock do
        next unless @session.may_fail_with?

        keep_flashed_tree_key!
        record_failure!(@session, transcript: @executor.results, error: error.class.name)
        @session.fail_with!(reason)
      end
    rescue StandardError => persist_error
      Rails.logger.error "🚨 [SEC.3] Could not record session failure: #{persist_error.message}"
    end
  end
end
