#!/usr/bin/env bash
# compact_lock.sh — after a compaction, the first repo edit stops ONCE until a skill
# file is read [DOC-T.122].
#
# Measured 2026-10-17 over 31 transcripts: compaction hands the invoked skills back
# cut at ~19.9k CHARACTERS of body — the same point in every domain — so a long skill
# loses its tail (the Gotchas of memory-maintenance and ssot-maintenance, the
# Guard-craft pointer, in-silico's When Modifying, legal-business's gate traps) and
# every companion file is out of context. Each skill's DESCRIPTION names its
# companions, but the skill listing is NOT re-injected after compaction (documented,
# verified 2026-10-17, DOC-T.123), so after the cut only the re-attached heads of
# already-invoked skills name them — and 11 of 13 repo edits after a compaction were
# made without reading one. A pointer the reader may not even have is no carrier;
# this is a LOCK, one file, three stances:
#   --arm      SessionStart, matcher `compact`: arm this session — and reset the memory
#              gate's once-per-session WRITE-TIME marker, whose line compaction dropped
#   --release  PostToolUse Read of any `.claude/skills/*/*.md`: disarm
#   (none)     PreToolUse Edit|Write of a file inside this repo while armed: DENY once,
#              and record that it fired, so the retry passes
# No transcript parsing and no per-domain map: any skill file counts — the lock buys
# one re-orientation, not a verdict on which skill the edit needed.
# ⚠️ Ceilings, named: a skill read through Bash (`sed -n`, `cat`) does not disarm it
# (the one stop still comes, and its reason says Read); files outside the repo — the
# memory corpus, the scratchpad — pass untouched, the memory gate guards the first;
# and an edit OF a skill file never meets the lock: Edit requires a Read of its target,
# and that Read — even a few lines by offset — disarms it (measured live 2026-10-17).
# [⊕ 2026-12-06: not «never» — twice in seven weeks a skill file read BEFORE the
# compaction was edited after it with no new Read, and the lock stopped it (DOC-T.122).]
# ⊕ Two more, measured live 2026-10-29: re-invoking a skill through the Skill tool
# hands its whole SKILL.md back yet does not disarm — only a Read does; and an edit
# made through Bash (a script, `sed -i`, `ruby`) never meets the lock at all, because
# the lock stands on Edit|Write — so a session that edits by script after a compaction
# is exactly the case the lock was built for and one it cannot see. And the marker is
# keyed on `session_id`, which a subagent shares with its parent (its transcript carries
# the parent's id; one denial was seen in a subagent that never compacted — what armed
# it was not established): a subagent's edit can spend the parent's one stop, and a
# subagent's Read of a skill file can disarm it.
# ⊕ Measured 2026-12-06 over seven weeks (DOC-T.122): 7 of the 9 subagent stops came
# minutes after the PARENT compacted, every one inside an agent worktree, and in all
# seven the parent got no stop of its own. So an edit inside `.claude/worktrees/agent-*`
# now passes untouched — that agent never lost its context, and its stop was the
# parent's. A subagent editing the main tree can still spend it, and a parent's own
# named worktree stays under the lock. ⚠️ The key is the PATH, not who edits: a parent
# session that itself works inside an agent worktree (it happens — one transcript holds
# hundreds of records with its cwd in one) now passes there unstopped; none was seen
# editing so.
# ⚠️ And one silence stays unexplained: a compaction (session 878288c7, 2026-11-06)
# whose first repo edit met no stop, with no subagent active in that window — the
# silent direction this header warns about, seen once. Bash-first is the common case, not the rare one:
# 99 of 121 compactions in that window wrote the repo by script before any Edit|Write.
# ⛔ «Stop until a skill Read, not once» — measured and refused the same day: 15 of 50
# stops were retried with nothing read, but after a forced Read 19 of 32 retries were
# byte-identical — the Read mostly confirms the edit; one change traced to it (a gate
# gained its two-way mutation after guard-craft-index). Price: a third of the stops buy
# nothing. Reopen on the first harm traced to a bare retry.
# ⊕ One LINE handed to the model at the compaction itself [DOC-T.133 · ⚖️ founder
# 2026-12-17, «Рядок у хук (Recommended)» — «Recommended» was the machine's
# recommendation]. `--arm` prints, as SessionStart additionalContext, the address of
# `docs/00_08_Execution_Discipline.md` (its sweep, verification and agents sections):
# read at the start of the session, the page is out of context after a compaction, and
# nothing brought it back. Ground, measured 2026-12-17 over the sessions since the page
# was split off (2026-12-02): 14 of 57 sessions that read it at the start were
# compacted, all 14 committed after the compaction, and 2 of the 14 read the page again
# [⊕ 2026-12-20: touched it, both after their first commit or agent past the compaction;
# read before acting — 0 of 14, below];
# by the agents' inventory 45 of its 101 norms have no carrier that arrives by itself at
# the start or at the moment of action (an adversary's sample confirmed 4 of 6). This
# branch already re-arms the memory gate's WRITE-TIME line for the same reason, and,
# unlike the lock, a line printed at the compaction does not depend on the edit channel
# (the Bash-first compactions above). Price: one line in the compacted context; a
# session that obeys it pays about 20k tokens for the page. Weakest link: that a
# SessionStart hook's output reaches the compacted context is the harness
# documentation's word, not yet seen live [⊕ 2026-12-20: seen in every compaction since,
# below]; and the line is a pointer, not a lock —
# whether it is obeyed is unmeasured [⊕ 2026-12-20: observed on three sessions — one
# re-read in the line's own words, below].
# From the option as it was shown to him: «не дійде —
# це стає другою опцією» — if the first live compaction shows that the line does not
# arrive, it is removed, the price is accepted (the second option, «Прийняти ціну») and
# no other carrier is built. The machine's reading, NOT part of the verdict: the same
# probe re-run over the sessions that START after this change (the share of compacted
# sessions that read the page again) — if it does not rise above the 2 of 14 measured
# before, the line is removed as well. The probe and the tables live in the relay corpus
# (handoff, harness wave 5 of 2026-12-17), not in this repo. Also the machine's reading,
# shown behind the screen: the address is not hung on AskUserQuestion or Agent — before
# a compaction the page is in context, after it this line returns the address.
# ⊕ Measured 2026-12-20 — the check this verdict named (DOC-T.133; the machine's reading,
# not a new verdict). All three sessions compacted since this change (one on 2026-12-18,
# two on 2026-12-19) got the line: the transcript holds it as the SessionStart:compact
# hook_additional_context attachment and then inside the system text of the next request
# to the model («SessionStart hook additional context: [compact-lock] …»), so the
# option's removal clause did not fire. The 12-17 probe re-run from this change on:
# 2 of 3 compacted sessions read the page again, against 2 of 14 before (one-sided
# Fisher p ≈ 0.12). ⚠️ The probe counts any command that touches the page, not a re-read:
# the two «before» were a grep for one flag and a ref-retargeting script followed by
# spot reads of single lines, both after that session's first commit or agent past the
# compaction. Counted as the line asks — the page read before the first commit, submission or agent
# after the compaction — it is 0 of 14 before and 2 of 3 after (p ≈ 0.02; this cut was
# chosen after seeing the data, though it is the line's own words): one session read
# §4–§6 as its first call after the compaction, its reasoning in the line's own words
# («перед наступним комітом перечитаю `00_08` §4–§6»), the other read §6 right before a
# batch of agents with no reason stated; the third kept committing without the page; no
# compaction summary told any of them to re-read. Neither removal condition
# holds, so the line stays. Weakest link: three sessions; and whether a re-read changed
# what was done next is unmeasured. Return event: the first harm traced to a commit,
# submission or agent launch made after a compaction without the page — then a pointer
# is not enough. No leg re-measures on a schedule, by choice: the sample grows by
# itself and a re-run is one command. Scripts and record — relay corpus (handoff,
# folder 2026-12-20_doct133_compact_line_check).
set -uo pipefail

REPO=$(cd "$(dirname "$0")/../.." && pwd)
marker() { printf '%s/claude-compact-lock-%s' "${TMPDIR:-/tmp}" "$1"; }

# ── --selftest · all three stances, both arms of each ─────────────────────────
# A lock fails in two silent directions: armed forever (every edit denied — loud, so
# it gets switched off) or never armed (reads exactly like «nothing to stop»). Each
# case below pins one of them; fresh session ids and an own TMPDIR keep the markers
# out of the verdicts.
if [[ "${1:-}" == "--selftest" ]]; then
  TMPDIR=$(mktemp -d "${TMPDIR:-/tmp}/compactlock-selftest.XXXXXX"); export TMPDIR
  trap 'rm -rf "$TMPDIR"' EXIT
  self="$0"; fails=0; n=0
  in_repo="$REPO/docs/00_07_Action_Plan_Tracker.md"
  skill="$REPO/.claude/skills/memory-maintenance/traps.md"
  run() {  # run <stance-arg|-> <json> → stdout of the hook
    if [[ "$1" == "-" ]]; then printf '%s' "$2" | bash "$self"; else printf '%s' "$2" | bash "$self" "$1"; fi
  }
  armo() { run --arm "$(jq -nc --arg s "$1" --arg src "${2:-compact}" '{session_id:$s,source:$src}')"; }  # → stdout of --arm
  arm()  { armo "$@" >/dev/null; }
  rd()   { run --release "$(jq -nc --arg s "$1" --arg f "$2" '{session_id:$s,tool_input:{file_path:$f}}')"; }
  ed()   { run - "$(jq -nc --arg s "$1" --arg f "$2" '{session_id:$s,tool_input:{file_path:$f}}')"; }
  c() {  # c <name> <expect deny|silent> <output>
    n=$((n + 1))
    local got=silent
    [[ "$3" == *'"permissionDecision":"deny"'* ]] && got=deny
    if [[ "$got" == "$2" ]]; then printf '  ✓ %-58s %s\n' "$1" "$got"
    else printf '  ✗ %-58s expected %s, got %s\n    out: %s\n' "$1" "$2" "$got" "${3:0:200}"; fails=$((fails + 1)); fi
  }
  s="st-$$-a"; arm "$s"
  c "armed: the first repo edit is DENIED"                deny   "$(ed "$s" "$in_repo")"
  c "armed: the retry passes — the stop is once"          silent "$(ed "$s" "$in_repo")"
  s="st-$$-b"; arm "$s"; rd "$s" "$skill" >/dev/null
  c "a skill companion read disarms it"                   silent "$(ed "$s" "$in_repo")"
  s="st-$$-c"; arm "$s"; rd "$s" "$REPO/.claude/skills/backend/SKILL.md" >/dev/null
  c "a SKILL.md read disarms it too"                      silent "$(ed "$s" "$in_repo")"
  s="st-$$-d"; arm "$s"; rd "$s" "$REPO/docs/00_05_AI_Native_Operating_Model.md" >/dev/null
  c "a NON-skill read leaves it armed"                    deny   "$(ed "$s" "$in_repo")"
  s="st-$$-e"; arm "$s"
  c "an edit OUTSIDE the repo passes"                     silent "$(ed "$s" "$TMPDIR/scratch.md")"
  c "…and the lock stays armed for the next repo edit"    deny   "$(ed "$s" "$in_repo")"
  s="st-$$-f"
  c "never armed: silent"                                 silent "$(ed "$s" "$in_repo")"
  s="st-$$-g"; arm "$s" startup
  c "a NON-compact SessionStart does not arm it"          silent "$(ed "$s" "$in_repo")"
  s="st-$$-h"; arm "$s"
  c "a sibling dir named like the repo is NOT the repo"   silent "$(ed "$s" "${REPO}-other/x.md")"
  s="st-$$-k"; arm "$s"
  c "an edit in an AGENT worktree passes (DOC-T.122)"     silent "$(ed "$s" "$REPO/.claude/worktrees/agent-x/docs/a.md")"
  c "…and the parent's stop is still there"               deny   "$(ed "$s" "$in_repo")"
  s="st-$$-l"; arm "$s"
  c "a NAMED worktree stays under the lock"               deny   "$(ed "$s" "$REPO/.claude/worktrees/night-lock/docs/a.md")"
  # The memory gate's WRITE-TIME marker — reset by a compaction, kept by any other start.
  s="st-$$-i"; : > "$TMPDIR/claude-memory-writetime-$s"; arm "$s" >/dev/null; n=$((n + 1))
  if [[ ! -e "$TMPDIR/claude-memory-writetime-$s" ]]; then printf '  ✓ %-58s %s\n' "a compaction re-arms the memory WRITE-TIME line" "reset"
  else printf '  ✗ %-58s marker survived\n' "a compaction re-arms the memory WRITE-TIME line"; fails=$((fails + 1)); fi
  s="st-$$-j"; : > "$TMPDIR/claude-memory-writetime-$s"; arm "$s" startup >/dev/null; n=$((n + 1))
  if [[ -e "$TMPDIR/claude-memory-writetime-$s" ]]; then printf '  ✓ %-58s %s\n' "…a NON-compact SessionStart leaves it alone" "kept"
  else printf '  ✗ %-58s marker removed\n' "…a NON-compact SessionStart leaves it alone"; fails=$((fails + 1)); fi
  # The line handed to the model [DOC-T.133]: printed by a compaction, and ONLY by one — a
  # line printed at every session start would be one more thing read on every start.
  s="st-$$-m"; out=$(armo "$s"); n=$((n + 1))
  if [[ "$out" == *'"hookEventName":"SessionStart"'* && "$out" == *'"additionalContext"'* && "$out" == *'docs/00_08_Execution_Discipline.md'* ]]; then printf '  ✓ %-58s %s\n' "a compaction prints the 00_08 address line" "printed"
  else printf '  ✗ %-58s out: %s\n' "a compaction prints the 00_08 address line" "${out:0:160}"; fails=$((fails + 1)); fi
  s="st-$$-n"; out=$(armo "$s" startup); n=$((n + 1))
  if [[ -z "$out" ]]; then printf '  ✓ %-58s %s\n' "…a NON-compact SessionStart prints nothing" "silent"
  else printf '  ✗ %-58s out: %s\n' "…a NON-compact SessionStart prints nothing" "${out:0:160}"; fails=$((fails + 1)); fi
  if (( fails > 0 )); then echo "compact_lock --selftest: ${fails}/${n} FAILED"; exit 1; fi
  echo "compact_lock --selftest: OK (${n} cases — arm · release · once-only stop · repo scope · the 00_08 line)"
  exit 0
fi

input=$(cat)
session=$(printf '%s' "$input" | jq -r '.session_id // empty' 2>/dev/null)
[[ -n "$session" ]] || exit 0
m=$(marker "$session")

case "${1:-}" in
  --arm)
    src=$(printf '%s' "$input" | jq -r '.source // "compact"' 2>/dev/null)
    if [[ "$src" == "compact" ]]; then
      printf 'armed\n' > "$m"
      # memory_gate.sh shows its WRITE-TIME rules once per session; compaction drops
      # that line from context while the session's riskiest appends are still ahead,
      # so a compaction re-arms it too (DOC-T.123). Marker name — write_time_once there.
      rm -f "${TMPDIR:-/tmp}/claude-memory-writetime-$session"
      # The 00_08 address line — verdict, ground and return event in the header [DOC-T.133].
      line="[compact-lock] Після компакції сторінки docs/00_08_Execution_Discipline.md у контексті немає. Перед комітом, поданням founder-у чи запуском агентів перечитай її: §4 свіп · §5 перевірка · §6 агенти."
      jq -nc --arg ctx "$line" '{hookSpecificOutput:{hookEventName:"SessionStart",additionalContext:$ctx}}'
    fi
    exit 0
    ;;
  --release)
    fp=$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
    [[ "$fp" == "$REPO/.claude/skills/"*/*.md ]] && rm -f "$m"
    exit 0
    ;;
esac

[[ -f "$m" && "$(cat "$m" 2>/dev/null)" == "armed" ]] || exit 0
fp=$(printf '%s' "$input" | jq -r '.tool_input.file_path // empty' 2>/dev/null)
[[ "$fp" == "$REPO/"* ]] || exit 0
[[ "$fp" == "$REPO/.claude/worktrees/agent-"* ]] && exit 0  # a subagent's own checkout (header)
printf 'fired\n' > "$m"
reason="[compact-lock] Після компакції тіла викликаних скілів повернуто обрізаними (~19.9 тис. символів тіла): хвіст довгого скіла і всі його компаньйони поза контекстом. Перш ніж правити ${fp#"$REPO/"}, прочитай Read-ом компаньйон свого домену (\`ls .claude/skills/<скіл>/\` — опис скіла після компакції не повертається) або сам SKILL.md, тоді повтори правку. Зупинка одна на компакцію (DOC-T.122)."
jq -nc --arg r "$reason" '{hookSpecificOutput:{hookEventName:"PreToolUse",permissionDecision:"deny",permissionDecisionReason:$r}}'
exit 0
