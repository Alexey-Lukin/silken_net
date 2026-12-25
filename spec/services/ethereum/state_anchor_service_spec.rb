# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe Ethereum::StateAnchorService do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:tree) { create(:tree, cluster: cluster) }

  before do
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    silence_broadcasts!(:tree_map)
  end

  # Консольний `set` на новому ключі створює рядок без типу, тож модель його числом не судить — судить читач.
  describe ".min_balance_wei" do
    it "falls back to the default when the parameter does not read as a number, instead of a zero threshold" do
      SystemParameter.set(:oracle_min_balance_eth, "0,05", source: "admin")
      expect(described_class.min_balance_wei).to eq(10**16)

      SystemParameter.set(:oracle_min_balance_eth, "0.05", source: "admin")
      expect(described_class.min_balance_wei).to eq(5 * 10**16)
    end
  end

  describe "#generate_state_root" do
    it "returns a Hash with state_root as a 64-character SHA256 hex string" do
      result = described_class.new.generate_state_root

      expect(result).to be_a(Hash)
      expect(result[:state_root]).to match(/\A[a-f0-9]{64}\z/)
    end

    it "includes all leaf0 components for reproducibility (BLOCKER-6, E.54) — and no money sums" do
      result = described_class.new.generate_state_root

      expect(result).to include(:state_root, :active_tree_count, :chain_hash, :anchored_at)
      expect(result[:anchored_at]).to be_a(Time)
      expect(result[:active_tree_count]).to be_a(Integer)
      expect(result.keys).not_to include(:total_growth_points, :total_scc_supply, :total_sfc)
    end

    # [DOC-T.131] Якір свідчить про дерева, не про емісію. ⊕ [W1] Пін «баланс гаманця корінь не
    # рухає» знято разом із гаманцем; гроші з leaf0 стереже приклад вище (`not_to include` сум).

    it "incorporates chain_hash from latest AuditLog" do
      user = create(:user, organization: organization)

      freeze_time do
        AuditLog.create!(
          user: user,
          organization: organization,
          action: "test_action_1",
          chain_hash: "abc123"
        )

        root1 = described_class.new.generate_state_root[:state_root]

        AuditLog.create!(
          user: user,
          organization: organization,
          action: "test_action_2",
          chain_hash: "def456"
        )

        root2 = described_class.new.generate_state_root[:state_root]

        expect(root1).not_to eq(root2)
      end
    end

    # 🔴 [ARCH.122, ⚖️ founder 2026-10-24] Доти якір брав голову ГЛОБАЛЬНО останнього рядка,
    # тож запечатував ланцюг лише організації, що писала останньою. Тепер голова тієї, що писала
    # ПЕРШОЮ, мусить доводитись до кореня голів у якорі — на старій формулі цей пін червоний.
    it "seals the head of EVERY organization's chain, not only of the last writer" do
      first = create(:organization)
      last  = create(:organization)
      AuditLog.create!(user: create(:user, organization: first), organization: first, action: "first_writes")
      AuditLog.create!(user: create(:user, organization: last), organization: last, action: "last_writes")
      first_head = AuditLog.where(organization: first).order(id: :desc).pick(:chain_hash)

      result = described_class.new.generate_state_root
      heads = result[:subtree_roots].first["chain_heads"]
      index = heads.index { |org, _head| org == first.id }

      expect(heads).to include([ first.id, first_head ])
      expect(result[:chain_hash]).to eq(EthereumAnchor.chain_heads_root(heads))
      expect(MerkleTree.verify(EthereumAnchor.chain_head_leaf(first.id, first_head),
                               MerkleTree.proof(heads.map { |o, h| EthereumAnchor.chain_head_leaf(o, h) }, index),
                               result[:chain_hash])).to be true
    end

    # Голова — за визначенням ПИСАЧІВ (останній за `id` у межах організації), а системний ланцюг
    # (NULL) стоїть першим: порядок — частина контракту кореня, і пін іде через справжній запит.
    it "takes each chain's LATEST row as its head and orders the system chain first" do
      org = create(:organization)
      user = create(:user, organization: org)
      AuditLog.create!(user: user, organization: org, action: "older")
      AuditLog.create!(user: user, organization: org, action: "newer")
      AuditLog.create!(user: user, organization: nil, action: "system_row")
      newest = AuditLog.where(organization: org).order(id: :desc).pick(:chain_hash)
      system_head = AuditLog.where(organization: nil).order(id: :desc).pick(:chain_hash)

      heads = AuditLog.chain_heads

      expect(heads.first).to eq([ nil, system_head ])
      expect(heads).to include([ org.id, newest ])
      expect(heads.count { |o, _| o == org.id }).to eq(1)
    end

    it "uses GENESIS fallback when no AuditLog exists (leaf0 = aggregate, root = Merkle over [leaf0])" do
      freeze_time do
        leaf0 = Digest::SHA256.hexdigest("0|GENESIS|#{Time.current.utc.iso8601}")
        result = described_class.new.generate_state_root
        expect(result[:state_root]).to eq(MerkleTree.root([ leaf0 ]))
        expect(result[:chain_hash]).to eq("GENESIS")
        expect(result[:active_tree_count]).to eq(0)
      end
    end

    describe "Merkle tier2 [ARCH.12 Фаза 1а]" do
      it "empty window → tier2 = [aggregate leaf0] only, root_version 1, leaf_count 0" do
        result = described_class.new.generate_state_root

        expect(result[:root_version]).to eq(1)
        expect(result[:leaf_count]).to eq(0)
        expect(result[:subtree_roots].size).to eq(1)
        expect(result[:subtree_roots].first["kind"]).to eq("aggregate")
        expect(result[:window_from]).to be_nil
        expect(result[:window_to]).to eq(result[:anchored_at] - described_class::WINDOW_GRACE)
      end

      it "leaf0 equals the aggregate hash" do
        freeze_time do
          result = described_class.new.generate_state_root
          expected_leaf0 = Digest::SHA256.hexdigest(
            EthereumAnchor.aggregate_payload(
              active_tree_count: result[:active_tree_count],
              chain_hash: result[:chain_hash], anchored_at: result[:anchored_at]
            )
          )
          expect(result[:subtree_roots].first["root"]).to eq(expected_leaf0)
        end
      end

      it "builds one cluster subroot per cluster and counts leaves; state_root = Merkle over tier2" do
        log = create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
        result = described_class.new.generate_state_root

        cluster_entry = result[:subtree_roots].find { |e| e["cluster_id"] == cluster.id }
        expect(cluster_entry).to be_present
        expect(cluster_entry["root"]).to eq(MerkleTree.root([ Mrv::TelemetryLeaf.cid_for(log) ]))
        expect(result[:leaf_count]).to eq(1)
        expect(result[:state_root])
          .to eq(MerkleTree.root(result[:subtree_roots].map { |e| e["root"] }))
      end

      it "GRACE boundary: logs newer than window_to are excluded (no forever-lost rows)" do
        create(:telemetry_log, tree: tree, created_at: 1.minute.ago)
        result = described_class.new.generate_state_root

        expect(result[:leaf_count]).to eq(0)
      end

      it "window chains from previous confirmed merkle anchor's window_to" do
        old_log = create(:telemetry_log, tree: tree, created_at: 3.days.ago)
        create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
        # window_to СВІДОМО розведено з anchored_at: тест мусить розрізняти
        # «код бере prev.window_to» (правильно) від «prev.anchored_at» (регресія
        # → загублені-назавжди рядки між ними) — review-фікс слабкого assert.
        prev = create(:ethereum_anchor, :confirmed,
                      root_version: 1, window_to: 1.day.ago - 10.minutes,
                      subtree_roots: [ { "kind" => "aggregate", "root" => "ab" * 32 } ],
                      leaf_count: 1, anchored_at: 1.day.ago)

        result = described_class.new.generate_state_root

        expect(result[:window_from]).to eq(prev.reload.window_to)
        expect(result[:leaf_count]).to eq(1) # old_log поза вікном (≤ prev.window_to)
        cluster_entry = result[:subtree_roots].find { |e| e["cluster_id"] == cluster.id }
        expect(cluster_entry["root"]).not_to eq(MerkleTree.root([ Mrv::TelemetryLeaf.cid_for(old_log) ]))
      end

      it "NULL-cluster trees form a sentinel group sorted last" do
        clusterless_tree = create(:tree, cluster: nil)
        create(:telemetry_log, tree: clusterless_tree, created_at: 2.hours.ago)
        create(:telemetry_log, tree: tree, created_at: 2.hours.ago)

        result = described_class.new.generate_state_root

        expect(result[:subtree_roots].last["cluster_id"]).to be_nil
        expect(result[:subtree_roots].last).not_to have_key("kind")
        expect(result[:leaf_count]).to eq(2)
      end
    end

    it "incorporates timestamp so results differ over time" do
      root1 = travel_to(Time.utc(2026, 3, 1, 12, 0, 0)) { described_class.new.generate_state_root[:state_root] }
      root2 = travel_to(Time.utc(2026, 3, 1, 12, 0, 1)) { described_class.new.generate_state_root[:state_root] }

      expect(root1).not_to eq(root2)
    end

    it "executes within a REPEATABLE READ transaction for snapshot isolation" do
      # Verify that generate_state_root wraps SQL queries in a transaction
      # with isolation level :repeatable_read to prevent inconsistent snapshots
      # when parallel workers (AuditLogWorker, the telemetry intake) write between queries.
      allow(ActiveRecord::Base).to receive(:transaction).with(isolation: :repeatable_read).and_call_original

      described_class.new.generate_state_root

      expect(ActiveRecord::Base).to have_received(:transaction).with(isolation: :repeatable_read)
    end
  end

  # Приклади нижче підставляють відповідь контракту, тож хибний ABI вони б не побачили: тут кодує справжній гем,
  # а імʼя гетера звірено з джерелом контракту.
  it "reads the contract's own lastAnchorTime getter" do
    client = Eth::Client.create("https://rpc.invalid")
    contract = Eth::Contract.from_abi(name: "StateRootAnchor", address: "0x#{'cd' * 20}", abi: described_class::ANCHOR_ABI)
    allow(client).to receive(:eth_call).and_return("result" => "0x#{1_800_000_000.to_s(16).rjust(64, '0')}")

    expect(client.call(contract, "lastAnchorTime")).to eq(1_800_000_000)
    selector = Eth::Util.bin_to_prefixed_hex(Eth::Util.keccak256("lastAnchorTime()")[0, 4])
    expect(client).to have_received(:eth_call).with(hash_including(data: a_string_starting_with(selector)))
    expect(Rails.root.join("contracts/StateRootAnchor.sol").read).to include("uint256 public lastAnchorTime;")
  end

  describe "#anchor_to_l1!" do
    let(:mock_client) { instance_double(Eth::Client) }
    let(:mock_key) { instance_double(Eth::Key, address: "0x" + "ab" * 20) }
    let(:mock_contract) { instance_double(Eth::Contract) }

    before do
      allow(Eth::Client).to receive(:create).and_return(mock_client)
      allow(Eth::Key).to receive(:new).and_return(mock_key)
      allow(Eth::Contract).to receive(:from_abi).and_return(mock_contract)

      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("ALCHEMY_ETHEREUM_RPC_URL").and_return("https://eth-mainnet.g.alchemy.com/v2/test-key")
      allow(ENV).to receive(:fetch).with("ETHEREUM_ANCHOR_PRIVATE_KEY").and_return("0x" + "ab" * 32)
      allow(ENV).to receive(:fetch).with("ETHEREUM_ANCHOR_CONTRACT").and_return("0x" + "cd" * 20)
      allow(ENV).to receive(:fetch).with("ETHEREUM_MAX_FEE_GWEI", anything).and_return(100)
      allow(ENV).to receive(:fetch).with("ETHEREUM_PRIORITY_FEE_GWEI", anything).and_return(2)
      # Дефолт сервісу, а не власне число: `.env` машини приклади не судить.
      allow(ENV).to receive(:fetch).with("ETHEREUM_GAS_LIMIT", anything) { |_key, default| default }

      # [BLOCKER-4] Mock balance check — sufficient balance by default

      # [ARCH.66 companion] get_nonce кличеться для нового anchor (nonce nil) перед broadcast.
      # `call` — lastAnchorTime контракту: 0 = він ще жодного кореня не приймав.
      allow(mock_client).to receive_messages(get_balance: 1 * (10**18), get_nonce: 42, call: 0)

      # [SEC.17] fee-cap ставиться АТРИБУТАМИ клієнта — гем fee-kwargʼи ігнорує, тож
      # кожен шлях, що доходить до broadcast, тепер їх присвоює.
      allow(mock_client).to receive(:max_fee_per_gas=)
      allow(mock_client).to receive(:max_priority_fee_per_gas=)

      # [ARCH.66] Не запускати реальний confirmation-поллер (happy-path enqueue після :sent /
      # re-arm на resume-гілці).
      allow(EthereumAnchorConfirmationWorker).to receive(:perform_in)
      allow(EthereumAnchorConfirmationWorker).to receive(:perform_async)
    end

    it "returns an EthereumAnchor record on success (BLOCKER-2)" do
      expected_tx_hash = "0x" + "fa" * 32
      allow(mock_client).to receive(:transact).and_return(expected_tx_hash)

      result = described_class.new.anchor_to_l1!

      expect(result).to be_a(EthereumAnchor)
      expect(result).to be_persisted
      expect(result.tx_hash).to eq(expected_tx_hash)
      expect(result).to be_status_sent
    end

    it "[ARCH.66] schedules confirmation polling after a successful send" do
      allow(mock_client).to receive(:transact).and_return("0x" + "fa" * 32)

      result = described_class.new.anchor_to_l1!

      expect(EthereumAnchorConfirmationWorker).to have_received(:perform_in).with(30.seconds, result.id)
    end

    it "persists state_root components for reproducibility (BLOCKER-6, E.54)" do
      allow(mock_client).to receive(:transact).and_return("0x" + "fa" * 32)

      result = described_class.new.anchor_to_l1!

      expect(result.state_root).to match(/\A[a-f0-9]{64}\z/)
      expect(result.active_tree_count).to be_present
      expect(result.chain_hash).to be_present
      expect(result.anchored_at).to be_present
      expect(result.verify_state_root).to be true
    end

    # 🔴 [SEC.17] Пін переїхав із KWARGʼІВ на АТРИБУТИ, бо саме звідти гем читає fee.
    # Стара форма пінила `opts[:max_fee_per_gas]` — тобто засвідчувала, що ми ПЕРЕДАЛИ
    # значення, і не мала чим помітити, що `#transact` його не читає взагалі. Тобто
    # спека цементувала дефект як норму: на дроті стояли gem-дефолти 42.69/1.01 Gwei,
    # НИЖЧІ за тодішні наші 100/2, і `ETHEREUM_MAX_FEE_GWEI` не робив нічого.
    it "puts the ENV fee-cap on the client attributes the gem actually reads (BLOCKER-3)" do
      allow(mock_client).to receive(:transact).and_return("0x" + "aa" * 32)

      described_class.new.anchor_to_l1!

      # 🔴 [ARCH.62] ДВІЧІ — і рахунок тут НЕСУЧИЙ, бо він і є доказом того, що
      # освіження fee на шві підписанта якоря НЕ ЧІПАЄ. Політика накладається на
      # народженні клієнта і ще раз перед підписом (`KeySigner#transact` →
      # `RpcConnectionPool#refresh_fee!`); Ethereum запінений ENV-дефолтами, тож
      # обидва рази приходить ТЕ САМЕ ратифіковане число, а виміру не відбувається
      # взагалі. Ослабити до `at_least(:once)` не можна: тоді пін лишився б зеленим
      # і в тому разі, якби друге накладання перетерло ці числа чимось міряним.
      aggregate_failures do
        expect(mock_client).to have_received(:max_fee_per_gas=).with(100 * (10**9)).twice
        expect(mock_client).to have_received(:max_priority_fee_per_gas=).with(2 * (10**9)).twice
        expect(mock_client).to have_received(:transact) do |_contract, _method, _root, **opts|
          expect(opts[:legacy]).to be false
          # ⛔ fee-kwargʼи більше НЕ їдуть: kwarg, якого приймач не читає, є
          # оголошенням без механізму — рівно те, що тут і зламалось.
          expect(opts).not_to include(:max_fee_per_gas)
          expect(opts).not_to include(:max_priority_fee_per_gas)
        end
      end
    end

    # 🔴 [ARCH.66, 2026-12-24] Доти фікстура підставляла 100_000 замість дефолту сервісу, а приклад
    # пінив те саме число: зелена спека над лімітом, на якому обидва перші якорі canopy згоріли
    # `out of gas` (Sepolia, 2026-09-07 і 09-14: `gasUsed == gasLimit`, `status 0x0`). Число тут —
    # `eth_estimateGas` ПЕРШОГО запису за дорожчими з двох виміряних правил (`05_04 §4`): доки він
    # не ліг, кожна спроба знову перша.
    it "gives storeStateRoot a gas limit that covers the FIRST write" do
      allow(mock_client).to receive(:transact).and_return("0x" + "aa" * 32)

      described_class.new.anchor_to_l1!

      expect(mock_client).to have_received(:transact) do |_contract, _method, _root, **opts|
        expect(opts[:gas_limit]).to be >= 687_620
      end
    end

    # 🔴 [DEPLOY-1, 2026-09-06] Приклад БУВ один і пінив рівно ХИБНУ половину:
    # фікстура давала `balance = 0`, а очікуваний текст казав «Insufficient», тобто
    # стверджував ВИТРАТУ на адресі, з якої не пішло жодної транзакції. Присуд
    # «нуль ≠ вичерпання» ратифікували 09-05 і роздали Polygon/Celo/Solana — L1-якір
    # свіп не дістав, і саме цей зелений пін цементував пропуск.
    # ⚠️ Тут ціна вища, ніж у сусідів: рядок ще й ПЕРСИСТИТЬСЯ в `error_message`,
    # тобто хибний діагноз переживає інцидент і читається пізніше як факт.
    it "розрізняє НЕ ПРОВІЖИНЕНО (рівно нуль) — і каже це в БД, не лише в помилці" do
      allow(mock_client).to receive(:get_balance).and_return(0)

      expect {
        described_class.new.anchor_to_l1!
      }.to raise_error(RuntimeError, /НЕ ПРОВІЖИНЕНО/)

      anchor = EthereumAnchor.last
      expect(anchor).to be_status_failed
      expect(anchor.error_message).to include("NOT PROVISIONED")
      expect(anchor.error_message).not_to include("Insufficient")
    end

    # ⊥ Друга половина пари: без неї перший приклад зелений і на гарді, що просто
    # перейменував повідомлення й перестав розрізняти взагалі.
    it "розрізняє НИЖЧИЙ ЗА МІНІМУМ (ненульовий, але замалий)" do
      allow(mock_client).to receive(:get_balance).and_return((0.001 * (10**18)).to_i)

      expect {
        described_class.new.anchor_to_l1!
      }.to raise_error(RuntimeError, /НИЖЧИЙ ЗА МІНІМУМ/)

      expect(EthereumAnchor.last.error_message).to include("Insufficient ETH balance")
    end

    it "connects to Alchemy Ethereum RPC" do
      allow(mock_client).to receive(:transact).and_return("0x" + "aa" * 32)

      described_class.new.anchor_to_l1!

      expect(Eth::Client).to have_received(:create).with("https://eth-mainnet.g.alchemy.com/v2/test-key")
    end

    it "calls storeStateRoot with a 0x-prefixed bytes32 root" do
      allow(mock_client).to receive(:transact).and_return("0x" + "aa" * 32)

      described_class.new.anchor_to_l1!

      expect(mock_client).to have_received(:transact) do |contract, method, root, **_opts|
        expect(contract).to eq(mock_contract)
        expect(method).to eq("storeStateRoot")
        expect(root).to match(/\A0x[a-f0-9]{64}\z/)
      end
    end

    it "rescues Net::OpenTimeout and keeps anchor as pending (S6.7 double-anchor guard)" do
      allow(mock_client).to receive(:transact).and_raise(Net::OpenTimeout, "execution expired")

      expect {
        described_class.new.anchor_to_l1!
      }.to raise_error(RuntimeError, /Ethereum L1 Timeout/)

      anchor = EthereumAnchor.last
      expect(anchor).to be_status_pending
      expect(anchor.error_message).to include("Timeout")
      # [ARCH.66 companion regression-guard] nonce персиститься ПЕРЕД transact → присутній навіть коли
      # broadcast timeout'ить (сам F2a crash-window); переміщення persist-after-transact = цей assert червоний.
      expect(anchor.nonce).to eq(42)
    end

    it "rescues Net::ReadTimeout and keeps anchor as pending (S6.7 double-anchor guard)" do
      allow(mock_client).to receive(:transact).and_raise(Net::ReadTimeout, "Net::ReadTimeout")

      expect {
        described_class.new.anchor_to_l1!
      }.to raise_error(RuntimeError, /Ethereum L1 Timeout/)

      anchor = EthereumAnchor.last
      expect(anchor).to be_status_pending
    end

    it "rescues IOError and keeps anchor as pending (S6.7 double-anchor guard)" do
      allow(mock_client).to receive(:transact).and_raise(IOError, "Connection reset by peer")

      allow(Rails.logger).to receive(:warn).with(/Connection error.*kept as :pending/)

      expect {
        described_class.new.anchor_to_l1!
      }.to raise_error(RuntimeError, /Ethereum L1 Connection Error/)

      expect(Rails.logger).to have_received(:warn).with(/Connection error.*kept as :pending/)
      expect(EthereumAnchor.last).to be_status_pending
    end

    # [INF.22] HTTPX — транспорт клієнта пулу: після `Web3::RpcConnectionPool::TransportErrors`
    # його помилки доходять сюди класом, і мусять лягти в ті самі гілки, що Net-таймаут і IOError.
    it "rescues an HTTPX timeout like Net::ReadTimeout and keeps anchor as pending" do
      allow(mock_client).to receive(:transact).and_raise(HTTPX::TimeoutError.new(5, "Timed out after 5 seconds"))

      expect {
        described_class.new.anchor_to_l1!
      }.to raise_error(RuntimeError, /Ethereum L1 Timeout/)

      anchor = EthereumAnchor.last
      expect(anchor).to be_status_pending
      expect(anchor.error_message).to start_with("Timeout (TX may be in-flight)")
    end

    it "rescues an HTTPX connection error like IOError and keeps anchor as pending" do
      allow(mock_client).to receive(:transact).and_raise(HTTPX::ConnectionError, "Connection refused")

      expect {
        described_class.new.anchor_to_l1!
      }.to raise_error(RuntimeError, /Ethereum L1 Connection Error/)

      anchor = EthereumAnchor.last
      expect(anchor).to be_status_pending
      expect(anchor.error_message).to start_with("Connection error (TX may be in-flight)")
    end

    # HTTPX віддає з обриву посеред запиту й сирі класи — гілка обриву судить їх домом
    # питання (`Web3::NodeAnswer::Transport`), а не власним переліком.
    {
      "an HTTPX DNS failure (ResolveError is not a ConnectionError)" => [ HTTPX::ResolveError, "Can't resolve eth-mainnet.g.alchemy.com" ],
      "a raw Errno::ECONNRESET from a mid-request reset" => [ Errno::ECONNRESET, "Connection reset by peer" ],
      "a raw TLS error" => [ OpenSSL::SSL::SSLError, "tlsv1 alert internal error" ]
    }.each do |label, (klass, message)|
      it "rescues #{label} on the connection branch and keeps anchor as pending" do
        allow(mock_client).to receive(:transact).and_raise(klass, message)

        expect {
          described_class.new.anchor_to_l1!
        }.to raise_error(RuntimeError, /Ethereum L1 Connection Error/)

        anchor = EthereumAnchor.last
        expect(anchor).to be_status_pending
        expect(anchor.error_message).to start_with("Connection error (TX may be in-flight)")
      end
    end

    it "re-raises the Timeout when generate_state_root fails before the anchor row is created" do
      service = described_class.new
      allow(service).to receive(:generate_state_root).and_raise(Net::OpenTimeout, "DB unreachable")

      before_count = EthereumAnchor.count
      expect {
        service.anchor_to_l1!
      }.to raise_error(RuntimeError, /Ethereum L1 Timeout/)

      expect(EthereumAnchor.count).to eq(before_count)
    end

    it "re-raises the Connection Error when generate_state_root fails before the anchor row is created" do
      service = described_class.new
      allow(service).to receive(:generate_state_root).and_raise(IOError, "broken pipe")

      before_count = EthereumAnchor.count
      expect {
        service.anchor_to_l1!
      }.to raise_error(RuntimeError, /Ethereum L1 Connection Error/)

      expect(EthereumAnchor.count).to eq(before_count)
    end

    it "logs successful anchoring" do
      allow(mock_client).to receive(:transact).and_return("0x" + "bb" * 32)

      allow(Rails.logger).to receive(:info).with(/State Root anchored/)

      described_class.new.anchor_to_l1!

      expect(Rails.logger).to have_received(:info).with(/State Root anchored/)
    end

    # [ARCH.66] Голови ланцюгів корінь бере на віру, тож порваний журнал без звірки ліг би в L1 як справний.
    describe "the audit journal check before a seal" do
      let(:user) { create(:user, organization: organization) }

      before do
        allow(mock_client).to receive(:transact).and_return("0x" + "fa" * 32)
        allow(Sentry).to receive(:capture_message)
      end

      def sealed_with(heads, at:)
        chains = EthereumAnchor.chain_heads_root(heads)
        leaf0 = Digest::SHA256.hexdigest(EthereumAnchor.aggregate_payload(active_tree_count: 1, chain_hash: chains, anchored_at: at))
        create(:ethereum_anchor, :confirmed, anchored_at: at, active_tree_count: 1, chain_hash: chains, state_root: MerkleTree.root([ leaf0 ]),
                                             subtree_roots: [ { "kind" => "aggregate", "root" => leaf0, "chain_heads" => heads } ])
      end

      it "names the chain and the row in the report — and seals all the same" do
        log = AuditLog.create!(user: user, organization: organization, action: "priv")
        AuditLog.where(id: log.id).update_all(action: "harmless")

        expect(described_class.new.anchor_to_l1!).to be_status_sent
        expect(Sentry).to have_received(:capture_message)
          .with(/організація #{organization.id}, рядки #{log.id} \(усього 1\)/,
                level: :error, fingerprint: [ "audit-chain", organization.id.to_s, "1", "0" ])
      end

      it "names the system chain by its own word, not by an empty organization" do
        allow(AuditLog).to receive(:broken_chains).and_return([ { organization_id: nil, rows: [ 5 ], rows_total: 1, lost_heads: 0 } ])

        described_class.new.anchor_to_l1!

        expect(Sentry).to have_received(:capture_message).with(/системний ланцюг, рядки 5/, hash_including(level: :error))
      end

      # Події з одного місця коду Sentry зводить за стеком, хоч би текст і різнився: другий розрив заходив би у старе,
      # вже заглушене повідомлення.
      it "opens a new Sentry issue for every new break" do
        fingerprints = []
        allow(Sentry).to receive(:capture_message) { |_text, fingerprint:, **| fingerprints << fingerprint }

        Array.new(2) { AuditLog.create!(user: user, organization: organization, action: "priv") }.each do |row|
          AuditLog.where(id: row.id).update_all(action: "harmless")
          described_class.new.send(:report_broken_audit_chains)
        end

        expect(fingerprints.size).to eq(2)
        expect(fingerprints.uniq).to eq(fingerprints)
      end

      it "speaks before the broadcast, so a failed one does not swallow the report" do
        log = AuditLog.create!(user: user, organization: organization, action: "priv")
        AuditLog.where(id: log.id).update_all(action: "harmless")
        allow(mock_client).to receive(:transact).and_raise(IOError, "вузол мовчить")

        expect { described_class.new.anchor_to_l1! }.to raise_error(StandardError)
        expect(Sentry).to have_received(:capture_message).with(/порвано/, hash_including(level: :error))
      end

      # Підроблену голову наступна печатка вже запечатала: звірка лише з останньою мовчала б від другого тижня.
      it "compares the journal with the heads of EVERY confirmed anchor, not only of the last one" do
        AuditLog.create!(user: user, organization: organization, action: "priv")
        sealed_with([ [ organization.id, "de" * 32 ] ], at: 15.days.ago)
        sealed_with(AuditLog.chain_heads, at: 8.days.ago)

        described_class.new.anchor_to_l1!

        expect(Sentry).to have_received(:capture_message)
          .with(/організація #{organization.id}, рядки — .* запечатаних голів, яких у журналі вже немає, — 1/, hash_including(level: :error))
      end

      # Голови лежать у тій самій базі, що й журнал. Хто переписав обидва, того видає корінь: він — у L1.
      it "does not take sealed heads on trust when their own anchor no longer adds up" do
        AuditLog.create!(user: user, organization: organization, action: "priv")
        anchor = sealed_with([ [ organization.id, "de" * 32 ] ], at: 8.days.ago)
        anchor.update_columns(subtree_roots: [ anchor.subtree_roots.first.merge("chain_heads" => AuditLog.chain_heads) ])

        described_class.new.anchor_to_l1!

        expect(Sentry).to have_received(:capture_message).with(/Якір ##{anchor.id} не збігається/, hash_including(level: :error)).once
      end

      it "does not take a head for sealed when its anchor never confirmed" do
        AuditLog.create!(user: user, organization: organization, action: "priv")
        create(:ethereum_anchor, :failed, anchored_at: 8.days.ago,
                                          subtree_roots: [ { "kind" => "aggregate", "root" => "ab" * 32, "chain_heads" => [ [ organization.id, "de" * 32 ] ] } ])

        described_class.new.anchor_to_l1!

        expect(Sentry).not_to have_received(:capture_message)
      end

      it "says nothing while the journal still holds the heads it was sealed with" do
        AuditLog.create!(user: user, organization: organization, action: "priv")
        sealed_with(AuditLog.chain_heads, at: 8.days.ago)

        described_class.new.anchor_to_l1!

        expect(Sentry).not_to have_received(:capture_message)
      end

      it "does not let its own failure cost the seal — and says it did not look" do
        allow(AuditLog).to receive(:broken_chains).and_raise(ActiveRecord::QueryCanceled)

        expect(described_class.new.anchor_to_l1!).to be_status_sent
        expect(Sentry).to have_received(:capture_message).with(/не звірено \(ActiveRecord::QueryCanceled\)/, level: :error)
      end

      it "stops when the connection that holds the run lock is gone" do
        allow(AuditLog).to receive(:broken_chains).and_raise(ActiveRecord::ConnectionFailed)

        expect { described_class.new.anchor_to_l1! }.to raise_error(ActiveRecord::ConnectionFailed)
        expect(mock_client).not_to have_received(:transact)
      end
    end

    context "with double-anchoring guard" do
      it "skips when a sent anchor exists within the last week" do
        sent_anchor = EthereumAnchor.create!(
          state_root: "c" * 64,
          subtree_roots: [ { "root" => "0" * 64 } ], window_to: Time.current,
          chain_hash: "existing_hash",
          anchored_at: 1.hour.ago,
          status: :sent,
          tx_hash: "0x#{"dd" * 32}"
        )

        allow(Rails.logger).to receive(:info).with(/In-flight anchor detected/)

        result = described_class.new.anchor_to_l1!

        expect(Rails.logger).to have_received(:info).with(/In-flight anchor detected/)
        expect(result).to eq(sent_anchor)
        expect(EthereumAnchor.count).to eq(1)
        # [ARCH.66 INFO-7] resume-гілка re-arm'ить поллер (recovery якщо enqueue загубився / поллер помер)
        expect(EthereumAnchorConfirmationWorker).to have_received(:perform_async).with(sent_anchor.id)
      end

      it "resumes a pending anchor instead of creating a new one" do
        pending_anchor = EthereumAnchor.create!(
          state_root: "d" * 64,
          subtree_roots: [ { "root" => "0" * 64 } ], window_to: Time.current,
          chain_hash: "pending_hash",
          anchored_at: 30.minutes.ago,
          status: :pending
        )

        expected_tx_hash = "0x#{"ee" * 32}"
        allow(mock_client).to receive(:transact).and_return(expected_tx_hash)

        result = described_class.new.anchor_to_l1!

        expect(result.id).to eq(pending_anchor.id)
        expect(result).to be_status_sent
        expect(result.tx_hash).to eq(expected_tx_hash)
        expect(EthereumAnchor.count).to eq(1)
      end

      # 🔴 [ARCH.66, 2026-12-24] Крон ходить рівно раз на тиждень, і вікно `in_flight` теж було рівно
      # тижнем: рядок понеділка 03:00:00 наступного понеділка о 03:00:01 уже випадав, поруч ставав
      # другий корінь, а транзакція першого могла лежати на L1 без сліду для оператора.
      it "resumes last Monday's :pending anchor even when this run starts a second later in the hour" do
        last_monday = travel_to((1.week + 1.second).ago) { create(:ethereum_anchor, nonce: 7) }
        allow(mock_client).to receive(:transact).and_return("0x#{"ab" * 32}")

        expect(described_class.new.anchor_to_l1!).to eq(last_monday)
        expect(EthereumAnchor.sole).to be_status_sent
      end

      # Дослано сьогодні, хоч створено тиждень тому: вік `:sent` рахують від трансляції, інакше
      # повторний прогін (ручний enqueue, джоб вмираючого контейнера) слав би другий корінь того ж дня.
      it "sends no second root when the run repeats after re-sending last Monday's row" do
        travel_to((1.week + 1.second).ago) { create(:ethereum_anchor, nonce: 7) }
        allow(mock_client).to receive(:transact) { "0x#{SecureRandom.hex(32)}" }

        2.times { described_class.new.anchor_to_l1! }

        expect(EthereumAnchor.sole).to be_status_sent
        expect(mock_client).to have_received(:transact).once
      end

      # 🔴 [ARCH.66, 2026-12-24] «`:pending` будь-якого віку» брало й рядки, які ніколи не
      # транслювались: після тижнів без ключа першою печаткою ліг би стан першого понеділка.
      it "seals the CURRENT state after weeks without a key, not the first Monday's" do
        allow(ENV).to receive(:fetch).with("ETHEREUM_ANCHOR_PRIVATE_KEY").and_raise(KeyError, "key not found")
        5.downto(1) do |weeks|
          travel_to(weeks.weeks.ago) { expect { described_class.new.anchor_to_l1! }.to raise_error(KeyError) }
        end
        allow(ENV).to receive(:fetch).with("ETHEREUM_ANCHOR_PRIVATE_KEY").and_return("0x" + "ab" * 32)
        allow(mock_client).to receive(:transact).and_return("0x#{"ab" * 32}")

        result = described_class.new.anchor_to_l1!

        expect(result).to be_status_sent
        expect(result.anchored_at).to be_within(1.minute).of(Time.current)
      end

      # Прогін стартує на 35 секунд РАНІШЕ в годині, ніж минулого понеділка: межа, рівна періоду
      # крона, тримала б тут `:sent` і пропустила б тиждень.
      it "ignores last Monday's :sent anchor whichever second this run starts at" do
        travel_to((1.week - 35.seconds).ago) do
          EthereumAnchor.create!(
            state_root: "e" * 64,
            subtree_roots: [ { "root" => "0" * 64 } ], window_to: Time.current,
            chain_hash: "old_hash",
            anchored_at: Time.current,
            status: :sent,
            tx_hash: "0x#{"ff" * 32}"
          )
        end

        allow(mock_client).to receive(:transact).and_return("0x#{"ab" * 32}")

        result = described_class.new.anchor_to_l1!

        expect(result.state_root).not_to eq("e" * 64)
        expect(EthereumAnchor.count).to eq(2)
      end

      it "ignores failed anchors and creates a new one" do
        EthereumAnchor.create!(
          state_root: "f" * 64,
          subtree_roots: [ { "root" => "0" * 64 } ], window_to: Time.current,
          chain_hash: "failed_hash",
          anchored_at: 1.hour.ago,
          status: :failed,
          error_message: "timeout"
        )

        allow(mock_client).to receive(:transact).and_return("0x#{"ab" * 32}")

        result = described_class.new.anchor_to_l1!

        expect(result.state_root).not_to eq("f" * 64)
        expect(result).to be_status_sent
        expect(EthereumAnchor.count).to eq(2)
      end
    end

    # [ARCH.66] Контракт приймає корінь не частіше ніж раз на 6 діб від ОСТАННЬОГО, а не від понеділка. Печатка, що
    # лягла пізно (газ, поповнення в середу, gas-bump оператора), робила наступний понеділок певним відкотом: газ і
    # тиждень без кореня, бо джоба на `:sent` уже зелена.
    context "when the previous seal landed late" do
      let(:monday) { Time.utc(2027, 2, 8, 3) }

      before { allow(mock_client).to receive(:transact).and_return("0x#{"ab" * 32}") }

      it "sends no root the contract would refuse — it comes back the moment the contract accepts one" do
        landed = Time.utc(2027, 2, 2, 4) # вівторок: до понеділка 03:00 — 5,96 доби
        allow(mock_client).to receive(:call).and_return(landed.to_i)

        travel_to(monday) { expect(described_class.new.anchor_to_l1!).to be_nil }

        expect(mock_client).not_to have_received(:transact)
        expect(EthereumAnchor.count).to eq(0)
        expect(Time.zone.at(EthereumAnchorWorker.jobs.sole["at"])).to be_between(landed + 6.days + 1.minute, landed + 6.days + 1.hour)
      end

      it "seals as usual once six days have passed" do
        allow(mock_client).to receive(:call).and_return((monday - 6.days - 1.minute).to_i)

        travel_to(monday) { expect(described_class.new.anchor_to_l1!).to be_status_sent }
        expect(EthereumAnchorWorker.jobs).to be_empty
      end

      # Повторний ручний запуск того ж понеділка: печатка цього тижня вже лягла. Поставлена на «+6 діб» спроба
      # печатала б у неділю, і розклад щотижня повз би на добу назад.
      it "leaves the next seal to the cron when this week's is already on chain" do
        allow(mock_client).to receive(:call).and_return((monday + 5.minutes).to_i)

        travel_to(monday + 7.hours) { expect(described_class.new.anchor_to_l1!).to be_nil }

        expect(mock_client).not_to have_received(:transact)
        expect(EthereumAnchorWorker.jobs).to be_empty
      end

      # Рядок минулого понеділка дотиснути не вдалось — його tx уже в блоці, і лягла вона щойно в середу.
      it "defers this week's root when last Monday's landed row turns out to be younger than six days" do
        travel_to(monday - 1.week) { create(:ethereum_anchor, nonce: 7) }
        allow(mock_client).to receive(:transact).and_raise(Eth::Client::RpcError.new("nonce too low"))
        allow(mock_client).to receive(:call).and_return((monday - 5.days).to_i)

        travel_to(monday) { described_class.new.anchor_to_l1! }

        expect(mock_client).to have_received(:transact).once
        expect(EthereumAnchor.sole).to be_status_manual_review
        expect(EthereumAnchorWorker.jobs.size).to eq(1)
      end

      # Порожня відповідь — коду за адресою немає. Нуль замість неї читався б «ще не якорились».
      it "refuses to write into an address that holds no contract" do
        allow(mock_client).to receive(:call).and_return(nil)

        expect { described_class.new.anchor_to_l1! }.to raise_error(/контракту немає/)
        expect(mock_client).not_to have_received(:transact)
        expect(EthereumAnchor.count).to eq(0)
      end
    end

    context "with the run lock (ARCH.66 — two runs at once)" do
      # Справжня ДРУГА сесія Postgres, не стаб: сесійний advisory-лок реентрантний усередині
      # своєї сесії, тож «інший прогін» грає лише окреме зʼєднання. Закриття зʼєднання знімає
      # його лок — саме на цьому стоїть і продова гарантія «мертвий власник лока не тримає».
      def other_session
        base = ActiveRecord::Base.connection_db_config.configuration_hash
        PG.connect({ host: base[:host], port: base[:port], user: base[:username],
                     password: base[:password], dbname: base[:database] }.compact)
      end

      # Лок знімаємо самі: по `close` Postgres віддає його, лише коли вийде бекенд, і наступний приклад заставав би його зайнятим.
      def leave(conn)
        conn&.exec("SELECT pg_advisory_unlock_all()")
        conn&.close
      end

      def run_lock_free_for_another_session?
        conn = other_session
        conn.exec("SELECT pg_try_advisory_lock(#{described_class::RUN_LOCK_KEY})").getvalue(0, 0) == "t"
      ensure
        leave(conn)
      end

      it "RAISES while another session holds the lock — no row, no RPC, and Sidekiq retries" do
        # Не `nil`: власником буває вмираючий прогін, чий джоб Sidekiq уже повернув у Redis, і
        # тихий вихід записав би тиждень без якоря як успіх.
        holder = other_session
        holder.exec("SELECT pg_advisory_lock(#{described_class::RUN_LOCK_KEY})")
        allow(mock_client).to receive(:transact)

        expect { described_class.new.anchor_to_l1! }.to raise_error(described_class::RunInProgress)
        expect(EthereumAnchor.count).to eq(0)
        expect(mock_client).not_to have_received(:get_balance)
        expect(mock_client).not_to have_received(:transact)
      ensure
        leave(holder)
      end

      context "when releasing the lock misbehaves" do
        let(:conn) { ActiveRecord::Base.connection }

        before do
          allow(conn).to receive(:select_value).and_call_original
          allow(mock_client).to receive(:transact).and_return("0x#{"ab" * 32}")
        end

        # Справжній лок цієї сесії знімаємо `execute` — його стаб не чіпає.
        after { conn.execute("SELECT pg_advisory_unlock_all()") }

        it "warns when unlock returns false (a reconnect swapped the session)" do
          allow(conn).to receive(:select_value).with(/pg_advisory_unlock/).and_return(false)
          allow(Rails.logger).to receive(:warn)

          expect(described_class.new.anchor_to_l1!).to be_status_sent
          expect(Rails.logger).to have_received(:warn).with(/повернув false/)
        end

        it "logs an unlock error instead of letting it replace the run's own outcome" do
          allow(conn).to receive(:select_value).with(/pg_advisory_unlock/).and_raise(ActiveRecord::StatementInvalid, "boom")
          allow(Rails.logger).to receive(:error)

          expect(described_class.new.anchor_to_l1!).to be_status_sent
          expect(Rails.logger).to have_received(:error).with(/Не вдалося зняти лок прогону: boom/)
        end
      end

      it "holds the lock through the broadcast, not just around the in_flight read" do
        free_mid_broadcast = nil
        allow(mock_client).to receive(:transact) do
          free_mid_broadcast = run_lock_free_for_another_session?
          "0x#{"ab" * 32}"
        end

        described_class.new.anchor_to_l1!

        expect(free_mid_broadcast).to be(false)
        expect(run_lock_free_for_another_session?).to be(true)
      end

      # Прозорий reconnect посеред прогону: запити йдуть далі іншою сесією, а лока вже немає — і мовчки.
      it "stops before the row and before the broadcast once the lock is gone" do
        allow(mock_client).to receive(:transact)
        allow(AuditLog).to receive(:broken_chains) do
          ActiveRecord::Base.connection.execute("SELECT pg_advisory_unlock(#{described_class::RUN_LOCK_KEY})")
          []
        end

        expect { described_class.new.anchor_to_l1! }.to raise_error(SessionAdvisoryLock::Lost)
        expect(EthereumAnchor.count).to eq(0)
        expect(mock_client).not_to have_received(:transact)
      end

      it "releases the lock when the run raises, so next week's run is not shut out" do
        allow(mock_client).to receive(:transact).and_raise(Net::ReadTimeout)

        expect { described_class.new.anchor_to_l1! }.to raise_error(/Ethereum L1 Timeout/)
        expect(run_lock_free_for_another_session?).to be(true)
      end
    end

    context "with nonce-persist (ARCH.66 F2a double-send guard)" do
      it "persists the broadcast nonce before sending and passes it explicitly to transact" do
        # Читається БАЗА посеред broadcast: nonce лише в памʼяті крах процесу забрав би з собою.
        nonce_in_db = nil
        allow(mock_client).to receive(:get_nonce).and_return(42)
        allow(mock_client).to receive(:transact) do
          nonce_in_db = EthereumAnchor.sole.nonce
          "0x#{"ab" * 32}"
        end

        result = described_class.new.anchor_to_l1!

        expect(nonce_in_db).to eq(42)
        expect(result.nonce).to eq(42)
        expect(mock_client).to have_received(:transact) do |_contract, _method, _root, **opts|
          expect(opts[:nonce]).to eq(42)
        end
      end

      it "reuses the persisted nonce on a pending resume instead of re-fetching (no N+1)" do
        # crash між transact() і update!(:sent): anchor лишився :pending з уже-персистованим nonce.
        pending_anchor = EthereumAnchor.create!(
          state_root: "a" * 64, subtree_roots: [ { "root" => "0" * 64 } ], window_to: Time.current, chain_hash: "resume_hash",
          anchored_at: 20.minutes.ago, status: :pending, nonce: 7
        )
        allow(mock_client).to receive(:transact).and_return("0x#{"cc" * 32}")

        result = described_class.new.anchor_to_l1!

        expect(result.id).to eq(pending_anchor.id)
        expect(result.nonce).to eq(7)
        expect(mock_client).not_to have_received(:get_nonce)
        expect(mock_client).to have_received(:transact) do |_contract, _method, _root, **opts|
          expect(opts[:nonce]).to eq(7)
        end
      end

      it "fetches a fresh nonce on resume when the crash landed before nonce was persisted" do
        # crash між create!(:pending) і persist nonce → tx НЕ полетів → безпечно фетчити свіжий.
        EthereumAnchor.create!(
          state_root: "b" * 64, subtree_roots: [ { "root" => "0" * 64 } ], window_to: Time.current, chain_hash: "no_nonce_hash",
          anchored_at: 15.minutes.ago, status: :pending, nonce: nil
        )
        allow(mock_client).to receive_messages(get_nonce: 99, transact: "0x#{"dd" * 32}")

        result = described_class.new.anchor_to_l1!

        expect(mock_client).to have_received(:get_nonce)
        expect(result.nonce).to eq(99)
        expect(EthereumAnchor.count).to eq(1) # resume-гілка перевикористала pending, не створила новий
      end

      # 🔴 [ARCH.66, 2026-12-24] Відповідь ноди загубилась, а газ тієї ж транзакції опустив баланс під
      # поріг: доти ретрай ставив такому рядку `:failed` без tx_hash — корінь на L1 лежав, у БД ні.
      { "below the threshold" => 9_500_000_000_000_000, "exactly zero" => 0 }.each do |label, balance|
        it "keeps a possibly broadcast row :pending when the retry finds the balance #{label}" do
          allow(mock_client).to receive(:get_balance).and_return(10_500_000_000_000_000, balance)
          allow(mock_client).to receive(:transact).and_raise(Net::ReadTimeout, "response lost")

          expect { described_class.new.anchor_to_l1! }.to raise_error(/Ethereum L1 Timeout/)
          expect { described_class.new.anchor_to_l1! }.to raise_error(/НИЖЧИЙ ЗА МІНІМУМ|НЕ ПРОВІЖИНЕНО/)

          anchor = EthereumAnchor.sole
          expect(anchor).to be_status_pending
          expect(anchor.nonce).to eq(42)
          expect(anchor.error_message).to include("TX may be in-flight")
        end
      end

      # Гарди підписанта: `nonce` уже в рядку, а підпису не було. Баланс 0.05 ETH — поріг 0.01
      # пройдено, резерв 0.09 (900 000 газу × 100 Gwei) — ні.
      context "when the signer refuses before signing" do
        before do
          allow(mock_client).to receive(:is_a?) { |klass| klass == Eth::Client }
          allow(mock_client).to receive_messages(max_fee_per_gas: 100 * (10**9), get_balance: 50_000_000_000_000_000)
          allow(mock_client).to receive(:transact)
        end

        # 🔴 [ARCH.66, 2026-12-24] Доти рядок із `nonce` читався «міг полетіти» й лишався
        # `:pending`: після поповнення першою печаткою ліг би стан найпершого понеділка.
        { "the gas reserve" => [ 100 * (10**9), Web3::KeySigner::InsufficientGasReserve, "insufficient funds" ],
          "a zero fee cap" => [ 0, Web3::KeySigner::NonPositiveFeeCap, "ETHEREUM_MAX_FEE_GWEI" ] }
          .each do |label, (max_fee, refusal, reason)|
          it "fails the row it has just given a nonce — nothing was broadcast (#{label})" do
            allow(mock_client).to receive(:max_fee_per_gas).and_return(max_fee)

            expect { described_class.new.anchor_to_l1! }.to raise_error(refusal)

            expect(EthereumAnchor.sole).to be_status_failed
            expect(EthereumAnchor.sole.error_message).to include(reason)
            expect(mock_client).not_to have_received(:transact)
          end
        end

        it "keeps a row whose nonce predates this run :pending — its tx may have landed" do
          create(:ethereum_anchor, nonce: 7)

          expect { described_class.new.anchor_to_l1! }.to raise_error(Web3::KeySigner::InsufficientGasReserve)

          expect(EthereumAnchor.sole).to be_status_pending
        end
      end
    end

    # Справжній гем замість дубля: підставлено лише відповіді вузла, тож клас і текст відмови — ті, що приходять у проді.
    # Тексти — з geth (`core/error.go`, `core/txpool/errors.go`) і anvil.
    context "when the node refuses the very first send of a fresh row" do
      let(:frames) { [] }
      let(:node) { { refusal: nil, sealed_at: 0 } } # чим вузол відповідає на кадр (nil — прийняв) і коли контракт узяв корінь

      before do
        allow(Eth::Key).to receive(:new).and_call_original
        allow(Eth::Contract).to receive(:from_abi).and_call_original
        allow(Eth::Client).to receive(:create) do |url|
          Eth::Client::Http.new(url).tap do |client|
            allow(client).to receive(:send_request) { |payload| JSON.generate(node_reply(JSON.parse(payload))) }
          end
        end
      end

      def node_reply(request)
        case request["method"]
        when "eth_call" then { "result" => "0x#{node[:sealed_at].to_i.to_s(16).rjust(64, "0")}" } # lastAnchorTime
        when "eth_getBalance" then { "result" => "0x#{(10**18).to_s(16)}" }
        when "eth_getTransactionCount" then { "result" => "0x2a" }
        when "eth_chainId" then { "result" => "0xaa36a7" }
        when "eth_sendRawTransaction"
          frames << request["params"].first
          node[:refusal] ? { "error" => { "code" => -32_000, "message" => node[:refusal] } } : { "result" => "0x#{"ab" * 32}" }
        end
      end

      # Стелю fee опустили нижче за чайову: вузол відмовляє щопонеділка, а рядок із `nonce` читався «міг полетіти» — і
      # після ремонту на L1 лягав би корінь найпершого понеділка.
      it "seals the CURRENT state after weeks of refusals, not the first Monday's" do
        node[:refusal] = "max priority fee per gas higher than max fee per gas"
        3.downto(1) do |weeks|
          travel_to(weeks.weeks.ago) { expect { described_class.new.anchor_to_l1! }.to raise_error(/Ethereum L1 RPC Error/) }
        end
        node[:refusal] = nil

        result = described_class.new.anchor_to_l1!

        expect(result).to be_status_sent
        expect(result.anchored_at).to be_within(1.minute).of(Time.current)
      end

      [
        "max priority fee per gas higher than max fee per gas",
        "max fee per gas less than block base fee",
        "transaction gas price below minimum: gas tip cap 0, minimum needed 1",
        "transaction underpriced",
        "insufficient funds for gas * price + value: balance 1, tx cost 2, overshot 1",
        "nonce too low: next nonce 43, tx nonce 42",
        "replacement transaction underpriced"
      ].each do |refusal|
        it "fails the row with the node's own reason and lets the retry start afresh («#{refusal}»)" do
          node[:refusal] = refusal

          expect { described_class.new.anchor_to_l1! }.to raise_error(/Ethereum L1 RPC Error/)
          expect(EthereumAnchor.sole).to be_status_failed
          expect(EthereumAnchor.sole.error_message).to include(refusal, "nonce 42")

          node[:refusal] = nil
          travel_to(1.minute.from_now) { expect(described_class.new.anchor_to_l1!).to be_status_sent }
        end
      end

      # Так скінчився б паралельний прогін на тому самому nonce, якби не лок: тиждень лишається за тим, хто встиг.
      it "leaves the week to the row that took the nonce first" do
        node[:refusal] = "replacement transaction underpriced"
        expect { described_class.new.anchor_to_l1! }.to raise_error(/Ethereum L1 RPC Error/)
        loser = EthereumAnchor.sole
        winner = create(:ethereum_anchor, :sent, nonce: 42)

        expect(described_class.new.anchor_to_l1!).to eq(winner)
        expect(loser.reload).to be_status_failed
        expect(frames.size).to eq(1)
      end

      # Шлюз переслав кадр двічі, і перша відправка вже в блоці: «nonce too low» — про нашу ж tx. Другого кореня ретрай не
      # шле, а рядок посилає читача на контракт. Довга відповідь шлюзу кореня з рядка не витісняє.
      it "sends whoever reads the failed row to the contract, because a refusal may be about our own landed frame" do
        node[:refusal] = "nonce too low: next nonce 43, tx nonce 42 #{"x" * 400}"
        expect { described_class.new.anchor_to_l1! }.to raise_error(/Ethereum L1 RPC Error/)
        row = EthereumAnchor.sole
        expect(row.error_message).to include("nonce too low", "rootTimestamps(0x#{row.state_root})")

        node[:sealed_at] = Time.current
        expect(described_class.new.anchor_to_l1!).to be_nil
        expect(frames.size).to eq(1)
      end

      # «Уже відомо» — про САМЕ ЦЕЙ кадр: корінь щойно народжений, іншої такої tx не існує. Він у мемпулі.
      [ "already known", "transaction already imported" ].each do |answer|
        it "does not fail a frame the node already holds («#{answer}»)" do
          node[:refusal] = answer

          expect(described_class.new.anchor_to_l1!).to be_status_manual_review
        end
      end

      # Невідома відповідь — не доказ відмови: шлюз, що вже переслав кадр, відповідає так само.
      it "keeps the row :pending on an answer nobody has classified" do
        node[:refusal] = "upstream request timeout"

        expect { described_class.new.anchor_to_l1! }.to raise_error(/Ethereum L1 RPC Error/)
        expect(EthereumAnchor.sole).to be_status_pending
      end

      # `"900k".to_i` = 900: гем відмовляє, ще не зібравши кадру.
      it "fails the row when the gem refuses to build the transaction — no frame ever left" do
        allow(ENV).to receive(:fetch).with("ETHEREUM_GAS_LIMIT", anything).and_return("900k")

        expect { described_class.new.anchor_to_l1! }.to raise_error(Eth::Tx::ParameterError)
        expect(frames).to be_empty
        expect(EthereumAnchor.sole).to be_status_failed
        expect(EthereumAnchor.sole.error_message).to include("Invalid gas limit 900")
      end
    end

    context "when a resume re-broadcast is rejected — nonce already landed → escalate (ARCH.66 companion)" do
      let(:pending_resume) do
        # F2a: crash між broadcast і update!(:sent) лишив :pending з персистованим nonce; на resume
        # перший tx уже досяг мережі → same-nonce re-broadcast відхиляється нодою (RpcError < IOError).
        EthereumAnchor.create!(
          state_root: "a" * 64, subtree_roots: [ { "root" => "0" * 64 } ], window_to: Time.current, chain_hash: "ambiguous_hash",
          anchored_at: 20.minutes.ago, status: :pending, nonce: 7
        )
      end

      it "escalates a pending resume to :manual_review on 'nonce too low' (tx already mined)" do
        pending_resume
        allow(mock_client).to receive(:transact).and_raise(Eth::Client::RpcError.new("nonce too low"))

        result = described_class.new.anchor_to_l1!

        expect(result.id).to eq(pending_resume.id)
        expect(result.reload).to be_status_manual_review
        expect(result.error_message).to include("nonce 7")
        # людина звіряє КОРІНЬ, а не лише адресу+nonce: під nonce може лежати чужий запис ключа
        expect(result.error_message).to include("0x#{"a" * 64}")
        expect(result.tx_hash).to be_nil
      end

      it "keeps the expected root inside the 450-char error_message even with a long node error" do
        pending_resume
        long = "nonce too low: #{"x" * 400}"
        allow(mock_client).to receive(:transact).and_raise(Eth::Client::RpcError.new(long))

        message = described_class.new.anchor_to_l1!.reload.error_message

        expect(message).to include("0x#{"a" * 64}")
        expect(message).to include("вписати tx_hash")
      end

      it "escalates on 'already known' (tx still in mempool)" do
        pending_resume
        allow(mock_client).to receive(:transact).and_raise(Eth::Client::RpcError.new("already known"))

        expect(described_class.new.anchor_to_l1!.reload).to be_status_manual_review
      end

      # 🔴 [ARCH.66, 2026-12-24] Доти прогін на цьому й закінчувався: джоба зелена, а тиждень без
      # кореня. Стара транзакція лягла тиждень тому, тож контракт уже прийме новий.
      it "escalates last Monday's landed row and seals THIS week in the same run" do
        last_monday = travel_to((1.week + 1.second).ago) { create(:ethereum_anchor, nonce: 7) }
        allow(mock_client).to receive(:get_nonce).and_return(8)
        allow(mock_client).to receive(:transact) do |*_args, nonce:, **_opts|
          raise Eth::Client::RpcError, "nonce too low: next nonce 8, tx nonce 7" if nonce == 7

          "0x#{"ab" * 32}"
        end

        result = described_class.new.anchor_to_l1!

        expect(last_monday.reload).to be_status_manual_review
        expect(result).to be_status_sent
        expect(result.nonce).to eq(8)
        expect(result.anchored_at).to be_within(1.minute).of(Time.current)
      end

      # Стара ще в мемпулі: новий корінь ліг би одразу за нею й відкотився — `MIN_ANCHOR_INTERVAL`
      # рахує від неї (виміряно на anvil: старий `status 1`, новий `status 0`).
      [ "already known", "already imported", "replacement transaction underpriced" ].each do |answer|
        it "sends no new root while last Monday's tx still waits in the mempool («#{answer}»)" do
          last_monday = travel_to((1.week + 1.second).ago) { create(:ethereum_anchor, nonce: 7) }
          allow(mock_client).to receive(:transact).and_raise(Eth::Client::RpcError.new(answer))

          expect(described_class.new.anchor_to_l1!).to eq(last_monday)
          expect(EthereumAnchor.sole).to be_status_manual_review
        end
      end

      it "re-raises a NON-ambiguous RpcError (fresh insufficient-funds) without escalating" do
        pending_resume
        allow(mock_client).to receive(:transact).and_raise(Eth::Client::RpcError.new("insufficient funds for gas"))

        expect { described_class.new.anchor_to_l1! }.to raise_error(/Ethereum L1 RPC Error/)
        expect(pending_resume.reload).to be_status_pending # доля справді невідома → НЕ escalate
      end
    end
  end
end
