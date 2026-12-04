#!/usr/bin/env ruby
# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# Solidity signature-arity gate (DOC-T.89).
#
# `contracts/*.sol` is the code-SSOT of every on-chain function and event; the
# canon RESTATES those signatures. Until the W1 cut (2026-12-04) the declared home
# was `05_03` (§Функції, §Події and the mint-flow diagram), with a short «Ключові
# функції» summary for a different module's reader in `05_01`; W1 removed the SCC
# and Timelock contracts, those sections are tombstones now, and the one deployable
# surface left is `StateRootAnchor` — restated in `05_04` (its «Roles & Events»
# bullet and the flow diagram). Mirrors are WANTED — the same judgement the
# canonical-pin engine records for the Lorenz block — so the answer is not to
# delete them but to pin them.
#
# What rotted, and why nothing went red: E.60 Фаза 1б added `bytes32 archiveRoot`
# to `mint`/`mintForTree`/`_mintSCC`/`batchMint` and to the `CarbonMinted` /
# `ForestMinted` events, symmetrically on SCC and SFC, and updated
# `subgraph.yaml`. The canon kept the four-parameter form in twenty places, and
# the «Повна Матриця» went on certifying ✅ against a signature that neither the
# contract nor the subgraph uses — a document attesting to itself. Every
# reference gate stayed green because a reference gate judges whether a link
# resolves, never whether a sentence about the target is still true. The
# canonical-pin engine cannot reach this class either: it extracts `NAME = value`
# definitions, so it sees constants and is blind to parameter lists by
# construction. That is the hole this script fills.
#
# ── The axis: ARITY, and only arity ─────────────────────────────────────────
# The corpus spells one signature in four dialects — Solidity source
# (`function mint(address to, uint256 amount, …)`), the ABI/topic form
# (`CarbonMinted(indexed address,uint256,…)`), a NatSpec-ish table cell
# (`CarbonMinted(address indexed investor, …)`) and a bare heading. A gate keyed
# on the TEXT would know only the spellings its author happened to meet
# (§Guard-craft #75). Arity is the one property all four dialects agree on, and
# it is exactly what the drift moved (4 → 5). So the gate compares a number, not
# a string, and is dialect-proof by construction rather than by enumeration.
#
# ── ⛔ Declared ceiling — what a green run does NOT say ──────────────────────
#   * TYPES, ORDER, NAMES and MODIFIERS are unchecked. A doc that renames
#     `treeDid` → `did`, reorders two parameters, or drops `indexed` passes.
#     Those are cheaper drifts and they read as wrong to a human; a missing
#     parameter does not.
#   * A symbol declared in BOTH tokens (`mint`, `batchMint`, `slash`, `_update`,
#     `pause`) is judged against the UNION of the declared arities, because a
#     doc line carries no attribution to one contract. So an ASYMMETRIC change —
#     SCC grows a parameter, SFC does not — is invisible here. The symmetry that
#     makes the union safe today is a property of E.60, not an invariant; if the
#     two tokens ever diverge, this ceiling is the thing to revisit first.
#     ⊕ W1 (2026-12-04) removed both tokens: one contract is left, so the union
#     is exact until a second contract declares a shared symbol.
#   * Shorthand (`mint(bytes32)`, `batchMint(+bytes32)`) is deliberately OUT of
#     scope: it names the CHANGE, not the signature, and admitting it would put
#     the gate's precision at 27% (measured — 8 of 11 hits outside the two homes
#     were shorthand or a Ruby-call diagram). Two discriminators buy that back:
#     a candidate needs ≥2 top-level parameters, and no `:` — Solidity parameter
#     lists never contain one, Ruby kwarg diagrams always do.
#   * 🔴 An argument list written with NAMES ONLY — a CALL rather than a
#     declaration, e.g. a flow diagram's `mint(to, amount, treeDid)` or a Ruby
#     `client.transact(contract, "mint", …)` where the symbol is a STRING
#     argument — is invisible here, because it carries no type token, and the
#     type token is the single discriminator holding precision at 100%.
#     🔴 **Do not read the first draft of this paragraph: it said "two such
#     lines" and was wrong by 4×.** A hand sweep the same day found EIGHT,
#     across FIVE docs (`05_03` mint-flow ×2, `00_04` batchMint, `05_01`
#     diagram ×2, `05_02` transact ×2, `05_03` transact) — the author counted
#     the doc he was editing and generalised. So the honest statement is: this
#     blind zone is corpus-wide and its size is unknown until swept BY HAND;
#     when a signature changes, grep the flow diagrams AND the `transact(`
#     call sites, in every doc, not only the owner.
#     ⊕ W1 (2026-12-04): all eight sat on the mint surface and left with it; the
#     anchor's flow diagram in `05_04` is the call-site population that remains.
#     ⛔ **Widening was MEASURED and REFUSED — do not re-open it.** Dropping the
#     type-token requirement gives 78 candidates and 12 hits, of which 3 are
#     real: **25% precision**, i.e. a noisy advisory, which is a disabled gate.
#     The 9 false ones are legitimate house conventions — the semantic-pair
#     shorthand (`slashUpTo(investor, maxAmount)`, three deliberate sites), a
#     business-doc shorthand naming WHAT is minted (`mint(to, payout)`), plain
#     prose, and one pure collision on the word `state(` in a `gs://` comment.
#   * 🔴 A JSON **ABI object** — `{ "name": "mint", "inputs": ["address to", …] }`
#     or the verbose `{"internalType": …, "name": …, "type": …}` form — is a THIRD
#     blind shape, and it is NOT covered by either bullet above: it carries the
#     very type tokens the names-only bullet declares missing, yet no `mint(`
#     token at all, so the extractor never sees a candidate. Recorded because the
#     previous paragraph's own lesson is that an UNNAMED blind shape reads as
#     covered: `05_02` carried a three-input `mint` ABI through the whole
#     post-E.60 era while this gate ran green, and the item that finally caught
#     it (`ARCH.117`) had to state that the ceiling was narrower than the hole.
#     ⊕ Population MEASURED, not guessed (2026-08-29): the shape lives in exactly
#     TWO docs — `05_02` (`mint`, `batchMint`; both were drifted, both fixed that
#     day) and `05_04` (`storeStateRoot`, `getRootAtIndex`; both verified CORRECT
#     against `contracts/StateRootAnchor.sol` — the negative is written down so
#     the next pass does not re-measure it). Widening is not proposed: at two
#     homes the honest carrier is this line plus the hand-sweep reflex above.
#     ⊕ W1 (2026-12-04): the `05_02` mint ABI went with the mint (Крок E is a
#     tombstone), so the shape's live population is the `05_04` pair alone.
#
# ── Perimeter ───────────────────────────────────────────────────────────────
# ALL of `docs/**/*.md`, not a named allow-list. Measured before enabling: 44
# candidates corpus-wide, 20 of them drifted, and after the two discriminators
# ZERO false positives — so the wide perimeter is free, and it catches the next
# restatement wherever someone writes it. `docs/**` and `contracts/**` are both
# already inside the `changes:` filter of docs.yml; without that this gate would
# be decorative (§Guard-craft #1).
#
# Victory here is NOT an empty set (§Guard-craft #61): the legitimate
# restatements must keep matching, and that live population is what proves the
# gate is still looking (24 when written; after the W1 cut removed SCC and Timelock
# it is the anchor's own — run the script for the number, it prints it). It prints the green count for exactly that reason — a
# candidate count that silently falls to zero means the extraction broke, not
# that the corpus got clean.
#
# Mutation-verified ×3, and the first attempt is worth recording because it
# FAILED to discriminate for two separate reasons, both instructive:
#   (1) mutating `mintForTree` proved nothing — that symbol appears in the canon
#       only as a bare `mintForTree()` mention, i.e. it is not in the set this
#       gate judges, and a no-op mutation is indistinguishable from a blind gate;
#   (2) mutating `mint` in ONE contract also stayed green — `mint` is declared in
#       both tokens, so the union ceiling above swallowed it. That is not a bug
#       found during verification; it is the declared ceiling demonstrating
#       itself, and it is the strongest argument for re-reading this header the
#       day SCC and SFC stop changing symmetrically.
# The three that DO discriminate: a parameter removed SYMMETRICALLY from both
# contracts (reds 6 named doc sites), a parameter removed from ONE doc line
# (reds exactly that line), and a broken `DECL` regex (aborts loudly — it must
# never report a clean tree on an empty truth set). Files restored byte-identical
# after each. There is no spec for this script; this header is the only record.

require "pathname"

ROOT = Pathname.new(File.expand_path("..", __dir__))
CONTRACTS_GLOB = "contracts/*.sol"
DOCS_GLOB = "docs/**/*.md"

# A parameter list is a candidate only if it looks like Solidity.
TYPE_TOKEN = /\b(?:address|uint\d*|int\d*|bytes\d*|string|bool)\b/
MIN_PARAMS = 2

# Top-level `function` / `event` declarations are indented exactly four spaces in
# every contract here (contract-body scope). Nested/interface declarations are
# deliberately out of the truth set — the canon restates the deployable surface.
DECL = /^\s{4}(?:function|event)\s+(\w+)\s*\(/

# Slice the balanced parenthesis run starting at `open_idx`. A naive `[^)]*`
# truncates `keccak256(bytes(treeDid))` and reports a WRONG arity, which is the
# failure that would make this gate's own numbers untrustworthy.
def balanced_inner(str, open_idx)
  depth = 0
  idx = open_idx
  while idx < str.length
    case str[idx]
    when "(" then depth += 1
    when ")"
      depth -= 1
      return str[(open_idx + 1)...idx] if depth.zero?
    end
    idx += 1
  end
  nil
end

# Split on commas at nesting depth 0 — `string[] calldata treeDids` and
# `mapping(a => b) x` must each stay ONE parameter.
def split_top_level(inner)
  depth = 0
  parts = [ +"" ]
  inner.each_char do |char|
    case char
    when "(", "[" then depth += 1
      parts.last << char
    when ")", "]" then depth -= 1
      parts.last << char
    when ","
      depth.zero? ? parts << +"" : parts.last << char
    else parts.last << char
    end
  end
  parts.map(&:strip).reject(&:empty?)
end

def declared_arities
  truth = {}
  Dir.chdir(ROOT) { Dir[CONTRACTS_GLOB].sort }.each do |rel|
    source = (ROOT + rel).read
    source.scan(DECL) do
      name = Regexp.last_match(1)
      open_idx = source.index("(", Regexp.last_match.begin(1))
      inner = balanced_inner(source, open_idx)
      next unless inner

      (truth[name] ||= []) << split_top_level(inner).size
    end
  end
  truth.transform_values(&:uniq)
end

def scan_docs(truth)
  candidates = 0
  violations = []
  Dir.chdir(ROOT) { Dir[DOCS_GLOB].sort }.each do |rel|
    (ROOT + rel).each_line.with_index(1) do |line, lineno|
      truth.each_key do |name|
        pos = 0
        while (found = line.index(/(?<![\w.])#{Regexp.escape(name)}\s*\(/, pos))
          open_idx = line.index("(", found)
          inner = balanced_inner(line, open_idx)
          pos = open_idx + 1
          next unless inner
          next unless inner.match?(TYPE_TOKEN)
          next if inner.include?(":") # Ruby kwarg diagram, not a Solidity list

          params = split_top_level(inner)
          next if params.size < MIN_PARAMS # shorthand `mint(bytes32)` — see ceiling

          candidates += 1
          next if truth[name].include?(params.size)

          violations << [ rel, lineno, name, params.size, truth[name], line.strip ]
        end
      end
    end
  end
  [ candidates, violations ]
end

truth = declared_arities
if truth.empty?
  warn "❌ solidity_signature_arity: НУЛЬ декларацій витягнуто з #{CONTRACTS_GLOB} — " \
       "зламана екстракція, не чисте дерево. Перевір DECL-регекс."
  exit 1
end

candidates, violations = scan_docs(truth)

if violations.empty?
  puts "✅ Solidity signature arity: #{candidates} переказів сигнатур у docs/ — усі несуть " \
       "арність контракту (#{truth.size} символів у джерелі)."
  exit 0
end

warn "❌ Solidity signature arity — #{violations.size} із #{candidates} переказів розійшлись із contracts/*.sol:"
violations.each do |rel, lineno, name, actual, expected, text|
  warn "   #{rel}:#{lineno}  #{name}: #{actual} параметр(и) ≠ #{expected.join('/')} у контракті"
  warn "        #{text[0, 150]}"
end
warn ""
warn "   Лік: звірити переказ із декларацією в contracts/*.sol (ДЖЕРЕЛО), не навпаки."
warn "   Гейт судить ЛИШЕ арність — типи/порядок/імена лишаються на очах ревʼюера."
exit 1
