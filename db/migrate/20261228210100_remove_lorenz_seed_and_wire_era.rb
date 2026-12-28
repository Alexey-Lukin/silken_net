# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# ⚖️ [FW.2, founder 2026-12-28 — зріз ECB телеметрії, крок 6] Дві колонки без предмета:
#   · `hardware_keys.lorenz_seed_hex` — `K_seed`: прошивка слота не читає, сервер нічого з нього не рахує, а свідком
#     майстер-ключа тепер є `provisioning_sessions.master_key_check` (сусідня міграція);
#   · `bio_contract_firmwares.wire_era` — ера дроту одна, тож звіряти нема з чим.
# Індексів і CHECK, що називали б ці колонки, немає.
#
# `safety_assured` — названа підстава, не обхід: крок `ignored_columns` стереже rolling-деплой, а на canopy старі web і
# job прибирають ДО міграції (`06_01`, крок 2 рецепта підйому); production не деплоївся.
# ⚠️ Живий старий процес після неї (виміряно на копії коду) телеметрію приймає далі, бо ключ лише читає, але падає на
# записі: провіжн пристрою, ротація ключа, завантаження прошивки, прошивка плати. Кампанію OTA він відхилить: еру свого
# контракту прочитає як ECB.
#
# 🔴 Відкат образу за цей коміт вимагає спершу `db:rollback:primary STEP=2` НОВИМ образом: перезапущений старий код без
# `wire_era` не вантажить `BioContractFirmware` зовсім (enum без колонки), а її читає розбір телеметрії.
# `down` повертає схему, а не сіди: з порожнім сідом старий код не оновить жодного ключа й назве чужим майстер кожної
# дошитої плати. Сід виводиться з майстра, тож лік — старим кодом, у консолі:
#   HardwareKey.find_each { |k| k.update!(lorenz_seed_hex: SilkenNet::SeedDerivation.derive_seed(k.device_uid)) }
# Ера в `down` — `ccm`: інших контрактів жодна чинна прошивка не запустить.
class RemoveLorenzSeedAndWireEra < ActiveRecord::Migration[8.1]
  def up
    safety_assured do
      remove_column :hardware_keys, :lorenz_seed_hex
      remove_column :bio_contract_firmwares, :wire_era
    end
  end

  def down
    add_column :hardware_keys, :lorenz_seed_hex, :string
    add_column :bio_contract_firmwares, :wire_era, :string, null: false, default: "ccm"
    change_column_default :bio_contract_firmwares, :wire_era, from: "ccm", to: nil
  end
end
