# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe "Blockchain minting pipeline" do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:tree_family) { create(:tree_family) }
  let!(:tree) { create(:tree, cluster: cluster, tree_family: tree_family) }
  # [KYC.1] Власна адреса + approved: гейт = статус бенефіціара адреси
  # (без власної адреси правив би org-статус — kyc_approved_for_minting?).
  let!(:wallet) do
    (tree.wallet || create(:wallet, tree: tree)).tap do |w|
      w.update_columns(crypto_public_address: "0x" + "b" * 40, hadron_kyc_status: "approved")
    end
  end
  let(:naas_contract) { create(:naas_contract, organization: organization, cluster: cluster) }

  before do
    ENV["ALCHEMY_POLYGON_RPC_URL"] ||= "https://polygon-rpc.example.com"
    ENV["ORACLE_MINTER_PRIVATE_KEY"] ||= "0x" + "a" * 64
    ENV["CARBON_COIN_CONTRACT_ADDRESS"] ||= "0x" + "0" * 40
    ENV["FOREST_COIN_CONTRACT_ADDRESS"] ||= "0x" + "1" * 40
    ENV["DAO_TREASURY_ADDRESS"] ||= "0x" + "2" * 40

    unless defined?(Kredis)
      kredis_mod = Module.new do
        def self.lock(*, **, &block)
          block&.call
        end
      end
      stub_const("Kredis", kredis_mod)
    end
    allow(Kredis).to receive(:lock).and_yield

    silence_broadcasts!(:wallet_balance)
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    allow(Turbo::StreamsChannel).to receive(:broadcast_prepend_to)
    allow(ActionCable.server).to receive(:broadcast)
  end

  # ---------------------------------------------------------------------------
  # BlockchainMintingService
  # ---------------------------------------------------------------------------
  describe "BlockchainMintingService" do
    let!(:tx) do
      create(:blockchain_transaction,
             wallet: wallet,
             status: :pending,
             amount: 1.0,
             token_type: :carbon_coin,
             to_address: organization.crypto_public_address)
    end

    let(:mock_client) { instance_double(Eth::Client) }
    let(:mock_key) { instance_double(Eth::Key, address: "0xOracle") }

    before do
      allow(Eth::Client).to receive(:create).and_return(mock_client)
      allow(Eth::Key).to receive(:new).and_return(mock_key)
      allow(mock_client).to receive_messages(get_balance: 1 * 10**18, transact: "0xfake_tx_hash")
      allow(mock_client).to receive(:call).and_return(0)
      allow(Eth::Contract).to receive(:from_abi).and_return(instance_double(Eth::Contract))
      allow(BlockchainConfirmationWorker).to receive(:perform_in)
      Rails.cache.delete(BlockchainMintingService::TREASURY_BALANCE_CACHE_KEY)
    end

    it "mints a single carbon coin transaction" do
      BlockchainMintingService.call(tx.id)

      tx.reload
      expect(tx.status).to eq("sent")
      expect(tx.tx_hash).to eq("0xfake_tx_hash")
    end

    it "processes batch minting for multiple transactions" do
      tx2 = create(:blockchain_transaction,
                   wallet: wallet, status: :pending, amount: 2.0,
                   token_type: :carbon_coin, to_address: organization.crypto_public_address)

      BlockchainMintingService.call_batch([ tx.id, tx2.id ])

      reloaded = BlockchainTransaction.where(id: [ tx.id, tx2.id ]).index_by(&:id)
      expect(reloaded[tx.id].status).to eq("sent")
      expect(reloaded[tx2.id].status).to eq("sent")
      expect(reloaded[tx.id].tx_hash).to eq(reloaded[tx2.id].tx_hash)
    end

    it "skips already confirmed transactions" do
      tx.update!(status: :confirmed)

      expect { BlockchainMintingService.call(tx.id) }.not_to raise_error
      tx.reload
      expect(tx.status).to eq("confirmed")
    end

    it "marks transactions as failed on a pre-broadcast error (revert)" do
      allow(mock_client).to receive(:transact).and_raise(StandardError, "execution reverted: RPC")

      expect { BlockchainMintingService.call(tx.id) }.to raise_error(StandardError)
      tx.reload
      expect(tx.status).to eq("failed")
    end

    it "escalates to manual_review on an ambiguous broadcast error (P0-1 double-mint guard)" do
      allow(mock_client).to receive(:transact).and_raise(Net::ReadTimeout, "reset after broadcast")

      expect { BlockchainMintingService.call(tx.id) }.not_to raise_error
      expect(tx.reload.status).to eq("manual_review")
    end

    it "розрізняє НЕ ПРОВІЖИНЕНО (нуль) від вичерпання" do
      # ⛔ [2026-09-05] Пін тримає РОЗРІЗНЕННЯ, не факт помилки: нуль означає
      # «не провіжинено» (стан налаштування), а не «вичерпано». Доти обидві гілки
      # давали текст «критично НИЗЬКИЙ», тобто алерт посилав шукати витік, якого
      # немає — виміряно on-chain: `nonce = 0`, з адреси не йшло нічого.
      allow(mock_client).to receive(:get_balance).and_return(0)
      expect { BlockchainMintingService.call(tx.id) }
        .to raise_error(RuntimeError, /НЕ ПРОВІЖИНЕНО/)
    end

    # [DOC-T.89, ⚖️ 2026-08-26] Перевернуто разом із присудом: SFC-мінт заблоковано до
    # активації governance (SEC.1). ⚠️ Підстава ПЕРЕМІРЯНА: quorum рахується від immutable
    # `QUORUM_BASE` = SFC `MAX_SUPPLY` (той самий DOC-T.89), тож «перші 10k = 100% голосів»
    # спростовано; вціліла вужча небезпека — `proposalThreshold` = абсолютні `10_000e18`,
    # тобто перші 10k дають ОДНООСІБНЕ ПРАВО ПОДАВАТИ пропозиції.
    it "НЕ мінтить forest_coin до активації governance" do
      tx.update!(token_type: :forest_coin)
      allow(ENV).to receive(:fetch).and_call_original
      allow(ENV).to receive(:fetch).with("FOREST_COIN_CONTRACT_ADDRESS").and_return("0xForestCoin")

      BlockchainMintingService.call(tx.id)

      expect(tx.reload.status).to eq("pending")
    end

    it "schedules confirmation worker after successful send" do
      BlockchainMintingService.call(tx.id)

      expect(BlockchainConfirmationWorker).to have_received(:perform_in).with(30.seconds, "0xfake_tx_hash", kind_of(String))
    end
  end

  # ---------------------------------------------------------------------------
  # MintCarbonCoinWorker
  # ---------------------------------------------------------------------------
  describe "MintCarbonCoinWorker" do
    let!(:pending_tx) do
      create(:blockchain_transaction,
             wallet: wallet, status: :pending, amount: 5.0,
             token_type: :carbon_coin, to_address: organization.crypto_public_address)
    end

    let!(:telemetry_log) do
      create(:telemetry_log, :verified_telemetry, tree: tree)
    end

    before do
      allow(BlockchainMintingService).to receive(:call_batch)
    end

    it "processes pending transactions via telemetry_log (oracle-driven flow)" do
      MintCarbonCoinWorker.new.perform(telemetry_log.id_value, telemetry_log.created_at.iso8601(6))

      expect(BlockchainMintingService).to have_received(:call_batch)
        .with([ pending_tx.id ], telemetry_log: telemetry_log, created_at_span: all(be_a(Time)).and(be_present))
    end

    it "auto-discovers pending transactions when no IDs given" do
      MintCarbonCoinWorker.new.perform

      expect(BlockchainMintingService).to have_received(:call_batch)
        .with(array_including(pending_tx.id), created_at_span: all(be_a(Time)).and(be_present))
    end

    it "skips when no pending transactions exist" do
      pending_tx.update!(status: :confirmed)
      MintCarbonCoinWorker.new.perform

      expect(BlockchainMintingService).not_to have_received(:call_batch)
    end

    it "re-raises on RPC error so Sidekiq retries (auto-discovery; statuses untouched — ARCH.62)" do
      allow(BlockchainMintingService).to receive(:call_batch).and_raise(StandardError, "RPC timeout")

      expect {
        MintCarbonCoinWorker.new.perform
      }.to raise_error(StandardError)
    end
  end

  # ---------------------------------------------------------------------------
  # BlockchainConfirmationWorker
  # ---------------------------------------------------------------------------
  describe "BlockchainConfirmationWorker" do
    let(:tx_hash) { "0xconfirmable" }
    let!(:bc_tx) do
      create(:blockchain_transaction,
             wallet: wallet, status: :sent, tx_hash: tx_hash,
             to_address: organization.crypto_public_address)
    end
    let(:mock_client) { instance_double(Eth::Client) }

    before do
      allow(Web3::RpcConnectionPool).to receive(:client_for).with("ALCHEMY_POLYGON_RPC_URL").and_return(mock_client)
    end

    it "confirms transaction when receipt shows success" do
      allow(mock_client).to receive(:eth_get_transaction_receipt)
        .and_return({ "result" => { "status" => "0x1" } })

      BlockchainConfirmationWorker.new.perform(tx_hash)
      bc_tx.reload
      expect(bc_tx.status).to eq("confirmed")
    end

    it "fails transaction when receipt shows revert" do
      allow(mock_client).to receive(:eth_get_transaction_receipt)
        .and_return({ "result" => { "status" => "0x0" } })

      BlockchainConfirmationWorker.new.perform(tx_hash)
      bc_tx.reload
      expect(bc_tx.status).to eq("failed")
    end

    it "retries when no receipt yet (mempool pending)" do
      allow(mock_client).to receive(:eth_get_transaction_receipt).and_return(nil)

      expect {
        BlockchainConfirmationWorker.new.perform(tx_hash)
      }.to raise_error(RuntimeError, /Очікування підтвердження/)
    end

    it "ignores unknown tx hashes gracefully" do
      allow(mock_client).to receive(:eth_get_transaction_receipt)
        .and_return({ "result" => { "status" => "0x1" } })

      expect {
        BlockchainConfirmationWorker.new.perform("0xunknown_hash")
      }.not_to raise_error
    end
  end

  # ---------------------------------------------------------------------------
  # End-to-end Trustless Minting Flow
  # ---------------------------------------------------------------------------
  describe "End-to-end trustless minting flow" do
    let(:mock_client) { instance_double(Eth::Client) }
    let(:mock_key) { instance_double(Eth::Key, address: "0xOracle") }

    before do
      allow(Eth::Client).to receive(:create).and_return(mock_client)
      allow(Eth::Key).to receive(:new).and_return(mock_key)
      # [DOC-T.89] `:call` стабиться, бо архів-групування питає тепер ОБИДВІ половини
      # податкової умови через One-Home `taxing?`, а стан пулу — це `balanceOf` eth_call.
      # Доти сюди доходили лише одиночні мінти, тож `build_batch_arrays` не викликався
      # і читання балансу на цьому шляху не було. `MockExpectationError < Exception`, а
      # не `StandardError`, тож fail-open-`rescue` в `insurance_pool_requires_funding?`
      # його НЕ ковтає — без цього рядка приклад падав би гучно, а не деградував тихо.
      allow(mock_client).to receive_messages(get_balance: 1 * 10**18, transact: "0xtrustless_tx", call: 0)
      allow(Eth::Contract).to receive(:from_abi).and_return(instance_double(Eth::Contract))
      allow(BlockchainConfirmationWorker).to receive(:perform_in)
    end

    it "mints only when both IoTeX and Chainlink verifications pass" do
      # 1. Створюємо pending транзакцію (як від TokenomicsEvaluatorWorker)
      pending_tx = create(:blockchain_transaction,
        wallet: wallet, status: :pending, amount: 1.0,
        token_type: :carbon_coin, to_address: organization.crypto_public_address,
        locked_points: 10_000)

      # 2. Створюємо верифіковану телеметрію (як після IoTeX + Chainlink)
      telemetry_log = create(:telemetry_log, :verified_telemetry, tree: tree)

      # 3. Виконуємо мінтинг через trustless flow
      BlockchainMintingService.call(pending_tx.id, telemetry_log: telemetry_log)

      pending_tx.reload
      expect(pending_tx.status).to eq("sent")
      expect(pending_tx.tx_hash).to eq("0xtrustless_tx")
      # Перевіряємо аудит-зв'язок з децентралізованими доказами
      expect(pending_tx.chainlink_request_id).to eq(telemetry_log.chainlink_request_id)
      expect(pending_tx.zk_proof_ref).to eq(telemetry_log.zk_proof_ref)
    end

    it "rejects minting when IoTeX verification is missing" do
      pending_tx = create(:blockchain_transaction,
        wallet: wallet, status: :pending, amount: 1.0,
        token_type: :carbon_coin, to_address: organization.crypto_public_address)

      unverified_log = create(:telemetry_log, tree: tree,
        verified_by_iotex: false, oracle_status: "fulfilled")

      expect {
        BlockchainMintingService.call(pending_tx.id, telemetry_log: unverified_log)
      }.to raise_error(RuntimeError, /Data not verified by IoTeX/)

      pending_tx.reload
      expect(pending_tx.status).not_to eq("sent")
    end

    it "rejects minting when Chainlink Oracle consensus is missing" do
      pending_tx = create(:blockchain_transaction,
        wallet: wallet, status: :pending, amount: 1.0,
        token_type: :carbon_coin, to_address: organization.crypto_public_address)

      dispatched_log = create(:telemetry_log, tree: tree,
        verified_by_iotex: true, oracle_status: "dispatched")

      expect {
        BlockchainMintingService.call(pending_tx.id, telemetry_log: dispatched_log)
      }.to raise_error(RuntimeError, /Chainlink Oracle consensus not fulfilled/)
    end

    it "allows minting without telemetry_log (legacy batch flow)" do
      # TokenomicsEvaluatorWorker не передає telemetry_log —
      # guard clauses не активуються, мінтинг працює як раніше.
      pending_tx = create(:blockchain_transaction,
        wallet: wallet, status: :pending, amount: 1.0,
        token_type: :carbon_coin, to_address: organization.crypto_public_address)

      BlockchainMintingService.call(pending_tx.id)

      pending_tx.reload
      expect(pending_tx.status).to eq("sent")
      expect(pending_tx.chainlink_request_id).to be_nil
      expect(pending_tx.zk_proof_ref).to be_nil
    end

    it "correctly releases locked_balance on retries_exhausted rollback" do
      # Створюємо стан після lock_and_mint!: balance=20000, locked_balance=10000
      wallet.update!(balance: 20_000, locked_balance: 10_000)

      pending_tx = create(:blockchain_transaction,
        wallet: wallet, status: :pending, amount: 1.0,
        token_type: :carbon_coin, to_address: organization.crypto_public_address,
        locked_points: 10_000, tx_hash: nil)

      telemetry_log = create(:telemetry_log, :verified_telemetry, tree: tree)

      job = {
        "args" => [ telemetry_log.id_value, telemetry_log.created_at.iso8601(6) ],
        "error_message" => "All 5 retries exhausted"
      }

      MintCarbonCoinWorker.sidekiq_retries_exhausted_block.call(job, StandardError.new)

      wallet.reload
      pending_tx.reload

      # Balance НЕ змінюється — lock_and_mint! не змінює balance
      expect(wallet.balance).to eq(20_000)
      # locked_balance повертається до 0 — блокування знято
      expect(wallet.locked_balance).to eq(0)
      expect(wallet.available_balance).to eq(20_000)
      expect(pending_tx.status).to eq("failed")
    end
  end
end
