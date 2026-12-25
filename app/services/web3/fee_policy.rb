# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Web3
  # =========================================================================
  # ⛽ FEE POLICY (ARCH.62 — EIP-1559 fee на КОЖНОМУ EVM-клієнті)
  # =========================================================================
  # 🔴 ПРОБЛЕМА НЕ В ТОМУ, ЩО СТЕЛІ БРАКУВАЛО — вона вже СТОЯЛА, і обрав її
  # хтось третій. `eth 0.5.17` присвоює fee у КОНСТРУКТОРІ клієнта
  # (`client.rb`: `@max_fee_per_gas = Tx::DEFAULT_GAS_PRICE` = 42.69 Gwei,
  # `@max_priority_fee_per_gas = Tx::DEFAULT_PRIORITY_FEE` = 1.01 Gwei), а
  # `#send_transaction` при `legacy: false` вливає рівно ці атрибути як
  # `max_gas_fee`/`priority_fee` і актуальної ціни з ноди не питає НІКОЛИ.
  # Власний коментар гема над обома константами — `# Do not use.`
  #
  # ⚠️ НАПРЯМОК РИЗИКУ ІНВЕРСНИЙ ДО ІНТУЇЦІЇ: стеля — не стеля ВИТРАТ, а
  # підлога ГОТОВНОСТІ МАЙНИТИСЬ. За EIP-1559 платиться `baseFee + priorityFee`,
  # а `maxFee` лише обмежує; тож занизький `maxFee` не економить — він робить
  # tx невключабельним. Завищений теж не безплатний: резерв `ліміт × maxFee` мусить
  # лежати на гаманці (`Web3::KeySigner#assert_gas_reserve!`).
  #
  # 🏠 ДІМ — МІСЦЕ НАРОДЖЕННЯ КЛІЄНТА, і це вибір, а не зручність.
  # Перша редакція ставила політику в `LocalEnvSigner#transact` і питала мережу
  # через `client.chain_id`. Вона працювала — і повалила 78 прикладів у 22
  # файлах, бо кожен верифікуючий дубль `Eth::Client` мусив би тепер знати
  # `chain_id`. `Web3::RpcConnectionPool#build_client` знає `rpc_url_env_key`,
  # тож мережа деривується СТАТИЧНО з його імені — нуль RPC, нуль вимог до
  # тестових дублів, і кожен клієнт дерева народжується вже з політикою.
  #
  # 🔑 Ethereum (L1-якір) несе ратифіковані числа дефолтами `ENV.fetch`; ENV-число,
  # якщо задане, б'є дефолт — оператор, що пінить cap, робить це свідомо.
  # ⊕ [DOC-T.131 · W1] Гілку Polygon — ВИМІР fee з ноди (`eth_max_priority_fee_per_gas` +
  # `baseFeePerGas × 2`, бо gem-cap виміряно нижчим за потрібне на Amoy, 2026-09-05) і
  # пару `POLYGON_*_FEE_GWEI` — знято разом із мінтом. Урок, що лишається: `eth_fee_history`
  # через `eth 0.5.17` НЕПРИДАТНИЙ (гем маршалить percentiles hex-рядками, нода чекає
  # `float64`), тож вимір, якщо повернеться, рахує cap з `baseFeePerGas` останнього блоку
  # (тіло — тег `pre-w1-cut-2026-12-04`).
  #
  # 🔒 СТЕЛІ, названі явно:
  #   · ЦЕЙ клас відповідає на «яке fee», ніколи на «коли його перечитати». Моментів
  #     два: народження клієнта (`RpcConnectionPool#build_client`) і підпис транзакції
  #     (`Web3::KeySigner#transact` → `RpcConnectionPool#refresh_fee!`);
  #   · мережа впізнається за ІМЕНЕМ ENV-ключа, тож ключ, названий без імені
  #     мережі, політики не дістане — це судить `spec/services/web3/fee_policy_spec.rb`.
  # =========================================================================
  module FeePolicy
    GWEI = 10**9

    class << self
      # Ставить fee-атрибути щойно створеного клієнта під його мережу.
      # No-op для мережі без політики.
      #
      # @param client [Eth::Client] клієнт мережі
      # @param rpc_url_env_key [String] ENV-ключ, з якого клієнт народився
      def apply!(client, rpc_url_env_key)
        return unless network_for(rpc_url_env_key) == :ethereum

        # ⛔ Імена ENV — ЛІТЕРАЛАМИ, дзеркально до `Web3::OracleSigner`: табличний lookup
        # вивів би їх зі статично сканованої множини.
        client.max_fee_per_gas = ENV.fetch("ETHEREUM_MAX_FEE_GWEI", 10).to_i * GWEI
        client.max_priority_fee_per_gas = ENV.fetch("ETHEREUM_PRIORITY_FEE_GWEI", 2).to_i * GWEI
      end

      # Мережа з імені ENV-ключа (`ALCHEMY_ETHEREUM_RPC_URL` → :ethereum).
      # Публічний, бо його судить спека-ліхтар: ключ, з якого мережа НЕ впізнається,
      # лишився б на gem-дефолтах мовчки.
      def network_for(rpc_url_env_key)
        :ethereum if rpc_url_env_key.to_s.upcase.include?("ETHEREUM")
      end
    end
  end
end
