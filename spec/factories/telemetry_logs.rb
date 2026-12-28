# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

FactoryBot.define do
  # Рядок телеметрії — кадр ефіру CCM (30 Б). Перші 4 байти кадру — DID дерева, байти 5..7 — номер кадру (`fc`), як у
  # справжньому; решта — довільні (шифртекст офлайн не читається). Номер росте від рядка до рядка, як у вузла.
  # Акустики кадр не везе, тож її тут немає (NULL).
  factory :telemetry_log do
    transient { sequence(:fc) }

    tree
    leaf_version { 2 }
    raw_record do
      [ tree.did.delete_prefix("SNET-").to_i(16) ].pack("N") + Random.bytes(1) + [ fc ].pack("N").byteslice(1, 3) + Random.bytes(22)
    end
    bio_status { :homeostasis }
    voltage_mv { 4200 }
    temperature_c { 22.5 }
    metabolism_s { 120 }
    # [S8b] Бали — формула листа v2 від входу (`LeafPayloadShape.v2_credited_points`):
    # EMA 7200 с → мінімум гомеостазу 5 × масштаб 2 = 10.
    ema_delta_t_s { 7200 }
    growth_points { 10 }
    # Прямий кадр: стартовий DEFAULT_TTL=3 (soldier/main.c), жодної ретрансляції.
    mesh_ttl { 3 }
    rssi { -65 }
  end
end
