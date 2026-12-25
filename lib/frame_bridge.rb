# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [FW.70] Міст стенда «кадр із плати-приймача → локальний сервер» (⚖️ 2026-11-29, `01_03 §4` ⊕ «П3 — радіо»); кроки —
# RUNBOOK §6, «День першого кадру», (8). Вхід — записаний журнал термінала, тож плат уже не треба. Кадр міст везе, як
# Королева: не правлячи й не відсіюючи чужих, — а судить його сервер.
module FrameBridge
  GATEWAY_UID = "SNET-Q-0000BE4C"
  ROW_WAIT_S  = 20

  # Відмова, яку людина біля стенда лагодить сама: rake друкує її без трасування.
  class Refusal < StandardError; end

  # Дві фрази модема — усе, що береться з журналу: довкола них луна команд, тайм-аути, шум порту й обірвані рядки. Кома
  # після RSSI несуча: луна посеред числа лишила б від нього інше число. Лапки не обовʼязкові: специфікація AT їх не має.
  PHRASE = /\+TEST: (?:LEN:(\d+), RSSI:(-?\d+),|RX "?(\h*))/

  # `whole` — кадр рівно тієї довжини, яку оголосив модем.
  Frame = Struct.new(:air, :rssi, :whole) do
    def ccm?    = whole && air.bytesize == TelemetryUnpackerService::CCM_CHUNK_SIZE - 1
    def did     = format("SNET-%08X", air.unpack1("N"))
    def counter = ("\0".b + air[5, 3]).unpack1("N")

    # Запис Королеви: від себе вона додає лише |RSSI| (`firmware/queen/rx_route.h`).
    def record = air[0, 4] + [ -rssi ].pack("C") + air[4..]

    def opened_by?(key)
      Cryptography::LoraCcm.decrypt(key: [ key ].pack("H*"), did_bytes: air[0, 4], gossip_ts_lsb: air.getbyte(4),
                                    frame_counter: counter, ciphertext: air[8, 14], mic: air[22, 8])
      true
    rescue Cryptography::LoraCcm::AuthError
      false
    end
  end

  module_function

  def run(journal, keys: Rails.root.join("tmp/kadr-keys.txt"), io: $stdout)
    raise Refusal, "Міст працює лише на власному Mac, а тут #{Rails.env}." unless Rails.env.local?

    missing = [ journal, keys ].find { |path| !File.file?(path) }
    raise Refusal, "Немає файла «#{missing}»." if missing

    key = File.read(keys).scan(/^K=(\h{32});/).flatten.last
    raise Refusal, "У #{keys} немає рядка «K=…; KB=…» — його пише крок (4)." unless key

    frames = frames_of(File.binread(journal))
    ccm    = frames.select(&:ccm?)
    own    = ccm.select { |frame| frame.opened_by?(key) }
    if own.empty?
      raise Refusal, "30-байтних кадрів у #{journal} — #{ccm.size}, і жодного не відкриває останній ключ із #{keys}. " \
                     "Серверу нічого не пішло."
    end

    rekey(own, key)
    gateway_key = enroll(own.first.did, key)
    frames.each { |frame| io.puts deliver(frame, key, gateway_key) }
  rescue CoapClient::NetworkError
    raise Refusal, "Сервер на 127.0.0.1 мовчить: чи біжить `TELEMETRY_CCM_ENABLED=true bin/dev`?"
  end

  # Кадр — це LEN і RX одразу за ним. Половину без пари теж віддаємо: кадр почуто, і мовчки він зникати не сміє.
  def frames_of(journal)
    journal.scan(PHRASE).slice_when { |(size), (_, _, hex)| !(size && hex) }.map do |halves|
      size, rssi, hex = halves.transpose.map { |values| values.compact.first.to_s }
      Frame.new([ hex ].pack("H*"), rssi.to_i, halves.size == 2 && hex.size == size.to_i * 2)
    end
  end

  # Ключ, що вже стоїть у базі, міст міняє лише заради кадру, якого там ще немає, і лише свій на новіший. Нова прошивка
  # лічить кадри наново, тож дістає нову епоху: вікно повтору старої їх не пустило б. Але нова епоха — це порожнє вікно:
  # старий ключ, повернутий у неї, поклав би свої кадри вдруге. А плату з паспортом веде завод.
  def rekey(own, key)
    node = HardwareKey.find_by(device_uid: own.first.did)
    return if node.nil? || node.aes_key_hex.casecmp?(key) || own.all? { |frame| row_of(frame) }

    if node.tree.silicon_uid_hex ||
       node.tree.telemetry_logs.pluck(:raw_record).any? { |air| Frame.new(air).opened_by?(key) }
      raise Refusal, "#{node.device_uid} у цій базі вже має інший ключ — конвеєра чи новішої прошивки, і міст його не " \
                     "змінить. Серверу нічого не пішло: цьому журналу потрібна порожня база — RUNBOOK §6, крок (8)."
    end
    node.update!(aes_key_hex: key, epoch: node.epoch + 1)
  end

  # Заводить стендові шлюз і дерево, віддає ключ шлюзу. Ключ дня лягає лише дереву, чий кадр він відкриває: поруч бувають
  # ключі, які писав завод. `maintenance` і `dormant` — щоб сторожі тиші не кликали людину до стендової плати, а
  # симулятор лісу не дописав їй вигаданих рядків.
  def enroll(did, key)
    name    = "Стенд"
    owner   = Organization.create_with(billing_email: "bench@example.com").find_or_create_by!(name: name)
    cluster = Cluster.create_with(organization: owner, region: name, time_zone: "Europe/Kyiv").find_or_create_by!(name: name)
    family  = TreeFamily.find_or_create_by!(name: name)
    Gateway.create_with(cluster: cluster, config_sleep_interval_s: 3600, state: :maintenance)
           .find_or_create_by!(uid: GATEWAY_UID)
    Tree.create_with(cluster: cluster, tree_family: family, status: :dormant).find_or_create_by!(did: did)

    HardwareKey.create_with(aes_key_hex: key, lorenz_seed_hex: SecureRandom.hex(32)).find_or_create_by!(device_uid: did)
    HardwareKey.create_with(aes_key_hex: SecureRandom.hex(32), lorenz_seed_hex: SecureRandom.hex(32))
               .find_or_create_by!(device_uid: GATEWAY_UID).coap_binary_key
  end

  def deliver(frame, key, gateway_key)
    return "обірваний рядок — пропущено" unless frame.whole

    size  = frame.air.bytesize
    label = "#{size} Б, #{frame.rssi} дБм"
    return "#{label}: #{size == 16 ? 'hello або еталон' : 'не наш кадр'} — серверу не шлю" unless frame.ccm?

    known = row_of(frame)
    batch = SilkenNet::LoadTest::TelemetryBatchFactory.encrypt(frame.record, gateway_key)
    port  = ENV.fetch("COAP_PORT", CoapSmoke::DEFAULT_PORT).to_i
    reply = CoapClient.put("coap://127.0.0.1:#{port}/telemetry/batch/#{GATEWAY_UID}", batch)

    verdict =
      if known                    then "уже прийнятий"
      elsif frame.opened_by?(key) then landed(frame)
      else                             "ключ дня не відкриває — рядка не буде"
      end
    "#{label}, FC #{frame.counter}: #{reply.class_string}, #{verdict}"
  end

  # 2.04 каже лише «в черзі»: рядок кладе Sidekiq, тож чекаємо на нього самого. Не дочекались — питання, чи брав сервер
  # під цим ключем хоч щось: перший узятий кадр відчиняє вікно повтору. Брав — отже, відкинув саме цей, і решта журналу
  # їде далі. Не брав — річ у сервері, і решті чекати нема на що.
  def landed(frame)
    fields = %w[voltage_mv temperature_c leaf_version time_unsynced_fallback]
    (ROW_WAIT_S * 10).times do
      row = row_of(frame)
      return "рядок #{fields.map { |field| "#{field}=#{row[field]}" }.join(' ')}" if row

      sleep 0.1
    end
    if HardwareKey.where(CcmReplayWindow::WINDOW_EXISTS_SQL).exists?(device_uid: frame.did)
      return "рядка за #{ROW_WAIT_S} с немає — причина в log/#{Rails.env}.log"
    end

    raise Refusal, "Сервер узяв кадр FC #{frame.counter}, а рядка за #{ROW_WAIT_S} с немає: чи стоїть у його вікні " \
                   "TELEMETRY_CCM_ENABLED=true? Причина — у log/#{Rails.env}.log, за #{frame.did}."
  end

  def row_of(frame) = TelemetryLog.find_by(raw_record: frame.air)
end
