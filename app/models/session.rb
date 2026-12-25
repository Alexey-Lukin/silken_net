# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Вхід. Cookie несе лише вказівник на цей рядок [SEC.16]: рядка немає — немає й входу, хоч би в кого лишилась копія cookie.
class Session < ApplicationRecord
  # --- ЗВ'ЯЗКИ ---
  belongs_to :user

  # --- ВАЛІДАЦІЇ ---
  validates :ip_address, presence: true
  validates :user_agent, presence: true

  # --- КОЛБЕКИ (Operational Pulse) ---
  after_create :track_user_activity
  # [СИНХРОНІЗОВАНО]: after_touch — це наш єдиний центр оновлення активності
  after_touch :track_user_activity
  # Зʼєднання звіряє вхід лише в мить підключення, тож відкритий сокет сам кінця входу не помітить.
  after_destroy_commit :close_sockets

  # --- СКОУПИ ---
  scope :stale, -> { where("updated_at < ?", 30.days.ago) }
  scope :active_in_field, -> {
    joins(:user).where(users: { role: :forester }).where("sessions.updated_at > ?", 24.hours.ago)
  }

  # --- МЕТОДИ ---

  # Вхід, який несе cookie (сесія Rack або її розшифрований хеш, ключі рядкові), чи nil. Двері — `BaseController`,
  # `LocalesController`, `ApplicationCable::Connection`, маршрут `/sidekiq` — спільного предка не мають, тож звірка живе
  # тут одна. Сіль гасить усі входи разом зі зміною пароля, рядок — саме цей.
  def self.from_cookie(data)
    login = find_by(id: data["login_id"]) if data["login_id"]
    login if login && login.user.session_salt_matches?(data["ps"])
  end

  # `reconnect: false` свідомо: дефолт гема — `true`, а перепідключений сокет підписався б на ті самі імена, бо вони
  # лежать у ще не перечитаному DOM. Новий сокет підніме свіжа сторінка — наступна або ця сама, перечитавши себе
  # (`application.js`).
  def close_sockets
    ActionCable.server.remote_connections.where(login: self).disconnect(reconnect: false)
  end

  def mobile_app?
    user_agent.to_s.match?(/SilkenNetMobile/i)
  end

  # [ВИПРАВЛЕНО]: Ми ліквідували "Ефект Подвійного Удару".
  # Тепер метод touch просто тригерить after_touch колбек, який оновить користувача.
  def touch_activity!
    touch
  end

  private

  def track_user_activity
    # [ВИПРАВЛЕНО]: Видалено respond_to? та зайвий update_column.
    # Існування last_seen_at гарантоване схемою Матриці.
    user.update_column(:last_seen_at, Time.current)
  end
end
