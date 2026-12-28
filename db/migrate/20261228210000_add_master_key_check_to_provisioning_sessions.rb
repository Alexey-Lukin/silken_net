# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [SEC.3 · FW.2, крок 6] Контрольне значення майстер-ключа, яким завод дошив плату: за ним наступна прошивка й кампанія
# OTA впізнають чужий майстер (`FactoryFlashing::MasterKeySource.foreign_witness`). Доти свідком був `K_seed` дерева, а
# його знімає сусідня міграція — тож ця йде першою.
#
# Порожнє — сесія, завершена до цієї колонки. Заповнити її заднім числом нема чим: майстра в базі немає, а сервер знає
# лише свій. Такі сесії свідком не стають; живою платою завод не дошив жодної, тож у продакшні їх нуль.
#
# Старий процес колонки не бачить і працює далі; відкат образу її не чіпає.
class AddMasterKeyCheckToProvisioningSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :provisioning_sessions, :master_key_check, :string
  end
end
