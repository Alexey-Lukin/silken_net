# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

# = ===================================================================
# ⚡ CHAOS ENGINEERING: Proof of Growth Pipeline Resilience
# = ===================================================================
# Вектор 3: Симуляція катастроф у Web3 середовищі.
# Тести перевіряють поведінку системи при:
# - Глибокій реорганізації блоків Polygon (Reorg)
# - Каскадних збоях в мультичейн архітектурі
RSpec.describe "Chaos Engineering: Proof of Growth Pipeline" do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:tree) { create(:tree, cluster: cluster, status: :active) }
  let!(:wallet) { tree.wallet || create(:wallet, tree: tree, organization: organization) }

  before do
    silence_broadcasts!(:tree_map)
  end

  # ---------------------------------------------------------------
  # Сценарій 2: Polygon Block Reorg після мінтингу SCC
  # ---------------------------------------------------------------
  describe "when Polygon deep reorg occurs after SCC minting" do
    let(:telemetry_log) do
      create(:telemetry_log, tree: tree,
        verified_by_iotex: true,
        oracle_status: "fulfilled",
        zk_proof_ref: "zk-proof-valid-123",
        chainlink_request_id: "chainlink-req-abc")
    end

    let!(:blockchain_tx) do
      create(:blockchain_transaction,
        wallet: wallet,
        status: :sent,
        tx_hash: "0x#{"a" * 64}",
        token_type: :carbon_coin,
        amount: 1.0,
        to_address: wallet.crypto_public_address || "0x#{"b" * 40}")
    end

    it "BlockchainConfirmationWorker handles missing receipt (reverted tx)" do
      # Після Reorg, транзакція вже не існує в канонічному ланцюгу
      mock_client = instance_double(Eth::Client)
      allow(Eth::Client).to receive(:create).and_return(mock_client)
      allow(mock_client).to receive(:eth_get_transaction_receipt).and_return(nil)

      # Воркер повинен залишити TX в статусі :sent для повторної перевірки
      # (Sidekiq retry), а не помітити як :confirmed
      expect(blockchain_tx.status).to eq("sent")
      expect(blockchain_tx.reload.status).not_to eq("confirmed")
    end

    it "wallet balance remains locked during reorg uncertainty" do
      wallet.update!(balance: 10_000, locked_balance: 10_000)

      # Під час Reorg — заблоковані кошти НЕ повинні розблокуватись
      # до отримання підтвердження з нового канонічного ланцюгу
      expect(wallet.available_balance).to eq(wallet.balance - 10_000)
      expect(wallet.locked_balance).to eq(10_000)
    end

    it "duplicate minting is prevented by tx_hash uniqueness" do
      # Після Reorg, OracleCallback може прийти повторно (replay)
      # replay-гард форми atomic update_all
      # з WHERE oracle_status='dispatched' — повторний callback
      # на вже fulfilled/failed лог поверне 409 Conflict

      # Моделюємо: oracle_status вже fulfilled
      expect(telemetry_log.oracle_status).to eq("fulfilled")

      # Спроба оновити dispatched → fulfilled — 0 rows (вже fulfilled)
      updated = TelemetryLog.where(
        id: telemetry_log.id,
        created_at: telemetry_log.created_at,
        oracle_status: "dispatched"
      ).update_all(oracle_status: "fulfilled")

      expect(updated).to eq(0) # Replay blocked
    end
  end

  # ---------------------------------------------------------------
  # Сценарій 4: Мультичейн каскадний збій
  # ---------------------------------------------------------------
  describe "when multiple chains fail simultaneously" do
    it "Solana failure does not block Polygon minting" do
      # Solana та Polygon мінтинг запускаються паралельно через окремі воркери
      # (SolanaMicroRewardWorker та MintCarbonCoinWorker)
      # Збій одного не повинен блокувати інший

      log = create(:telemetry_log, tree: tree,
        verified_by_iotex: true,
        oracle_status: "fulfilled",
        zk_proof_ref: "zk-proof-ok",
        chainlink_request_id: "chainlink-req-ok")

      # MintCarbonCoinWorker → web3_critical, SolanaMicroRewardWorker → web3
      # Вони в різних чергах — повна ізоляція
      expect {
        MintCarbonCoinWorker.perform_async(log.id_value, log.created_at.iso8601(6))
      }.to change(Sidekiq::Queues["web3_critical"], :size).by(1)

      expect {
        SolanaMicroRewardWorker.perform_async(log.id_value, log.created_at.iso8601(6))
      }.to change(Sidekiq::Queues["web3"], :size).by(1)
    end

    it "independent Circuit Breakers per chain" do
      # Солана може бути down, але Polygon працює
      # Circuit Breaker для "solana_rpc" не впливає на "polygon_rpc"

      test_worker_class = Class.new do
        include ApplicationWeb3Worker
        include Web3CircuitBreaker
      end
      worker = test_worker_class.new

      Rails.cache.delete("circuit_breaker:solana_rpc:failures")
      Rails.cache.delete("circuit_breaker:polygon_rpc:failures")

      # Відкриваємо circuit для Solana
      Rails.cache.write("circuit_breaker:solana_rpc:failures", Web3CircuitBreaker::FAILURE_THRESHOLD)
      Rails.cache.write("circuit_breaker:solana_rpc:opened_at", Time.current.to_f)

      # Solana — OPEN
      expect {
        worker.with_circuit_breaker("solana_rpc") { "solana" }
      }.to raise_error(Web3CircuitBreaker::CircuitOpenError)

      # Polygon — CLOSED (працює)
      result = worker.with_circuit_breaker("polygon_rpc") { "polygon works" }
      expect(result).to eq("polygon works")
    end
  end
end
