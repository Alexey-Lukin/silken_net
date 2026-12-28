# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ota::DeploymentDispatcherService do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:firmware) { create(:bio_contract_firmware) }
  let(:actor) { create(:user, :admin, organization: organization) }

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
    let!(:gateways) { Array.new(2) { create(:gateway, cluster: cluster) } }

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
    let!(:gateway) { create(:gateway, cluster: cluster) }

    it "is one row for the whole campaign, naming only the clusters that got the order" do
      second = create(:cluster, organization: organization)
      create(:gateway, cluster: second)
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
    let!(:gateway) { create(:gateway, cluster: cluster) }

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
    it "skips gateways without ip_address, in maintenance/faulty/updating" do
      create(:gateway, cluster: cluster, ip_address: nil)
      create(:gateway, cluster: cluster, state: :maintenance)
      create(:gateway, cluster: cluster, state: :faulty)
      create(:gateway, cluster: cluster, state: :updating)
      eligible = create(:gateway, cluster: cluster, state: :idle)

      result = call_service

      expect(result.dispatched_gateways).to eq(1)
      expect(eligible.reload.pending_firmware_id).to eq(firmware.id)
      expect(Gateway.where.not(id: eligible.id).pluck(:pending_firmware_id)).to all(be_nil)
    end

    # Версію для кластера спалено, тож саме її відсіяна Королева вже не дістане ніколи: мовчання про неї читалось
    # як повна кампанія. Решту канарки лишено свідомо — вона сюди не входить.
    describe "whom the campaign left behind" do
      it "is every unfit gateway of the clusters it reached, with the reason" do
        create(:gateway, cluster: cluster)
        unfit = { "not_heard" => create(:gateway, cluster: cluster, ip_address: nil),
                  "maintenance" => create(:gateway, cluster: cluster, state: :maintenance),
                  "faulty" => create(:gateway, cluster: cluster, state: :faulty, ip_address: nil),
                  "updating" => create(:gateway, cluster: cluster, state: :updating) }
        bare = create(:cluster, organization: organization)
        create(:gateway, cluster: bare, state: :faulty) # кластер без наказу: його версію не спалено

        left = call_service(cluster_id: nil).skipped_gateways

        expect(left.map { |gateway| [ gateway.reason, gateway.uid ] }).to match_array(unfit.map { |reason, gw| [ reason, gw.uid ] })
        expect(left.map(&:cluster_id)).to all(eq(cluster.id))
      end

      # Свіп тиші оголосив її мовчазною вже після відбору когорти.
      it "never names a gateway that got the order, even if the sweep has declared it faulty meanwhile" do
        gateway = create(:gateway, cluster: cluster)
        allow(Ota::PackageStore).to receive(:warm!) { gateway.update_columns(state: :faulty) }

        result = call_service

        expect(result.dispatched_gateways).to eq(1)
        expect(result.skipped_gateways).to eq([])
        expect(gateway.reload.state).to eq("faulty") # втрачений звʼязок наказ не скасовує
      end

      # Дзеркало: Королева озвалась, доки кампанія пакувалась. У когорту вона вже не потрапила, тож мовчати про неї не
      # можна, хоч зараз вона й справна.
      it "names a gateway that returned to service while the campaign was being packaged" do
        create(:gateway, cluster: cluster)
        returned = create(:gateway, cluster: cluster, state: :faulty)
        allow(Ota::PackageStore).to receive(:warm!) { returned.update_columns(state: :idle) }

        result = call_service

        expect(result.dispatched_gateways).to eq(1)
        expect(result.skipped_gateways.map(&:to_h))
          .to eq([ { uid: returned.uid, cluster_id: cluster.id, reason: "faulty" } ])
      end

      it "never names the healthy rest of a canary" do
        Array.new(4) { create(:gateway, cluster: cluster) }

        expect(call_service(canary_percentage: 25).skipped_gateways).to eq([])
      end
    end

    it "does NOT burn hiwater for a cluster with zero eligible gateways" do
      create(:gateway, cluster: cluster, ip_address: nil)

      result = call_service

      expect(result.dispatched?).to be(false)
      expect(result.skipped_clusters.map(&:reason)).to eq([ "no_gateways" ])
      expect(cluster.reload.ota_version_hiwater).to eq(0)
      expect(firmware.reload.is_active).to be(false)
    end
  end

  # ⚖️ [SEC.20 — врізка 04_03 §5.7] Дерева Королеви, що вже тягне старішу версію, збирають її, і перемикання здебільшого
  # лишило б їх без обох, — тож нова її поки оминає. Ту, якій старішої лише наказано, забирає: збирати ще нічого.
  describe "a Queen with an older version" do
    let!(:older) { create(:bio_contract_firmware) } # до лінивого `firmware`, тож його id менший

    def holding(state)
      create(:gateway, cluster: cluster, state: state, pending_firmware_id: older.id, ota_started_at: 2.hours.ago)
    end

    it "keeps it while she is still fetching, and is named among those left without the order" do
      busy = holding(:updating)
      create(:gateway, cluster: cluster)

      result = call_service

      expect(result).to have_attributes(dispatched_gateways: 1, retargeted_gateways: [])
      expect(result.skipped_gateways.map(&:to_h)).to eq([ { uid: busy.uid, cluster_id: cluster.id, reason: "updating" } ])
      expect(busy.reload).to have_attributes(pending_firmware_id: older.id, state: "updating")
    end

    it "gives it up when it was never announced, and is named apart from those who had nothing to give up" do
      waiting = holding(:idle)
      create(:gateway, cluster: cluster)

      expect(call_service.retargeted_gateways).to eq([ waiting.uid ])
      expect(waiting.reload).to have_attributes(pending_firmware_id: firmware.id, state: "idle",
                                                ota_started_at: be_within(1.minute).of(Time.current))
    end

    # Нової їй ще не анонсовано, тож `updating` від старої тримав би на сторінці TRANSMITTING, а перший hint нової
    # промовчав би свої 0 %.
    it "waits for the newer one's hint even if the older one was announced while the campaign was being packaged" do
      waiting = holding(:idle)
      allow(Ota::PackageStore).to receive(:warm!) { waiting.update_columns(state: :updating) }

      call_service

      expect(waiting.reload).to have_attributes(pending_firmware_id: firmware.id, state: "idle")
    end
  end

  describe "canary cohort (per-cluster, stable first-N-by-id)" do
    let!(:gateways) { Array.new(4) { create(:gateway, cluster: cluster) } }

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
    let!(:gateway) { create(:gateway, cluster: cluster) }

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
    let!(:gateway) { create(:gateway, cluster: cluster) }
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
      create(:gateway, cluster: cluster)

      expect(call_service(fw: past_rerequest).skipped_clusters.map(&:reason)).to eq([ "oversized_firmware" ])
      expect(cluster.reload.ota_version_hiwater).to eq(0)
    end

    # ⚖️ [FW.66 S4 · FW.67] Справжній контракт пристрою мусить вкладатися в УСІ стелі OTA без
    # підйому — інакше ратифікована драбина FW.67 вимагає підняти ту стелю тією ж ревізією
    # (00_07 FW.67). Байткод і стелю бітмапи перезапиту 0x55 пін читає з прошивки.
    it "fits the real CCM-era contract under the Queen, Soldier and 0x55 re-request ceilings" do
      header = Rails.root.join("firmware/common/ccm_bytecode.h").read
      hex = header[header.index("{")..header.rindex("}")].scan(/0x(\h{2})/).join
      rereq = Rails.root.join("firmware/common/ota_rerequest_wire.h").read
      rereq_cap = rereq[/#define OTA_REQ_BITMAP_MAX_BYTES\s+(\d+)u/, 1].to_i * 8
      contract = create(:bio_contract_firmware, bytecode_payload: hex)

      manifest = OtaPackagerService.prepare(contract, chunk_size: OtaChunkable::CHUNK_SIZE)[:manifest]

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

  # Переїзд мітку живості стирає, а адресу ні. Між ділянками Королева часто їде через стенд, тож до першого голосу звідси
  # наказ лише спалив би версію кластера.
  describe "a Queen moved in from another cluster" do
    let(:moved) { create(:gateway, cluster: create(:cluster, organization: organization)).tap { |gw| gw.update!(cluster: cluster) } }

    it "gets no order and burns no version until she is heard from here" do
      moved

      expect(call_service.skipped_clusters.map(&:reason)).to eq([ "no_gateways" ])
      expect(cluster.reload.ota_version_hiwater).to eq(0)

      moved.heard!
      expect(call_service.dispatched_gateways).to eq(1)
    end

    it "is named among those left without it when her neighbours get it" do
      create(:gateway, cluster: cluster)
      moved

      result = call_service

      expect(result.dispatched_gateways).to eq(1)
      expect(result.skipped_gateways.map(&:to_h)).to eq([ { uid: moved.uid, cluster_id: cluster.id, reason: "not_heard" } ])
    end
  end

  # [SEC.3] Печатку підписує майстер сервера, а KPUB на плату поклала станція — від свого. Розійшлись — образ відкине
  # кожен вузол, і видно це лише за сесією, що плату дошила.
  describe "the server's master key against the one the boards were flashed with" do
    let!(:gateway) { create(:gateway, cluster: cluster) }

    def flashed_tree(master:, into: cluster, at: Time.current)
      create(:provisioning_session, :flashed, device_uid: create(:tree, cluster: into).did, master: master, completed_at: at)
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
      create(:gateway, cluster: reflashed)
      flashed_tree(master: "the master before the rotation", at: 1.day.ago)
      flashed_tree(master: ENV.fetch("PROVISIONING_MASTER_KEY"), into: reflashed)

      result = call_service(cluster_id: nil)

      expect(result.dispatched_gateways).to eq(1)
      expect(result.skipped_clusters.map(&:to_a)).to eq([ [ cluster.id, cluster.name, "foreign_master_key" ] ])
    end

    # Ключ, якого завод не писав (db/seeds, стенд, поле), про майстра не каже нічого.
    it "asks nothing where the factory has flashed no board yet" do
      create(:hardware_key, device_uid: create(:tree, cluster: cluster).did, aes_key_hex: SecureRandom.hex(16).upcase)

      expect(call_service.dispatched_gateways).to eq(1)
    end
  end

  describe "targeting scope" do
    it "whole-forest (nil cluster_id) covers every org cluster but never foreign orgs" do
      second_cluster = create(:cluster, organization: organization)
      create(:gateway, cluster: cluster)
      create(:gateway, cluster: second_cluster)
      foreign_cluster = create(:cluster) # інша організація
      create(:gateway, cluster: foreign_cluster)

      result = call_service(cluster_id: nil)

      expect(result.dispatched_gateways).to eq(2)
      expect(foreign_cluster.reload.ota_version_hiwater).to eq(0)
    end

    it "mixed forest: stale cluster skipped, fresh cluster dispatched" do
      stale = create(:cluster, organization: organization, ota_version_hiwater: firmware.id)
      create(:gateway, cluster: stale)
      create(:gateway, cluster: cluster)

      result = call_service(cluster_id: nil)

      expect(result.dispatched?).to be(true)
      expect(result.dispatched_gateways).to eq(1)
      expect(result.skipped_clusters.map(&:id)).to eq([ stale.id ])
    end
  end
end
