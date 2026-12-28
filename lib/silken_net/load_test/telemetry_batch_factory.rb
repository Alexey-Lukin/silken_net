# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "openssl"
require "securerandom"

module SilkenNet
  module LoadTest
    # = ===================================================================
    # 🏭 TelemetryBatchFactory — детермінований генератор вхідного
    #    навантаження пайплайну (INF.23 load-harness)
    # = ===================================================================
    #
    # Один дім для «що робить Королева»: запис батча з кадру ефіру, конверт AES-256-CBC і CoAP CON PUT
    # /telemetry/batch/<uid>. Сам кадр складає вузол — `Hil::SoldierNode` чи справжня плата (`lib/frame_bridge.rb`).
    # Випадкові лише MID та IV — семантики обробки вони не міняють.
    #
    # Два рівні навантаження:
    #   • coap_datagram   — чистий intake-контракт (демон parse-ить CoAP і
    #     enqueue-ить; payload НЕ декриптить — це робить воркер), тож для
    #     виміру стелі demon-parse байти payload неважливі.
    #   • encrypted_batch — валідний батч provisioned Королеви (повний drain-каскад:
    #     decrypt → MIC → вікно повтору → бали → commit → fanout).
    module TelemetryBatchFactory
      module_function

      AES_BLOCK = 16

      # Запис Королеви: кадр ефіру як є, а від себе — лише |RSSI| після DID (`Cifo_Write_Record`, cifo_cache.h).
      def record(air, rssi:)
        air.byteslice(0, 4) + [ rssi.abs ].pack("C") + air.byteslice(4..)
      end

      # AES-256-CBC: [IV:16][CT:N*16], zero-pad, padding=0 — байт-ідентично
      # Королеві й дзеркально decrypt_aes воркера.
      def encrypt(plaintext, key)
        cipher = OpenSSL::Cipher.new("aes-256-cbc")
        cipher.encrypt
        cipher.key     = key
        cipher.padding = 0
        iv  = cipher.random_iv
        pad = (AES_BLOCK - (plaintext.bytesize % AES_BLOCK)) % AES_BLOCK
        iv + cipher.update(plaintext + ("\x00".b * pad)) + cipher.final
      end

      # Готовий батч provisioned Королеви (key = `HardwareKey#coap_binary_key`, 32B) із кадрів ефіру.
      def encrypted_batch(key:, airs:, rssi: -60)
        encrypt(airs.map { |air| record(air, rssi: rssi) }.join, key)
      end

      # CoAP CON PUT /telemetry/batch/<uid> — wire-дзеркало Королеви
      # (CoapClient.build_put). payload будь-який: демон його не декриптить.
      def coap_datagram(gateway_uid:, payload:)
        CoapClient.build_put(
          message_id: SecureRandom.random_number(0xFFFF) + 1,
          path: "/telemetry/batch/#{gateway_uid}",
          payload: payload
        )
      end

      # Синтетичний payload заданого розміру для structural intake-flood
      # (демон-parse не залежить від вмісту — лише від наявності/розміру).
      def random_payload(byte_size)
        SecureRandom.bytes(byte_size)
      end
    end
  end
end
