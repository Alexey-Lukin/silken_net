# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Запасні коди входу лежали в базі відкритим текстом; відтепер їх шифрує модель (`User`, `encrypts :recovery_codes`).
#
# Старі набори анульовано, а не перешифровано: вони вже є в копіях бази, тож таємницею їх шифрування не поверне. Без
# цього кроку модель на відкритому рядку кидала б `Decryption` (`support_unencrypted_data` лишається false) — і екран
# безпеки, і вхід за запасним кодом. Людина бачить «0 кодів» і видає собі новий набір; вхід із телефоном не змінюється.
class VoidPlaintextRecoveryCodes < ActiveRecord::Migration[8.1]
  # Гола модель: справжня вже шифрує колонку й відкритого рядка не прочитала б.
  class MigrationUser < ActiveRecord::Base
    self.table_name = "users"
  end

  def up
    MigrationUser.where.not(recovery_codes: nil).update_all(recovery_codes: nil)
  end

  # Анульованих кодів не повернути, а відкотити схему це не заважає.
  def down; end
end
