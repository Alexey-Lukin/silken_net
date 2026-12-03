---
name: web3-pipeline
description: "Use when working on the silken_net Web3 / on-chain surface — the Proof-of-Growth money path (app/services/ + workers; cut in blocks — DOC-T.131, the W5 external chains are gone): SCC Solidity contracts (SFC removed — W4), batchMint + Binary-Search poisoned-record isolation, the BlockchainTransaction AASM (incl. manual_review double-spend guard), minting guard-clauses (beneficiary KYC; PATH 1 dead since W5), Dynamic Tax, the contract-side `slash()` (backend slashing removed — W2), the SCC Timelock (DAO / Governor / SFC removed — W4), WEB3_STRICT_MODE. The gotchas — WEB3_STRICT_MODE is belt-and-suspenders not the switch, `:manual_review` is age-unbounded by design, the KYC-gate reads the BENEFICIARY, a money row carries two units in adjacent columns — are indexed here one line each and written in full in this skill's gotchas.md, which loads on demand: open it before touching anything that moves a balance. Routes to CLAUDE.md §1 (overview) + §5–§6 (the invariants that must be in EVERY prompt, deliberately not demoted into the companion) + the 05_01..05_06 canon (solc One-Home = 05_03), does not restate. Examples: \"add a chain integration\", \"change the minting threshold\", \"why is a tx stuck in manual_review\", \"batchMint reverts on dry-run\", \"dynamic SCC pricing / a bonding curve\"."
---

# Web3 Pipeline

> ⚖️ **2026-11-28 — грошовий шлях ріжеться блоками; тижневий якір і AuditLog лишаються** (`01_03 §4` ⊕ «П4 — перегляд» · «П4 — розшивання»; ноги — `00_07` DOC-T.131). Якір розшито від карбування й від `Treasury::MonitorService`: CID, `leaf0`, lineage-бандл і спостережуваність (`EthereumAnchorSamplerWorker`). ⛔ Спільного з грошовим шляхом у якоря лишилось більше, ніж видно з імен — перелік того, чого зріз блоку не зносить, у `05_04 §5.1` (Observability). До зрізу свого блоку код живий і гочі нижче чинні; нової роботи в грошовий шлях не кладемо (П4).

> ⊕ 2026-12-03 — **W2 (слешинг і спалення) застосовано** (`01_03 §4` ⊕ «П4 — W2»; код `e0222c20d` · канон `b18823338` · чернетки `52dde2024` · трекер `e2f8fd704` · шви `580b2fcf2`): бекенд-вироку, воріт positive-A, uplift, форфейтури й щодобової перевірки договорів більше немає, `trees.status_changed_at` знято міграцією, `05_05` — сторінка-залишок. Гочі #8 · #9 · #35 · #38 · #42 — надгробки (уроки переїхали до сусідів, названих у кожному), #14 звужено до контракту. До W1 лишаються контрактні `slash()`/`slashUpTo()`/`SLASHER_ROLE` і рядки спалення в `blockchain_transactions` (`direction`, `burn?`, `BURN_SOURCEABLE_TYPE`, `net_minted_supply`, показ «спалено») — без писача.

## SSOT Documents — Read These First

| Document | What it covers |
|----------|---------------|
| `CLAUDE.md §1` + `§6` | overview (§1); web3 gotchas (§6: manual_review, mint guards, partition-pruning) |
| `docs/05_01_Multichain_Architecture.md` | the stack (W5 removed eight external chains — Polygon and the L1 anchor remain), WEB3_STRICT_MODE (§5 boot-guard + per-service cards) |
| `docs/05_02_Proof_of_Growth_Pipeline.md` | Minting sequence, `[DOC.7]` guard inventory (the PATH 1 oracle callback — a W5 tombstone, its guard dead until W1), trust-origin ladder L0/L1/L2 |
| `docs/05_03_Tokenomics_SCC_and_SFC.md` | Solidity contracts (SCC ERC-20, SFC), roles, batchMint, **Dynamic Tax** (S6.17 admin parameter — home) |
| `docs/05_04_Ethereum_L1_State_Anchor.md` | Weekly SHA-256 state-root → Ethereum L1; `StateRootAnchor` + the DOUBLE-ANCHOR intent-marker pattern that ARCH.45 idempotency reuses; **§5.1 confirmation-lifecycle [ARCH.66]** (`EthereumAnchorConfirmationWorker` poll→confirm/fail/manual_review + `StuckSentAnchorSweeperWorker` + reorg-gate); ARCH.13 EigenLayer-AVS cost-opt |
| `docs/05_05_Slashing_and_Risk_Policy.md` | Page-remainder since W2: §1 philosophy (don't punish the victim), §3.3 L2 clawback policy (until W1), §7 Lorenz ≠ the only truth (who controls the SAMPLE), §8 ground-truth protocol; the verdict, the positive-A gate, the penalty formula and forfeiture are tombstones (body — tag `pre-w2-cut-2026-12-03`; insurance — §4, W3) |
| `docs/05_06_Governance_and_DAO.md` | Page-remainder: on-chain DAO (Governor, ProtocolParameters, SFC) removed by W4; §6 (no algorithmic SCC price) lives until W1; standing powers → `05_03` registry |
| `docs/03_05_Hardware_Symmetric_Crypto_and_Security.md` | Edge AES key management / HKDF; AES channel table (§6) |

## Gotchas Not Obvious From Docs

**Bodies live in `gotchas.md` — open it before touching the money path** (minting, slashing,
payouts, the L1 anchor, governance parameters, anything that moves a balance).
Below is one generated line per gotcha: the line is the CARRIER, meant to stop you mid-action;
the mechanism, the incident and the bounds are in the companion. Numbering is append-only
(`1a` = suffix insert). ⚠️ The invariants you must have without opening anything — the
unit/direction trap, the minting guard-clauses (the SLASH-1 positive-A line left with W2) — are inline in `CLAUDE.md`
§5–§6, prepended to every prompt; this section is the SECOND layer.

<!-- WEB3-GOTCHAS-INDEX:AUTO — generated from gotchas.md by `ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->

1. `WEB3_STRICT_MODE` is belt-and-suspenders, not the switch — the live hardened readers (the `Web3NetworkGuard` boot guard and the Helium-webhook HMAC) fail-closed in prod REGARDLESS of the flag
1a. A monitoring read that MUTATES what it reports is not a probe — and both circuit breakers in this tree had exactly that
1b. `WEB3_STRICT_MODE` is not the switch — but a switch now EXISTS, for the other half of what `production` used to mean
1c. An unconfigured external leg whose «fail-closed raise at call» fires on every event is a retry ladder, not a guard — gate the leg on ACTIVATION, and on IoTeX/W3bstream that shape burned ~85 % of a slot's jobs (which remedy fits depends on the transport — 1e)
1d. The reflex of 1c had a SIBLING it never reached, and the sibling was found by the first live traffic rather than by the sweep that ratified the rule
1e. Правило 1d ПРОГНАНО по всьому дереву 2026-09-04, і воно недорахувало себе: негейтованих ніг лишалось ТРИ, а не одна — але лік у них РІЗНИЙ, бо різнить не форма виразу, а ТРАНСПОРТ
2. `manual_review` — не черга на розгляд, а DOUBLE-SPEND GUARD: tx_hash є, результат невідомий, кошти заблоковані до ручної перевірки
3. `batchMint` bisects a reverting batch to isolate the poisoned record — never bypass the dry-run, and bisect only WITHIN one archive-root subgroup
4. Dynamic tax is admin-set (read from `SystemParameter`), applies to `batchMint` ONLY, and is on from genesis — a single `mint()` never taxes, and an RPC failure fails to `false`
5. Знято зі зрізом W5 (DOC-T.131, 2026-11-30): Solana-мікровинагороди (лампорти, Ed25519-підпис, ATA за власником) більше не існують
6. The partition helper depends on CARDINALITY — one known row versus a SET — and a `status`-scan deliberately stays unbounded
7. Знято зі зрізом W5 (DOC-T.131, 2026-11-30): батч-виплат Solana з порогом `solana_batch_threshold_usdc` більше немає
8. Знято зі зрізом W2 (DOC-T.131, 2026-12-03): вироку слешингу за positive-A — воріт `Slashing::CauseEvidence` і розміру шкоди за чотирма осями — більше немає
9. Знято зі зрізом W2 (DOC-T.131, 2026-12-03): uplift `penalty_factor` — де-кореляції корельованих сигналів через `max()` і двох предикатів-переліків — більше немає
10. Persist the `:pending` intent BEFORE the on-chain call, and treat `:manual_review` as age-UNBOUNDED — a windowed re-fire is a calendar bug, not a race
11. The economic parameter set lives in `SystemParameter`, admin-set since W4 — a hardcoded constant on that path is already wrong
12. The mint KYC-gate reads the BENEFICIARY — and in the PRODUCTION SLOT it is TODAY a closed door, not a filter: no runtime writer of `approved` exists (the Hadron leg left with W5), so `pending` never lifts on EITHER branch and every beneficiary is dropped each cycle (canopy, dev and test alike: only seed- or factory-approved wallets pass)
13. Every `BlockchainTransaction` status change enqueues `AuditLogWorker` [MRV.1 2026-07-04; hook re-based ARCH.57 2026-07-13]
14. `slashUpTo` у контракті (до W1) клампить до живого балансу замість revert, а `contextHash` звʼязує on-chain спалення з бекенд-інтентом — якого з W2 немає
15. A systemic stop-loss sits inert at zero by default and HOLDs a batch rather than failing it — per-tx guards do not cover aggregate runaway
16. The L1 anchor is no longer fire-and-forget, and its poller gates on FINALITY (64 confirmations), not on first receipt like the money path
17. Знято зі зрізом W3 (DOC-T.131, 2026-12-02): параметричної страхової виплати (Trigger-1 — наш AI, Trigger-2 — незалежне підтвердження) більше немає
18. `wallets.balance` is a GROSS lifetime counter — the mint never debits it, and anything deciding "how much can be minted" must read `available_balance`
19. «Скільки SCC існує» has exactly ONE home — `BlockchainTransaction.net_minted_supply` — and it is NOT `sum(:amount)`
20. A money row carries TWO units in adjacent columns; the DIRECTION gap is CLOSED — the unit one is not
21. A device-side "neutral" fallback constant landed on the MAXIMUM of the money output — a shipped latent defect (no fleet, no incident), and the fix leaves a NEW wire pair every money consumer must know
22. «Скільки намінтовано» рахували ТРИ незалежні поверхні, вони НЕ були взаємозамінні, і дві з них подавались на одному екрані — сьогодні жива одна (#19)
23. SFC не мінтиться взагалі — заборона стоїть в ОДНОМУ місці: друге, енум полісу, пішло зрізом W3 разом з єдиним писачем, який воно стерегло
24. Третя вісь грошового рядка — не одиниця й не напрямок, а ВИБІРКА: хто обирає, які дані оракул узагалі побачить
25. Приватний ключ оракула береться ЛИШЕ через seam `Web3::OracleSigner` — інлайновий `Eth::Key.new(priv: ENV[...])` є дефектом, навіть якщо поведінка тотожна
26. Вирок судиться правом ПОДІЇ, а не правом ВИКОНАННЯ — і знаменник шкоди рахує тих, хто СВІДЧИВ
27. Реалістичне захоплення протоколу — АДМІНІСТРАТИВНЕ, тож рахуй не експлойти, а СТОЯЧІ ПОВНОВАЖЕННЯ після деплою
28. Kwarg, якого ПРИЙМАЧ не читає, — оголошення без механізму, і на money-path обидва наші такі kwargʼи були латентні при ЗЕЛЕНИХ спеках
29. Знято зі зрізом W4 (DOC-T.131, 2026-12-03): стелі голосів на актора не існує, бо немає ні `SilkenGovernor`, ні SFC
30. Знято зі зрізом W5 (DOC-T.131, 2026-11-30): субграфа, що деривував природу емісії з префікса `identifier`, більше немає
31. Fee на EVM-клієнті вже СТОЇТЬ, і поставив його гем — тож новий money-сайт fee не задає, а нова МЕРЕЖА мусить дістати політику, інакше народиться з чужою стелею
31a. `eth_fee_history` — стандартний спосіб читати percentile-чайові — НЕПРИДАТНИЙ через `eth 0.5.17`, і це виміряно, не припущено
31b. ЛІМІТ газу — ДРУГИЙ параметр того самого виклику, і гем обрав його теж. Полагодивши ОДИН параметр, який за нас обрала третя сторона, спитай, які ще параметри ТОГО САМОГО виклику вона обрала
31c. І перевір КЛАСИФІКАТОР помилки окремо від причини — він старіє незалежно
31d. Виміряне fee ОСВІЖУЄТЬСЯ перед підписом, а не живе від народження клієнта — тож transact, що обійшов шов `KeySigner#transact`, поїде з протухлим cap, і про це не почервоніє НІЩО
32. Hardcoded-фолбек на ГРОШОВОМУ шляху існує рівно щоб пережити брак конфіга — і це небезпека, не зручність; тож чесний лік ЗНЯТТЯ, а не перецілення
32a. Знімаючи фолбек, перелічи споживачів за ФОРМОЮ посилання — і не лікуй їх однаково: серед них майже завжди є ЧИТАЛЬНИЙ, якому fail-loud шкідливий
33. HSM-підпис відрізняється від `Eth::Key#sign` ТРЬОМА речами, і кожну з них робить бекенд, а не HSM
34. Третя вісь грошового рядка — ВАЛЮТА (`token_type`), і вона ⊥ ТРАНСПОРТУ (`blockchain_network`); агрегат читає лише першу
35. Знято зі зрізом W2 (DOC-T.131, 2026-12-03): форфейтури нарахованого при достроковому розірванні — і її бази з вікном терміну договору — більше немає
36. Балансовий гард має ЧОТИРИ осі, і кожна ламається окремо: ТЕКСТ (нуль ⊥ вичерпання) · ШКАЛА (літерал ⊥ `SystemParameter`) · ЧИТАБЕЛЬНІСТЬ (чи є чим виміряти) · ВЕЛИЧИНА (операторська підлога ⊥ ціна ЦІЄЇ операції)
37. Батч усередині `ActiveRecord::Base.transaction`: виняток на ОДНОМУ елементі відкочує роботу СУСІДІВ — і природний лік («пом'якшити виклик») лишає дефект живим
38. Знято зі зрізом W2 (DOC-T.131, 2026-12-03): замка доказу Кат-A (закриває лише платформа, служить лише чинному договору й строку дії) більше немає
39. Власність грошового рядка встановлює CLAIM під `FOR UPDATE`, а не лок підписанта і не SELECT кандидатів — тож джоб, що рядка не взяв, не чіпає його НІЯК: ні `fail!`, ні reset у `:pending`, ні rollback
40. Каскад `Web3::ResilientClient` повторює ЗАПИС на КОЖНІЙ JSON-RPC-відповіді-помилці вузла, тож `nonce` закріплюється ДО нього — інакше фолбек дає nonce+1 і ДРУГУ транзакцію з тими самими рядками
41. Питання «вузол ВІДПОВІВ про наш запит ⊥ провайдер ЗЛАМАВСЯ» має ОДИН дім — `Web3::NodeAnswer`; нова родина відмов, новий класифікатор чи новий breaker читає ЙОГО, а не пише власну регулярку
42. Знято зі зрізом W2 (DOC-T.131, 2026-12-03): гарантії «одна шкода — один слеш на кластер» (`Slashing::CauseEvidence#live_evidence` · `#claim_verdict!`) більше немає — разом зі слешингом
43. Алгоритмічної ціни SCC НЕМАЄ — bonding curve на «здоровʼї лісу» знято як void за конструкцією, і механізм цінового відкриття, якщо колись знадобиться, є НОВИМ предметом, а не оживленням

<!-- /WEB3-GOTCHAS-INDEX -->

## Common Tasks

- **Add new chain integration**: service in `app/services/`, worker, ENV vars, guard clause check → update `05_02` + `CLAUDE.md §2` (routing table)
- **Change minting threshold**: `Wallet#lock_and_mint!` conversion (default 10k points = 1 SCC; an admin parameter via `TokenomicsEvaluatorWorker.emission_threshold` — GOV.1; bounds — `SystemParameter::BOUNDS`) → update `05_03` (Конверсія — the one-home per 00_06 §2) + verify `05_01`/`05_02` mirrors
- **Edit / test a contract (`contracts/*.sol`)**: Foundry conventions + invariant gates → `04_06 §B.2` п.6/6а (moved out of the prepend layer 2026-09-08 — they are test methodology, and that is its home); spec/roles → `05_03`. `CLAUDE.md §8` now keeps only the money invariant: `slash()`=`SLASHER_ROLE` ⊥ `mint()`=`MINTER_ROLE`, physically separate keys. 🔴 **Change a SIGNATURE (add/remove a parameter, add an event field) and you owe the canon mirrors in the SAME commit — `ruby scripts/solidity_signature_arity_check.rb` (HARD, `docs.yml`) will red on `05_03`/`05_01` until you do.** It judges ARITY only, over all of `docs/**`. ⛔ Its declared blind zone is the half that bites: an argument list written with NAMES ONLY — a flow diagram's `mint(to, amount, treeDid)`, or `transact(contract, "mint", …)` where the symbol is a STRING — carries no type token and is invisible to it. Measured 2026-08-26: eight such sites across FIVE docs, all hand-fixed, and widening the gate to reach them was measured at **25% precision and refused**. **So after a signature change, grep the flow diagrams and the `transact(` call sites by hand, corpus-wide — the green gate is a statement about declarations, not about prose.** The CI audit gates live in `.github/workflows/solidity_audit.yml` — each **fail-on in its own job**, and the `Solidity passed` aggregate IS merge-required on `main` (OPS.15 landed 2026-07-19 — money-path no longer merges red; one of the required contexts — the live list is branch protection, not this line): Slither + Aderyn (static) · Halmos + hevm (symbolic, `test/symbolic/`: `prove_` — both engines, `check_` — Halmos alone; the prefix names the engines, `05_03`) · Medusa + Foundry (fuzz/invariant, `test/medusa/` `property_` + `test/invariant/` `invariant_`) · gas-snapshot (`forge snapshot --check` vs committed baseline, tolerance 3%, excluding `invariant_` **and `testFuzz_`**) · coverage-floor (deployable contracts ≥90% lines per-file). Refresh the baseline with the **same** pattern the check uses — `forge snapshot --no-match-test "invariant_|testFuzz_"`. 🔴 **The trigger is "touched a test BODY", NOT "intended a gas change"** — this line said the latter until TEST.14 measured it (2026-08-09). Consequence for a working session: **every commit that touches test bodies carries its own regen**, or the money-path baseline is red BETWEEN commits; and a renamed test hard-fails **regardless of tolerance** (a new key has no baseline to be tolerant about). Magnitudes per axis, and why in-body vs constructor-initialiser differ → `04_06 §B.2` #6 (home — do not restate here). 🔴 The older advice here said `--no-match-test "invariant_"`, i.e. keep fuzz rows, and it went stale when `00bb766e` excluded them from the check: a `+3.1%` fuzz μ-shift under the pinned seed had broken `main` on a docs-only commit. Following the old form now writes **10 foreign `testFuzz_` rows** into a baseline the check never produces. The tell is cheap and beats any doc: the committed `contracts/.gas-snapshot` carries **zero** `invariant_` and **zero** `testFuzz_` lines, so the WRITE pattern is readable off the artefact itself. Reason lives beside the step in `solidity_audit.yml`.
  🔴 **`contracts/medusa-*.json` narrows `platformConfig.target` to the ONE harness file with `args: []`, and that is load-bearing, not tidiness.** crytic-compile cannot parse forge-std's `LibVariable` ABI, so a whole-project build (`--foundry-compile-all`, or a broader `target`) **errors out**; pointing at the single harness makes it compile only that file's import tree — token + OZ, no forge-std. The reason cannot live beside the setting, because JSON carries no comments, so it lives here: **widening that target looks more thorough and breaks the fuzz job with an unrelated-sounding parse error.** Its sibling constraint is already in the harness NatSpec — Medusa has no `targetContract()` routing, so handler wrappers and every `property_*` share ONE contract.
  Remaining memory-only detail is the founder's local darwin install (venv/brew paths, mac release assets) → `reference_solidity_audit_stack`; the rest of that file's stack facts now stand in git — `CLAUDE.md §8` (naming), `contracts/aderyn.toml` (exclude rationale), `solidity_audit.yml` (hash-pin + snapshot cmd), skill `dependency-update` (`gh api code-scanning` + the 280-char `dismissed_comment` wall).
