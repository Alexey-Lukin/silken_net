# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [ARCH.66 · SEC.3] Сесійний advisory-лок Postgres на ввесь прогін: тримає між транзакціями, рядків не блокує, а з
# мертвим ПРОЦЕСОМ його одразу знімає сам Postgres. Дві його тихі діри закриває цей дім:
# • згас КОМПʼЮТЕР власника — база дізнається про це лише з keepalive, а дефолт ОС — години; строк ставимо самі;
# • ActiveRecord після обриву мовчки перепідʼєднується й повторює запит — прогін живий, а лока вже немає. Тому перед
#   кожним незворотним кроком клич `#verify!`.
class SessionAdvisoryLock
  class Lost < StandardError; end

  # Півтори хвилини тиші — і Postgres вважає власника мертвим. Локальному сокету ці налаштування байдужі.
  DEAD_PEER_SETTINGS = { tcp_keepalives_idle: 60, tcp_keepalives_interval: 10, tcp_keepalives_count: 3 }.freeze

  # @param key [Integer] до 32 біт (`Zlib.crc32`)
  # @param busy [Exception] чим відмовити, коли лок тримає інша сесія
  def self.hold(key, busy:)
    ActiveRecord::Base.with_connection do |connection|
      raise busy unless connection.select_value("SELECT pg_try_advisory_lock(#{key})")

      lock = new(connection, key)
      begin
        DEAD_PEER_SETTINGS.each { |name, value| connection.execute("SET #{name} = #{value}") }
        yield lock
      ensure
        lock.release
      end
    end
  end

  def initialize(connection, key)
    @connection = connection
    @key = key
  end

  def verify!
    # Повз кеш запитів: у джобі він увімкнений і вдруге віддав би стару відповідь.
    held = @connection.uncached { @connection.select_value(<<~SQL.squish) }
      SELECT EXISTS (SELECT 1 FROM pg_locks WHERE locktype = 'advisory' AND classid = 0 AND objid = #{@key}
                     AND objsubid = 1 AND granted AND pid = pg_backend_pid())
    SQL
    raise Lost, "лок прогону зник: зʼєднання з базою підмінив reconnect — далі йти без нього не можна" unless held
  end

  # Помилка зняття не мусить сховати підсумок прогону.
  def release
    return if @connection.select_value("SELECT pg_advisory_unlock(#{@key})")

    Rails.logger.warn "🔒 pg_advisory_unlock повернув false — зʼєднання підмінив reconnect, кінець прогону йшов без лока."
  rescue StandardError => e
    Rails.logger.error "🔒 Не вдалося зняти лок прогону: #{e.message}"
  end
end
