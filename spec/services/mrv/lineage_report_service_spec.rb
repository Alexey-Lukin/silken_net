# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

require "rails_helper"
require "open3"

RSpec.describe Mrv::LineageReportService do
  let(:organization) { create(:organization) }
  let(:cluster) { create(:cluster, organization: organization) }
  let(:tree) { create(:tree, cluster: cluster) }

  before do
    allow(Turbo::StreamsChannel).to receive(:broadcast_replace_to)
    silence_broadcasts!(:tree_map)
  end

  def anchor_confirmed!(status: :confirmed)
    root_data = Ethereum::StateAnchorService.new.generate_state_root
    EthereumAnchor.create!(root_data.merge(status: status, tx_hash: "0x#{SecureRandom.hex(32)}", block_number: 1))
  end

  def bundle(org = organization, from: 1.day.ago, to: 1.minute.from_now)
    JSON.parse(JSON.generate(described_class.call(organization: org, from: from, to: to)))
  end

  def copy(data) = JSON.parse(JSON.generate(data))

  def first_window(data) = data["anchors"][0]["windows"][0]

  # Рядок — пишеться як є (dup-key), Hash — серіалізується.
  def run_lineage_verifier(data)
    path = Rails.root.join("tmp/lineage_verify_spec_#{Process.pid}.json")
    File.write(path, data.is_a?(String) ? data : JSON.generate(data))
    out, status = Open3.capture2e(RbConfig.ruby, Rails.root.join("scripts/verify_lineage_bundle.rb").to_s, path.to_s)
    [ status.success?, out ]
  ensure
    FileUtils.rm_f(path)
  end

  # [DOC-T.131] Хребет бандла — якір, не мінт (таблицю транзакцій знято зрізом W1).
  it "будує бандл із вікон дерев без жодного мінту — верифікатор приймає, сум токенів у ньому немає" do
    log = create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    anchor = anchor_confirmed!
    data = bundle

    expect(defined?(BlockchainTransaction)).to be_nil
    expect(data["schema"]).to eq("silken.mrv.windows.v2")
    expect(data["anchors"].sole["state_root"]).to eq(anchor.state_root)
    expect(first_window(data)).to include("cluster_id" => cluster.id, "status" => "anchored")
    expect(first_window(data)["leaves"].map { |l| l["telemetry_log_id"] }).to eq([ log.id ])
    expect(data.keys).not_to include("credits", "insurance_payouts")
    # Період тягнеться за межу якоря (now − GRACE), тож хвіст є — і він чесно порожній.
    expect(data["pending_anchor"]).to include("after" => anchor.window_to.utc.iso8601(6), "leaf_count" => 0)

    ok, out = run_lineage_verifier(data)
    expect(ok).to be(true), out
    expect(out).to include("anchored=1 subroot_diverged=0", "лише В МЕЖАХ поданих вікон", "Сум токенів бандл не несе")
  end

  # ⚖️ «П4 — розшивання» (А): викинутий кадр робить вікно `subroot_diverged`, і за ARCH.70 це
  # лічба, не падіння. Мітка статусу виводиться з перерахунку — у будь-який бік вона не довіряється.
  it "викинутий кадр робить вікно subroot_diverged — лічба, а мітка, що з перерахунком розходиться, — відмова" do
    create(:telemetry_log, tree: tree, created_at: 3.hours.ago)
    create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    anchor_confirmed!
    clean = bundle

    dropped = copy(clean).tap { |b| first_window(b)["leaves"].pop }
    expect(run_lineage_verifier(dropped))
      .to match([ false, a_string_including("мітка \"anchored\" розходиться з перерахунком (subroot_diverged)") ])

    relabelled = copy(dropped).tap { |b| first_window(b)["status"] = "subroot_diverged" }
    expect(run_lineage_verifier(relabelled)).to match([ true, a_string_including("anchored=0 subroot_diverged=1") ])

    down = copy(clean).tap { |b| first_window(b)["status"] = "subroot_diverged" }
    expect(run_lineage_verifier(down)).to match([ false, a_string_including("розходиться з перерахунком (anchored)") ])

    reordered = copy(clean).tap { |b| first_window(b)["leaves"].reverse! }
    expect(run_lineage_verifier(reordered))
      .to match([ false, a_string_including("мітка \"anchored\" розходиться з перерахунком (subroot_diverged)") ])
  end

  # Мітка кластера в корінь не хешується (tier2-листя — голі субкорені), тож вікно, скопійоване під
  # іншою міткою, чи якір, поданий двічі, роздули б лічбу `anchored`; бандл групує за поточною
  # приналежністю, тож запис стоїть в одному вікні якоря.
  it "дубль якоря й вікно, скопійоване під іншою міткою, — відмова, а не подвійна лічба" do
    create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    anchor_confirmed!
    clean = bundle

    relabelled = copy(clean).tap do |b|
      b["cluster_ids"] << 999_999
      b["anchors"][0]["windows"] << first_window(b).merge("cluster_id" => 999_999)
    end
    expect(run_lineage_verifier(relabelled)).to match([ false, a_string_including(
      "запис уже стоїть у цьому якорі", "збережений субкорінь уже стоїть під іншою міткою"
    ) ])

    # Кожна половина умови — окремо: той самий state_root під іншим id і той самий id з іншим state_root.
    # Копія — НЕЗАЛЕЖНИЙ Hash: `Array#*` повторює посилання, і правка «другої» зачепила б обидві.
    same_root = copy(clean).tap { |b| b["anchors"] << copy(b["anchors"][0]).merge("id" => -1) }
    expect(run_lineage_verifier(same_root)).to match([ false, a_string_including("якір повторюється в бандлі") ])
    same_id = copy(clean).tap { |b| b["anchors"] << copy(b["anchors"][0]).merge("state_root" => "ab" * 32) }
    expect(run_lineage_verifier(same_id)).to match([ false, a_string_including("якір повторюється в бандлі") ])
  end

  it "офлайн-верифікатор валить tamper-класи: payload · збережений субкорінь · набір кластерів · dup-key" do
    create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    anchor_confirmed!
    clean = bundle

    payload = copy(clean).tap { |b| first_window(b)["leaves"][0]["payload"]["z_value"] = "999.99" }
    expect(run_lineage_verifier(payload)).to match([ false, a_string_including("payload → CID mismatch") ])

    # Підмінений субкорінь із чесною міткою «розбіжне» мусить падати на tier2, а не тонути в лічбі.
    subroot = copy(clean).tap { |b| first_window(b).merge!("stored_subroot" => "ff" * 32, "status" => "subroot_diverged") }
    expect(run_lineage_verifier(subroot))
      .to match([ false, a_string_including("tier2 path не веде від збереженого субкореня до state_root") ])

    foreign = copy(clean).tap { |b| b["cluster_ids"] = [] }
    expect(run_lineage_verifier(foreign)).to match([ false, a_string_including("кластера немає в поданому наборі") ])

    twice = copy(clean).tap { |b| b["anchors"][0]["windows"] *= 2 }
    expect(run_lineage_verifier(twice)).to match([ false, a_string_including("вікно кластера повторюється в межах якоря") ])

    # Dup-key smuggling (json ≥ 2.20 дедуплікує ДО object_class — захист двошаровий).
    dup_json = JSON.generate(clean).sub('"stored_subroot":', "\"stored_subroot\":\"#{'aa' * 32}\",\"stored_subroot\":")
    expect(run_lineage_verifier(dup_json)).to match([ false, a_string_including("duplicate") ])
  end

  # Старіший бандл не несе рядка агрегату там, де ланцюга організації ще не було, — дату його якоря звірити нема з чим.
  it "відкидає бандл старої схеми й каже, що робити" do
    create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    anchor_confirmed!

    %w[silken.mrv.lineage.v2 silken.mrv.windows.v1].each do |old|
      expect(run_lineage_verifier(bundle.merge("schema" => old)))
        .to match([ false, a_string_including("Невідома схема: #{old}", "зібрати його заново") ])
    end
  end

  # `05_04` §Merkle, overlap-правило: `manual_review`-якір, підтверджений оператором пізніше, і
  # наступний тижневий, що ланцюжився повз нього, легально несуть той самий лист. Той самий запис
  # чи кадр під ІНШИМ листом і лист двічі в одному вікні — ні.
  it "легальний лист під двома перекритими якорями ⊥ підміни запису, кадру й повтор у вікні" do
    create(:telemetry_log, :ccm_leaf, tree: tree, created_at: 2.hours.ago)
    late = anchor_confirmed!(status: :manual_review)
    weekly = travel_to(1.minute.from_now) { anchor_confirmed! }
    late.update!(status: :confirmed)
    clean = bundle

    expect(clean["anchors"].map { |a| a["id"] }).to eq([ late.id, weekly.id ])
    expect(run_lineage_verifier(clean)).to match([ true, a_string_including("anchored=2") ])

    other = copy(clean)
    leaf = other["anchors"][1]["windows"][0]["leaves"][0]
    leaf["payload"]["raw_record"] = leaf["payload"]["raw_record"][0, 8] + "00" * 26
    leaf["leaf_cid"] = CidGenerator.cidv1(leaf["payload"])
    expect(run_lineage_verifier(other)).to match([ false, a_string_including("той самий запис стоїть під іншим листом") ])

    reframed = copy(clean)
    leaf = reframed["anchors"][1]["windows"][0]["leaves"][0]
    leaf["payload"]["telemetry_log_id"] = leaf["telemetry_log_id"] = 424_242
    leaf["leaf_cid"] = CidGenerator.cidv1(leaf["payload"])
    expect(run_lineage_verifier(reframed)).to match([ false, a_string_including("сирий кадр уже стоїть під іншим листом") ])

    doubled = copy(clean).tap { |b| first_window(b)["leaves"] *= 2 }
    expect(run_lineage_verifier(doubled)).to match([ false, a_string_including("лист повторюється в межах вікна") ])
  end

  # ⚖️ [FW.66 (Б) · S8] Верифікатор судить форму v2: підміна DID кадру дає САМЕ повідомлення
  # перевірки форми (CID перераховано — падати на ньому підміна не може).
  it "лист v2 у вікні проходить верифікатор, а кадр чужого DID — ні" do
    create(:telemetry_log, :ccm_leaf, tree: tree, created_at: 2.hours.ago)
    anchor_confirmed!
    data = bundle
    expect(first_window(data)["leaves"][0]["payload"]["leaf_version"]).to eq(2)
    expect(run_lineage_verifier(data)).to match([ true, anything ])

    leaf = first_window(data)["leaves"][0]
    leaf["payload"]["raw_record"] = "ffffffff" + leaf["payload"]["raw_record"][8..]
    leaf["leaf_cid"] = CidGenerator.cidv1(leaf["payload"])
    expect(run_lineage_verifier(data)).to match([ false, a_string_including("DID кадру SNET-FFFFFFFF") ])
  end

  # Межа скоупу: чужа організація ділить той самий якір, але її вікна в бандл не йдуть, а tier2 однаково
  # доводить наше вікно під спільним коренем; дерево без кластера (NULL-група якоря спільна для всіх
  # організацій) — поза бандлом.
  it "бере лише кластери організації: чужі вікна й дерева без кластера — поза бандлом (IDOR)" do
    stranger = create(:organization)
    foreign_tree = create(:tree, cluster: create(:cluster, organization: stranger))
    create(:telemetry_log, tree: foreign_tree, created_at: 2.hours.ago)
    create(:telemetry_log, tree: create(:tree, cluster: nil), created_at: 2.hours.ago)
    own = create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    silent = create(:cluster, organization: organization) # без телеметрії: субкореня в якорі немає — і вікна теж
    anchor = anchor_confirmed!
    expect(anchor.subtree_roots.size).to eq(4) # агрегат + два кластери + NULL-група

    data = bundle
    expect(data["cluster_ids"]).to eq([ cluster.id, silent.id ])
    expect(data["anchors"].sole["windows"].map { |w| w["cluster_id"] }).to eq([ cluster.id ])
    expect(first_window(data)["leaves"].map { |l| l["telemetry_log_id"] }).to eq([ own.id ])
    expect(run_lineage_verifier(data)).to match([ true, a_string_including("anchored=1") ])

    expect(bundle(create(:organization))["anchors"]).to be_empty
  end

  # Переїзд дерева в інший кластер тієї ж організації: старе вікно втратило листя (субкорінь у якорі
  # є, перерахунок порожній), нове має листя без субкореня в якорі — обидва розбіжні й ЛІЧАТЬСЯ.
  it "переїзд дерева дає два розбіжні вікна, і верифікатор їх рахує, а не падає" do
    create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    anchor_confirmed!
    moved_to = create(:cluster, organization: organization)
    tree.update!(cluster: moved_to)

    data = bundle
    windows = data["anchors"].sole["windows"]
    expect(windows.map { |w| [ w["cluster_id"], w["status"], w["leaves"].size ] })
      .to eq([ [ cluster.id, "subroot_diverged", 0 ], [ moved_to.id, "subroot_diverged", 1 ] ])
    expect(windows.last.values_at("stored_subroot", "tier2_path")).to eq([ nil, nil ])
    expect(run_lineage_verifier(data)).to match([ true, a_string_including("anchored=0 subroot_diverged=2") ])
  end

  it "другий якір ланцюжиться від першого: кожен лист — у вікні свого якоря" do
    early = create(:telemetry_log, tree: tree, created_at: 3.hours.ago)
    first = anchor_confirmed!
    # created_at МУСИТЬ бути > first.window_to (= now − GRACE): у проді created_at ставиться при
    # INSERT, тож рядок не може «просочитись» у вже-заякорене вікно.
    late = create(:telemetry_log, tree: tree, created_at: 2.minutes.ago)
    travel_to(1.hour.from_now) do
      second = anchor_confirmed!
      expect(second.window_from).to be_present

      data = bundle
      ids = data["anchors"].to_h { |a| [ a["id"], a["windows"].sole["leaves"].map { |l| l["telemetry_log_id"] } ] }
      expect(ids).to eq(first.id => [ early.id ], second.id => [ late.id ])
      expect(run_lineage_verifier(data)).to match([ true, a_string_including("anchored=2") ])

      # Межі перетину вікна (from, to] з періодом — з обох боків.
      expect(bundle(to: first.window_to)["anchors"].map { |a| a["id"] }).to eq([ first.id ])
      expect(bundle(from: first.window_to)["anchors"].map { |a| a["id"] }).to eq([ first.id, second.id ])
      expect(bundle(from: first.window_to + 1.second)["anchors"].map { |a| a["id"] }).to eq([ second.id ])
    end
  end

  it "листя після останнього якоря лише лічить під pending_anchor, а період до його межі хвоста не має" do
    create(:telemetry_log, tree: tree, created_at: 3.hours.ago)
    expect(bundle["pending_anchor"]).to include("after" => nil, "leaf_count" => 1)

    anchor = anchor_confirmed!
    create(:telemetry_log, tree: tree, created_at: 1.minute.ago)
    data = bundle
    expect(data["pending_anchor"]).to include("after" => anchor.window_to.utc.iso8601(6), "leaf_count" => 1)
    expect(run_lineage_verifier(data)).to match([ true, a_string_including("pending_anchor: листів після останнього підтвердженого якоря") ])

    expect(bundle(to: 1.hour.ago)["pending_anchor"]).to be_nil
  end

  # 🔴 [ARCH.122, ⚖️ founder 2026-10-24] Ланцюг організації запечатано, навіть коли останньою
  # перед якорем писала ІНША організація: доти leaf0 ніс голову лише того, хто писав останнім.
  it "seals the organization's AuditLog chain under its anchor even when another org wrote last" do
    # Стороння — ПЕРШОЮ: менший id ставить її голову перед нашою, тож печатка не може
    # випадково брати «перший лист» і влучати.
    stranger = create(:organization)
    create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    AuditLog.create!(user: create(:user, organization: organization), organization: organization, action: "own_row")
    AuditLog.create!(user: create(:user, organization: stranger), organization: stranger, action: "stranger_last")
    anchor = anchor_confirmed!
    own_head = AuditLog.where(organization: organization).order(id: :desc).pick(:chain_hash)

    data = bundle
    seal = data["audit_chain_seals"].sole
    expect(seal).to include("anchor_id" => anchor.id, "status" => "sealed", "chain_head" => own_head)

    ok, out = run_lineage_verifier(data)
    expect(ok).to be(true), out
    expect(out).to include("печатка ланцюга AuditLog")

    seal["chain_head"] = "f" * 64
    expect(run_lineage_verifier(data)).to match([ false, a_string_including("голова ланцюга не веде до кореня голів") ])
  end

  # Печатка мусить стояти на КОЖНОМУ якорі бандла, і лише на них — інакше емітент пропустив би її чи
  # підклав чужу, а ✓ однаково обіцяв би «ланцюг запечатано».
  it "rejects a bundle whose anchor seal is missing, foreign or detached from its state_root" do
    create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    AuditLog.create!(user: create(:user, organization: organization), organization: organization, action: "own_row")
    anchor_confirmed!
    good = bundle

    expect(run_lineage_verifier(good.merge("audit_chain_seals" => []))).to match([ false, /печатки ланцюга в бандлі немає/ ])

    foreign = copy(good).tap { |b| b["audit_chain_seals"][0]["organization_id"] = organization.id + 1 }
    expect(run_lineage_verifier(foreign)).to match([ false, /печатка іншої організації/ ])

    detached = copy(good).tap { |b| b["audit_chain_seals"][0]["tier2_path"] = [] }
    expect(run_lineage_verifier(detached)).to match([ false, /рядок агрегату не веде до state_root/ ])
  end

  # Дату якоря запечатано в рядку агрегату, час листя — під його CID; межі вікна, період і дата в полі якоря — лише
  # підписи видавця поруч. Доки їх ніхто не звіряв, грудневі виміри під травневою датою проходили з ✓.
  [ true, false ].each do |chain|
    describe "дати бандла, #{chain ? "ланцюг організації запечатано" : "ланцюга на мить якоря немає"}" do
      let!(:log) { create(:telemetry_log, tree: tree, created_at: 2.hours.ago) }
      let(:clean) do
        AuditLog.create!(user: create(:user, organization: organization), organization: organization, action: "own_row") if chain
        freeze_time do
          create(:telemetry_log, tree: tree, created_at: Mrv::WINDOW_GRACE.ago) # рівно на межі вікна — ще в ньому
          anchor_confirmed!
          bundle
        end
      end

      def shifted(field, time) = copy(clean).tap { |b| b["anchors"][0][field] = time.utc.iso8601(6) }

      it "чесний бандл проходить, а кожна зсунута дата — відмова" do
        expect(run_lineage_verifier(clean)).to match([ true, a_string_including("anchored=1") ])

        backdated = copy(clean).tap { |b| b["anchors"][0]["anchored_at"] = 7.months.ago.utc.iso8601 }
        expect(run_lineage_verifier(backdated)).to match([ false, a_string_including("дата якоря", "запечатано") ])

        [ shifted("window_to", log.created_at - 1.minute), shifted("window_from", log.created_at) ].each do |moved|
          expect(run_lineage_verifier(moved)).to match([ false, a_string_including("поза вікном якоря") ])
        end
        expect(run_lineage_verifier(shifted("window_to", 1.hour.from_now))).to match([ false, a_string_including("вікно закрито пізніше за дату якоря") ])

        [ [ 8.months.ago, 7.months.ago ], [ 1.day.from_now, 2.days.from_now ] ].each do |from, to|
          relabelled = shifted("window_from", 1.day.ago)
          relabelled["period"] = { "from" => from.utc.iso8601, "to" => to.utc.iso8601 }
          expect(run_lineage_verifier(relabelled)).to match([ false, a_string_including("не перетинає періоду бандла") ])
        end
      end
    end
  end

  # Узгоджені між собою дати видавець напише й заднім числом: незалежний час у цій історії один — час блока, і
  # відкочена транзакція таргетить той самий контракт. Аудитор мусить почути обидва кроки — і у файлі, і з верифікатора.
  it "посилає аудитора по час і долю кореня на контракт, а дату біля кореня називає заявою видавця" do
    create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    anchor = anchor_confirmed!
    data = bundle

    expect(Rails.root.join("contracts/StateRootAnchor.sol").read).to include("mapping(bytes32 => uint256) public rootTimestamps;")
    expect(data["verification_instructions"]).to include("rootTimestamps(0x<state_root>)", "issuer's own clock")
    expect(run_lineage_verifier(data)).to match([ true, a_string_including(
      "rootTimestamps(0x<корінь>)", "0x#{anchor.state_root} · заявлено #{anchor.anchored_at.utc.iso8601}"
    ) ])
  end

  # Не той номер організації, переплутаний період, якір ще не підтверджено — усе це порожній файл, а код виходу 0
  # читався б як доведене свідчення.
  it "бандл без жодного вікна — відмова, бо доводити нема чого" do
    create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    anchor = anchor_confirmed!(status: :failed)
    unsealed = bundle
    anchor.update!(status: :confirmed)

    [ unsealed, bundle(create(:organization)), bundle.tap { |b| b["anchors"][0]["windows"] = [] } ].each do |empty|
      expect(run_lineage_verifier(empty)).to match([ false, a_string_including("жодного вікна") ])
    end
  end

  # Вікно, чиє листя зніс ретеншн, — розбіжність, тобто лічба (ARCH.70), але мовчати про неї верифікатор не сміє.
  it "вікно без листя проходить, і верифікатор каже, що до якоря не доведено нічого" do
    log = create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    anchor_confirmed!
    log.delete

    expect(run_lineage_verifier(bundle)).to match([ true, a_string_including("subroot_diverged=1", "ЖОДНЕ вікно не збіглося") ])
  end

  # Битої дати верифікатор не читає — і каже це, а не падає трасою.
  it "якір без дати чи з битою датою — відмова з причиною, а не виняток" do
    create(:telemetry_log, tree: tree, created_at: 2.hours.ago)
    anchor_confirmed!

    [ nil, "торік" ].each do |broken|
      data = bundle.tap { |b| b["anchors"][0]["window_to"] = broken }
      expect(run_lineage_verifier(data)).to match([ false, a_string_including("✗ ВІДМОВА", "якір ##{data["anchors"][0]["id"]}") ])
    end
  end

  # ⚖️ [FW.66 (Б) · S8b — ратифіковано 2026-10-11] Бандл несе підписані конверти, на які посилається
  # v2-листя, і запис реєстрації ключа Королеви. Ланцюг тут справжній: ключ зареєстровано ДО прийому,
  # конверт підписано OpenSSL (незалежно від серверного будівника), рядок посилається на збережений.
  describe "конверти QATT у бандлі [S8b]" do
    let(:gateway) { create(:gateway, cluster: cluster) }
    let(:queen_key) { OpenSSL::PKey.generate_key("ED25519") }
    let(:envelope) do
      # IV + шифртекст на один 31-байтний CCM-запис (вирівняний до 32): місткість конверта — один лист
      body = [ 0x02, 1_750_000_000, 7 ].pack("CNN") + ("\x00" * 8) + Random.bytes(16 + 32)
      body + queen_key.sign(nil, "SLKN-QATT2".b + [ gateway.uid.bytesize ].pack("C") + gateway.uid.b + body)
    end

    let(:operator) { create(:user, organization: organization) }
    let(:hw_key) { create(:hardware_key, device_uid: gateway.uid) }

    def envelope_bundle(growth_points: 38, register: true, leaves: 1)
      if register
        travel_to(3.hours.ago) { hw_key.register_attestation_key!(queen_key.raw_public_key.unpack1("H*"), user_id: operator.id) }
      else
        hw_key.update!(ed25519_public_key_hex: queen_key.raw_public_key.unpack1("H*"))
      end
      sha = QattEnvelope.record!(envelope: envelope, gateway: gateway, public_key_hex: hw_key.reload.ed25519_public_key_hex,
                                 received_at: 150.minutes.ago)
      leaves.times do
        create(:telemetry_log, :ccm_leaf, tree: tree, created_at: 2.hours.ago, qatt_envelope_sha256: sha,
                                          ema_delta_t_s: 3600, growth_points: growth_points)
      end
      anchor_confirmed!
      bundle
    end

    # Підроблений вміст листа робить вікно розбіжним; мітку виправлено, щоб відмова йшла лише від
    # перевірки вмісту, а не від мітки.
    def releafed(data)
      leaf = first_window(data)["leaves"][0]
      yield leaf["payload"]
      leaf["leaf_cid"] = CidGenerator.cidv1(leaf["payload"])
      first_window(data)["status"] = "subroot_diverged"
      data
    end

    it "несе конверт із записом реєстрації ключа, і верифікатор перевіряє підпис" do
      data = envelope_bundle
      entry = data["qatt_envelopes"].sole

      expect(entry).to include("gateway_uid" => gateway.uid, "envelope" => envelope.unpack1("H*"))
      expect(entry["key_registration"]).to include("public_key_hex" => entry["public_key_hex"])
      expect(run_lineage_verifier(data)).to match([ true, a_string_including("конвертів=1", "підписи конвертів QATT") ])
    end

    it "утримані бали рахуються, а не падають; третє значення балів — підробка листа" do
      expect(run_lineage_verifier(envelope_bundle(growth_points: 0))).to match([ true, a_string_including("бали утримано=1") ])

      forged = releafed(bundle) { |payload| payload["growth_points"] = 40 }
      expect(run_lineage_verifier(forged)).to match([ false, a_string_including("growth_points 40 ∉ {0, 38}") ])
    end

    it "байт конверта, підставлений разом із хешем, ламає підпис Королеви" do
      data = envelope_bundle
      entry = data["qatt_envelopes"].sole
      bytes = [ entry["envelope"] ].pack("H*").tap { |b| b.setbyte(20, b.getbyte(20) ^ 0x01) }
      entry["envelope"] = bytes.unpack1("H*")
      entry["sha256"] = Digest::SHA256.hexdigest(bytes)

      expect(run_lineage_verifier(data)).to match([ false, a_string_including("не сходиться") ])
    end

    it "конверт, якого бракує, і конверт, на який ніхто не посилається, — відмова" do
      data = envelope_bundle
      missing = copy(data).tap { |b| b["qatt_envelopes"] = [] }
      stray = copy(data).tap { |b| b["qatt_envelopes"] << b["qatt_envelopes"].first.merge("sha256" => "ff" * 32) }

      expect(run_lineage_verifier(missing)).to match([ false, a_string_including("якого бандл не несе") ])
      expect(run_lineage_verifier(stray)).to match([ false, a_string_including("не посилається жоден лист") ])
    end

    # Дати судить час, запечатаний у листі: `received_at` і дата запису реєстрації — твердження емітента.
    it "реєстрація ключа чи прийом, заявлені ПІЗНІШЕ за найраніший лист, — відмова" do
      data = envelope_bundle
      late_key = copy(data).tap { |b| b["qatt_envelopes"].sole["key_registration"]["created_at"] = 1.minute.ago.utc.iso8601(6) }
      late_receipt = copy(data).tap { |b| b["qatt_envelopes"].sole["received_at"] = 1.minute.ago.utc.iso8601(6) }

      expect(run_lineage_verifier(late_key)).to match([ false, a_string_including("ключ зареєстровано ПІЗНІШЕ за найраніший лист") ])
      expect(run_lineage_verifier(late_receipt)).to match([ false, a_string_including("прийом заявлено ПІЗНІШЕ") ])
    end

    # Вибір за датою без ключа взяв би запис іншого ключа, зареєстрованого пізніше, — вічна хибна відмова.
    it "бере запис реєстрації САМЕ ключа, що перевірив конверт, а не останній за датою" do
      data = envelope_bundle
      travel_to(170.minutes.ago) { hw_key.register_attestation_key!("cd" * 32, user_id: operator.id) }

      entry = bundle["qatt_envelopes"].sole
      expect(entry["key_registration"]["public_key_hex"]).to eq(data["qatt_envelopes"].sole["public_key_hex"])
    end

    # Перекриті якорі несуть той самий v2-лист двічі; місткість конверта судиться по РІЗНИХ листах,
    # інакше легальне перекриття давало б хибну відмову «листів більше, ніж записів».
    it "той самий v2-лист під двома перекритими якорями місткість конверта не подвоює" do
      travel_to(3.hours.ago) { hw_key.register_attestation_key!(queen_key.raw_public_key.unpack1("H*"), user_id: operator.id) }
      sha = QattEnvelope.record!(envelope: envelope, gateway: gateway, public_key_hex: hw_key.reload.ed25519_public_key_hex,
                                 received_at: 150.minutes.ago)
      create(:telemetry_log, :ccm_leaf, tree: tree, created_at: 2.hours.ago, qatt_envelope_sha256: sha,
                                        ema_delta_t_s: 3600, growth_points: 38)
      late = anchor_confirmed!(status: :manual_review)
      travel_to(1.minute.from_now) { anchor_confirmed! }
      late.update!(status: :confirmed)

      expect(run_lineage_verifier(bundle)).to match([ true, a_string_including("anchored=2", "конвертів=1") ])
    end

    it "листів на конверт більше, ніж CCM-записів уміщає його шифртекст, — відмова" do
      expect(run_lineage_verifier(envelope_bundle(leaves: 2))).to match([ false, a_string_including("несе щонайбільше 1 CCM-записів, а листів на нього 2") ])
    end

    # Запис реєстрації й запечатану голову ланцюга файл несе, а рядків між ними — ні, і готового експорту їх немає.
    # Тож інструкція називає, з чого складається доказ, — і цей рецепт мусить сходитись на справжньому ланцюгу. Дату в
    # самому записі тримає лише хеш рядка ПЕРЕД ним: решта ланок сходиться й із підміненою.
    it "не шле аудитора по експорт, якого немає, а каже, з чого складається доказ дати ключа" do
      travel_to(4.hours.ago) { AuditLog.create!(user: operator, organization: organization, action: "earlier_row") }
      envelope_bundle
      AuditLog.create!(user: operator, organization: organization, action: "later_row", ip_address: "10.0.0.1")
      create(:telemetry_log, tree: tree, created_at: 2.minutes.ago)
      travel_to(1.hour.from_now) { anchor_confirmed! }
      data = bundle(to: 2.hours.from_now)
      registration = data["qatt_envelopes"].sole["key_registration"]

      before, rows = AuditLog.where(organization: organization).order(:id).partition { |row| row.id < registration["audit_log_id"] }
      expect(rows.size).to be > 1
      expect(rows.first.chain_payload).to include(registration["public_key_hex"], registration["created_at"])
      head = rows.reduce(before.last.chain_hash) do |previous, row|
        Digest::SHA256.hexdigest("#{previous}|#{row.chain_payload}").tap { |hash| expect(hash).to eq(row.chain_hash) }
      end
      expect(head).to eq(data["audit_chain_seals"].last["chain_head"])

      ok, out = run_lineage_verifier(data)
      expect(ok).to be(true), out
      expect(out).to include("chain_hash рядка ПЕРЕД записом (GENESIS, якщо запис перший)", "chain_hash = SHA256(попередній chain_hash|payload)",
                             "на час блока того якоря")
      expect(data["verification_instructions"]).to include(
        "chain_hash of the row BEFORE the registration (GENESIS if it is the first)", "chain_hash = SHA-256(previous chain_hash|payload)",
        "by the block time of that anchor", "the issuer's word"
      )
      expect(out + data["verification_instructions"]).not_to match(/експортом|AuditLog export|the export must/)
    end

    it "конверт без запису реєстрації проходить, але ✓ не обіцяє дати ключа" do
      expect(run_lineage_verifier(envelope_bundle(register: false)))
        .to match([ true, a_string_including("лише самоузгодженість", "без дати реєстрації ключа)") ])
    end

    it "битий запис секції — відмова з причиною, а не виняток" do
      data = envelope_bundle.tap { |b| b["qatt_envelopes"] << nil }

      expect(run_lineage_verifier(data)).to match([ false, a_string_including("qatt_envelopes[1] не є обʼєктом JSON") ])
    end
  end
end
