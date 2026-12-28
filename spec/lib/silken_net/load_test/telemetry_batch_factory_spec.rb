# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe SilkenNet::LoadTest::TelemetryBatchFactory do
  let(:airs) { [ 0xA, 0xB, 0xC ].map { |did| [ did ].pack("N") + Random.bytes(26) } }

  it "запис Королеви — кадр ефіру як є, а від себе лише |RSSI| після DID" do
    air = airs.first

    expect(described_class.record(air, rssi: -61)).to eq(air[0, 4] + "\x3D".b + air[4..])
  end

  # AES-256-CBC — дзеркало UnpackTelemetryWorker#decrypt_aes (padding = 0).
  it "батч розшифровується назад у ті самі записи, добиті нулями до блока" do
    key   = SecureRandom.bytes(32)
    batch = described_class.encrypted_batch(key: key, airs: airs, rssi: -70)

    cipher = OpenSSL::Cipher.new("aes-256-cbc").decrypt
    cipher.key, cipher.iv, cipher.padding = key, batch.byteslice(0, 16), 0
    plain = cipher.update(batch.byteslice(16..)) + cipher.final

    expect(plain).to eq(airs.map { |air| described_class.record(air, rssi: -70) }.join.ljust(96, "\0"))
  end

  describe ".coap_datagram" do
    it "будує CoAP CON PUT, який Брама маршрутизує як telemetry_batch" do
      uid      = "SNET-Q-DEADBEEF"
      datagram = described_class.coap_datagram(gateway_uid: uid, payload: "abc".b)

      intake = CoapServerPdu.handle_telemetry_datagram(datagram)
      expect(intake.status).to eq(:telemetry_batch)
      expect(intake.gateway_uid).to eq(uid)
      expect(intake.payload).to eq("abc".b)
    end
  end

  describe ".random_payload" do
    it "повертає запитаний розмір (structural intake-flood)" do
      expect(described_class.random_payload(64).bytesize).to eq(64)
    end
  end
end
