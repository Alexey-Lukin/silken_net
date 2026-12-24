# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# Гейт ідентичності WebSocket-зʼєднання (`00_07` SEC.25 Ф1, канон `04_04 §8.1`).
#
# 🔒 Що цей файл НЕ доводить — назване тут, бо зелений прогін інакше читається
# ширше, ніж він є:
#   · він не перевіряє авторизацію ПІДПИСКИ (її свідомо не будували — клас
#     каналу вибирає клієнт, тож власний канал обходиться атрибутом);
#   · він не розрізняє рядкові й символьні ключі сесії. Продакшн-cookie
#     серіалізується `:json` і дає рядкові, але `TestCookies` успадковує
#     `HashWithIndifferentAccess`, тож у харнесі обидві форми читаються
#     однаково. Рядковий доступ у коді тримається на вимірі серіалізатора,
#     не на цьому прикладі.
RSpec.describe ApplicationCable::Connection do
  let!(:user) { create(:user) }
  # Два входи навмисно. Те, що тут перевіряється, — це ВИБІР рядка за вмістом
  # cookie, а односубʼєктна фікстура не відрізняє «того, кого просили» від
  # «першого в таблиці»: мутація `find_by(id:)` → `Session.first` лишилась би
  # зеленою. З двома вона червоніє.
  let!(:phone) { create(:session, user: user) }
  let!(:laptop) { create(:session, user: user) }

  # `TestCookies#[]=` бере `options.symbolize_keys[:value]`, коли їй дають Hash,
  # тож сесію треба класти саме обгорнутою — інакше вона мовчки стає `nil`, і
  # кожен приклад «доводив» би відмову з порожнього cookie.
  def stamp_session(login: laptop, ps: user.session_salt_stamp)
    cookies.encrypted[Rails.application.config.session_options[:key]] = {
      value: { "login_id" => login.id, "ps" => ps }
    }
  end

  describe "#connect" do
    it "identifies the login carried by the session cookie" do
      stamp_session

      connect

      expect(connection.login).to eq(laptop)
    end

    # 🔴 Розходження імен каналу тут — не помилка, а ТИША: відкликання летіло б у канал, якого ніхто не слухає. Тому адресу
    # бере саме зʼєднання, а broadcast робить вхід.
    it "is closed by the end of ITS login, without a reconnect" do
      stamp_session
      connect
      channel = "action_cable/#{connection.connection_identifier}"

      expect { phone.destroy! }.not_to have_broadcasted_to(channel)
      expect { laptop.destroy! }.to have_broadcasted_to(channel).with(type: "disconnect", reconnect: false)
    end

    it "rejects a connection with no session cookie at all" do
      expect { connect }.to have_rejected_connection
    end

    it "rejects a session whose salt stamp is stale [SEC.16]" do
      stamp_session(ps: "outdated00")

      expect { connect }.to have_rejected_connection
    end

    it "rejects a login that has ended" do
      stamp_session
      laptop.destroy!

      expect { connect }.to have_rejected_connection
    end
  end
end
