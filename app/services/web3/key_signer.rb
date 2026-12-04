# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Web3
  # =========================================================================
  # 🔏 KEY SIGNER (SEC.17 — the surface a signing service talks to)
  # =========================================================================
  # `#address` · `#transact(client, …)` over ONE key object that quacks like `Eth::Key`.
  # Measured against eth 0.5.17 (06_04 §5.5): `Eth::Client#transact` → `send_transaction`
  # → `Eth::Tx::Eip1559#sign(key)` touch exactly `key.address` and
  # `key.sign(blob, chain_id)` — no `is_a?` anywhere on that path — so a backend is just
  # a different key object. Today there is one: `LocalEnvSigner` — `Eth::Key` derived from
  # deploy-ENV plaintext. The split lives HERE and in `OracleSigner.for`; no call-site knows
  # which.
  # ⊕ [DOC-T.131 · W1] The Cloud-KMS backend (`KmsSigner` · `KmsKey` — the minter's HSM key),
  # the `eth_call` dry-run `#static_call` (its one reader was the mint's `batchMint`
  # pre-check) and the nonce pin for the `Web3::ResilientClient` cascade left with the mint
  # (body — tag `pre-w1-cut-2026-12-04`).
  #
  # 🔴 Клієнт — ПАРАМЕТР кожного виклику, ніколи не стан підписанта:
  # `Web3::RpcConnectionPool.client_for` = per-thread кеш, тож підписант, що
  # тримав би клієнта, дублював би той кеш (і пережив би `reset!`).
  # =========================================================================
  class KeySigner
    # =====================================================================
    # ⛽💰 RESERVE-GATE — «чи проїде ЦЯ транзакція», а не «чи є ЩОСЬ на рахунку»
    # =====================================================================
    # 🔴 **Куплено живим інцидентом на canopy 2026-09-06:** мінт упав
    # `insufficient funds for gas * price + value` при балансі РІВНО на операторському
    # порозі — тобто поріг був ЗЕЛЕНИЙ (`ratio = 1.00`), а шлях непрацездатний.
    #
    # 🔑 **Геометрія ARCH.95: гард міряв не ту величину, що предмет.** «Скільки Є»
    # і «скільки ТРЕБА на одну операцію» — різні питання, і константа не відповідає
    # на друге НІ ЗА ЯКИХ обставин: ціну задає рухома чайова мережі, а `gasLimit` —
    # сама операція.
    #
    # ⚖️ **Присуд founder-а 2026-09-07: предикат стоїть ПОРУЧ, а не ЗАМІСТЬ порога.**
    # `oracle_min_balance_*` лишається ОПЕРАТОРСЬКОЮ шкалою (ґейдж `ratio` і алерт —
    # `EthereumAnchorSamplerWorker`); тут судиться рівно ціна цієї операції.
    #
    # 📐 **Формула — та сама, що перевіряє сам EVM:** `gasLimit × maxFeePerGas + value`.
    # ⛔ Не `gasUsed`: ланцюг РЕЗЕРВУЄ за лімітом, а не за фактом, і відхиляє
    # транзакцію саме на резерві. Тому предикат не «оцінює витрату» — він відтворює
    # вирок ноди ДО того, як ми за нього заплатили.
    #
    # 🔑 **Текст винятку НЕСЕ англійський маркер `insufficient funds`, і це КОНТРАКТ,
    # не стиль:** `Web3::NodeAnswer.rejected?` судить ТЕКСТ, не клас, тож наш вирок
    # читається так само, як вирок ноди. ⚠️ Звʼязок доведено ПІНОМ
    # (`key_signer_transact_spec`), не цим абзацом.
    class InsufficientGasReserve < StandardError; end

    # @param key [#address, #sign] `Eth::Key` or a duck-typed twin
    def initialize(key)
      @key = key
    end

    # 🔴 Повертає адресу ключа ВЕРБАТИМ (обʼєкт `Eth::Address`, не рядок): будь-яка
    # нормалізація (`.to_s`, `.downcase`, checksum-фліп) розвела б її з тим, що
    # підписує `Eth::Key`.
    def address
      @key.address
    end

    # ⊕ [ARCH.62] Fee тут не ЗАДАЄТЬСЯ — політика лишається однією, і живе вона в
    # `Web3::FeePolicy`; шов лише просить пул ПЕРЕНАКЛАСТИ її перед підписом, бо
    # число старіє разом із per-thread клієнтом, а Sidekiq-потік живе до деплою.
    # Підстава дому й підстава «чому не TTL» — у `RpcConnectionPool#refresh_fee!`.
    #
    # 🔴 ПОРЯДОК НЕСУЧИЙ: освіження стоїть ПЕРЕД `assert_gas_reserve!`, який множить
    # `gas_limit` саме на `max_fee_per_gas`. Освіжити ПІСЛЯ означало б судити резерв за
    # протухлою ціною, а відправити за свіжою.
    # @param client [Eth::Client] per-thread клієнт мережі (параметр, не стан)
    def transact(client, contract, function, *args, **kwargs)
      Web3::RpcConnectionPool.refresh_fee!(client)
      # ⛔ kwargs чіпаються ЛИШЕ коли є що сказати: без оцінки вони проходять
      # НЕДОТОРКАНИМИ, і гем застосовує власний фолбек рівно як раніше
      # (пін pass-through — `local_env_signer_spec`).
      unless kwargs.key?(:gas_limit)
        estimated = gas_limit_for(client, contract, function, args, kwargs)
        kwargs = kwargs.merge(gas_limit: estimated) if estimated
      end
      assert_gas_reserve!(client, kwargs[:gas_limit], kwargs[:value])
      client.transact(contract, function, *args, sender_key: @key, **kwargs)
    end

    # =====================================================================
    # ⛽ GAS LIMIT — СЕСТРА ARCH.62
    # =====================================================================
    # 🔴 Виміряно на живому canopy 2026-09-05: 44 транзакції поспіль осіли в лімбі з
    # `tx_hash = nil`, а ланцюг відповідав дослівно `Transaction gas limit is too low,
    # try 74494!`. Причина — гем: `Eth::Client#transact` без `gas_limit:` бере
    # `Tx.estimate_intrinsic_gas(contract.bin)`, тобто **ІНТРИНСИК** — газ на ДОСТАВКУ
    # транзакції, не на ВИКОНАННЯ функції.
    #
    # ⛔ **Константою це НЕ лікується:** зависокий ЛІМІТ не коштує нічого (платиться газ
    # ВИКОРИСТАНИЙ), а занизький відхиляє транзакцію ДО відправки. Тому: питаємо мережу
    # й додаємо запас. L1-якір несе власний `ETHEREUM_GAS_LIMIT`, тож для нього цей шлях
    # не спрацьовує — він для викликача без ліміту.
    #
    # ⚠️ `HEADROOM` не декоративний — оцінка робиться на ПОТОЧНОМУ стані, а між
    # нею й включенням стан міняється.
    #
    # 🔴 **Допитуємо лише справжній `Eth::Client`:** тестовий дубль ним не є, а
    # `rescue StandardError` тут не рятує, бо `RSpec::Mocks::MockExpectationError` є
    # `Exception` (урок 175 падінь сюїти, ARCH.62).
    HEADROOM = 1.25

    private

    def gas_limit_for(client, contract, function, args, kwargs)
      return nil unless client.is_a?(Eth::Client)

      data = contract.function(function, args: args.size).encode_call(*args)
      envelope = client.eth_estimate_gas(
        { from: address.to_s, to: kwargs[:address] || contract.address, data: data }
      )
      raw = envelope.is_a?(Hash) ? envelope["result"] : nil
      return nil unless raw.is_a?(String) && raw.match?(/\A0x[0-9a-f]+\z/i)

      (raw.to_i(16) * HEADROOM).ceil
    rescue StandardError => e
      Rails.logger.warn("⚠️ [gas] оцінка ліміту не вдалась (#{e.class}: #{e.message}) — лишаю гем-дефолт")
      nil
    end

    # Повний контракт — у шапці `InsufficientGasReserve` вище.
    #
    # ⚠️ **Стеля оголошена: гейт fail-OPEN на збої ПРИЛАДУ, і це присуд, а не недогляд.**
    # Він судить лише те, що зміг ПРОЧИТАТИ: без ліміту, без ціни або без балансу вирок
    # не виноситься, і транзакція йде як раніше — блокувати підпис через RPC-гикавку
    # означає купити недоступність дорожче за дефект. Мовчазний гейт помиляється в бік
    # ПРОПУСКУ, тож `warn` тут не косметика — це єдиний слід його сліпоти.
    def assert_gas_reserve!(client, gas_limit, value)
      return unless client.is_a?(Eth::Client)
      return if gas_limit.nil?

      max_fee = client.max_fee_per_gas
      return unless max_fee.is_a?(Numeric) && max_fee.positive?

      reserve = (gas_limit.to_i * max_fee).to_i + value.to_i
      # `get_balance` (eth 0.5.18) = `["result"].to_i 16`: Integer або виняток — не-числа не буває,
      # а виняток веде в fail-OPEN `rescue` нижче.
      balance = client.get_balance(address)
      return if balance >= reserve

      raise InsufficientGasReserve,
            "🚨 [Web3] insufficient funds для ЦІЄЇ транзакції (резерв газу перевірено ДО відправки): " \
            "баланс #{balance} wei < резерв #{reserve} wei " \
            "(gasLimit #{gas_limit.to_i} × maxFeePerGas #{max_fee.to_i}#{" + value #{value.to_i}" if value.to_i.positive?}). " \
            "⛔ Це НЕ поріг `oracle_min_balance_*` — той міряє операторську шкалу; " \
            "тут виміряна ціна саме цієї операції."
    rescue InsufficientGasReserve
      raise
    rescue StandardError => e
      Rails.logger.warn("⚠️ [gas] резерв не перевірено (#{e.class}: #{e.message}) — вирок НЕ виноситься, транзакція йде")
    end
  end
end
