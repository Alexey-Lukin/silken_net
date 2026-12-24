# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

module Mrv
  # ==========================================================================
  # 📜 MRV LINEAGE BUNDLE — свідчення дерев організації за період (ARCH.12)
  # ==========================================================================
  # [DOC-T.131, ⚖️ «П4 — розшивання» (А), `01_03 §4`] Хребет бандла — тижневі якорі, а не мінти:
  # для кожного confirmed v1-якоря, чиє вікно перетинає період, і кожного кластера організації —
  # УСЕ листя вікна (якір, кластер) у канонічному порядку якоря. Аудитор перераховує субкорінь
  # вікна сам (scripts/verify_lineage_bundle.rb, офлайн, без Rails/БД/мережі), тож кадр із
  # поданого вікна непомітно не викинеш: вікно стає `subroot_diverged`, а цей статус за ARCH.70
  # рахується й друкується. Сум токенів бандл не несе й про емісію нічого не стверджує (лист v2
  # лишається з балами кадру до зважування).
  #
  # Межа довіри, сказана вголос у самому файлі: повнота — лише В МЕЖАХ поданих вікон. Які
  # кластери організації й які якорі (тижні) подано — на слові видавця: звʼязок кластер →
  # організація живе лише в БД, межі вікна в leaf0 не входять, а мітка `cluster_id` вікна в
  # корінь не хешується (tier2-листя — голі субкорені). Кластер, переданий іншій організації,
  # розбіжності не дає: його минулі вікна лишаються `anchored` і їдуть у бандл нового власника
  # (дрейф атрибуції), а з бандла старого зникають.
  #
  # ⛔ Причину розбіжності тракт НЕ ізолює: листя перегруповується за ПОТОЧНОЮ приналежністю
  # дерев, тож субкорінь розходиться однаково від переїзду дерева, дропу рядків ретеншном чи
  # знищенням дерева (каскад) і від підміни payload'а. Звідси ім'я за наслідком, а не `mismatch`
  # (у знятого зрізом W1 `TelemetryArchiveBatch` те слово означало integrity-провал). Розчеплення потребує
  # джерела, що переживає переїзд, — знімка складу кластера на мить якоря; його немає.
  #
  # [transitional] У память вантажиться все листя поданих вікон організації за період (з вікном
  # від генезису для першого якоря; report-time, не hot-path) — пік памʼяті вищий, ніж у тижневого
  # скану (той тримає CID одного кластера за раз), тож стеля ARCH.52 для бандла нижча.
  # ==========================================================================
  class LineageReportService
    SCHEMA = "silken.mrv.windows.v2"

    VERIFICATION_INSTRUCTIONS =
      "Run `ruby scripts/verify_lineage_bundle.rb <bundle.json>` (pure Ruby, offline). " \
      "Cryptographically verified from this file alone: leaf payload -> CID; for every submitted " \
      "window (anchor, cluster) the cluster subroot recomputed from ALL its leaves in array order " \
      "against the subroot stored in the anchor; stored subroot -> tier2 path -> state_root; this " \
      "organization's AuditLog chain head -> anchor chains root -> leaf0 -> state_root " \
      "(`audit_chain_seals`); the dates against each other: `anchored_at` equals the date sealed in " \
      "that anchor's aggregate row (leaf0), every leaf's created_at falls into its window, and no " \
      "window closes after its anchor or misses `period`; leaf v2 also: the first 4 bytes of " \
      "raw_record are the device DID, and a raw frame never appears under two different leaves — " \
      "this catches VERBATIM repeats " \
      "only, since the issuer holds the keys; one telemetry_log_id is one leaf across the bundle " \
      "(the same leaf legitimately appears under two anchors whose windows overlap). " \
      "COMPLETENESS HOLDS ONLY WITHIN THE SUBMITTED WINDOWS: in an `anchored` window no frame can " \
      "be dropped, added or altered without the window becoming `subroot_diverged`, which is " \
      "counted and printed, never failed. Which clusters of the organization and which anchors " \
      "(weeks) are submitted is issuer-asserted: the cluster -> organization link lives only in " \
      "the issuer's database and window bounds are not part of leaf0. A window's cluster_id " \
      "label is issuer-asserted too: tier2 leaves are bare subroots, so the file proves which " \
      "subroot the leaves form, not which cluster it belongs to. Leaves are regrouped by CURRENT " \
      "cluster membership, so a moved tree, or rows dropped by retention or by a deleted tree, " \
      "make a window `subroot_diverged` for reasons that may be legitimate — the verifier does " \
      "not tell them apart from tampering; a cluster moved to another organization stays " \
      "`anchored` and its past weeks travel into the new owner's bundle (attribution drift). " \
      "Trees without a cluster are outside the bundle; leaves newer than the last confirmed " \
      "anchor are only counted under `pending_anchor`. This bundle carries no token amounts and " \
      "makes no claim about issued credits; a v2 leaf still carries the frame's points before " \
      "weighting (below). " \
      "A v2 leaf commits to the IDENTITY of a CCM air frame, not to a measurement: raw_record is " \
      "ciphertext under the node's session key, which the key ratchet destroys, so its MIC and " \
      "contents are checkable only by the key holder while that key lives. A v2 leaf also carries " \
      "what the server DERIVED from the frame: the EMA input of the points formula (the server's " \
      "statement — decrypted from ciphertext you cannot open), the frame's points before " \
      "weighting (0, or the v2 formula of that input, frozen with the leaf version — their " \
      "CONSISTENCY is checked, not the input; a zero at a positive formula means the points were " \
      "held, and the leaf does not carry why) and the sha256 of the Queen-signed QATT envelope " \
      "of its batch (null = the batch was not attested). Those envelopes travel in this bundle " \
      "only, never in the public archive artifact: the verifier checks each one's hash, frame " \
      "and Ed25519 signature (strict, S < L) under the key named beside it. That this key is the " \
      "Queen's is what the issuer's registration row (`key_registration`) says, and the date of that " \
      "row is NOT proven by the file: it carries the row and this organization's AuditLog head sealed " \
      "under each anchor (`audit_chain_seals`, ARCH.122), but not the rows between them, and no ready " \
      "export of those exists. Ask the issuer for the payload and chain_hash of every row from the " \
      "registration to the head sealed under an anchor, and for the chain_hash of the row BEFORE the " \
      "registration (GENESIS if it is the first) — without it a changed date in the registration row " \
      "itself goes unnoticed. Every chain_hash = SHA-256(previous chain_hash|payload). If they add up, " \
      "the row stood in the chain with that date by the block time of that anchor; until you have " \
      "checked them, the date is the issuer's word. " \
      "That a leaf's frame lies inside its envelope is issuer-asserted (the ciphertext is under " \
      "the Queen's key). THEN verify each printed state_root on-chain: the storeStateRoot tx " \
      "MUST target the canonical StateRootAnchor contract — cross-check the `anchor_contract` " \
      "address against an INDEPENDENT source (project canon / official site), never against " \
      "this file alone. Take the time from the chain too: `rootTimestamps(0x<state_root>)` of that " \
      "contract is the block time, and 0 means the root is not there (a reverted tx targets the " \
      "same contract). Every date in this file is the issuer's own clock: the chain proves that the " \
      "data existed by the block time, not that it is as old as it claims."

    def self.call(organization:, from:, to:)
      new(organization: organization, from: from, to: to).call
    end

    def initialize(organization:, from:, to:)
      @organization = organization
      @from = from
      @to = to
    end

    def call
      cluster_ids = @organization.clusters.order(:id).pluck(:id)
      pairs = covering_anchors.filter_map { |anchor| (entry = anchor_entry(anchor, cluster_ids)) && [ anchor, entry ] }
      anchors = pairs.map(&:last)
      leaves = anchors.flat_map { |a| a[:windows].flat_map { |w| w[:leaves] } }
      {
        schema: SCHEMA,
        generated_at: Time.current.utc.iso8601,
        organization: { id: @organization.id, name: @organization.name },
        period: { from: @from.utc.iso8601(6), to: @to.utc.iso8601(6) },
        anchor_contract: ENV["ETHEREUM_ANCHOR_CONTRACT"],
        cluster_ids: cluster_ids,
        anchors: anchors,
        pending_anchor: pending_anchor(cluster_ids),
        qatt_envelopes: qatt_envelope_entries(leaves),
        audit_chain_seals: pairs.map { |anchor, _entry| audit_chain_seal(anchor) },
        verification_instructions: VERIFICATION_INSTRUCTIONS
      }
    end

    private

    # Один дім фільтра версії кореня в бандлі: нова версія кореня міняє його тут (`00_06 §2`).
    def confirmed_anchors
      EthereumAnchor.status_confirmed.where(root_version: 1)
    end

    # Усі confirmed v1-якорі, чиє вікно (window_from, window_to] перетинає період. Перекриті вікна
    # легальні (`manual_review`-якір, підтверджений пізніше, — `05_04` §Merkle), і бандл везе обидва.
    def covering_anchors
      confirmed_anchors.where(window_to: @from..)
                       .where("window_from IS NULL OR window_from < ?", @to)
                       .order(:anchored_at, :id)
    end

    def anchor_entry(anchor, cluster_ids)
      windows = cluster_ids.filter_map { |cluster_id| window_entry(anchor, cluster_id) }
      return if windows.empty?

      {
        id: anchor.id, tx_hash: anchor.tx_hash, state_root: anchor.state_root,
        anchored_at: anchor.anchored_at.utc.iso8601, block_number: anchor.block_number,
        etherscan_url: anchor.etherscan_url,
        window_from: anchor.window_from&.utc&.iso8601(6), window_to: anchor.window_to.utc.iso8601(6),
        windows: windows
      }
    end

    # Вікно (якір, кластер): збережений субкорінь і його tier2-шлях — з якоря, листя — перевибірка
    # тим самим порядком, що в `Ethereum::StateAnchorService#telemetry_subtree_roots`. Кластер без
    # субкореня в якорі й без листя тепер — не вікно; без субкореня, але з листям — розбіжність.
    def window_entry(anchor, cluster_id)
      roots = anchor.subtree_roots.map { |entry| entry["root"] }
      index = anchor.subtree_roots.index { |entry| entry.key?("cluster_id") && entry["cluster_id"] == cluster_id }
      logs = window_logs(anchor, cluster_id)
      return if index.nil? && logs.empty?

      leaves = logs.map { |log| leaf_entry(log) }
      stored = index && roots[index]
      {
        cluster_id: cluster_id,
        status: stored && MerkleTree.root(leaves.map { |l| l[:leaf_cid] }) == stored ? "anchored" : "subroot_diverged",
        stored_subroot: stored,
        tier2_path: index && MerkleTree.proof(roots, index),
        leaves: leaves
      }
    end

    # Закрите вікно по `created_at` — partition-pruning на партиційованій таблиці.
    def window_logs(anchor, cluster_id)
      scope = TelemetryLog.joins(:tree).where(trees: { cluster_id: cluster_id })
                          .where(created_at: ..anchor.window_to)
      scope = scope.where("telemetry_logs.created_at > ?", anchor.window_from) if anchor.window_from
      scope.order(:created_at, :id).preload(:tree).to_a
    end

    def leaf_entry(log)
      { telemetry_log_id: log.id, payload: Mrv::TelemetryLeaf.payload_for(log), leaf_cid: Mrv::TelemetryLeaf.cid_for(log) }
    end

    # Листя після останнього ПІДТВЕРДЖЕНОГО якоря: межа й лічба, без листя (непідтверджений якір —
    # pending/sent/manual_review — його вже може нести; proof після підтвердження). Немає хвоста —
    # ключ `null`.
    def pending_anchor(cluster_ids)
      after = confirmed_anchors.maximum(:window_to)
      return if after && after >= @to

      scope = TelemetryLog.joins(:tree).where(trees: { cluster_id: cluster_ids }).where(created_at: @from..@to)
      scope = scope.where("telemetry_logs.created_at > ?", after) if after
      { after: after&.utc&.iso8601(6), until: @to.utc.iso8601, leaf_count: scope.count }
    end

    # ⚖️ [FW.66 (Б) · S8b, `05_02 §E.60`] Підписані конверти QATT, на які посилається v2-листя, — ЛИШЕ
    # тут, в аудиторському каналі (присуд стояв проти публічного IPFS-артефакту, знятого зрізом W5:
    # публікація незворотна, а підписаний заголовок не редагується). До кожного — запис реєстрації ключа Королеви
    # в ланцюгу AuditLog: останній до прийому конверта, тобто ключ, чинний у ту мить.
    def qatt_envelope_entries(leaves)
      shas = leaves.filter_map { |l| l[:payload][:qatt_envelope_sha256] }.uniq
      return [] if shas.empty?

      envelopes = QattEnvelope.where(sha256: shas.map { |hex| [ hex ].pack("H*") }).to_a
      registrations = AuditLog.where(action: HardwareKey::ATTESTATION_KEY_AUDIT_ACTION)
                              .where("metadata->>'gateway_uid' IN (?)", envelopes.map(&:gateway_uid).uniq)
                              .order(:created_at, :id).to_a
      envelopes.map { |env| qatt_envelope_entry(env, registrations) }.sort_by { |entry| entry[:sha256] }
    end

    # Запис реєстрації САМЕ того ключа, що перевірив конверт: останній до прийому, а якщо такого немає —
    # найраніший після (верифікатор тоді чесно скаже, що ключ зареєстровано пізніше за лист). Вибір за
    # датою без ключа брав би запис попереднього ключа, щойно годинник заводу випередив прийом.
    def qatt_envelope_entry(env, registrations)
      same_key = registrations.select { |r| r.metadata.values_at("gateway_uid", "public_key_hex") == [ env.gateway_uid, env.public_key_hex ] }
      registration = same_key.reverse.find { |r| r.created_at <= env.received_at } || same_key.first
      {
        sha256: env.sha256.unpack1("H*"),
        gateway_uid: env.gateway_uid,
        public_key_hex: env.public_key_hex,
        received_at: env.received_at.utc.iso8601(6),
        envelope: env.envelope.unpack1("H*"),
        key_registration: registration && {
          audit_log_id: registration.id,
          organization_id: registration.organization_id,
          created_at: registration.created_at.utc.iso8601(6),
          chain_hash: registration.chain_hash,
          gateway_uid: registration.metadata["gateway_uid"],
          public_key_hex: registration.metadata["public_key_hex"]
        }
      }
    end

    # [ARCH.122] Печатка на кожному якорі бандла: рядок агрегату (його хеш — leaf0) і tier2-шлях
    # leaf0 → state_root — завжди, бо в рядку запечатано дату якоря, і без нього її нема з чим звірити;
    # голова ланцюга організації на мить якоря й шлях від неї до кореня голів — якщо ланцюг тоді був.
    def audit_chain_seal(anchor)
      heads = anchor.subtree_roots.first["chain_heads"] || []
      index = heads.index { |org, _head| org == @organization.id }
      seal = {
        anchor_id: anchor.id, state_root: anchor.state_root, aggregate_payload: anchor.components_payload,
        tier2_path: MerkleTree.proof(anchor.subtree_roots.map { |entry| entry["root"] }, 0)
      }
      return seal.merge(status: "no_chain_at_anchor") if index.nil?

      seal.merge(
        status: "sealed", organization_id: @organization.id, chain_head: heads[index].last,
        chain_path: MerkleTree.proof(heads.map { |org, head| EthereumAnchor.chain_head_leaf(org, head) }, index)
      )
    end
  end
end
