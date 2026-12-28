# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "securerandom"
require "openssl"

class HardwareKeyService
  include Auditable

  # Gateway CoAP channel (Queen ↔ Rails): AES-256-CBC.
  COAP_KEY_SIZE_BYTES = 32
  COAP_HKDF_INFO      = "silken-aes-256-device-key"

  # Tree LoRa channel (Soldier ↔ Queen): AES-128-CCM (post-ARCH.42 Variant B, 2026-05-23).
  # AES-128 = свідомий вибір ARCH.42, не SE-constraint (SE = SE050 — 03_05 §3.7).
  LORA_KEY_SIZE_BYTES = 16
  LORA_HKDF_INFO      = "silken-aes-128-lora-key"

  # [FW.2 гейт (в), двоключова модель] Cluster control-plane ключ (KEYB):
  # спільний AES-128 кластера для downlink-broadcast Королеви (OTA/beacon/
  # команди — один TX на всіх → один ключ by construction) + uplink 0x55/0x56.
  # Per-cluster з тієї ж причини, що ключ печатки OTA (OtaSealKeyService — broadcast за
  # визначенням; cluster = природна одиниця ізоляції). Соло-домен info-string;
  # ротація = re-provision (FW.17-ратчет цього ключа не торкається).
  # Прошивається: Tree → KEYB-слот (стор. 125), Gateway → її KEYL-слот
  # (Королева живе цим ключем як єдиним LoRa-ключем). Канон: 03_05 §2.1 (в).
  BROADCAST_KEY_SIZE_BYTES = 16
  BROADCAST_HKDF_INFO      = "silken-aes-128-broadcast-key"

  MASTER_CHECK_SIZE_BYTES = 32
  MASTER_CHECK_HKDF_SALT  = "silken-master-key-check-v1"
  MASTER_CHECK_HKDF_INFO  = "silken-master-key-check"

  # ⛔ [SEC.34] Тут стояли compat-аліаси `KEY_SIZE_BYTES`/`HKDF_INFO` = CoAP-пара,
  # позначені «поточний default до повного code-side rollout». Rollout відбувся:
  # вимір 2026-08-23 дав НУЛЬ споживачів обох — усі сайти вже звуться явно
  # (`COAP_*`/`LORA_*`/`BROADCAST_*`). Не відбудовувати: голе імʼя
  # `HKDF_INFO` існує ще й у `OtaSealKeyService` з ІНШИМ значенням
  # (`silken-ota-ed25519-v1`), тож нова деривація, написана як `info: HKDF_INFO`,
  # мовчки підхопила б те, що опинилось у лексичному скоупі — і при
  # `device_uid`-солі стала б байт-у-байт ключем CoAP-каналу Королеви.

  # Помилка подвійної ротації: пристрій ще не підтвердив попереднє оновлення ключа.
  class RotationPendingError < StandardError; end

  # [FW.17] Ratchet-ротація Tree-ключа замкнена, доки прошивка кроку не вмикає: 0x9E,
  # якого вузол не виконує, перевидавався б на кожному poll'і, а grace ротації не
  # закрилось би ніколи. Дзеркало FW17_RATCHET_ENABLED.
  class RatchetGateClosedError < StandardError; end

  # ENV-гейт диспатчу ратчет-ротації (default off — інертний шлях, 03_05 §3.8).
  FW17_GATE_ENV = "FW17_RATCHET_DOWNLINK_ENABLED"

  def self.ratchet_dispatch_enabled?
    ENV[FW17_GATE_ENV].to_s.downcase == "true"
  end

  # =========================================================================
  # ПРОВІЗІОНУВАННЯ (Zero-Trust Key Derivation, post-ARCH.42)
  # =========================================================================
  # [P0 BLOCKER FIX + ARCH.42]: ключ не генерується випадково й не їде мережею — його
  # деривує HKDF (HMAC-based Key Derivation Function), і робить це лише БЕКЕНД: у пристрій
  # фабричний конвеєр пише вже похідний ключ (`03_06 §2`).
  #
  # Post-ARCH.42 (2026-05-23, Variant B) — два різні info-strings за device type:
  #   • Tree   → derive_lora_key  (16 bytes, info "silken-aes-128-lora-key")
  #   • Gateway → derive_device_key (32 bytes, info "silken-aes-256-device-key")
  #
  # Вхід деривації:
  #   1. Master key: явний `master_key:` параметр (фабричний конвеєр несе
  #      його від FactoryFlashing::MasterKeySource — SEC.3 DI) або
  #      PROVISIONING_MASTER_KEY з env (runtime-fallback). ⛔ У пристрій він не
  #      пишеться ніколи: один зчитаний вузол віддав би ключі всього флоту.
  #   2. device_uid (DID дерева або uid шлюзу)
  #
  # Ключ НІКОЛИ не передається по мережі.
  def self.provision(device, master_key: nil)
    build(device, master_key: master_key).tap(&:save!).aes_key_hex
  end

  # Той самий рядок, ще не записаний: план прошивки деривує справжні ключі, а чип їх ще не тримає.
  def self.build(device, master_key: nil)
    HardwareKey.new(
      device_uid: device.respond_to?(:did) ? device.did : device.uid,
      aes_key_hex: derive_key_for(device, master_key: master_key)
    )
  end

  # Post-ARCH.42 (2026-05-23): обираємо derivation за device type.
  #   Tree    → LoRa AES-128 (16 bytes)
  #   Gateway → CoAP AES-256 (32 bytes)
  def self.derive_key_for(device, master_key: nil)
    device_uid = device.respond_to?(:did) ? device.did : device.uid
    if device.is_a?(Tree) || device.respond_to?(:did)
      derive_lora_key(device_uid, master_key: master_key)
    else
      derive_device_key(device_uid, master_key: master_key)
    end
  end

  # Tree LoRa AES-128 key — post-ARCH.42 Variant B (16 bytes).
  # HKDF info: "silken-aes-128-lora-key". AES-128 = вибір (SE = SE050 — 03_05 §3.7).
  # [FW.17] `epoch:` — корінь ЕПОХИ (⚖️ founder 2026-09-28, 03_05 §3.8): e = 0 —
  # info без суфікса, бітово ключ до присуду; e ≥ 1 — `…:e<N>`, корінь, не
  # виводжуваний із жодного старого K_v. Епоху піднімає лише re-provision
  # (FactoryFlashing::Session), і він же пише її в `hardware_keys.epoch`; платі
  # стенда з її випадковим ключем — міст (`lib/frame_bridge.rb`).
  def self.derive_lora_key(device_uid, epoch: 0, master_key: nil)
    raise ArgumentError, "epoch must be a non-negative Integer" unless epoch.is_a?(Integer) && epoch >= 0

    info = epoch.zero? ? LORA_HKDF_INFO : "#{LORA_HKDF_INFO}:e#{epoch}"
    hkdf_derive(device_uid, info: info, length: LORA_KEY_SIZE_BYTES, master_key: master_key)
  end

  # [FW.2 гейт (в)] Cluster control-plane ключ (KEYB) — salt-домен той самий,
  # що ключ печатки OTA ("cluster:<id>"), info-string власний. Повертає 32-hex (16 байт).
  def self.derive_broadcast_key(cluster_id, master_key: nil)
    raise ArgumentError, "cluster_id is required" if cluster_id.blank?

    hkdf_derive("cluster:#{cluster_id}", info: BROADCAST_HKDF_INFO,
                length: BROADCAST_KEY_SIZE_BYTES, master_key: master_key)
  end

  # [SEC.3] Контрольне значення самого майстра — не ключ: його кладе на сесію завод, а звіряє `foreign_witness`.
  # Назад до майстра воно не веде, і вгадувати за ним нема чого: інших, ніж 256 випадкових біт, адаптер не пускає.
  # ⛔ Salt та info не міняти: кожен уже записаний майстер став би «чужим» (golden-пін у спеці).
  def self.derive_master_check(master_key: nil)
    hkdf_derive(MASTER_CHECK_HKDF_SALT, info: MASTER_CHECK_HKDF_INFO,
                length: MASTER_CHECK_SIZE_BYTES, master_key: master_key)
  end

  # Gateway CoAP AES-256 key — без змін після ARCH.42 (32 bytes).
  # HKDF info: "silken-aes-256-device-key". Зберігається у Queen Protected Flash.
  #
  # [SEC.11] Always requires a master key — the explicit `master_key:`
  # param (factory pipeline, SEC.3 DI), else the PROVISIONING_MASTER_KEY
  # ENV fallback; there is no SecureRandom fallback. Without it the
  # backend would generate values that do NOT match firmware HKDF
  # derivation → silent system breakage. Tests pin a stable value in
  # spec/rails_helper.rb.
  def self.derive_device_key(device_uid, master_key: nil)
    hkdf_derive(device_uid, info: COAP_HKDF_INFO, length: COAP_KEY_SIZE_BYTES, master_key: master_key)
  end

  # Private HKDF helper — shared by both LoRa та CoAP derivation paths.
  # `master_key:` = ключ від Session/MasterKeySource (SEC.3 DI); nil → ENV.
  def self.hkdf_derive(device_uid, info:, length:, master_key: nil)
    master_key ||= ENV["PROVISIONING_MASTER_KEY"]

    if master_key.blank?
      raise SecurityError,
            "PROVISIONING_MASTER_KEY ENV is required. Backend cannot derive " \
            "device AES key without it (would silently diverge from firmware " \
            "HKDF). See SEC.11 in docs/00_07_Action_Plan_Tracker.md."
    end

    derived = OpenSSL::KDF.hkdf(
      master_key,
      salt: device_uid.to_s,
      info: info,
      length: length,
      hash: "SHA256"
    )

    derived.unpack1("H*").upcase
  end
  private_class_method :hkdf_derive

  def self.rotate(device_uid)
    device = Tree.find_by(did: device_uid) || Gateway.find_by(uid: device_uid)
    raise "Пристрій #{device_uid} не знайдено" unless device

    new(device).rotate!
  end

  def initialize(device)
    @device = device
    @device_uid = device.respond_to?(:did) ? device.did : device.uid
  end

  # =========================================================================
  # РОТАЦІЯ (The Dual-Key Handshake)
  # =========================================================================
  # Два шляхи за типом пристрою:
  #   • Tree   → [FW.17] Hash-Ratchet: ключ НІКОЛИ не летить ефіром — backend
  #     деривує K_{v+1} (Cryptography::KeyRatchet, дзеркало key_ratchet.h),
  #     а в ефір іде лише `CMD_ROTATE_KEY 0x9E [target_version]` — адресний
  #     CCM-кадр під ПОПЕРЕДНІМ ключем вузла (Downlink::CommandFrame, 03_05 §2.5).
  #     Гейт: FW17_RATCHET_DOWNLINK_ENABLED (фліп після FW.2 CCM).
  #   • Gateway → випадковий новий CoAP AES-256 ключ; доставка = фізичний
  #     re-provision (SEC.3 Factory Flashing) — CoAP-downlink ключа не існує
  #     (legacy "sys/key_update" видалено: він не мав firmware-споживача і
  #     суперечив принципу §3.8 «ключ не летить ефіром»).
  # ACK — Dual-Key Grace закриває той, хто може ДОВЕСТИ, що пристрій тримає
  # новий ключ: для Tree — перший кадр, чий CCM-MIC пройшов новим
  # (TelemetryUnpackerService#decrypt_ccm_with_grace); для Gateway — лише
  # re-provision (FactoryFlashing::Session), бо її AES-CBC без MAC
  # розшифровується будь-яким ключем (HardwareKey#coap_binary_key).
  def rotate!
    key_record = HardwareKey.find_by!(device_uid: @device_uid)

    # Гард і запис — під локом рядка: сесія прошивки тримає його, доки біжить CLI, і ротація, що прочитала
    # рядок до її коміту, дописала б крок ратчета від СТАРОГО кореня поверх ключа, який уже на чипі.
    new_hex_key = key_record.with_lock do
      # ⚡ [ЗАХИСТ ВІД ПОДВІЙНОЇ РОТАЦІЇ]: Якщо попередній ключ ще присутній,
      # це означає, що пристрій не підтвердив отримання нового ключа.
      # Повторна ротація затре old_key і ми назавжди втратимо доступ.
      if key_record.previous_aes_key_hex.present?
        raise RotationPendingError, "Ротація заблокована для #{@device_uid}: пристрій ще не підтвердив попередню ротацію. " \
                                    "#{pending_rotation_way_out}"
      end

      @device.is_a?(Tree) ? rotate_tree_via_ratchet!(key_record) : rotate_gateway_random!(key_record)
    end

    # Audit-збій (Redis down на enqueue) не сміє валити ВЖЕ успішну ротацію:
    # retry впреться в RotationPendingError (guard вище), а не в подвійний advance.
    begin
      record_rotation_audit!(key_record)
    rescue StandardError => e
      Rails.logger.warn "📋 [ARCH.57] rotation-audit enqueue провалено для #{@device_uid}: #{e.message}"
    end

    new_hex_key
  end

  private

  # Те, що закриває grace насправді. ⛔ Закривати його рукою не радимо: `previous_aes_key_hex` — єдиний
  # ключ, який пристрій зараз тримає, і стертий він лишає бекенд говорити ключем, якого на чипі немає.
  # Виняток — відкат бази, що забув прошивку Королеви: поточний ключ тоді вже на чипі.
  def pending_rotation_way_out
    return "Дочекайтесь першого кадру новим ключем — його MIC і закриє grace." if @device.is_a?(Tree)

    "Прошийте її на стенді (factory:flash → factory:approve → EXECUTE=1 REFLASH_ACK=#{@device_uid} factory:execute): " \
      "сесія заллє вже ротований ключ і сама закриє grace. Вдруге не ротуйте. Після відкату бази спершу docs/06_06 §5.8: " \
      "ключ міг уже бути на чипі."
  end

  # [ARCH.57] Ротація = привілейований security-акт → запис у ланцюг (сам ключ у
  # metadata не потрапляє ніколи).
  # Пристрій без кластера → org=nil → глобальний ланцюг (свідомо: краще запис
  # у global-chain, ніж жодного).
  def record_rotation_audit!(key_record)
    record_audit_trail!(
      action: "hardware_key_rotated",
      organization_id: @device.cluster&.organization_id,
      auditable: key_record,
      metadata: {
        device_uid: @device_uid,
        device_type: @device.class.name,
        mode: @device.is_a?(Tree) ? "ratchet" : "random_reprovision",
        key_version: key_record.key_version
      }
    )
  end

  # [FW.17] Tree: один ратчет-крок вперед. Інкремент по одному — target у
  # кадрі абсолютний, тож пропущена команда доганяється наступною; стрибки
  # понад MAX_JUMP неможливі за побудовою.
  def rotate_tree_via_ratchet!(key_record)
    unless self.class.ratchet_dispatch_enabled?
      raise RatchetGateClosedError,
            "[FW.17] Ratchet-ротація #{@device_uid} відхилена: #{FW17_GATE_ENV} вимкнено. " \
            "Grace ротації закриває MIC CCM-аплінку — фліп після FW.2 CCM (03_05 §3.8)."
    end

    old_key = key_record.aes_key_hex
    target_version = key_record.key_version + 1
    new_hex_key = Cryptography::KeyRatchet.advance_hex(
      old_key,
      Cryptography::KeyRatchet.did_to_u32(@device_uid),
      from: key_record.key_version,
      to: target_version
    )

    # [FW.60] Доставки тут немає: відкритий Grace (`previous_aes_key_hex`) і Є
    # заявкою — `Downlink::PendingQueueService#key_rotation_payload` деривує з
    # нього кадр 0x9E на poll'і Королеви, коли ця ротація — найстаріший відкритий
    # grace кластера, а CMD-черга порожня (межа — `00_07` FW.17).
    # [FW.17 · 03_05 §2.5] DLFC кадру 0x9E видається тут, тією ж транзакцією, що
    # відкриває grace, і живе з ротацією: перевидача на кожному poll — той самий
    # кадр. 0x9E — єдина адресна команда: інших DLFC не видає ніхто.
    key_record.update!(
      previous_aes_key_hex: old_key, # "Подушка безпеки" до першого uplink'а на K_{v+1}
      aes_key_hex: new_hex_key,
      key_version: target_version,
      downlink_frame_counter: key_record.downlink_frame_counter + 1,
      rotated_at: Time.current
    )

    Rails.logger.warn "🔄 [FW.17] Ratchet-ротація #{@device_uid} → v#{target_version}. " \
                      "Старий ключ у Grace до першого пакета на новому."
    new_hex_key
  end

  # Gateway: випадковий ключ тієї самої довжини. Без downlink'а — новий ключ
  # доїжджає лише фізичним re-provision (SEC.3); до того часу обидва напрямки
  # CoAP ідуть старим (HardwareKey#coap_binary_key), а grace закриває сесія,
  # що залила новий.
  def rotate_gateway_random!(key_record)
    old_key = key_record.aes_key_hex
    new_hex_key = SecureRandom.hex(old_key.length / 2).upcase

    key_record.update!(
      previous_aes_key_hex: old_key,
      aes_key_hex: new_hex_key,
      rotated_at: Time.current
    )

    Rails.logger.warn "🔄 [Zero-Trust] Ротація для #{@device_uid} активована. " \
                      "Старий ключ у Grace; доставка нового — re-provision (SEC.3)."
    new_hex_key
  end
end
