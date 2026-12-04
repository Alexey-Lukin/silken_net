# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "eth"

# ⛽ Носій ЛІМІТУ газу на шві підписанта.
#
# 🔴 Куплено живим дефектом 2026-09-05: на canopy **44 мінти SCC поспіль** осіли в
# `manual_review` з `tx_hash = nil` — жодна не пішла в мережу, — а Amoy відповідав
# дослівно `Transaction gas limit is too low, try 74494!`. Причина не наша арифметика,
# а гем: `Eth::Client#transact` без `gas_limit:` бере `Tx.estimate_intrinsic_gas`,
# тобто ІНТРИНСИК (21 000 + байти calldata) — газ на ДОСТАВКУ, не на ВИКОНАННЯ.
#
# 🔑 Це сестра ARCH.62 з тією ж геометрією: присвоєння в усьому `app/` існувало РІВНО
# ОДНЕ (L1-якір, `ETHEREUM_GAS_LIMIT`), решта тракту їхала на гем-дефолті. Ми лікували
# вісь ЦІНИ газу й не подивились на вісь ЛІМІТУ в тому самому виклику.
#
# ⊕ [DOC-T.131 · W1-фікси] Лік тоді — оцінка `eth_estimate_gas × HEADROOM` на шві. Її єдиний
# викликач без ліміту (мінт) пішов зрізом W1, тож оцінку знято, а `gas_limit:` став
# обовʼязковим kwarg-ом: гем-дефолт недосяжний за побудовою (тіло оцінки й її піни — тег
# `pre-w1-cut-2026-12-04`).
RSpec.describe Web3::KeySigner, "#transact" do
  let(:key)       { instance_double(Eth::Key, address: Eth::Address.new("0x#{'d' * 40}")) }
  let(:signer)    { described_class.new(key) }
  let(:contract)  { instance_double(Eth::Contract, address: "0x#{'c' * 40}") }
  let(:gas_limit) { 100_000 }

  # ⚠️ СПРАВЖНІЙ `Eth::Client`, не дубль — лише його допитує reserve-перевірка
  # (`assert_gas_reserve!` → `is_a?(Eth::Client)`), і саме тому решта сюїти не мусить стабити
  # цінові RPC (урок 175 падінь; `rescue StandardError` тут не рятує — `MockExpectationError`
  # є `Exception`). `Eth::Client.create` мережі не чіпає: перший мережевий виклик — `chain_id`.
  # ⚠️ Баланс і ціна стабляться ТУТ: без стабу reserve-перевірка пішла б у мережу на кожному
  # прикладі й тихо деградувала через fail-open — приклади лишились би зеленими, а гілка не
  # виконувалась би ЖОДНОГО разу. Щедрий баланс = гейт проходить.
  let(:real_client) do
    Eth::Client.create("http://127.0.0.1:8545").tap do |c|
      allow(c).to receive_messages(transact: "0x#{'f' * 64}", get_balance: 10**18)
      c.max_fee_per_gas = 1_000_000
    end
  end

  it "явний `gas_limit:` іде на дріт як є — L1-якір лишається на своєму числі" do
    signer.transact(real_client, contract, "storeStateRoot", gas_limit: gas_limit)

    expect(real_client).to have_received(:transact)
      .with(contract, "storeStateRoot", sender_key: key, gas_limit: gas_limit)
  end

  # 🔑 Носій зняття оцінки: забутий ліміт мусить падати ДО підпису, а не їхати на
  # інтринсику гема — саме той дефект, що дав 44 транзакції в лімбі.
  it "без `gas_limit:` підпис не стартує — інтринсик гема недосяжний" do
    expect { signer.transact(real_client, contract, "storeStateRoot") }
      .to raise_error(ArgumentError, /gas_limit/)
    expect(real_client).not_to have_received(:transact)
  end

  # =======================================================================
  # ⛽💰 RESERVE-GATE — «чи проїде ЦЯ транзакція»
  # =======================================================================
  # 🔴 Куплено живим інцидентом 2026-09-06: `MintBatchCollectorWorker` упав
  # `insufficient funds for gas * price + value` при балансі РІВНО `0.05` MATIC,
  # тобто рівно на порозі `oracle_min_balance_matic` — операторська шкала була
  # зелена (`ratio = 1.00`), money-шлях непрацездатний. Гард міряв «скільки Є»
  # там, де питання було «скільки ТРЕБА на одну операцію» (геометрія ARCH.95).
  describe "резерв газу (`assert_gas_reserve!`)" do
    let(:reserve) { gas_limit * 1_000_000 }

    def call(**kwargs)
      signer.transact(real_client, contract, "storeStateRoot", gas_limit: gas_limit, **kwargs)
    end

    it "відмовляє ДО відправки, коли балансу не вистачає на gasLimit × maxFeePerGas" do
      allow(real_client).to receive(:get_balance).and_return(reserve - 1)

      expect { call }.to raise_error(described_class::InsufficientGasReserve, /insufficient funds/)
      expect(real_client).not_to have_received(:transact)
    end

    # ⛔ Межа несуча: EVM резервує за ЛІМІТОМ і пропускає рівність, тож гейт, що
    # відхиляв би `balance == reserve`, був би СУВОРІШИМ за сам ланцюг — тобто
    # блокував би транзакцію, яка проїде.
    it "рівність балансу й резерву ПРОПУСКАЄ — ланцюг її пропускає теж" do
      allow(real_client).to receive(:get_balance).and_return(reserve)

      expect { call }.not_to raise_error
      expect(real_client).to have_received(:transact)
    end

    it "`value:` входить у резерв — EVM рахує `gasLimit × maxFeePerGas + value`" do
      allow(real_client).to receive(:get_balance).and_return(reserve)

      expect { call(value: 1) }.to raise_error(described_class::InsufficientGasReserve, /\+ value 1/)
    end

    # Маркер `insufficient funds` тримає звʼязок із домом множини: вирок гарда читається
    # `Web3::NodeAnswer` так само, як вирок ноди. ⊕ [DOC-T.131 · W5/W1] Продових читачів тексту
    # більше немає — Celo (`REJECTED_PATTERNS`) пішов із рейкою, мінт-класифікатор і аудит-код
    # (`TransactionErrorClassifier`) — із мінтом (шапка `InsufficientGasReserve`); пін тримає
    # маркер для наступного класифікатора, а не продовий шлях.
    it "текст вироку читається як PRE-BROADCAST домом множини" do
      allow(real_client).to receive(:get_balance).and_return(0)

      message = begin
        call
        nil
      rescue described_class::InsufficientGasReserve => e
        e.message
      end

      aggregate_failures do
        expect(message).to be_present
        expect(Web3::NodeAnswer.rejected?(StandardError.new(message))).to be true
        expect(Web3::NodeAnswer.already_submitted?(StandardError.new(message))).to be false
      end
    end

    # ⚠️ Оголошена стеля гейта: він судить лише те, що ЗМІГ ПРОЧИТАТИ. Мовчазна деградація
    # тут свідома — блокувати підпис через RPC-гикавку дорожче за дефект, який гейт стереже.
    it "збій читання балансу вирок НЕ виносить — транзакція йде" do
      allow(real_client).to receive(:get_balance).and_raise(Net::ReadTimeout)

      expect { call }.not_to raise_error
      expect(real_client).to have_received(:transact)
    end

    # 🔴 Ціна — не прилад, а конфігурація: `Web3::FeePolicy` множить `ETHEREUM_MAX_FEE_GWEI.to_i`,
    # тож `0` чи «abc» дає нульову стелю. ⊕ [DOC-T.131 · W1-фікси] Доти тут стояв пін «без ціни
    # балансу не питає — транзакція йде», тобто норма закріплювала tx, яка не майниться;
    # тепер гард падає гучно й називає змінну.
    it "непозитивна стеля fee падає ДО підпису й балансу не питає" do
      real_client.max_fee_per_gas = 0

      aggregate_failures do
        expect { call }.to raise_error(described_class::NonPositiveFeeCap, /ETHEREUM_MAX_FEE_GWEI/)
        expect(real_client).not_to have_received(:get_balance)
        expect(real_client).not_to have_received(:transact)
      end
    end
  end

  # =======================================================================
  # ⛽🕰 ОСВІЖЕННЯ ВИМІРЯНОГО FEE НА ШВІ [ARCH.62]
  # =======================================================================
  # 🔴 Предмет: fee міряється на НАРОДЖЕННІ клієнта, клієнт кешується per-thread,
  # а Sidekiq-потік живе до деплою — тож виміряне число далі лише старіє. Режим
  # відмови детермінований: протухлий-занизький cap → tx не майниться → вічний
  # `:sent` → rollback → `manual_review`, тобто заблоковані кошти.
  #
  # 🔑 ЧОМУ НЕ TTL: TTL є проксі для «щось змінилось», а пускач тут відомий точно —
  # мить перед підписом.
  # ⊕ [DOC-T.131 · W1] Виміряна гілка (Polygon: tip і база з ноди) знята разом із мінтом;
  # Ethereum-гілка статична (ENV-пін або ратифікований дефолт), тож «свіже» тут = політика,
  # накладена заново поверх числа, яке встигло змінитись на клієнті.
  describe "освіження fee перед підписом" do
    let(:stale_cap)     { 1_000_000 }              # число, що встигло змінитись на клієнті
    let(:fresh_tip)     { 2 * (10**9) }            # ETHEREUM_PRIORITY_FEE_GWEI дефолт
    let(:fresh_cap)     { 100 * (10**9) }          # ETHEREUM_MAX_FEE_GWEI дефолт
    let(:stale_reserve) { gas_limit * stale_cap }

    # Клієнт, народжений ПУЛОМ, — саме це робить його впізнаваним для освіження.
    let(:pooled_client) do
      Eth::Client.create("http://127.0.0.1:8545").tap do |c|
        allow(c).to receive(:transact).and_return("0x#{'f' * 64}")
      end
    end

    before do
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:[]).and_call_original
      # ⛔ Не покладатись на оточення машини: експортований ENV-пін змінив би «свіже» число.
      allow(ENV).to receive(:fetch).with("ETHEREUM_MAX_FEE_GWEI", 100).and_return(100)
      allow(ENV).to receive(:fetch).with("ETHEREUM_PRIORITY_FEE_GWEI", 2).and_return(2)
      allow(ENV).to receive(:fetch).with("ALCHEMY_ETHEREUM_RPC_URL").and_return("http://127.0.0.1:8545")
      allow(Eth::Client).to receive(:create).and_return(pooled_client)
      Web3::RpcConnectionPool.reset!
    end

    after { Web3::RpcConnectionPool.reset! }

    # Клієнт беруть із пулу, і аж ТОДІ його число протухає — саме так воно й
    # старіє в проді: вимір лишається на народженні, а мережа їде далі.
    def client_with_stale_cap
      Web3::RpcConnectionPool.client_for("ALCHEMY_ETHEREUM_RPC_URL").tap do |c|
        c.max_fee_per_gas = stale_cap
      end
    end

    # 🔑 НЕСУЧИЙ ПІН, і він дискримінує саме той дефект, а не сусідній: баланс
    # рівно покриває резерв за ПРОТУХЛИМ cap і не покриває за СВІЖИМ. Без
    # освіження резерв рахувався б за протухлою ціною, гейт мовчав би, і на дріт
    # пішла б невключабельна транзакція — тобто зелений прогін над заблокованими
    # коштами. ⚠️ Пін ловить і ПОРЯДОК — мутаційно доведено в ОБИДВА боки: зняти
    # освіження ЦІЛКОМ і пересунути його ПІСЛЯ `assert_gas_reserve!` червонять
    # саме цей приклад (сусід нижче при тій самій перестановці лишається зеленим
    # правильно — свіжий cap на дроті є й тоді). Тобто приклади міряють різне.
    it "резерв судиться за СВІЖОЮ ціною, а не за протухлою" do
      client = client_with_stale_cap
      allow(client).to receive(:get_balance).and_return(stale_reserve)

      expect { signer.transact(client, contract, "storeStateRoot", gas_limit: gas_limit) }
        .to raise_error(described_class::InsufficientGasReserve, /insufficient funds/)
      expect(client).not_to have_received(:transact)
    end

    it "на дріт іде СВІЖИЙ cap — протухле число не переживає підпису" do
      client = client_with_stale_cap
      allow(client).to receive(:get_balance).and_return(10**18)

      signer.transact(client, contract, "storeStateRoot", gas_limit: gas_limit)

      aggregate_failures do
        expect(client.max_fee_per_gas).to eq(fresh_cap)
        expect(client.max_priority_fee_per_gas).to eq(fresh_tip)
        expect(client).to have_received(:transact)
      end
    end

    # 🔴 ДРУГИЙ ГАРД освіження — членство В ПУЛІ (`RpcConnectionPool#env_key_for`): клієнт,
    # який НЕ народився в пулі, не впізнається за ENV-ключем, тож політику на нього не
    # накладають і свого числа він не втрачає. Саме це тримає периметр правки нульовим і
    # закриває той клас регресії, що вже коштував 175 і 78 падінь сюїти.
    it "клієнт ПОЗА пулом не перенакладається й свого числа не втрачає" do
      signer.transact(real_client, contract, "storeStateRoot", gas_limit: gas_limit)

      expect(real_client.max_fee_per_gas).to eq(1_000_000)
    end
  end

  # ⊕ [DOC-T.131 · W1] Закріплення nonce перед каскадом (`Web3::ResilientClient` повторював ЗАПИС
  # на фолбеку, гоча `web3-pipeline` #40) знято разом із каскадом: якір несе власний персистований
  # nonce і їде одним клієнтом (тіла — тег `pre-w1-cut-2026-12-04`).
end
