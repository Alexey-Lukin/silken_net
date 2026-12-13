# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "eth"

module Web3
  # = ===================================================================
  # 🔗 RPC CONNECTION POOL (Thread-Safe Client Caching)
  # = ===================================================================
  # Кешує Eth::Client інстанси per-thread для запобігання:
  # - Повторному встановленню TCP з'єднань при кожному виклику worker'а
  # - Rate-limiting від RPC провайдера (Alchemy)
  # - Зайвому навантаженню на TLS handshake у Sidekiq-потоках
  #
  # Thread-safety: кожен Sidekiq thread отримує власний клієнт через Thread.current.
  # Це безпечно, оскільки Sidekiq worker'и виконуються ізольовано в межах потоку.
  #
  # Використання:
  #   client = Web3::RpcConnectionPool.client_for("ALCHEMY_ETHEREUM_RPC_URL")
  #
  # ⊕ [DOC-T.131 · W1] Каскад фолбеків (`NETWORK_FALLBACK_ENV_KEYS`, keyless PublicNode/dRPC,
  # ARCH.114) жив лише для Polygon і пішов разом із ним і з `Web3::ResilientClient`. L1-якір
  # тижневий і низькочастотний, Sidekiq-retry його покриває; keyless PublicNode для Ethereum
  # виміряно живим з app-VM 2026-09-02, тож якщо знадобиться — повертай каскад реєстром МЕРЕЖІ
  # (кеш-ключ — лише `rpc_url_env_key`, тож kwarg на сайті виклику мовчки не діяв би, якщо
  # потік раніше бачив сайт без нього), а не kwarg-ом (тіло — тег `pre-w1-cut-2026-12-04`).
  module RpcConnectionPool
    THREAD_KEY_PREFIX = :web3_rpc_client_

    # 🔴 [INF.22] ПОВЕРТАЄ ОБРИВУ ЙОГО СПРАВЖНІЙ ВИНЯТОК. `Eth::Client::Http#send_request`
    # (eth 0.5.18, апстрім так само) кличе `response.body` на тому, що віддав HTTPX, а на
    # обриві це `HTTPX::ErrorResponse` без `#body` — тож обрив виходить назовні як
    # `NoMethodError`, і жоден `rescue` транспорту його не впізнає: рядок якоря лишався без
    # «TX may be in-flight», а фінальна перевірка поллера писала «перевірити баг» там, де
    # лежав RPC. Справжня причина — `receiver.error`: то власний клас HTTPX (DNS, обрив фази
    # зʼєднання, таймаути), то сирий `Errno::*`/`SocketError`/`IOError`/TLS/http-2 — і в фазі
    # зʼєднання теж; чи це транспорт, судить `Web3::NodeAnswer.transport?`. `cause` перепіднятого
    # лишається той `NoMethodError` — свідчення перекладу. Через `super`, без копії тіла гема.
    # ⚠️ Стеля: якщо апстрім замінить `.body` на `raise_for_status`, статус-відповіді прийдуть
    # як `HTTPX::HTTPError` — це відповідь, не транспорт; тоді переміряти, чи JSON-RPC-відмова
    # з не-2xx не губить свого `RpcError` (на ній стоїть ескалація resume у `:manual_review`).
    module TransportErrors
      def send_request(payload)
        super
      rescue NoMethodError => e
        receiver = begin
          e.receiver
        rescue ArgumentError # NoMethodError без приймача — не наша форма
          nil
        end
        raise unless receiver.is_a?(HTTPX::ErrorResponse)

        raise receiver.error
      end
    end

    class << self
      # Повертає кешований клієнт для вказаного RPC URL env key.
      #
      # @param rpc_url_env_key [String] назва ENV-змінної з RPC URL
      # @return [Eth::Client]
      def client_for(rpc_url_env_key)
        thread_key = :"#{THREAD_KEY_PREFIX}#{rpc_url_env_key}"
        Thread.current[thread_key] ||= build_client(rpc_url_env_key)
      end

      # 🔴 [ARCH.62] ПЕРЕНАКЛАДАЄ fee-політику на клієнта, ЯКОГО ВИДАВ ЦЕЙ ПУЛ.
      #
      # Fee ставиться на народженні клієнта, а клієнт кешується per-thread і
      # Sidekiq-потоки живуть до деплою; шов підписанта (`Web3::KeySigner#transact`)
      # просить перенакласти її перед підписом.
      #
      # 🔑 ЧОМУ НЕ TTL, і це не смак: TTL є ПРОКСІ для «щось змінилось», а тут
      # пускач відомий ТОЧНО — мить перед підписом транзакції. Кеш із пускачем
      # гасять на події, не за годинником.
      #
      # 🏠 ДІМ — ПУЛ, бо ENV-ключ знає лише він: клієнт його не несе, а деривація
      # мережі через `client.chain_id` уже коштувала 78 падінь (шапка `FeePolicy`).
      # Ключ не зберігається окремо — він УЖЕ є в імені thread-local'а, тож нового
      # стану цей метод не заводить. ⛔ Не класти цю логіку у `FeePolicy`: вона
      # замкнула б цикл `pool → policy → pool`.
      #
      # ⚠️ Клієнт, що НЕ народився тут (тестовий дубль, інлайновий `Eth::Client`),
      # не впізнається — і тоді це чесний no-op, а не тиха підміна політики.
      #
      # @return [Boolean] `true`, якщо клієнт пуловий і політику перенакладено
      def refresh_fee!(client)
        env_key = env_key_for(client)
        return false if env_key.nil?

        Web3::FeePolicy.apply!(client, env_key)
        true
      end

      # ENV-ключ, під яким ЦЕЙ обʼєкт лежить у кеші поточного потоку; `nil` — якщо
      # клієнт не з цього пулу. Порівняння саме `equal?` (тотожність), не `==`:
      # питання тут «чи це той самий обʼєкт», а не «чи вони рівні».
      def env_key_for(client)
        prefix = THREAD_KEY_PREFIX.to_s
        Thread.current.keys.each do |thread_key|
          name = thread_key.to_s
          next unless name.start_with?(prefix)
          return name.delete_prefix(prefix) if Thread.current[thread_key].equal?(client)
        end
        nil
      end

      # Скидає всі кешовані клієнти в поточному потоці.
      #
      # ⛔ **ЛИШЕ тести — продових викликачів НУЛЬ, і це не недогляд, а межа
      # механізму.** `reset!` чистить `Thread.current`, тож детектор, що його
      # покличе, скине ВЛАСНОГО клієнта й не торкнеться тих потоків, які тримають
      # протухле значення. Для fee ця гілка й не потрібна — див. `refresh_fee!`.
      def reset!
        prefix = THREAD_KEY_PREFIX.to_s
        Thread.current.keys.each do |key|
          Thread.current[key] = nil if key.to_s.start_with?(prefix)
        end
      end

      private

      # 🔴 [ARCH.62] FEE-ПОЛІТИКА НАКЛАДАЄТЬСЯ НА НАРОДЖЕННІ, І ЦЕ ДІМ, А НЕ
      # ЗРУЧНІСТЬ. Гем ставить fee у власному конструкторі (42.69/1.01 Gwei,
      # позначені в ньому ж `# Do not use.`) і ціни з ноди не питає ніколи —
      # тобто КОЖЕН клієнт народжується з чужою стелею. Тут вона перекривається
      # один раз для всіх, хто цей клієнт візьме: мережа відома СТАТИЧНО з
      # `rpc_url_env_key`, тож ні RPC, ні `chain_id` для цього не потрібні.
      # ⚠️ Порожній URL лишає гучну помилку гема (`Unable to detect client type!`) —
      # підключатись справді нема до чого.
      def build_client(rpc_url_env_key)
        client = Eth::Client.create(ENV.fetch(rpc_url_env_key).to_s)
        client.extend(TransportErrors) if client.is_a?(Eth::Client::Http)
        Web3::FeePolicy.apply!(client, rpc_url_env_key)
        client
      end
    end
  end
end
