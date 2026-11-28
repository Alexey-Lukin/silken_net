#!/usr/bin/env ruby
# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Anchor payload-composition gate (ARCH.97).
#
# `EthereumAnchor.aggregate_payload` builds ONE pipe-joined string that becomes
# `leaf0` of the weekly Ethereum L1 state root. Its field composition — WHICH
# fields and IN WHAT ORDER — is mirrored in six places, and the mirror is what
# rots: E.53/E.54 added two fields and left the contract's NatSpec describing a
# 3-field formula for months. A stale mirror here is not cosmetic, because the
# document IS the instruction an external auditor follows to reproduce the hash:
# a wrong field order makes «anyone can verify this» false while every hash the
# backend produces stays internally consistent, so nothing ever goes red.
#
# ── CHECK A — composition parity (order-sensitive) ──────────────────────────
# Source of truth = the method itself: kwargs of the signature ∪ the order of
# `#{…}` slots in the returned string. Those two are compared to EACH OTHER
# first — a kwarg accepted and never interpolated is a field the caller believes
# it anchored and did not (silent evidence loss, the worst direction).
#
# ⛔ CHECK B (шкала decimal-колонок, ARCH.97) знято [DOC-T.131]: грошових сум у payload'і більше
# немає, numeric-колонок у DDL якоря — нуль, тож вісь лишилась без предмета й на порожній множині
# могла б лише abort-ити. Відбудовувати — лише разом із поверненням decimal-поля в leaf0, а це вже
# нова версія кореня (`05_04 §3`).
#
# ── CEILING (declared, per §Guard-craft #3) ─────────────────────────────────
# • Sees only the PIPE form. The kwarg form (`create!(active_tree_count:, …)`,
#   the return hash) was measured and deliberately EXCLUDED: it enumerates
#   COLUMNS, not the hashed string — it legitimately carries `state_root` and
#   legitimately orders fields differently. Including it produced a confident
#   false positive on the first run.
# • A segment that is not a canonical field NAME is checked POSITIONALLY only.
#   Real mirrors quote the service's LOCAL variables (`timestamp`,
#   `latest_chain_hash`) and method suffixes (`anchored_at.iso8601`); the gate
#   judges that such a segment sits in the right SLOT, never what it holds.
#   Consequence, stated plainly: renaming `chain_hash` to something wrong INSIDE
#   a doc example is invisible here.
# • Prose describing the payload in words does not exist for this gate.
# • Judges COMPOSITION and ORDER, never APPROPRIATENESS — a field that should
#   not be anchored at all passes, as long as all mirrors agree on it.
# • A mirror whose sequence count drifts from MIRRORS goes RED with both causes named
#   (a dropped field ⊥ a mention added/removed or a changed form), never passes vacuously
#   (§Guard-craft #10 — announcing failure and exiting 0 is worse than silence).
#
# Mutation-verified ×5 (2026-08-23), each class in isolation with a revert between: a field
# dropped from the NatSpec (the literal E.53/E.54 defect) · two fields swapped in
# the canon home · a column scale lowered to `(30,4)` · a kwarg accepted without
# an interpolation slot · a mirror's form erased entirely (must ABORT, not pass).
# Base and post-revert runs both exit 0. There is no spec for this script; this
# header is the only record that the proof was done.
# ⊕ Re-verified ×4 after the 3-field narrowing and CHECK B removal [DOC-T.131]: a field
# DROPPED from 05_01 and from 05_04 (the class a first ×2 run missed — silent GREEN in
# 05_01 until the per-mirror count) → RED naming the file; fields swapped in 05_04 → RED;
# a kwarg without a slot → RED; reverts byte-identical, post-revert exit 0.
#
# Pure Ruby, stdlib only, no Rails boot (UI.1 — every `docs_check` step must run
# without the app). Run: `ruby scripts/anchor_payload_sync.rb`
# Exit 0 = in sync; exit 1 = drift. Method/why → docs/00_06 §3.

ROOT  = File.expand_path("..", __dir__)
MODEL = File.join(ROOT, "app/models/ethereum_anchor.rb")

# Mirrors: every file that spells the composition out, with the number of parsed
# sequences it must yield. The count is load-bearing, not bookkeeping: with a
# 3-field canon the extraction minimum (3 segments) EQUALS the canon size, so a
# mirror that DROPS a field yields a 2-segment run that is never extracted — the
# literal E.53/E.54 defect would pass silently without the count [DOC-T.131].
# Price: a new spelling of the formula in a mirror needs its count bumped here.
MIRRORS = {
  "docs/05_04_Ethereum_L1_State_Anchor.md" => [ "канон-дім формули", 1 ],
  "docs/05_01_Multichain_Architecture.md"  => [ "дзеркало §4", 2 ],
  "docs/04_01_Data_Models_and_Entities.md" => [ "картка EthereumAnchor", 1 ],
  "docs/04_02_Business_Logic_and_Services.md" => [ "картка StateAnchorService", 1 ],
  "contracts/StateRootAnchor.sol"          => [ "NatSpec контракту", 1 ]
}.freeze

errors = []

# ── Source of truth ──────────────────────────────────────────────────────────
model = File.read(MODEL)

sig = model[/def self\.aggregate_payload\((.*?)\)\s*$/m, 1] or
  abort("anchor_payload_sync: сигнатуру `aggregate_payload` не розпарсено (форма змінилась?)")
kwargs = sig.scan(/(\w+):/).flatten

body = model[/def self\.aggregate_payload\(.*?\)\s*\n(.*?)\n  end/m, 1] or
  abort("anchor_payload_sync: тіло `aggregate_payload` не розпарсено (форма змінилась?)")
slots = body.scan(/\#\{(\w+)/).flatten
abort("anchor_payload_sync: у тілі `aggregate_payload` нема `\#{…}`-слотів (форма змінилась?)") if slots.empty?

# A kwarg accepted but never interpolated = evidence the caller believes it
# anchored and did not. Compared as SETS here (order is CHECK A's business).
if kwargs.sort != slots.sort
  (kwargs - slots).each do |k|
    errors << "`#{k}` приймається як kwarg `aggregate_payload`, але НЕ потрапляє в рядок — " \
              "викликач вважає поле заякореним, а воно не хешується (тиха втрата доказу)"
  end
  (slots - kwargs).each do |s|
    errors << "`#{s}` інтерполюється в payload, але не оголошений kwarg'ом — " \
              "значення приїде з зовнішньої змінної/методу, а не з аргументу"
  end
end

CANON = slots # порядок у РЯДКУ, не в сигнатурі: хешується саме він

# ── Extraction ───────────────────────────────────────────────────────────────
# Normalisation must survive all four spellings measured in the corpus:
#   1. `"#{a}|#{b}|…"`                      (Ruby, docs code-fence)
#   2. `"#{a}|#{b}|" \` + continuation line (Ruby line-continuation)
#   3. `a | b | …` split across two NatSpec ` * ` lines
#   4. `a \| b \| …`                        (inside a markdown TABLE cell)
def normalise(text)
  text
    .gsub(/\\\n\s*/, "")        # Ruby line-continuation
    .gsub(/\n\s*\*\s*/, " ")    # NatSpec ` * ` prefix on a wrapped line
    .gsub("\\|", "|")           # escaped pipe inside a markdown table cell
    .gsub(/[\#{}"]/, "")        # interpolation punctuation
end

# A composition claim = ≥3 pipe-joined identifier segments where at least two
# are canonical field names. Below that it is prose, not a claim about the hash.
# Each segment keeps only its BASE name (`anchored_at.iso8601` → `anchored_at`);
# a non-canonical base stays as-is and is judged by POSITION alone.
def pipe_sequences(text, canon)
  text.scan(/[a-z_][\w.]*(?:\s*\|\s*[a-z_][\w.]*){2,}/)
      .map { |hit| hit.split("|").map { |seg| seg.strip.split(".").first } }
      .select { |seq| (seq & canon).size >= 2 }
end

# ── CHECK A — every mirror agrees on composition AND order ───────────────────
MIRRORS.each do |rel, (label, expected)|
  path = File.join(ROOT, rel)
  abort("anchor_payload_sync: дзеркало #{rel} не існує (перейменовано?)") unless File.exist?(path)

  text = normalise(File.read(path))
  seqs = pipe_sequences(text, CANON)

  if seqs.size != expected
    errors << "#{rel} (#{label}): послідовностей полів #{seqs.size}, очікувалось #{expected} — " \
              "або з дзеркала ВИКИНУТО поле (коротша послідовність не витягується), або згадку " \
              "додано/знято чи форма змінилась (dead-mirror tripwire). Звір дзеркало; лічба — у MIRRORS"
  end

  seqs.uniq.each do |seq|
    detail = []

    if seq.size != CANON.size
      detail << "полів #{seq.size}, а формула має #{CANON.size} (#{seq.join('|')})"
    else
      # Позиційна звірка: канонічне ім'я мусить стояти у СВОЄМУ слоті;
      # неканонічний сегмент = локальна змінна прикладу, судимо лише місце.
      CANON.each_with_index do |field, i|
        next if seq[i] == field
        next unless CANON.include?(seq[i]) || seq.include?(field)

        detail << "слот #{i + 1} несе `#{seq[i]}`, а формула — `#{field}`"
      end
    end

    next if detail.empty?

    errors << "#{rel} (#{label}): склад payload'а розходиться з `aggregate_payload` — #{detail.join('; ')}. " \
              "Зовнішній аудитор, що йде за цим документом, відтворить ІНШИЙ хеш"
  end
end

if errors.empty?
  puts "✅ anchor_payload_sync: склад payload'а (#{CANON.size} полів) узгоджений у #{MIRRORS.size} дзеркалах"
  exit 0
end

warn "❌ anchor_payload_sync: розходження складу payload'а L1-якоря"
errors.each { |e| warn "   • #{e}" }
exit 1
