# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Ota
  # [SEC.20 Rails-half] Диспетчер OTA-кампанії: таргетує прошивку на шлюзи
  # організації через per-gateway `pending_firmware_id` — [FW.60] доставку
  # виконує сама Королева (poll-після-флашу → OTA-hint → chunk-server
  # `Downlink::PendingQueueService`); push на шлюз неможливий (CGNAT-egress
  # inbound-недосяжний).
  #
  # Anti-rollback: firmware.id мусить СТРОГО перевершити clusters.ota_version_hiwater
  # (Rails-дзеркало Солдатового інваріанта — той самий firmware.id їде в seg-7
  # трейлера печатки і палиться у Flash-KV 0x15 при APPLY, docs/03_06 §4).
  # Слот палиться при DISPATCH (свідомо суворіше за Soldier APPLY-time):
  # обірвана кампанія перевипускається НОВИМ записом прошивки, не re-issue.
  class DeploymentDispatcherService
    # [FW.60 · FW.67] Дзеркало буфера збирання Королеви — `OTA_MAX_CHUNKS` чанків по 512 Б
    # (firmware/queen/ota_window.h; пару тримає спека). Довшого тіла вона не тягне зовсім, і
    # кампанія висіла б до сторожа, тож відхиляємо її ДО burn.
    QUEEN_MAX_BYTECODE_CHUNKS = 2

    # [FW.67] Дзеркало стелі збирання Солдата: `ota_buffer[1024]` (firmware/soldier/ota_assembly.h)
    # бере LoRa-чанк, лише коли offset + 11 ≤ 1024, — щонайбільше 93 чанки (тіло ≤ 1 019 Б).
    # Понад — хвіст мовчки відкидається, збирання стає на 93 і печатку не перевіряють ніколи.
    SOLDIER_OTA_BUFFER_BYTES = 1024
    SOLDIER_MAX_LORA_CHUNKS = SOLDIER_OTA_BUFFER_BYTES / OtaPackagerService::LORA_MTU
    # [FW.67 · FW.66 S4] Третя стеля — покриття перезапиту 0x55: бітмапа зойку несе
    # `OTA_REQ_BITMAP_MAX_BYTES × 8` = 72 чанки (firmware/common/ota_rerequest_wire.h; пінить спека),
    # і в рої чанк із індексом ≥ 72, пропущений першим проходом, не добирається ніколи — збирання
    # стає. Тож реальна стеля тіла — ця (72), найнижча з трьох, доки перезапит не сторінкують
    # (драбина FW.67); буфер Королеви розміряно рівно під неї.
    SOLDIER_REREQUEST_MAX_CHUNKS = 72

    SkippedCluster = Struct.new(:id, :name, :reason)
    SkippedGateway = Struct.new(:uid, :cluster_id, :reason)
    # `skipped_gateways` — лише непридатні шлюзи кластерів, що ОТРИМАЛИ наказ; решта канарки сюди не входить:
    # її лишено свідомо, а не через ваду. `retargeted_gateways` — UID тих із когорти, хто не дотягнув старішої версії:
    # дерева, що вже почали збирати її, можуть лишитись без обох (03_02 §5.1.3, ризик 4).
    Result = Struct.new(:dispatched_gateways, :retargeted_gateways, :skipped_clusters, :skipped_gateways, keyword_init: true) do
      def dispatched? = dispatched_gateways.positive?
    end

    def self.call(**kwargs) = new(**kwargs).call

    # Вада самої прошивки — та сама для кожного кластера, тож судиться раз і до спалення версії. Цей самий вирок читає
    # таблиця прошивок: кнопка розгортання на такій завжди вела б у відмову.
    def self.firmware_rejection(firmware)
      return "not_for_every_soldier" unless for_every_soldier?(firmware)
      return "oversized_firmware" unless fits_assembly?(firmware)

      nil
    end

    # Контракт чує кожен Солдат, що чує Королеву, — адресувати одну породу чи саму Королеву OTA не вміє:
    # така прошивка дісталась би не тим деревам, а лічильник розбіжності й далі звіряв би їх зі старою.
    private_class_method def self.for_every_soldier?(firmware)
      firmware.target_hardware_type == BioContractFirmware::OTA_HARDWARE_TYPE && firmware.tree_family_id.nil?
    end

    # [FW.60] Перша стеля — Королеви: manifest дешевий (lazy-packages не
    # матеріалізуються), total_chunks = чисті bytecode-чанки 0x99 —
    # трейлер печатки 0x9B живе поза Queen-bitmap'ом і стелі не їсть.
    # [FW.67] Друга й третя стелі — Солдата: lora_total_chunks того самого wire-потоку проти
    # `ota_buffer` (93) і проти бітмапи перезапиту 0x55 (72).
    private_class_method def self.fits_assembly?(firmware)
      manifest = OtaPackagerService.prepare(firmware, chunk_size: OtaChunkable::CHUNK_SIZE)[:manifest]

      manifest[:total_chunks] <= QUEEN_MAX_BYTECODE_CHUNKS &&
        manifest[:lora_total_chunks] <= [ SOLDIER_MAX_LORA_CHUNKS, SOLDIER_REREQUEST_MAX_CHUNKS ].min
    end

    def initialize(firmware:, organization:, actor:, cluster_id: nil, canary_percentage: 100)
      @firmware = firmware
      @organization = organization
      @actor = actor
      @cluster_id = cluster_id
      @canary_percentage = canary_percentage.to_i.clamp(1, 100)
    end

    def call
      if (reason = self.class.firmware_rejection(@firmware))
        skipped = target_clusters.map { |c| SkippedCluster.new(c.id, c.name, reason) }
        return Result.new(dispatched_gateways: 0, retargeted_gateways: [], skipped_clusters: skipped, skipped_gateways: [])
      end

      cohort, skipped, unfit = plan_and_burn_hiwater!

      # Оживлення read-live шва: TelemetryUnpackerService#latest_tree_firmware_id
      # читає .active — без активації check_firmware_mismatch! лишається no-op.
      @firmware.deploy_globally!(percentage: @canary_percentage) if cohort.any?

      Result.new(dispatched_gateways: cohort.size, retargeted_gateways: cohort.select(&:pending_firmware_id).map(&:uid),
                 skipped_clusters: skipped, skipped_gateways: unfit)
    end

    private

    # У одній транзакції: lock цільових кластерів → відсів rollback/порожніх →
    # canary-когорта per-cluster → hiwater-бамп + pending_firmware_id-таргет
    # ЛИШЕ кластерам з реальним диспатчем (атомарно: обірваний dispatch не
    # лишає когорту без таргета при спаленому hiwater).
    def plan_and_burn_hiwater!
      ordered = []
      burned_ids = []
      skipped = []
      unfit = []

      Cluster.transaction do
        # Не `FOR UPDATE`: на нього, доки кампанія пакується, чекала б кожна тривога кластера (її зовнішній ключ просить
        # цей рядок), а та, що вже тримає рядок шлюзу, стала б навхрест із таргетом нижче. Два накази чекають і так.
        clusters = target_clusters.lock("FOR NO KEY UPDATE").order(:id).to_a
        fleet = fleet_snapshot(clusters.map(&:id))

        clusters.each do |cluster|
          if cluster.ota_version_hiwater >= @firmware.id
            skipped << SkippedCluster.new(cluster.id, cluster.name, "rollback")
            next
          end

          deployable, left_out = fleet.fetch(cluster.id, []).partition(&:deployable)
          cohort = canary_cohort(deployable)
          uids = cohort.map(&:uid)
          if uids.empty?
            skipped << SkippedCluster.new(cluster.id, cluster.name, "no_gateways")
            next
          end

          if (era_reason = era_rejection(cluster, uids))
            skipped << SkippedCluster.new(cluster.id, cluster.name, era_reason)
            next
          end

          # [SEC.3] Печатку підписує майстер сервера, а KPUB на плату поклала станція — від свого. Розійшлись — образ
          # відкине кожен вузол, а версію вже спалено. Судить кожен кластер за своїми платами: ротація йде по одному.
          if FactoryFlashing::MasterKeySource.foreign_witness(cluster.trees)
            skipped << SkippedCluster.new(cluster.id, cluster.name, "foreign_master_key")
            next
          end

          # [FW.60] Пакуємо ТУТ, бо coap-процес, що віддаватиме чанки, master-key
          # не має (SEC.22) і сам пакувати не сміє — `Ota::PackageStore`. До
          # спалення hiwater: збій пакування відкочує транзакцію, і та сама версія
          # лишається диспатчабельною.
          Ota::PackageStore.warm!(@firmware, cluster.id)
          cluster.update_column(:ota_version_hiwater, @firmware.id)
          # [FW.60] Канарейкова когорта персистується per-gateway: Королева
          # дізнається через OTA-hint на власному poll'і, не push'ем.
          # [ARCH.59] Якір ставиться ТУТ, а не на першому hint'і: доти між
          # таргетингом і анонсом шлюз ніс кампанію без жодної позначки часу й
          # без стану, тож sweep не бачив його за побудовою — а саме там живуть
          # keyless-таргет, Королева, що не поллить, і видалена прошивка.
          # `ota_started_at` = «відколи шлюз відповідає за цю кампанію»; poll
          # його НЕ перезаписує (`Downlink::PendingQueueService#ota_hint_payload`).
          targets = cluster.gateways.where(uid: uids)
          targets.update_all(pending_firmware_id: @firmware.id, ota_started_at: Time.current)
          # Нової ще не анонсовано, тож `updating` від старої гасне: поверне його перший hint нової, разом із 0 % на барі.
          targets.updating.update_all(state: :idle)
          ordered.concat(cohort)
          burned_ids << cluster.id
          unfit.concat(left_out) # версію кластера спалено, тож саме її вони вже не дістануть
        end

        record_order!(burned_ids, ordered.size) if burned_ids.any?
      end

      [ ordered, skipped, unfit.map { |gateway| skipped_gateway(gateway) } ]
    end

    # Шлюзи всього лісу ОДНИМ запитом — і придатні, і ні. Доки кампанія пакується, стан шлюзу рухають poll і пульс:
    # за двома запитами той, хто повернувся в стрій між ними, не потрапив би ні в когорту, ні у відсіяні.
    def fleet_snapshot(cluster_ids)
      deployable = Gateway.arel_table[:id].in(Gateway.ota_deployable.select(:id).arel).as("deployable")

      Gateway.where(cluster_id: cluster_ids).order(:id)
             .select(:cluster_id, :uid, :state, :pending_firmware_id, deployable).group_by(&:cluster_id)
    end

    # У робочому стані відсіяти могла лише адреса.
    def skipped_gateway(gateway)
      reason = gateway.state.in?(Gateway::COMMAND_REFUSING_STATES) ? gateway.state : "no_address"
      SkippedGateway.new(gateway.uid, gateway.cluster_id, reason)
    end

    # [ARCH.57] Слід наказу — у тій самій транзакції, що й спалення версії: дія незворотна й накриває ліс,
    # тож рядок про неї мусить лягти разом із нею (скіл `backend` #41).
    def record_order!(cluster_ids, gateways)
      AuditLog.create!(user: @actor, organization: @organization, action: "firmware_deploy_ordered", auditable: @firmware,
                       metadata: { firmware_version: @firmware.version, canary_percentage: @canary_percentage,
                                   cluster_ids: cluster_ids, gateways: gateways })
    end

    # ⚖️ [FW.66 S4, 2026-10-10 — врізка `03_04 §7.3`] Ера контракту ⟷ ера Королев: ера Королеви —
    # прапорець її останнього СВІЖОГО пульсу (`ccm_era?`). Пульс потрібен від кожного шлюзу КОГОРТИ
    # (без нього — відмова, fail-closed), а розбіжність судиться ще й по ЖИВИХ Королевах кластера — в ефірі або з
    # доведеним poll-ом: печатка й KEYB — на кластер, тож кампанію чує кожен Солдат, що чує будь-яку Королеву когорти.
    # Poll тут несучий: чий підпис розійшовся з реєстром, та `faulty` і не `online`, а її Солдати чують сусідку.
    # 🔴 Мовчазна голосу не має: свіжість пульсу міряється від `last_seen_at` того самого шлюзу, тож у мертвої
    # Королеви останній пульс «свіжий» вічно, і одна списана з ECB закривала б CCM-кампанії всьому кластеру.
    # ⚠️ Ціна: ECB-Королева, що мовчить лише тимчасово, теж не голосує — це вікно тримає правило чекліста
    # фліпу («жодного OTA в кластер посеред cutover'а»). До спалення hiwater, тож відмова версії не палить.
    # Без мітки живості — переведена з іншого кластера: дорогою могла побувати на стенді, тож її старий пульс когорті не
    # доказ, доки вона не озветься тут.
    def era_rejection(cluster, cohort_uids)
      queens = cluster.gateways
      seen = queens.online.or(queens.polling).or(queens.where(uid: cohort_uids)).pluck(:uid, :last_seen_at).to_h
      pulses = GatewayTelemetryLog.latest_per_gateway(seen.keys)
                                  .select { |uid, pulse| era_pulse_fresh?(pulse, seen[uid]) }
      return "no_era_pulse" unless cohort_uids.all? { |uid| seen[uid] && pulses.key?(uid) }
      return "wire_era_mismatch" unless pulses.each_value.all? { |pulse| pulse.ccm_era? == @firmware.wire_era_ccm? }

      nil
    end

    # Пульс пишеться лише з підписаного конверта, а `last_seen_at` рухає й непідписаний батч, з якого ліг рядок
    # [ARCH.109], — тож Королева без підпису чи щойно перепрошита жива, а її ера сказала б пульсом будь-якого віку.
    # Та, чиї підписи ВІДКИДАЮТЬ, живості не рухає: за вікно живості вона `faulty`, тобто поза когортою, — а доки поллить,
    # голосує останнім пульсом, який ми прийняли.
    def era_pulse_fresh?(pulse, last_seen_at)
      last_seen_at.nil? || pulse.created_at >= last_seen_at - Gateway::LIVENESS_WINDOW_S.seconds
    end

    def target_clusters
      scope = @organization.clusters
      @cluster_id ? scope.where(id: @cluster_id) : scope
    end

    # Canary = стабільна когорта: перші N% ota_deployable-шлюзів кластера за id,
    # ceil (мінімум 1 шлюз на непорожній кластер).
    def canary_cohort(gateways)
      return gateways if @canary_percentage == 100

      gateways.first((gateways.size * @canary_percentage / 100.0).ceil)
    end
  end
end
