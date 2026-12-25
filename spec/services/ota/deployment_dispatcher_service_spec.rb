# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ota::DeploymentDispatcherService do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:firmware) { create(:bio_contract_firmware) }
  let(:actor) { create(:user, :admin, organization: organization) }

  # ⚖️ [FW.66 S4] Гард ери читає останній пульс КОЖНОГО шлюзу когорти, і без пульсу відмовляє —
  # тож шлюз цієї спеки народжується з пульсом. Фабрика контракту — ECB, тож дефолтний пульс теж.
  def queen(ccm: false, **attrs)
    create(:gateway, **attrs).tap { |gw| pulse!(gw, ccm: ccm) }
  end

  def pulse!(gateway, ccm: false, at: Time.current)
    create(:gateway_telemetry_log, gateway: gateway, created_at: at,
                                   health_flags: ccm ? GatewayTelemetryLog::HFLAG_CCM_ERA : 0)
  end

  def call_service(cluster_id: cluster.id, canary_percentage: 100, fw: firmware)
    described_class.call(
      firmware: fw,
      organization: organization,
      actor: actor,
      cluster_id: cluster_id,
      canary_percentage: canary_percentage
    )
  end


  describe "per-gateway targeting (FW.60 poll-тракт)" do
    let!(:gateways) { Array.new(2) { queen(cluster: cluster) } }

    it "persists pending_firmware_id per eligible gateway and never push-enqueues" do
      result = call_service

      expect(result.dispatched_gateways).to eq(2)
      gateways.each do |gw|
        expect(gw.reload.pending_firmware_id).to eq(firmware.id)
      end
      # [FW.60] push-fan-out superseded: доставку тягне Королева через poll.
    end

    it "burns the cluster hiwater to firmware.id on dispatch" do
      expect { call_service }.to change { cluster.reload.ota_version_hiwater }.from(0).to(firmware.id)
    end

    # [ARCH.59] Якір ставиться при ТАРГЕТИНГУ, не на першому hint'і — інакше
    # шлюз, якому hint не пішов ЖОДНОГО разу, лишається з `ota_started_at IS
    # NULL`, і третя нога `GatewayStalenessSweepWorker#stuck_ota_scope` не
    # бачить його за побудовою (її часова межа не матчить NULL).
    it "stamps the campaign anchor so an unannounced target can age out" do
      call_service

      gateways.each do |gw|
        expect(gw.reload.ota_started_at).to be_present
      end
    end

    it "activates the firmware (feeds latest_tree_firmware_id / mismatch detection)" do
      call_service(canary_percentage: 25)

      firmware.reload
      expect(firmware.is_active).to be(true)
      expect(firmware.rollout_percentage).to eq(25)
    end

    # [FW.60 · SEC.22] coap, що віддаватиме чанки, master-key не має і сам не
    # пакує — тож пакунки кампанії мусять лежати готовими до першого poll'а.
    it "packages the campaign for the coap reader in the process that holds the key" do
      call_service

      expect(Ota::PackageStore.read(firmware.id, cluster.id)).to eq(
        OtaPackagerService.prepare(firmware, chunk_size: OtaChunkable::CHUNK_SIZE,
                                             cluster_id: cluster.id)[:packages].to_a
      )
    end

    it "burns nothing when packaging fails — the same version stays dispatchable" do
      allow(OtaSealKeyService).to receive(:signing_key_for)
        .and_raise(SecurityError, "PROVISIONING_MASTER_KEY ENV is required")

      expect { call_service }.to raise_error(SecurityError)
      expect(cluster.reload.ota_version_hiwater).to eq(0)
      gateways.each { |gw| expect(gw.reload.pending_firmware_id).to be_nil }
    end
  end

  # [ARCH.57] Наказ незворотний, тож слід про нього стоїть і падає разом зі спаленням версії.
  describe "the trail in the organization's journal" do
    let!(:gateway) { queen(cluster: cluster) }

    it "is one row for the whole campaign, naming only the clusters that got the order" do
      second = create(:cluster, organization: organization)
      queen(cluster: second)
      create(:cluster, organization: organization) # без Королев — наказу не дістане

      call_service(cluster_id: nil)

      trail = AuditLog.sole
      expect(trail).to have_attributes(action: "firmware_deploy_ordered", user_id: actor.id, auditable: firmware)
      expect(trail.metadata).to include("cluster_ids" => [ cluster.id, second.id ], "gateways" => 2)
    end

    it "burns nothing when it cannot be written" do
      allow(AuditLog).to receive(:create!).and_raise(ActiveRecord::StatementInvalid, "journal is down")

      expect { call_service }.to raise_error(ActiveRecord::StatementInvalid)
      expect(cluster.reload.ota_version_hiwater).to eq(0)
      expect(gateway.reload.pending_firmware_id).to be_nil
    end

    it "is not written when nobody got the order" do
      cluster.update!(ota_version_hiwater: firmware.id)

      expect { call_service }.not_to change(AuditLog, :count)
    end
  end

  describe "anti-rollback guard (Rails mirror of Soldier Flash-KV 0x15, strictly >)" do
    let!(:gateway) { queen(cluster: cluster) }

    it "skips a cluster whose hiwater already reached firmware.id" do
      cluster.update!(ota_version_hiwater: firmware.id)

      result = call_service

      expect(result.dispatched?).to be(false)
      expect(result.skipped_clusters.map(&:reason)).to eq([ "rollback" ])
      expect(firmware.reload.is_active).to be(false)
    end

    it "burns the slot at dispatch: re-issuing the SAME firmware is rejected (fix = new record)" do
      expect(call_service.dispatched?).to be(true)

      second = call_service

      expect(second.dispatched?).to be(false)
      expect(second.skipped_clusters.map(&:reason)).to eq([ "rollback" ])
    end

    it "does not lower hiwater when a newer campaign already passed" do
      firmware # матеріалізуємо лінивий let ПЕРШИМ — newer мусить мати БІЛЬШИЙ id
      newer = create(:bio_contract_firmware)
      cluster.update!(ota_version_hiwater: newer.id)

      call_service

      expect(cluster.reload.ota_version_hiwater).to eq(newer.id)
    end
  end

  describe "eligibility filter" do
    it "skips gateways without ip_address, in maintenance/faulty" do
      queen(cluster: cluster, ip_address: nil)
      queen(cluster: cluster, state: :maintenance)
      queen(cluster: cluster, state: :faulty)
      eligible = queen(cluster: cluster, state: :idle)

      result = call_service

      expect(result.dispatched_gateways).to eq(1)
      expect(eligible.reload.pending_firmware_id).to eq(firmware.id)
      expect(Gateway.where.not(id: eligible.id).pluck(:pending_firmware_id)).to all(be_nil)
    end

    # Версію для кластера спалено, тож саме її відсіяна Королева вже не дістане ніколи: мовчання про неї читалось
    # як повна кампанія. Решту канарки лишено свідомо — вона сюди не входить.
    describe "whom the campaign left behind" do
      it "is every unfit gateway of the clusters it reached, with the reason" do
        queen(cluster: cluster)
        unfit = { "no_address" => queen(cluster: cluster, ip_address: nil),
                  "maintenance" => queen(cluster: cluster, state: :maintenance),
                  "faulty" => queen(cluster: cluster, state: :faulty, ip_address: nil) }
        bare = create(:cluster, organization: organization)
        queen(cluster: bare, state: :faulty) # кластер без наказу: його версію не спалено

        left = call_service(cluster_id: nil).skipped_gateways

        expect(left.map { |gateway| [ gateway.reason, gateway.uid ] }).to match_array(unfit.map { |reason, gw| [ reason, gw.uid ] })
        expect(left.map(&:cluster_id)).to all(eq(cluster.id))
      end

      # Свіп тиші оголосив її мовчазною вже після відбору когорти.
      it "never names a gateway that got the order, even if the sweep has declared it faulty meanwhile" do
        gateway = queen(cluster: cluster)
        allow(Ota::PackageStore).to receive(:warm!) { gateway.update_columns(state: :faulty) }

        result = call_service

        expect(result.dispatched_gateways).to eq(1)
        expect(result.skipped_gateways).to eq([])
        expect(gateway.reload.state).to eq("faulty") # втрачений звʼязок наказ не скасовує
      end

      # Дзеркало: Королева озвалась, доки кампанія пакувалась. У когорту вона вже не потрапила, тож мовчати про неї не
      # можна, хоч зараз вона й справна.
      it "names a gateway that returned to service while the campaign was being packaged" do
        queen(cluster: cluster)
        returned = queen(cluster: cluster, state: :faulty)
        allow(Ota::PackageStore).to receive(:warm!) { returned.update_columns(state: :idle) }

        result = call_service

        expect(result.dispatched_gateways).to eq(1)
        expect(result.skipped_gateways.map(&:to_h))
          .to eq([ { uid: returned.uid, cluster_id: cluster.id, reason: "faulty" } ])
      end

      it "never names the healthy rest of a canary" do
        Array.new(4) { queen(cluster: cluster) }

        expect(call_service(canary_percentage: 25).skipped_gateways).to eq([])
      end
    end

    it "does NOT burn hiwater for a cluster with zero eligible gateways" do
      queen(cluster: cluster, ip_address: nil)

      result = call_service

      expect(result.dispatched?).to be(false)
      expect(result.skipped_clusters.map(&:reason)).to eq([ "no_gateways" ])
      expect(cluster.reload.ota_version_hiwater).to eq(0)
      expect(firmware.reload.is_active).to be(false)
    end
  end

  # ⚖️ [SEC.20 — врізка 04_03 §5.7] Королева, що ще тягне старішу версію, переходить на новішу разом із вільними: версію
  # кластера спалює сам наказ, тож, оминувши її, він лишав би її дерева зі старою, доки ту саму не випустять новим номером.
  describe "a Queen still fetching an older version" do
    let!(:older) { create(:bio_contract_firmware) } # до лінивого `firmware`, тож його id менший

    def busy(state: :updating)
      queen(cluster: cluster, state: state, pending_firmware_id: older.id, ota_started_at: 2.hours.ago)
    end

    # Нової їй ще не анонсовано, тож `updating` від старої тримав би на сторінці TRANSMITTING, а перший hint нової
    # промовчав би свої 0 %.
    it "is switched to the newer one and waits for its hint, with the watchdog's clock started anew" do
      gateway = busy

      result = call_service

      expect(result).to have_attributes(dispatched_gateways: 1, skipped_clusters: [], skipped_gateways: [])
      expect(gateway.reload).to have_attributes(pending_firmware_id: firmware.id, state: "idle",
                                                ota_started_at: be_within(1.minute).of(Time.current))
    end

    # Частку назвала людина: ні зайнята поза нею, ні вільна замість зайнятої її не зсувають.
    it "counts in the canary share and never widens it" do
      busy
      Array.new(2) { queen(cluster: cluster) }
      busy

      expect(call_service(canary_percentage: 50).dispatched_gateways).to eq(2)
      expect(cluster.gateways.order(:id).pluck(:pending_firmware_id)).to eq([ firmware.id, firmware.id, nil, older.id ])
    end

    it "answers for its wire era like the rest of the cohort" do
      queen(cluster: cluster)
      create(:gateway, cluster: cluster, state: :updating, pending_firmware_id: older.id) # пульсу ще не слала

      expect(call_service.skipped_clusters.map(&:reason)).to eq([ "no_era_pulse" ])
      expect(cluster.reload.ota_version_hiwater).to eq(0)
    end

    it "is named apart from those who had nothing to leave, whether or not its older campaign was announced" do
      leaving = [ busy, busy(state: :idle) ]
      queen(cluster: cluster)

      expect(call_service.retargeted_gateways).to eq(leaving.map(&:uid))
    end
  end

  describe "canary cohort (per-cluster, stable first-N-by-id)" do
    let!(:gateways) { Array.new(4) { queen(cluster: cluster) } }

    it "takes ceil(count * pct / 100) gateways, lowest ids first" do
      result = call_service(canary_percentage: 25)

      expect(result.dispatched_gateways).to eq(1)
      expect(gateways.min_by(&:id).reload.pending_firmware_id).to eq(firmware.id)
      expect(gateways.max_by(&:id).reload.pending_firmware_id).to be_nil
    end

    it "rounds up so a small cluster still gets at least one gateway" do
      result = call_service(canary_percentage: 30) # 4 * 0.3 = 1.2 → 2

      expect(result.dispatched_gateways).to eq(2)
    end
  end

  # Іншого OTA-шляху, ніж бродкаст Королеви на всіх Солдатів, що її чують, немає: прошивку «для Королеви» він
  # роздавав деревам, а версію палив назавжди.
  describe "whom the firmware is for" do
    let!(:gateway) { queen(cluster: cluster) }

    { "the Queen herself" => { target_hardware_type: "Gateway" },
      "hardware nobody named" => { target_hardware_type: nil },
      "a single species" => { target_hardware_type: "Tree", tree_family_id: :a_family } }.each do |whom, attrs|
      it "refuses a firmware for #{whom} before burning the version" do
        attrs = attrs.merge(tree_family_id: create(:tree_family).id) if attrs.key?(:tree_family_id)
        result = call_service(fw: create(:bio_contract_firmware, **attrs))

        expect(result.dispatched?).to be(false)
        expect(result.skipped_clusters.map(&:reason)).to eq([ "not_for_every_soldier" ])
        expect(cluster.reload.ota_version_hiwater).to eq(0)
        expect(gateway.reload.pending_firmware_id).to be_nil
      end
    end
  end

  describe "oversized-firmware gate (FW.60 · FW.67 — стелі збирання Королеви й Солдата)" do
    let!(:gateway) { queen(cluster: cluster) }
    let(:oversized) { create(:bio_contract_firmware, bytecode_payload: "01" * 9_000) } # понад усі стелі

    # Оператор дізнається стелю з повідомлення: доти воно казало 93 чанки, а гейт відмовляв уже понад 72.
    it "names in every locale the ceiling the gate enforces" do
      ceiling = [ described_class::SOLDIER_MAX_LORA_CHUNKS, described_class::SOLDIER_REREQUEST_MAX_CHUNKS ].min

      I18n.available_locales.each do |locale|
        expect(I18n.t("flash.firmwares.deployment_oversized", locale: locale)).to match(/\b#{ceiling} LoRa/), locale.to_s
      end
    end

    it "rejects the campaign BEFORE burning hiwater or targeting gateways" do
      result = call_service(fw: oversized)

      expect(result.dispatched?).to be(false)
      expect(result.skipped_clusters.map(&:reason)).to eq([ "oversized_firmware" ])
      expect(cluster.reload.ota_version_hiwater).to eq(0)
      expect(gateway.reload.pending_firmware_id).to be_nil
      expect(oversized.reload.is_active).to be(false)
    end

    # [FW.2 · FW.67] Буфер Королеви розміряно рівно під найдовше тіло, яке рій здатен перепитати.
    # Тож стеля на чанк нижча відмовляла б чинним кампаніям, а вища — мертва статика.
    it "dispatches the longest body the swarm can re-request — the Queen holds it whole" do
      bytes = (described_class::SOLDIER_REREQUEST_MAX_CHUNKS * OtaPackagerService::LORA_MTU) -
              OtaPackagerService::LORA_CRC32_BYTES

      expect(call_service(fw: create(:bio_contract_firmware, bytecode_payload: "01" * bytes)).dispatched?).to be(true)
    end

    it "mirrors the Queen's assembly buffer — both numbers are read off firmware/queen/ota_window.h" do
      window = Rails.root.join("firmware/queen/ota_window.h").read
      define = ->(name) { window[/^#define\s+#{name}\s+(\d+)u/, 1].to_i }

      expect(described_class::QUEEN_MAX_BYTECODE_CHUNKS).to eq(define.call("OTA_MAX_CHUNKS"))
      expect(OtaChunkable::CHUNK_SIZE).to eq(define.call("MAX_OTA_CHUNK_PAYLOAD"))
    end

    # [FW.67] Стеля перезапиту 0x55 (72 чанки) — гейт, а не лише пін: у рої чанк понад неї,
    # пропущений першим проходом, не добирається, і збирання стає, хоч `ota_buffer` (93) його вмістив би.
    it "rejects a campaign that fits ota_buffer but not the 0x55 re-request bitmap" do
      past_rerequest = create(:bio_contract_firmware, bytecode_payload: "01" * 800) # 73 LoRa-чанки
      queen(cluster: cluster)

      expect(call_service(fw: past_rerequest).skipped_clusters.map(&:reason)).to eq([ "oversized_firmware" ])
      expect(cluster.reload.ota_version_hiwater).to eq(0)
    end

    # ⚖️ [FW.66 S4 · FW.67] Справжній контракт CCM-ери мусить вкладатися в УСІ стелі OTA без
    # підйому — інакше ратифікована драбина FW.67 вимагає підняти ту стелю тією ж ревізією
    # (00_07 FW.67). Байткод і стелю бітмапи перезапиту 0x55 пін читає з прошивки.
    it "fits the real CCM-era contract under the Queen, Soldier and 0x55 re-request ceilings" do
      header = Rails.root.join("firmware/common/ccm_bytecode.h").read
      hex = header[header.index("{")..header.rindex("}")].scan(/0x(\h{2})/).join
      rereq = Rails.root.join("firmware/common/ota_rerequest_wire.h").read
      rereq_cap = rereq[/#define OTA_REQ_BITMAP_MAX_BYTES\s+(\d+)u/, 1].to_i * 8
      ccm = create(:bio_contract_firmware, bytecode_payload: hex, wire_era: "ccm")

      manifest = OtaPackagerService.prepare(ccm, chunk_size: OtaChunkable::CHUNK_SIZE)[:manifest]

      expect(rereq_cap).to eq(described_class::SOLDIER_REREQUEST_MAX_CHUNKS)
      expect(manifest[:lora_total_chunks]).to be <= rereq_cap
      expect(manifest[:lora_total_chunks]).to be <= described_class::SOLDIER_MAX_LORA_CHUNKS
      expect(manifest[:total_chunks]).to be <= described_class::QUEEN_MAX_BYTECODE_CHUNKS
    end

    it "mirrors the Soldier's ota_buffer — the ceiling is read off firmware/soldier/ota_assembly.h" do
      soldier = Rails.root.join("firmware/soldier/ota_assembly.h").read

      expect(soldier).to match(/^static uint8_t ota_buffer\[#{described_class::SOLDIER_OTA_BUFFER_BYTES}\];/)
      expect(described_class::SOLDIER_MAX_LORA_CHUNKS).to eq(93)
    end
  end

  # ⚖️ [FW.66 S4, 2026-10-10 — врізка 03_04 §7.3] Контракт чужої ери на вузлі — три vm_error,
  # відкат і спалена версія; гард судить когорту ДО спалення hiwater.
  describe "wire-era guard (contract era ⟷ the cohort's Queen pulse)" do
    let(:ccm_firmware) { create(:bio_contract_firmware, wire_era: "ccm") }

    it "rejects an era mismatch before burning hiwater or targeting anyone" do
      gw = queen(cluster: cluster) # ECB-пульс

      result = call_service(fw: ccm_firmware)

      expect(result.skipped_clusters.map(&:reason)).to eq([ "wire_era_mismatch" ])
      expect(cluster.reload.ota_version_hiwater).to eq(0)
      expect(gw.reload.pending_firmware_id).to be_nil
    end

    it "fails closed on a Queen that has sent no pulse yet" do
      create(:gateway, cluster: cluster)

      expect(call_service.skipped_clusters.map(&:reason)).to eq([ "no_era_pulse" ])
      expect(cluster.reload.ota_version_hiwater).to eq(0)
    end

    it "dispatches a CCM contract to a CCM cohort" do
      queen(cluster: cluster, ccm: true)

      expect(call_service(fw: ccm_firmware).dispatched_gateways).to eq(1)
    end

    it "reads the era from the LATEST pulse (a Queen flipped to CCM is CCM)" do
      gw = create(:gateway, cluster: cluster)
      pulse!(gw, at: 2.hours.ago)
      pulse!(gw, ccm: true, at: 1.hour.ago)

      expect(call_service(fw: ccm_firmware).dispatched_gateways).to eq(1)
    end

    it "asks a pulse only of the canary cohort, not of the gateways it leaves out" do
      first = queen(cluster: cluster)
      create(:gateway, cluster: cluster) # поза когортою 25 % і без пульсу

      result = call_service(canary_percentage: 25)

      expect(result.dispatched_gateways).to eq(1)
      expect(first.reload.pending_firmware_id).to eq(firmware.id)
    end

    # Печатка й KEYB — на кластер: кампанію чує кожен Солдат, що чує будь-яку Королеву когорти.
    it "refuses on a mismatch anywhere in the cluster, even outside the canary cohort" do
      queen(cluster: cluster)              # у когорті 25 % — ECB, як контракт
      queen(cluster: cluster, ccm: true)   # поза когортою — CCM

      expect(call_service(canary_percentage: 25).skipped_clusters.map(&:reason)).to eq([ "wire_era_mismatch" ])
    end

    # Свіжість пульсу міряється від `last_seen_at` ТОГО Ж шлюзу, тож у мертвої Королеви останній пульс «свіжий»
    # вічно — без межі «в ефірі зараз» одна списана ECB-Королева закривала б кластеру OTA назавжди.
    it "does not let a dead Queen's last pulse veto the campaign" do
      dead = create(:gateway, cluster: cluster, state: :faulty, last_seen_at: 3.hours.ago)
      pulse!(dead, at: 3.hours.ago) # ECB, свіжий відносно власного last_seen_at
      queen(cluster: cluster, ccm: true)

      expect(call_service(fw: ccm_firmware).dispatched_gateways).to eq(1)
    end

    # Дзеркало: `faulty`, яку вже чути, OTA не отримує, але її Солдати кампанію чують — вона голосує.
    it "still counts a Queen outside the cohort that is on the air" do
      heard = create(:gateway, cluster: cluster, state: :faulty, last_seen_at: Time.current)
      pulse!(heard) # ECB
      queen(cluster: cluster, ccm: true)

      expect(call_service(fw: ccm_firmware).skipped_clusters.map(&:reason)).to eq([ "wire_era_mismatch" ])
    end

    # Королева, чий ключ підпису розійшовся з реєстром, живості не доводить і стає `faulty`, але щогодини приходить по
    # накази (ARCH.75) — отже жива, і її ECB-Солдати чують кампанію сусідки так само.
    it "still counts a Queen that only polls — alive, though her signature proves nothing" do
      polling = create(:gateway, cluster: cluster, state: :faulty, last_seen_at: 3.hours.ago, last_poll_at: 5.minutes.ago)
      pulse!(polling, at: 3.hours.ago) # ECB, останній прийнятий
      queen(cluster: cluster, ccm: true)

      expect(call_service(fw: ccm_firmware).skipped_clusters.map(&:reason)).to eq([ "wire_era_mismatch" ])
    end

    # Пульс пишеться лише з підписаного конверта, а `last_seen_at` рухає й непідписаний батч, з якого ліг рядок.
    it "treats a pulse older than the liveness window before last_seen_at as no pulse" do
      gw = create(:gateway, cluster: cluster)
      pulse!(gw, at: (Gateway::LIVENESS_WINDOW_S + 3600).seconds.ago)
      gw.update_column(:last_seen_at, Time.current)

      expect(call_service.skipped_clusters.map(&:reason)).to eq([ "no_era_pulse" ])
    end

    # Між ділянками Королева часто їде через стенд, і старий пульс про прошивку, з якою її поставили тут, не каже нічого.
    it "asks a Queen moved in from another cluster for a pulse sent from here" do
      moved = queen(cluster: create(:cluster, organization: organization))
      moved.update!(cluster: cluster)

      expect(call_service.skipped_clusters.map(&:reason)).to eq([ "no_era_pulse" ])

      moved.heard!
      pulse!(moved)
      expect(call_service.dispatched_gateways).to eq(1)
    end
  end

  # [SEC.3] Печатку підписує майстер сервера, а KPUB на плату поклала станція — від свого. Розійшлись — образ відкине
  # кожен вузол, і видно це лише за сідом дерева, яке завод дошив.
  describe "the server's master key against the one the boards were flashed with" do
    let!(:gateway) { queen(cluster: cluster) }

    def flashed_tree(master:, into: cluster, at: Time.current)
      tree = create(:tree, cluster: into)
      HardwareKeyService.provision(tree, master_key: master)
      create(:provisioning_session, device_uid: tree.did, state: "completed", completed_at: at)
    end

    it "refuses before burning the version when the boards carry another master's seal key" do
      flashed_tree(master: "the station's own master")

      result = call_service

      expect(result.dispatched?).to be(false)
      expect(result.skipped_clusters.map(&:reason)).to eq([ "foreign_master_key" ])
      expect(cluster.reload.ota_version_hiwater).to eq(0)
      expect(gateway.reload.pending_firmware_id).to be_nil
    end

    it "judges by the board flashed last, so a finished rotation opens the way" do
      flashed_tree(master: "the master before the rotation", at: 1.day.ago)
      flashed_tree(master: ENV.fetch("PROVISIONING_MASTER_KEY"))

      expect(call_service.dispatched_gateways).to eq(1)
    end

    # Ротація йде кластер за кластером: перешитий сусід не каже нічого про ліс, що досі тримає старий KPUB.
    it "judges every cluster by its own boards" do
      reflashed = create(:cluster, organization: organization)
      queen(cluster: reflashed)
      flashed_tree(master: "the master before the rotation", at: 1.day.ago)
      flashed_tree(master: ENV.fetch("PROVISIONING_MASTER_KEY"), into: reflashed)

      result = call_service(cluster_id: nil)

      expect(result.dispatched_gateways).to eq(1)
      expect(result.skipped_clusters.map(&:to_a)).to eq([ [ cluster.id, cluster.name, "foreign_master_key" ] ])
    end

    # Сід, якого завод не писав (db/seeds, стенд, поле), про майстра не каже нічого.
    it "asks nothing where the factory has flashed no board yet" do
      create(:hardware_key, device_uid: create(:tree, cluster: cluster).did, aes_key_hex: SecureRandom.hex(16).upcase)

      expect(call_service.dispatched_gateways).to eq(1)
    end
  end

  describe "targeting scope" do
    it "whole-forest (nil cluster_id) covers every org cluster but never foreign orgs" do
      second_cluster = create(:cluster, organization: organization)
      queen(cluster: cluster)
      queen(cluster: second_cluster)
      foreign_cluster = create(:cluster) # інша організація
      queen(cluster: foreign_cluster)

      result = call_service(cluster_id: nil)

      expect(result.dispatched_gateways).to eq(2)
      expect(foreign_cluster.reload.ota_version_hiwater).to eq(0)
    end

    it "mixed forest: stale cluster skipped, fresh cluster dispatched" do
      stale = create(:cluster, organization: organization, ota_version_hiwater: firmware.id)
      queen(cluster: stale)
      queen(cluster: cluster)

      result = call_service(cluster_id: nil)

      expect(result.dispatched?).to be(true)
      expect(result.dispatched_gateways).to eq(1)
      expect(result.skipped_clusters.map(&:id)).to eq([ stale.id ])
    end
  end
end
