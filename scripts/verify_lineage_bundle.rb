#!/usr/bin/env ruby
# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

#
# scripts/verify_lineage_bundle.rb — офлайн-верифікатор lineage-бандла організації
# (ARCH.12, схема `silken.mrv.windows.v2`). Pure Ruby, БЕЗ Rails/БД/мережі — аудитор ганяє його
# на власній машині проти bundle-файлу і довіряє лише on-chain кореням.
#
# Бандл — вікна (якір, кластер): усе листя кластера в тижневому вікні якоря [DOC-T.131].
# Крипто-перевірки (все — з самого файлу):
#   1. leaf_cid == CidGenerator.cidv1(canonical payload)  (цілісність вмісту)
#   2. payload.telemetry_log_id == leaf-id (лист не «переїхав» з чужого запису)
#   3. субкорінь вікна ПЕРЕРАХОВАНО з усього його листя в порядку масиву: збіг зі збереженим —
#      `anchored`; розбіжність або субкореня в якорі немає — `subroot_diverged`, і це ЛІЧБА, не
#      падіння (⚖️ ARCH.70: причину — переїзд, ретеншн чи підміну — емітент не ізолює); мітка
#      статусу з файлу виводиться, а не приймається — розбіжна мітка = відмова
#   4. збережений субкорінь + tier2-шлях → state_root якоря
#   5. форма листа за версією (lib/leaf_payload_shape.rb): точні ключі v1/v2, у v2 — DID у перших
#      4 байтах сирого кадру = device_uid; невідома версія — відмова; той самий сирий кадр під
#      РІЗНИМИ листами — відмова (ловить ДОСЛІВНИЙ повтор — кадр, що виглядає унікальним, власник
#      ключа вигадає)
#   6. один telemetry_log_id на весь бандл — один leaf_cid (той самий лист легально стоїть під
#      двома якорями з перекритими вікнами); у межах вікна лист не повторюється; якір не
#      повторюється; у межах якоря вікно кластера, запис і збережений субкорінь — по одному разу
#      (бандл групує за поточною приналежністю — дерево зараз в одному кластері), а мітка
#      кластера — з набору `cluster_ids`
#   7. [FW.66 (Б) · S8b] вміст листа v2 понад кадр: бали = 0 або формула v2 від ema_delta_t_s
#      (заморожена разом із версією листа; нуль при додатній формулі — «утримано», рахується);
#      конверти QATT: sha256 = хеш байтів, рамка конверта, Ed25519-підпис Королеви над ним і її
#      UID (OpenSSL, строгий S < L — самоперевірка на векторі RFC 8032 перед першим конвертом);
#      кожен v2-лист із хешем знаходить свій конверт, зайвий конверт — відмова; запис реєстрації
#      ключа (якщо є) — той самий ключ і до прийому конверта
#   8. [ARCH.122] печатка на КОЖНОМУ якорі бандла й лише на них: SHA256(рядок агрегату) = leaf0 →
#      tier2-шлях → state_root якоря; голова ланцюга організації → корінь голів (поле ланцюга в тому
#      рядку) — якщо на мить якоря ланцюг був
#   9. дати не суперечать одна одній: `anchored_at` якоря = дата, запечатана в рядку агрегату; кожен
#      лист (його created_at — під CID) створено в межах вікна; вікно закрито не пізніше за якір і
#      перетинає період бандла
#
# Межа довіри (свідома, задекларована): повнота — лише В МЕЖАХ поданих вікон. Які кластери
# організації й які якорі (тижні) подано — issuer-asserted: звʼязок кластер → організація живе в БД
# емітента, межі вікна в leaf0 не входять, а мітка `cluster_id` вікна в корінь не хешується
# (tier2-листя — голі субкорені), тож файл доводить, ЯКИЙ субкорінь складає листя, а не чий він.
# Листя перегруповано за ПОТОЧНОЮ приналежністю дерев: переїзд дерева, ретеншн чи знищення дерева
# дають `subroot_diverged` легітимно, а кластер, переданий іншій організації, розбіжності не дає —
# його минулі вікна їдуть у бандл нового власника (дрейф атрибуції). Сум токенів бандл не несе (лист
# v2 лишається з балами кадру до зважування). Лист v2 зобовʼязує щодо ІДЕНТИЧНОСТІ кадру ефіру, не
# щодо виміру: кадр — шифртекст сесійним ключем вузла, який ратчет знищує, тож MIC і вміст перевіряє
# лише власник ключа, поки той живий. Підпис конверта доводить, що його підписав ключ, НАЗВАНИЙ у
# бандлі; що це ключ Королеви, каже запис реєстрації видавця (`key_registration`), а дати того
# запису файл не доводить: він несе запис і запечатану голову ланцюга AuditLog організації (крок 8),
# рядків між ними — ні, і готового експорту їх немає. Їх дає видавець, разом із `chain_hash` рядка
# ПЕРЕД записом: дату в самому записі тримає лише цей хеш (рецепт — у виводі). Що кадр листа лежить
# усередині конверта — issuer-asserted: шифртекст під ключем Королеви. Дати файлу — годинник
# видавця, запечатана теж: крок 9 ловить суперечність, а не задню дату. On-chain звірка state_root —
# людина: tx МУСИТЬ таргетити канонічний StateRootAnchor-контракт; адресу `anchor_contract` звіряй з
# НЕЗАЛЕЖНИМ джерелом (канон проєкту / офіційний сайт), не з цим файлом; час бери з
# `rootTimestamps` того ж контракту.
#
# Usage: ruby scripts/verify_lineage_bundle.rb bundle.json
# Exit: 0 = всі перевірки пройшли; 1 = будь-яка відмова, крім розбіжності субкореня вікна (вона лічиться);
# бандл без жодного вікна — теж відмова.
#

require "json"
require "digest"
require "time"
require_relative "../lib/merkle_tree"
require_relative "../lib/cid_generator"
require_relative "../lib/leaf_payload_shape"
require_relative "../lib/qatt_envelope_signature"

abort "Usage: ruby scripts/verify_lineage_bundle.rb <bundle.json>" if ARGV.empty?

# Анти-smuggling: JSON з дубль-ключами (людина бачить перший, парсер бере
# останній) відкидається на вході — класика атак на JSON-верифікатори.
# ДВОШАРОВО: json ≥ 2.20 — нативний `allow_duplicate_key: false` (C-парсер
# дедуплікує ДО виклику []=, тож object_class-override там СЛІПИЙ — fable №2
# емпірично); старші json опцію мовчки ігнорують, але їхній парсер кличе []=
# на кожен ключ → StrictHash ловить. Захист не залежить від версії на машині
# аудитора.
class StrictHash < Hash
  def []=(key, value)
    raise JSON::ParserError, "duplicate JSON key: #{key.inspect}" if key?(key)

    super
  end
end

begin
  bundle = JSON.parse(File.read(ARGV[0]), object_class: StrictHash, allow_duplicate_key: false)
rescue JSON::ParserError => e
  abort "✗ Bundle відхилено: #{e.message}"
end
SCHEMA = "silken.mrv.windows.v2"
unless bundle["schema"] == SCHEMA
  abort "✗ Невідома схема: #{bundle['schema']} (цей верифікатор читає #{SCHEMA}). У старішому бандлі дату якоря " \
        "звірити нема з чим — попроси видавця зібрати його заново за той самий період."
end

failures = []
anchored_windows = 0
diverged_windows = 0
anchored_leaves = 0
total_leaves = 0
trees = {}
raw_seen = {}
id_cid = {}
v2_payloads = {} # leaf_cid → payload: той самий лист під двома якорями рахується раз
cluster_ids = Array(bundle["cluster_ids"])
anchored_at_by_root = {}
anchor_ids = []

bundle.fetch("anchors").each do |anchor|
  state_root = anchor.fetch("state_root")
  label = "якір ##{anchor['id']}"
  failures << "#{label}: якір повторюється в бандлі" if anchored_at_by_root.key?(state_root) || anchor_ids.include?(anchor["id"])
  anchored_at_by_root[state_root] = anchor["anchored_at"]
  anchor_ids << anchor["id"]
  # 9. Межі вікна й період у корінь не входять, тож довести їх нема чим — але суперечити листю й
  # запечатаній даті вони не сміють: сервіс вибирає листя рівно цими межами
  window_from = anchor["window_from"] && Time.iso8601(anchor["window_from"])
  window_to = Time.iso8601(anchor["window_to"].to_s)
  failures << "#{label}: вікно закрито пізніше за дату якоря" if window_to > Time.iso8601(anchor["anchored_at"].to_s)
  if window_to < Time.iso8601(bundle.dig("period", "from").to_s) ||
     (window_from && window_from >= Time.iso8601(bundle.dig("period", "to").to_s))
    failures << "#{label}: вікно не перетинає періоду бандла"
  end
  seen_clusters = {}
  seen_logs = {}
  seen_subroots = {}

  anchor.fetch("windows").each do |window|
    cluster_id = window["cluster_id"]
    wlabel = "#{label} / кластер #{cluster_id.inspect}"
    failures << "#{wlabel}: вікно кластера повторюється в межах якоря" if seen_clusters.key?(cluster_id)
    seen_clusters[cluster_id] = true
    failures << "#{wlabel}: кластера немає в поданому наборі cluster_ids" unless cluster_ids.include?(cluster_id)

    cids = []
    outside = 0
    window.fetch("leaves").each do |leaf|
      total_leaves += 1
      log_id = leaf.fetch("telemetry_log_id")
      payload = leaf.fetch("payload")
      cids << leaf["leaf_cid"]

      # 1. Цілісність payload → CID
      recomputed_cid = CidGenerator.cidv1(payload)
      unless recomputed_cid == leaf.fetch("leaf_cid")
        failures << "#{wlabel} / log #{log_id}: payload → CID mismatch (#{recomputed_cid} ≠ #{leaf['leaf_cid']})"
        next
      end

      # 2. Лист прив'язаний до власного запису
      unless payload["telemetry_log_id"] == log_id
        failures << "#{wlabel} / log #{log_id}: payload.telemetry_log_id #{payload['telemetry_log_id'].inspect} ≠ leaf-id"
      end
      trees[payload["device_uid"]] = true
      created_at = Time.iso8601(payload["created_at"].to_s)
      outside += 1 unless created_at <= window_to && (window_from.nil? || created_at > window_from)
      # Вікно, скопійоване під іншою міткою, несе ті самі записи, а бандл групує за поточною
      # приналежністю — дерево зараз в одному кластері, тож запис стоїть в одному вікні якоря
      failures << "#{wlabel} / log #{log_id}: запис уже стоїть у цьому якорі" if seen_logs.key?(log_id)
      seen_logs[log_id] = true
      # 5. Форма за версією й повтор сирого кадру під РІЗНИМИ листами
      shape_errors = LeafPayloadShape.errors(payload)
      shape_errors.each { |err| failures << "#{wlabel} / log #{log_id}: #{err}" }
      v2_payloads[leaf["leaf_cid"]] = payload if LeafPayloadShape.version_of(payload) == 2 && shape_errors.empty?
      # 6. Той самий запис — завжди той самий лист
      first_cid_for_id = (id_cid[log_id] ||= leaf["leaf_cid"])
      failures << "#{wlabel} / log #{log_id}: той самий запис стоїть під іншим листом" unless first_cid_for_id == leaf["leaf_cid"]
      if (raw = payload["raw_record"])
        first_cid = (raw_seen[raw] ||= leaf["leaf_cid"])
        failures << "#{wlabel} / log #{log_id}: сирий кадр уже стоїть під іншим листом — повтор кадру" unless first_cid == leaf["leaf_cid"]
      end
    end

    repeated = cids.tally.select { |_cid, n| n > 1 }.keys
    failures << "#{wlabel}: лист повторюється в межах вікна (#{repeated.size})" if repeated.any?
    failures << "#{wlabel}: листів, створених поза вікном якоря, — #{outside}" if outside.positive?

    # 3. Субкорінь з УСЬОГО листя вікна проти збереженого; статус виводиться, мітка судиться
    stored = window["stored_subroot"]
    failures << "#{wlabel}: збережений субкорінь уже стоїть під іншою міткою цього якоря" if !stored.nil? && seen_subroots.key?(stored)
    seen_subroots[stored] = true unless stored.nil?
    derived = !stored.nil? && MerkleTree.root(cids) == stored ? "anchored" : "subroot_diverged"
    unless window["status"] == derived
      failures << "#{wlabel}: мітка #{window['status'].inspect} розходиться з перерахунком (#{derived})"
    end
    # 4. Збережений субкорінь → state_root (і для розбіжного вікна: заява емітента про якір мусить бути заякорена)
    if !stored.nil? && !MerkleTree.verify(stored, Array(window["tier2_path"]), state_root)
      failures << "#{wlabel}: tier2 path не веде від збереженого субкореня до state_root якоря"
      next
    end
    if derived == "anchored"
      anchored_windows += 1
      anchored_leaves += cids.size
    else
      # [ARCH.70 ⚖️ 2026-08-29] Окремий рахунок, але НЕ падіння — і це присуд, не поблажливість:
      # розбіжність однаково настає від легітимного переїзду дерева чи ретеншну й від підміни
      # payload'а; падати на неоднозначному факті означало б стверджувати tamper без доказу.
      diverged_windows += 1
    end
  end
rescue ArgumentError, TypeError => e
  failures << "якір ##{anchor['id']}: #{e.message}"
end
# Розбіжне вікно — лічба (ARCH.70), а жодного вікна — це файл, у якому доводити нема чого: ✓ над ним
# читалось би як свідчення.
if bundle["anchors"].all? { |a| a["windows"].empty? }
  failures << "у бандлі немає жодного вікна: не та організація чи період, або якоря ще не підтверджено"
end

# 7. Конверти QATT: секція несе рівно ті, на які посилається v2-листя
envelopes = bundle["qatt_envelopes"]
failures << "бандл без масиву qatt_envelopes" unless envelopes.is_a?(Array)
envelopes = [] unless envelopes.is_a?(Array)
if envelopes.any? && !QattEnvelopeSignature.self_test
  abort "✗ Самоперевірка Ed25519 не пройшла (вектор RFC 8032 і відмова мутації S + L) — " \
        "OpenSSL цієї машини не годиться для перевірки підписів Королеви."
end

# Час, який лист ЗАПЕЧАТУЄ (created_at у payload під CID), — єдиний якір дати, що його емітент
# заднім числом не пересуне; `received_at` і дата запису реєстрації — його ж твердження. Допуск —
# розбіжність годинників хостів (прийом, воркер, фабрика): хибна відмова заякореного бандла була б
# вічною, а п'ять хвилин атаці «зареєструвати ключ після листа» нічого не дають.
CLOCK_SKEW_S = 300
leaves_by_envelope = v2_payloads.values.select { |p| p["qatt_envelope_sha256"] }.group_by { |p| p["qatt_envelope_sha256"] }
envelope_shas = {}
unregistered = 0
foreign_org = 0
envelopes.each_with_index do |env, i|
  unless env.is_a?(Hash)
    failures << "qatt_envelopes[#{i}] не є обʼєктом JSON"
    next
  end
  sha = env["sha256"]
  label = "конверт #{sha.to_s[0, 16]}…"
  unless sha.is_a?(String) && sha.match?(LeafPayloadShape::SHA256_HEX) && sha == sha.downcase &&
         env["envelope"].is_a?(String) && env["envelope"].match?(/\A(?:\h\h)+\z/) && env["envelope"] == env["envelope"].downcase
    failures << "#{label}: sha256 / envelope не нижній hex"
    next
  end
  failures << "#{label}: повторюється в секції" if envelope_shas.key?(sha)
  envelope_shas[sha] = true
  bytes = [ env["envelope"] ].pack("H*")
  failures << "#{label}: sha256 ≠ хеш байтів конверта" unless QattEnvelopeSignature.sha256(bytes).unpack1("H*") == sha
  failures << "#{label}: рамка конверта QATT v2 не ціла" unless QattEnvelopeSignature.shape_ok?(bytes)
  unless QattEnvelopeSignature.verify(bytes, uid: env["gateway_uid"], public_key_hex: env["public_key_hex"])
    failures << "#{label}: підпис Королеви #{env['gateway_uid'].inspect} ключем #{env['public_key_hex'].to_s[0, 16]}… не сходиться"
  end

  leaves = leaves_by_envelope.fetch(sha, [])
  # Кожен CCM-запис займає в шифртексті 31 Б (кадр ефіру + RSSI), тож листів на конверт не більше.
  capacity = [ bytes.bytesize - QattEnvelopeSignature::MIN_LEN, 0 ].max / 31
  failures << "#{label}: несе щонайбільше #{capacity} CCM-записів, а листів на нього #{leaves.size}" if leaves.size > capacity
  first_leaf_at = leaves.map { |p| Time.iso8601(p["created_at"].to_s) }.min
  if first_leaf_at && Time.iso8601(env["received_at"].to_s) > first_leaf_at + CLOCK_SKEW_S
    failures << "#{label}: прийом заявлено ПІЗНІШЕ за найраніший лист, що на конверт посилається"
  end

  registration = env["key_registration"]
  if registration.nil?
    unregistered += 1
  elsif !registration.is_a?(Hash)
    failures << "#{label}: key_registration не є обʼєктом JSON"
  elsif registration["gateway_uid"] != env["gateway_uid"] || registration["public_key_hex"] != env["public_key_hex"]
    failures << "#{label}: запис реєстрації ##{registration['audit_log_id']} — інший шлюз або ключ, ніж підписав конверт"
  else
    foreign_org += 1 unless registration["organization_id"] == bundle.dig("organization", "id")
    if first_leaf_at && Time.iso8601(registration["created_at"].to_s) > first_leaf_at + CLOCK_SKEW_S
      failures << "#{label}: ключ зареєстровано ПІЗНІШЕ за найраніший лист, що на конверт посилається (##{registration['audit_log_id']})"
    end
  end
rescue ArgumentError, TypeError => e
  failures << "конверт #{env.is_a?(Hash) ? env['sha256'].to_s[0, 16] : i}…: #{e.message}"
end
shas_in_order = envelopes.map { |e| e.is_a?(Hash) ? e["sha256"].to_s : "" }
failures << "qatt_envelopes не впорядковано за sha256" unless shas_in_order == shas_in_order.sort

referenced = leaves_by_envelope.keys
(referenced - envelope_shas.keys).each { |sha| failures << "лист посилається на конверт #{sha[0, 16]}…, якого бандл не несе" }
(envelope_shas.keys - referenced).each { |sha| failures << "конверт #{sha[0, 16]}… — на нього не посилається жоден лист" }
without_envelope = v2_payloads.values.count { |p| p["qatt_envelope_sha256"].nil? }
held = v2_payloads.values.count { |p| LeafPayloadShape.v2_points_held?(p) }

# 8. [ARCH.122] Печатка на кожному якорі бандла: SHA256(рядок агрегату) = leaf0, leaf0 → state_root —
# для обох статусів, бо в рядку запечатано дату якоря (9), і мітка «ланцюга не було» не сміє від неї
# рятувати. Голова ланцюга організації → корінь голів (поле ланцюга в рядку); що key_registration —
# предок цієї голови, з файлу не видно (шапка).
chains_sealed = 0
chains_absent = 0
seal_roots = []
Array(bundle["audit_chain_seals"]).each do |seal|
  root = seal["state_root"]
  seal_roots << root
  label = "печатка ланцюга / якір ##{seal['anchor_id']}"
  payload = seal["aggregate_payload"].to_s
  fields = payload.split("|", -1)
  if fields.size != 3 || fields[1] !~ /\A(?:\h{64}|GENESIS)\z/
    failures << "#{label}: рядок агрегату не тієї форми (3 поля, поле ланцюга — друге, 64 hex)"
    next
  elsif !MerkleTree.verify(Digest::SHA256.hexdigest(payload), Array(seal["tier2_path"]), root)
    failures << "#{label}: рядок агрегату не веде до state_root якоря"
    next
  elsif anchored_at_by_root[root] != fields[2]
    failures << "#{label}: дата якоря у файлі #{anchored_at_by_root[root].inspect}, а запечатано #{fields[2].inspect}"
  end

  case seal["status"]
  when "no_chain_at_anchor"
    chains_absent += 1
  when "sealed"
    if seal["organization_id"] != bundle.dig("organization", "id")
      failures << "#{label}: печатка іншої організації (#{seal['organization_id'].inspect})"
    elsif !MerkleTree.verify("#{seal['organization_id']}|#{seal['chain_head']}", Array(seal["chain_path"]), fields[1])
      failures << "#{label}: голова ланцюга не веде до кореня голів у рядку агрегату"
    else
      chains_sealed += 1
    end
  else
    failures << "#{label}: невідомий статус #{seal['status'].inspect}"
  end
end
# Печатка — на КОЖЕН якір бандла й лише на них: інакше емітент пропустив би печатку чи підклав
# чужу, а ✓ однаково обіцяв би «ланцюг запечатано».
(anchored_at_by_root.keys - seal_roots).each { |root| failures << "якір #{root.to_s[0, 16]}…: печатки ланцюга в бандлі немає" }
(seal_roots - anchored_at_by_root.keys).uniq.each { |root| failures << "печатка ланцюга для якоря #{root.to_s[0, 16]}…, якого бандл не несе" }
failures << "audit_chain_seals: на один якір — одна печатка" if seal_roots.size != seal_roots.uniq.size

puts "── Lineage bundle: #{bundle['anchors'].size} якор(і) · кластерів подано=#{cluster_ids.size} " \
     "(org #{bundle.dig('organization', 'id')}, #{bundle.dig('period', 'from')}..#{bundle.dig('period', 'to')})"
puts "   вікна anchored=#{anchored_windows} subroot_diverged=#{diverged_windows} · " \
     "листя=#{total_leaves} (у заякорених вікнах #{anchored_leaves}) · дерев=#{trees.size}"
puts "   ⚠️  Повнота — лише В МЕЖАХ поданих вікон: які кластери й які якорі (тижні) подано, — на слові " \
     "емітента (звʼязок кластер → організація живе в його БД, межі вікна в leaf0 не входять), і мітка " \
     "кластера вікна теж: tier2-листя — голі субкорені. subroot_diverged дає й легітимна причина " \
     "(переїзд дерева, ретеншн, знищення дерева) — верифікатор її від підміни не відрізняє; кластер, " \
     "переданий іншій організації, лишається anchored у бандлі нового власника. Сум токенів бандл не несе."
if (tail = bundle["pending_anchor"])
  puts "   ⚠️  pending_anchor: листів після останнього підтвердженого якоря (#{tail['after'] || 'підтверджених якорів ще немає'}) до " \
       "#{tail['until']} — #{tail['leaf_count']}; під підтвердженим якорем їх немає, і бандл їх не несе."
end
if chains_sealed.positive? || chains_absent.positive?
  puts "   ланцюг AuditLog організації: запечатано якорями=#{chains_sealed} · без ланцюга на мить якоря=#{chains_absent}. " \
       "⚠️ «Без ланцюга на мить якоря» — заява емітента, файл її не доводить."
end
if v2_payloads.any?
  puts "   v2: листів=#{v2_payloads.size} · бали утримано=#{held} (причину лист не несе) · " \
       "без конверта=#{without_envelope} (батч не атестовано) · конвертів=#{envelopes.size} · " \
       "ключ без запису реєстрації=#{unregistered} · Королев інших організацій=#{foreign_org}"
  puts "   ⚠️  Підпис конверта доводить ключ, НАЗВАНИЙ у бандлі. Що він Королевин, каже запис реєстрації видавця " \
       "(key_registration), а дати того запису файл не доводить: він несе запис і запечатану голову ланцюга AuditLog, " \
       "рядків між ними — ні, і готового експорту їх немає. Попроси їх у видавця: payload і chain_hash кожного рядка від " \
       "запису включно до голови, запечатаної якорем, а ще chain_hash рядка ПЕРЕД записом (GENESIS, якщо запис перший) — " \
       "без нього підміненої дати в самому записі не видно. Кожен chain_hash = SHA256(попередній chain_hash|payload). " \
       "Зійшлось — запис із цією датою стояв у ланцюгу на час блока того якоря; доти дата — слово видавця. Для Королеви " \
       "іншої організації бракує ще й голови ЇЇ ланцюга."
  puts "   ⚠️  Вхід ema_delta_t_s і бали — твердження сервера (перевірено лише їхню узгодженість за формулою v2); " \
       "що кадр листа лежить у конверті — issuer-asserted."
  if unregistered.positive?
    puts "   ⚠️  #{unregistered} конверт(и) без запису реєстрації ключа: їхній підпис доводить лише " \
         "самоузгодженість бандла — емітент, що вигадав рядки, вигадав би й ключ."
  end
end

if anchored_windows.zero?
  puts "   ⚠️  ЖОДНЕ вікно не збіглося з якорем — ланцюг листя до on-chain кореня НЕ доведено."
end

if bundle["anchors"].any?
  contract = bundle["anchor_contract"]
  puts "   Звір state_root(и) on-chain сам (StateRootAnchor):"
  puts "   ⚠️  tx МУСИТЬ таргетити контракт #{contract || '(anchor_contract не задано — pre-deploy)'}" \
       " — адресу звіряй з НЕЗАЛЕЖНИМ джерелом (канон/сайт), не з цим файлом."
  puts "   ⚠️  Час теж бери звідти: rootTimestamps(0x<корінь>) дає час блока, а 0 — кореня там немає (відкочена tx " \
       "таргетить той самий контракт). Дата біля кореня — заява видавця: ланцюг доводить, що дані існували на час " \
       "блока, а не що вони такі давні."
  bundle["anchors"].each do |a|
    puts "     0x#{a['state_root']} · заявлено #{a['anchored_at']} → #{a['etherscan_url'] || '(tx ще без etherscan-URL)'}"
  end
end

if failures.any?
  puts "✗ ВІДМОВА (#{failures.size}):"
  failures.each { |f| puts "   · #{f}" }
  exit 1
end

claim = envelopes.any? ? " + підписи конвертів QATT" : ""
claim += " + печатка ланцюга AuditLog" if chains_sealed.positive?
claim += " (#{unregistered} — без дати реєстрації ключа)" if unregistered.positive?
puts "✓ Перевірки пройшли (leaf-CID + субкорені: збіглись=#{anchored_windows}, розбіжні=#{diverged_windows} (не доведені) + tier2#{claim})."
exit 0
