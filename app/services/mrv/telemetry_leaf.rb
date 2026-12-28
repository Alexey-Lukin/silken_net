# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Mrv
  # ==========================================================================
  # 🍃 MRV TELEMETRY LEAF (canonical leaf-формула Merkle-дерев — ARCH.12/E.60)
  # ==========================================================================
  # ОДИН дім leaf-формули тижневого якоря Eth-L1 (state_root) і його lineage-бандла
  # (`Mrv::LineageReportService`): leaf = детермінований CIDv1 канонічного payload'а
  # запису телеметрії (`05_02 §E.60`). ⊕ [DOC-T.131 · W5/W1] Архів-якір Polygon
  # (`archive_root`) і mint-lineage вікна знято разом із їхніми трактами. Скаляри пінені явно — бо
  # JSON.generate(BigDecimal) дає scientific-notation, JSON.generate(Time) —
  # залежить від бібліотеки:
  #   growth_points → Integer (цілі за CHECK; колонка — numeric)
  #   created_at    → utc.iso8601(6) (µs — прецедент AuditLog#chain_payload)
  #   device_uid    → tree.did (attr_readonly — лист не «переїжджає» між DID)
  # Зміна формули = нова версія, і версія живе на РЯДКУ (`telemetry_logs.leaf_version`), не
  # глобально: кожен корінь перераховується формулою своїх рядків, тож історія не переписується.
  #
  # ⚖️ [FW.66 (Б) · S8, `05_02 §E.60`] Версія сьогодні одна — v2 (v1 стояла на Z Лоренца, і під
  # нею не заякорено нічого): лист зобовʼязує щодо сирого кадру ефіру `raw_record` (30 Б: DID ‖ gossip ‖
  # FC ‖ шифртекст ‖ MIC — gossip входить в AAD CCM) у нижньому hex, а версію декларує ключем.
  # ⚠️ Стеля: кадр зашифровано сесійним ключем, а ратчет його знищує (backward secrecy), тож після
  # ротації MIC і вимір з кадру не відтворить ніхто — лист зобовʼязує щодо ІДЕНТИЧНОСТІ кадру, не
  # щодо виміру.
  # ⚖️ [S8b, ратифіковано 2026-10-11] Тому лист v2 несе й те, що сервер із кадру ВИВІВ: вхід формули
  # балів `ema_delta_t_s` (розшифрований сервером — його твердження; NULL — паніка, вимір не
  # надіслано), бали кадру `growth_points` до зважування породою й відра E.64 (цілі — CHECK) і sha256
  # підписаного QATT-конверта батча (NULL —
  # конверт не збережено: батч не атестовано). Формулу балів v2 заморожено в `LeafPayloadShape`
  # — калібрування порогів (E.63) означає лист v3, а не тихо «підроблені» старі листи.
  # Після першого заякореного v2-листа будь-яка зміна вмісту = v3.
  # Інваріант пари (версія ⟷ кадр) тримає CHECK `telemetry_logs_leaf_version_shape`; «невідома
  # версія» тут — неможливий стан, і він падає голосно.
  # ==========================================================================
  module TelemetryLeaf
    module_function

    def payload_for(log)
      raise ArgumentError, "TelemetryLog ##{log.id}: невідома версія листа #{log.leaf_version.inspect}" unless log.leaf_version == 2

      {
        leaf_version: 2,
        telemetry_log_id: log.id,
        device_uid: log.tree.did,
        raw_record: log.raw_record.unpack1("H*"),
        qatt_envelope_sha256: log.qatt_envelope_sha256&.unpack1("H*"),
        ema_delta_t_s: log.ema_delta_t_s,
        growth_points: log.growth_points.to_i,
        created_at: log.created_at.utc.iso8601(6)
      }
    end

    def cid_for(log)
      CidGenerator.cidv1(payload_for(log))
    end
  end
end
