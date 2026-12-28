# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Shared builders for binary telemetry chunks used by uplink specs.
#
# Auto-included for specs whose path matches `spec/**/*telemetry*` —
# currently the TelemetryUnpackerService unit spec, the integration
# pipeline spec, and any future telemetry-adjacent worker / model specs.
#
# Why these helpers live in spec/support:
#
#   * Three near-identical `build_chunk` copies had drifted between
#     `spec/services/telemetry_unpacker_service_spec.rb` and
#     `spec/integration/telemetry_ingestion_pipeline_spec.rb` —
#     this is the canonical implementation.
#   * `build_ccm_chunk` was inlined inside one describe-block, blocking
#     reuse from `unpack_telemetry_worker_spec` and any future CCM
#     consumer (dual-write integration spec).
#   * Centralising the wire-format keeps changes in lockstep with
#     `TelemetryUnpackerService::CCM_SENSOR_PAYLOAD_FORMAT`
#     and the firmware specs in `docs/03_04` / `03_05`.
#
# All helpers return binary strings in ASCII-8BIT — pass them straight
# to `TelemetryUnpackerService.call` (or feed into `binary_batch` slots).
#
module TelemetryChunkHelper
  extend ActiveSupport::Concern

  # ---------------------------------------------------------------------
  # Кадр дерева з бази: ключ — той, що в дерева, номер — щоразу наступний. Для прикладів, чий предмет не сам кадр, а те,
  # що сервер із ним робить. Дерево без ключа чи невідомий DID дістає випадковий: сервер відкине його своїм шляхом.
  # ---------------------------------------------------------------------
  def build_chunk(did_hex, rssi, voltage, temp, metabolism, status_byte, ttl, **frame)
    @last_frame_counter = @last_frame_counter.to_i + 1
    key = HardwareKey.find_by(device_uid: format("SNET-%08X", did_hex.to_i(16)))&.binary_key
    build_ccm_chunk(did_hex: did_hex, key: key || SecureRandom.bytes(16), rssi: rssi, vcap: voltage, temp: temp, dt: metabolism,
                    status: status_byte, ttl: ttl, fc: @last_frame_counter, **frame)
  end

  # ---------------------------------------------------------------------
  # 31-byte AES-128-CCM chunk (FW.2 wire-rev2.2: rev2 2026-06-12 +
  # 2B EMA-delta_t 2026-07-03, E.63 (г); байти 11 · 16..17 · 18 · 19 перерозкладено (Б), FW.66).
  #
  #   [DID:4][RSSI:1][gossip_ts_lsb:1][FrameCounter:3 BE][ciphertext:14][MIC:8]
  #
  # Plaintext sensor layout (14 bytes, `CCM_SENSOR_PAYLOAD_FORMAT`):
  #   vcap_mv(2), temp_c(1), fw_report7(1, SEC.20 [reverted:1|id7]), delta_t_s(2, RAW),
  #   status_byte(1), mesh_ctrl(1), voc_mv(2 BE; 0 = не виміряно),
  #   diag(1), vpd_index(1; 0 = немає сенсора), ema_delta_t_s(2 BE — «wire = вхід GP»)
  #
  # `mesh_ctrl` packs `[ttl:4 high | fw_nibble:4 low]`;
  # `diag` packs `[reset_cause:3 | time_uncertain:1 | voc_attempt:1 | резерв:2 | fc_degraded:1]`
  # (дзеркало Pack_FW2_Diag, firmware/common/lora_ccm.h).
  # `ema:` дефолтить у `DELTA_T_UNKNOWN_S` (0, «не виміряно»): з FW.66 (Б) бали CCM-кадру
  # рахує сервер з EMA, а заява пристрою — тест відповідності, тож дефолт мусить бути
  # УЗГОДЖЕНИМ із дефолтним `status: 0` — інакше кожна спека тихо лічила б розбіжність
  # (`GP_CONFORMANCE_MISMATCH_TOTAL`). Бали й утримання тестуються явним `ema:`.
  #
  # `did_hex:` and `key:` are required — no implicit lookup from
  # surrounding `let` bindings. Specs that share a fixed key/DID
  # across many calls should define a thin local wrapper that fills
  # them in, keeping this helper pure and reusable.
  # ---------------------------------------------------------------------
  def build_ccm_chunk(did_hex:, key:, rssi:, vcap:, temp:, dt:, status:, ttl:,
                      fw_nibble: 0, fc: 1, fw_report7: 0, voc_mv: 0, diag: 0, vpd_index: 0,
                      gossip_ts_lsb: 0, ema: nil)
    mesh_ctrl    = ((ttl & 0x0F) << 4) | (fw_nibble & 0x0F)
    plaintext = [ vcap, temp, fw_report7, dt, status, mesh_ctrl,
                  voc_mv, diag, vpd_index, ema || 0 ].pack("n c C n C C n C C n")
    build_ccm_chunk_from_plaintext(did_hex: did_hex, key: key, rssi: rssi, plaintext: plaintext,
                                   fc: fc, gossip_ts_lsb: gossip_ts_lsb)
  end

  # Чанк із ГОТОВОГО 14-байтного plaintext — для золотих векторів прошивки
  # (`firmware/test/test_ccm.c` G_PT_REV22): розкладку тоді задає прошивка, а не цей хелпер.
  def build_ccm_chunk_from_plaintext(did_hex:, key:, rssi:, plaintext:, fc: 1, gossip_ts_lsb: 0)
    did_bytes = [ did_hex.to_i(16) ].pack("N")
    ct, mic   = Cryptography::LoraCcm.encrypt(
      key: key, did_bytes: did_bytes, frame_counter: fc,
      gossip_ts_lsb: gossip_ts_lsb, plaintext: plaintext
    )
    did_bytes + [ -rssi ].pack("C") + [ gossip_ts_lsb ].pack("C") +
      [ fc ].pack("N")[1..3] + ct + mic
  end

  # ---------------------------------------------------------------------
  # [TEST.16] Конверт Королеви → Rails: `[IV:16][AES-256-CBC ct]`, вирівняний
  # НУЛЬОВИМ padding'ом (дзеркало `Queen_Send_Batch`).
  #
  # 🔴 Правильна форма неочевидна рівно в одному місці, і воно коштувало
  # прихованого дефекту: **`cipher.padding = 0` обовʼязковий**. PKCS#7 в OpenSSL
  # увімкнено ЗА ЗАМОВЧУВАННЯМ, тож на вирівняному вході він додає ЦІЛИЙ зайвий
  # блок `16 × \x10`; прод-декрипт (`UnpackTelemetryWorker#decrypt_aes`) іде з
  # `padding = 0` і віддає той блок як частину plaintext. Пристрій такого не шле
  # ніколи.
  #
  # ⚠️ Чому хибна копія лишалась ЗЕЛЕНОЮ — дві незалежні причини, і обидві
  # тримаються без цього хелпера: (1) обидва файли-порушники глушать споживача
  # (`allow(TelemetryUnpackerService).to receive(:call)`), тож зіпсовані байти
  # нікуди не доходять; (2) `bytesize % 16` в обох формах ОДНАКОВИЙ, тож
  # residue-дискримінатор QATT їх не розрізняє за побудовою.
  #
  # ⊥ Це НЕ скасовує `04_06 §A.7` правило 27 («дублювання моків між файлами —
  # ОК»): те правило про мок-хелпери вʼю-спек, де копія або працює, або падає.
  # Тут інший клас — ритуал, чия ХИБНА копія лишається зеленою, тобто
  # дублювання коштує не рядків, а мовчазної неправди про дріт.
  # ---------------------------------------------------------------------
  def encrypt_queen_batch(plaintext, key:)
    cipher = OpenSSL::Cipher.new("aes-256-cbc")
    cipher.encrypt
    cipher.key = key
    iv = cipher.random_iv
    cipher.padding = 0

    pad = (16 - (plaintext.bytesize % 16)) % 16
    iv + cipher.update(plaintext + ("\x00".b * pad)) + cipher.final
  end
end

RSpec.configure do |config|
  # Auto-include for any spec whose path contains "telemetry" under
  # services / integration / workers. Narrow scope keeps the global
  # spec namespace clean and avoids accidental collisions.
  config.include TelemetryChunkHelper,
                 file_path: %r{spec/(?:services|integration|workers)/.*telemetry}i
end
