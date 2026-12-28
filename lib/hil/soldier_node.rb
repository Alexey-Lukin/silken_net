# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Hil
  # = ===================================================================
  # 🌳 HilSoldierNode — двійник Солдата: від виміру до кадру в ефірі
  # = ===================================================================
  #
  # Source: 00_03 §3.2 (реєстр HIL/SIL). Сусід `Hil::QueenSimulator`: той говорить пульсом Королеви,
  # цей — листком, тобто 30-байтним CCM-кадром провіжненого вузла (03_05 §2.1).
  #
  # 🔴 [E.64] ЧОМУ ЦЕЙ КЛАС ІСНУЄ. `bin/forest_simulator` колись брав статус і бали з `rand`, і перший
  # прогін на canopy 2026-09-05 запалив критичний алерт про підробку — істинно: «шахраєм» був наш власний
  # симулятор. Заява вузла мусить бути ОБЧИСЛЕНА, інакше тест відповідності (`ccm_growth_points`)
  # спростовує її за побудовою.
  #
  # Стану у вузла рівно два, і обидва тут живуть у памʼяті процесу:
  #   • EMA `delta_t` — вхід балів і поле кадру («wire = вхід GP»). Крок — `Telemetry::EmaRecurrence`,
  #     дзеркало `EMA_Update` (`firmware/common/ema_filter.h`); до третього зразка вузол чесно шле «не виміряно»;
  #   • лічильник кадрів — нонс CCM і межа повтору SEC.40.
  #
  # 🔑 Перезапуск процесу для двійника є ПОВНОЮ ВТРАТОЮ ЖИВЛЕННЯ, як для плати: EMA гріється заново, а
  # лічильник іде від межі, що її пережила. Плата тримає межу у Flash (`fc_hiwater.h`); тут вона — більший із
  # двох номерів: останній прийнятий сервером (вершина вікна повтору) і останній НАДІСЛАНИЙ (`spoken`, його
  # знає `FrameLedger#last_counters`). Один номер пропускаємо: процес міг упасти між відправкою й записом.
  # ⚠️ Без переліку лишається тільки сервер, і номери кадрів, що ще стоять у черзі, повторяться — сервер
  # відкине другий як дубль. ⛔ Стрибком уперед цього не лікувати: другий перезапуск виштовхне чергу з вікна.
  #
  # ⚠️ ОГОЛОШЕНА СТЕЛЯ: формула балів тут серверна (`GrowthPoints.expected_homeostasis_gp`), тож зелене доводить
  # ТРАКТ (шифр → транспорт → MIC → вікно → бали), а не контракт пристрою: його заяву судить `growth_points_spec`,
  # а байти шифру — KAT прошивки. Датчика повітря двійник не має, тож VPD — «немає сенсора».
  class SoldierNode
    # Кадр в ефірі й те, що вузол у нього поклав.
    Frame = Data.define(:air, :frame_counter, :ema_delta_t_s, :growth_points)

    class MissingKeyError < StandardError; end

    EMA_WARMUP_SAMPLES = 3 # EMA_WARMUP_CYCLES, ema_filter.h
    MESH_TTL           = 3 # DEFAULT_TTL, soldier/main.c
    RESET_CAUSE        = ResetCause::CAUSES.index(:power_on)

    Memory = Struct.new(:frame_counter, :ema_x100, :samples)

    # `spoken` — останній надісланий номер на DID із попередніх процесів.
    def initialize(spoken: {})
      @spoken = spoken
      @memory = {}
    end

    # `strict:` — форма відмови, коли в дерева немає ключа сесії. `true` кидає: такого вузла не існує.
    # `false` віддає `nil` для циклів, які мусять пережити одне погане дерево, — і викликач каже про нього вголос.
    def transmit(tree, metabolism_s:, voltage_mv:, temperature_c:, strict: true)
      key = tree.hardware_key&.binary_key
      unless key
        raise MissingKeyError, "#{tree.did}: немає ключа сесії" if strict

        return nil
      end

      memory = @memory[tree.did] ||= Memory.new(last_known_frame(tree) + 1, 0, 0)
      memory.frame_counter += 1
      ema = feed(memory, metabolism_s)
      points = SilkenNet::GrowthPoints.expected_homeostasis_gp(ema)

      Frame.new(air: seal(tree.did, key, memory.frame_counter,
                          sensor_payload(voltage_mv, temperature_c, metabolism_s, points, ema)),
                frame_counter: memory.frame_counter, ema_delta_t_s: ema, growth_points: points)
    end

    private

    def last_known_frame(tree)
      accepted = CcmReplayWindow.where(device_uid: tree.did, key_epoch: tree.hardware_key.epoch).pick(:top_fc)
      [ accepted.to_i, @spoken.fetch(tree.did, 0) ].max
    end

    def feed(memory, raw_s)
      recurrence = Telemetry::EmaRecurrence
      memory.ema_x100 = memory.samples.zero? ? raw_s * recurrence::SCALE : recurrence.step_x100(memory.ema_x100, raw_s)
      memory.samples += 1
      return recurrence.unknown if memory.samples < EMA_WARMUP_SAMPLES

      memory.ema_x100 / recurrence::SCALE
    end

    # Статус 0: контракт відпрацював. Звіт контракту 0 — заводська база: OTA двійникові не доїжджає.
    def sensor_payload(voltage_mv, temperature_c, metabolism_s, points, ema)
      [ voltage_mv, temperature_c, 0, metabolism_s, points, MESH_TTL << 4, 0,
        RESET_CAUSE << TelemetryUnpackerService::CCM_DIAG_RESET_CAUSE_SHIFT, 0, ema ]
        .pack(TelemetryUnpackerService::CCM_SENSOR_PAYLOAD_FORMAT)
    end

    def seal(did, key, frame_counter, plaintext)
      did_bytes = [ did.delete_prefix("SNET-") ].pack("H*")
      ciphertext, mic = Cryptography::LoraCcm.encrypt(key: key, did_bytes: did_bytes, frame_counter: frame_counter,
                                                      gossip_ts_lsb: 0, plaintext: plaintext)
      did_bytes + "\x00".b + [ frame_counter ].pack("N").byteslice(1, 3) + ciphertext + mic
    end
  end
end
