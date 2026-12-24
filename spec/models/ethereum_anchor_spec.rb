# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"

RSpec.describe EthereumAnchor, type: :model do
  subject(:anchor) do
    described_class.new(
      state_root: "a" * 64,
      chain_hash: "abc123",
      anchored_at: Time.current,
      window_to: 5.minutes.ago,
      subtree_roots: [ { "kind" => "aggregate", "root" => "c" * 64, "chain_heads" => [] } ]
    )
  end

  describe "validations" do
    it "is valid with correct attributes" do
      expect(anchor).to be_valid
    end

    it "requires state_root" do
      anchor.state_root = nil
      expect(anchor).not_to be_valid
      expect(anchor.errors[:state_root]).to include("can't be blank")
    end

    it "requires state_root to be 64-char hex" do
      anchor.state_root = "invalid"
      expect(anchor).not_to be_valid
      expect(anchor.errors[:state_root]).to include("must be a 64-char hex SHA-256")
    end

    it "requires chain_hash" do
      anchor.chain_hash = nil
      expect(anchor).not_to be_valid
    end

    it "requires anchored_at" do
      anchor.anchored_at = nil
      expect(anchor).not_to be_valid
    end

    it "validates state_root uniqueness" do
      anchor.save!
      duplicate = described_class.new(
        state_root: anchor.state_root,
        chain_hash: "def456",
        anchored_at: Time.current
      )
      expect(duplicate).not_to be_valid
      expect(duplicate.errors[:state_root]).to include("has already been taken")
    end

    it "validates tx_hash format when present" do
      anchor.tx_hash = "invalid_hash"
      expect(anchor).not_to be_valid
      expect(anchor.errors[:tx_hash]).to include("must be a valid Ethereum tx hash")
    end

    it "accepts valid tx_hash format" do
      anchor.tx_hash = "0x#{"ab" * 32}"
      expect(anchor).to be_valid
    end

    it "requires tx_hash for sent status" do
      anchor.status = :sent
      anchor.tx_hash = nil
      expect(anchor).not_to be_valid
      expect(anchor.errors[:tx_hash]).to include("can't be blank")
    end

    it "requires tx_hash for confirmed status" do
      anchor.status = :confirmed
      anchor.tx_hash = nil
      expect(anchor).not_to be_valid
    end

    it "validates block_number is positive integer" do
      anchor.block_number = -1
      expect(anchor).not_to be_valid
    end

    it "validates gas_used is non-negative" do
      anchor.gas_used = -1
      expect(anchor).not_to be_valid
    end

    it "validates nonce is a non-negative integer, allowing nil" do
      anchor.nonce = -1
      expect(anchor).not_to be_valid
      anchor.nonce = nil
      expect(anchor).to be_valid
    end
  end

  describe "enum :status" do
    it "defaults to pending" do
      expect(described_class.new.status).to eq("pending")
    end

    it "supports all statuses" do
      expect(described_class.statuses).to include(
        "pending" => 0, "sent" => 1, "confirmed" => 2, "failed" => 3, "manual_review" => 4
      )
    end
  end

  describe "#verify_state_root" do
    let(:now) { Time.current.utc }
    # [ARCH.122] Поле ланцюга агрегату — корінь голів усіх ланцюгів, голови — поруч у клітинці.
    let(:heads) { [ [ nil, "system_head" ], [ 3, "org3_head" ], [ 9, "org9_head" ] ] }
    let(:chains_root) { described_class.chain_heads_root(heads) }
    let(:leaf0) do
      Digest::SHA256.hexdigest(described_class.aggregate_payload(active_tree_count: 4, chain_hash: chains_root, anchored_at: now))
    end
    let(:cluster_root) { MerkleTree.root([ "bafkrei-leaf-1", "bafkrei-leaf-2" ]) }
    let(:tier2) do
      [ { "kind" => "aggregate", "root" => leaf0, "chain_heads" => heads },
        { "cluster_id" => 7, "root" => cluster_root } ]
    end

    def build_merkle_record(state_root:, subtree_roots: tier2)
      described_class.new(
        state_root: state_root, active_tree_count: 4, chain_hash: chains_root, anchored_at: now,
        root_version: 1, subtree_roots: subtree_roots, window_to: now - 5.minutes
      )
    end

    # [DOC-T.131] Рядок агрегату виписаний РУКОПИСНО й навмисно — незалежне твердження про
    # контракт, а не переграш `aggregate_payload`; інакше пін не міг би впасти від зміни формули.
    it "returns true when leaf0 matches the handwritten three-field payload and the root matches tier2" do
      freeze_time do
        handwritten = "4|#{chains_root}|#{now.iso8601}"
        record = build_merkle_record(state_root: MerkleTree.root([ Digest::SHA256.hexdigest(handwritten), cluster_root ]))
        expect(record.verify_state_root).to be true
      end
    end

    it "returns false when state_root does not match" do
      freeze_time do
        expect(build_merkle_record(state_root: "b" * 64).verify_state_root).to be false
      end
    end

    # 🔴 [ARCH.122] Корінь голів перевіряється з самого якоря: підмінена голова будь-якої
    # організації (чи відсутній перелік) — false, навіть коли leaf0 і корінь самоузгоджені.
    it "returns false when a stored chain head is tampered" do
      freeze_time do
        forged = [ tier2.first.merge("chain_heads" => [ [ nil, "system_head" ], [ 3, "FORGED" ], [ 9, "org9_head" ] ]), tier2.last ]
        record = build_merkle_record(state_root: MerkleTree.root([ leaf0, cluster_root ]), subtree_roots: forged)
        expect(record.verify_state_root).to be false
      end
    end

    it "returns false when the aggregate entry carries no chain heads" do
      freeze_time do
        bare = [ tier2.first.except("chain_heads"), tier2.last ]
        record = build_merkle_record(state_root: MerkleTree.root([ leaf0, cluster_root ]), subtree_roots: bare)
        expect(record.verify_state_root).to be false
      end
    end

    it "returns false when a stored subtree root is tampered" do
      freeze_time do
        tampered = [ tier2.first, { "cluster_id" => 7, "root" => "f" * 64 } ]
        record = build_merkle_record(state_root: MerkleTree.root([ leaf0, cluster_root ]), subtree_roots: tampered)
        expect(record.verify_state_root).to be false
      end
    end

    it "returns false when leaf0 does not match the stored components (tree-count tamper)" do
      freeze_time do
        record = build_merkle_record(state_root: MerkleTree.root([ leaf0, cluster_root ]))
        record.active_tree_count = 5
        expect(record.verify_state_root).to be false
      end
    end

    # [DOC-T.131] Якір свідчить про дерева, не про емісію: грошових сум у рядку немає.
    it "builds the aggregate from exactly three fields — trees, chain root, time — and no money" do
      freeze_time do
        payload = described_class.aggregate_payload(active_tree_count: 4, chain_hash: "h", anchored_at: now)
        expect(payload).to eq("4|h|#{now.iso8601}")
        expect(described_class.column_names).not_to include("total_growth_points", "total_scc_supply", "total_sfc")
      end
    end

    it "returns false on blank subtree_roots" do
      expect(build_merkle_record(state_root: "a" * 64, subtree_roots: nil).verify_state_root).to be false
    end

    it "requires subtree_roots + window_to and accepts only root_version 1" do
      merkle = described_class.new(root_version: 1)
      merkle.validate
      expect(merkle.errors[:subtree_roots]).to be_present
      expect(merkle.errors[:window_to]).to be_present
      expect(merkle.errors[:root_version]).to be_blank

      legacy = described_class.new(root_version: 0)
      legacy.validate
      expect(legacy.errors[:root_version]).to be_present
    end
  end

  describe "#etherscan_url" do
    it "returns nil without tx_hash" do
      expect(anchor.etherscan_url).to be_nil
    end

    it "returns etherscan URL with tx_hash" do
      anchor.tx_hash = "0x#{"ab" * 32}"
      expect(anchor.etherscan_url).to eq("https://etherscan.io/tx/0x#{"ab" * 32}")
    end

    # [INF.27] This link is the auditor's reference for the L1 anchor in a lineage proof
    # (`Mrv::LineageReportService`), so a mainnet URL on a testnet slot does not read as
    # "wrong environment" — it reads as "the anchor does not exist". Mainnet above is the
    # fail-closed default; this pins that the slot's declaration actually moves it.
    it "follows the slot's chain declaration" do
      anchor.tx_hash = "0x#{"ab" * 32}"
      previous = ENV.fetch("WEB3_CHAIN_ENV", nil)
      ENV["WEB3_CHAIN_ENV"] = "testnet"
      expect(anchor.etherscan_url).to eq("https://sepolia.etherscan.io/tx/0x#{"ab" * 32}")
    ensure
      previous.nil? ? ENV.delete("WEB3_CHAIN_ENV") : ENV["WEB3_CHAIN_ENV"] = previous
    end
  end

  describe "scopes" do
    before do
      described_class.create!(
        state_root: "a" * 64,
        subtree_roots: [ { "root" => "0" * 64 } ],
        window_to: Time.current,
        chain_hash: "hash1",
        anchored_at: 2.days.ago,
        status: :confirmed,
        tx_hash: "0x#{"aa" * 32}"
      )
      described_class.create!(
        state_root: "b" * 64,
        subtree_roots: [ { "root" => "0" * 64 } ],
        window_to: Time.current,
        chain_hash: "hash2",
        anchored_at: 1.day.ago,
        status: :failed,
        error_message: "timeout"
      )
    end

    it ".successful returns only confirmed anchors" do
      expect(described_class.successful.count).to eq(1)
      expect(described_class.successful.first.state_root).to eq("a" * 64)
    end

    it ".recent orders by created_at desc" do
      expect(described_class.recent.first.state_root).to eq("b" * 64)
    end

    # [ARCH.66] Віку не обмежує лише `nonce`: він каже, що транзакція могла полетіти. Рядок без
    # нього не летів, тож за межею він — просто застарілий стан.
    it ".in_flight keeps a possibly broadcast :pending at any age and the rest within MIN_ANCHOR_INTERVAL" do
      fresh = [ create(:ethereum_anchor), create(:ethereum_anchor, :sent) ]
      possibly_broadcast = travel_to(1.month.ago) { create(:ethereum_anchor, nonce: 7) }
      travel_to((described_class::MIN_ANCHOR_INTERVAL + 1.minute).ago) do
        create(:ethereum_anchor)
        create(:ethereum_anchor, :sent)
      end

      expect(described_class.in_flight).to contain_exactly(*fresh, possibly_broadcast)
    end

    it ".in_flight ages a :sent row from its broadcast, not from its creation" do
      resent = travel_to(1.week.ago) { create(:ethereum_anchor, nonce: 7) }
      resent.update!(status: :sent, tx_hash: "0x#{"cc" * 32}")

      expect(described_class.in_flight).to contain_exactly(resent)
    end
  end

  # Дім числа — контракт: поки не минув його інтервал від `:sent`, що ліг, новий корінь відкотиться.
  it "MIN_ANCHOR_INTERVAL mirrors the contract's own constant" do
    days = Rails.root.join("contracts/StateRootAnchor.sol").read[/MIN_ANCHOR_INTERVAL = (\d+) days;/, 1]

    expect(described_class::MIN_ANCHOR_INTERVAL).to eq(Integer(days).days)
  end

  describe ".stuck_sent scope [ARCH.66]" do
    it "returns :sent anchors older than the threshold, excludes fresh and terminal" do
      stuck = create(:ethereum_anchor, :sent)
      stuck.update_column(:updated_at, (described_class::STUCK_SENT_THRESHOLD + 1.hour).ago)
      create(:ethereum_anchor, :sent) # fresh — within threshold → not stuck
      terminal = create(:ethereum_anchor, :confirmed)
      terminal.update_column(:updated_at, 1.day.ago) # terminal never counts

      expect(described_class.stuck_sent).to contain_exactly(stuck)
    end
  end

  describe "[ARCH.66] guarded lifecycle transitions" do
    let(:sent_anchor) { create(:ethereum_anchor, :sent) }

    describe "#confirm!" do
      it "transitions :sent → :confirmed with block_number and gas_used" do
        sent_anchor.confirm!(15_000_000, 47_000)

        expect(sent_anchor.reload).to be_status_confirmed
        expect(sent_anchor.block_number).to eq(15_000_000)
        expect(sent_anchor.gas_used).to eq(47_000)
      end

      it "is idempotent — a second call on a non-:sent anchor is a no-op" do
        sent_anchor.confirm!(15_000_000, 47_000)

        expect(sent_anchor.confirm!(99, 99)).to be false
        expect(sent_anchor.reload.block_number).to eq(15_000_000)
      end

      it "[MEDIUM-A1] confirms FROM :manual_review — operator resolution after etherscan check" do
        sent_anchor.escalate_to_review!("stuck")
        expect(sent_anchor.reload).to be_status_manual_review

        expect(sent_anchor.confirm!(15_000_000, 47_000)).to be_truthy
        expect(sent_anchor.reload).to be_status_confirmed
      end
    end

    describe "#mark_failed!" do
      it "transitions :sent → :failed and truncates the reason to 450 chars" do
        sent_anchor.mark_failed!("x" * 600)

        expect(sent_anchor.reload).to be_status_failed
        expect(sent_anchor.error_message.length).to eq(450)
      end

      it "no-ops on a terminal anchor (already confirmed)" do
        confirmed = create(:ethereum_anchor, :confirmed)

        expect(confirmed.mark_failed!("revert")).to be false
        expect(confirmed.reload).to be_status_confirmed
      end

      it "[MEDIUM-A1] fails FROM :manual_review — operator marks a dropped tx" do
        sent_anchor.escalate_to_review!("stuck")

        expect(sent_anchor.mark_failed!("operator: tx dropped")).to be_truthy
        expect(sent_anchor.reload).to be_status_failed
      end
    end

    describe "#escalate_to_review!" do
      it "transitions :sent → :manual_review and leaves in_flight (unblocks next weekly seal)" do
        sent_anchor.escalate_to_review!("polling exhausted")

        expect(sent_anchor.reload).to be_status_manual_review
        expect(described_class.in_flight).not_to include(sent_anchor)
      end

      it "no-ops on a non-:sent anchor" do
        confirmed = create(:ethereum_anchor, :confirmed)

        expect(confirmed.escalate_to_review!("x")).to be false
        expect(confirmed.reload).to be_status_confirmed
      end
    end

    describe "#escalate_pending_ambiguous! [companion]" do
      it "transitions :pending → :manual_review without tx_hash (resume-landed, hash lost in crash)" do
        pending_anchor = create(:ethereum_anchor) # factory default = :pending, no tx_hash

        expect(pending_anchor.escalate_pending_ambiguous!("nonce 7 already used")).to be_truthy
        expect(pending_anchor.reload).to be_status_manual_review
        expect(pending_anchor.tx_hash).to be_nil
      end

      it "no-ops on a non-:pending anchor (only the resume-ambiguous window escalates here)" do
        expect(sent_anchor.escalate_pending_ambiguous!("x")).to be false
        expect(sent_anchor.reload).to be_status_sent
      end
    end
  end
end
