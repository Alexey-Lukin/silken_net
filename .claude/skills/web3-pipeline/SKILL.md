---
name: web3-pipeline
description: "Use when working on the silken_net on-chain surface left after the money-path cut (DOC-T.131 — W1 removed the SCC mint, the wallet, BlockchainTransaction and the SCC/Timelock contracts): the weekly Ethereum L1 state anchor (StateRootAnchor, StateAnchorService, the confirmation poller and stuck-sent sweeper, its own :manual_review, the gas sampler) and the EVM layer it keeps — the Web3::OracleSigner :anchor seam over LocalEnvSigner, KeySigner#transact (required gas limit, gas-reserve gate), RpcConnectionPool, FeePolicy, NodeAnswer, EvmReceiptClassifier, Explorer, ApplicationWeb3Worker — plus the anchor half of Web3NetworkGuard (WEB3_STRICT_MODE, WEB3_CHAIN_ENV) and the Solidity CI narrowed to the anchor. The gotchas — WEB3_STRICT_MODE is belt-and-suspenders not the switch, :manual_review is a double-act guard and age-unbounded, the gem picks fee AND gas limit for you, one home for \"the node answered\" vs \"the provider broke\" — and the lessons the removed money path left (unit, direction and currency of a money row; ownership by claim under FOR UPDATE) are indexed here one line each and written in full in gotchas.md — open it before touching the anchor, a signer, an RPC client, or bringing an on-chain leg back. Routes to CLAUDE.md §5–§6 + the 05_04 canon (the anchor's home; 05_01/05_03/05_06 are page-remainders; solc One-Home = 05_03), does not restate. Examples: \"why is the anchor stuck in :sent\", \"rotate the anchor key\", \"bring back a chain integration\", \"dynamic token pricing / a bonding curve\"."
---

# Web3 Pipeline

> ⊕ **2026-12-04 — W1 застосовано: грошового шляху в бекенді більше немає** (`01_03 §4` ⊕ «П4 — W1»; код `d3e0ed751` · канон `ff3662f3d` · чернетки `2db5d5aa2` · трекер `18f4455eb`; ноги — `00_07` DOC-T.131). Знято мінт SCC, `BlockchainTransaction`, гаманець, KYC-гейт, `Treasury::MonitorService`, KMS-підписанта, каскад `Web3::ResilientClient`, черги `web3_critical`/`web3`/`web3_emission`, контракти SCC і Timelock. Лишається тижневий якір L1 і все, що він тримає — ⛔ спільного з грошовим шляхом у якоря було більше, ніж видно з імен, і перелік живе в `05_04 §5.1`: `Web3::OracleSigner :anchor` над `LocalEnvSigner`, `KeySigner#transact`, `RpcConnectionPool`, `FeePolicy` (ethereum), `NodeAnswer`, `EvmReceiptClassifier`, `Explorer`, `ApplicationWeb3Worker` (черга `web3_low`), `RPC_ERRORS_TOTAL` (⊕ знято ⚖️ 2026-12-13, `06_03 §2.8`), `EwsAlert.oracle_balance_*`, `Mrv::TelemetryLeaf` + `LeafPayloadShape`, половина `Web3NetworkGuard`; у `contracts/` — `StateRootAnchor` + `DeployAnchor`, Solidity CI звужено до якоря. TRL модуля 05 = 4. Гочі, чий предмет пішов, — надгробки, що називають, куди переїхав урок (#3 · #4 · #6 · #12 · #13 · #14 · #15 · #18 · #22 · #23 · #33 · #40); уроки без іншого дому лишились короткими уроками під своїми номерами (#11 · #19 · #20 · #34 · #39); #2 і #10 звужено до `:manual_review` та інтенту якоря. Імʼя скіла лишається до кроку 4 кампанії.

> ⊕ 2026-12-03 — **W2 (слешинг і спалення) застосовано** (`01_03 §4` ⊕ «П4 — W2»; код `e0222c20d` · канон `b18823338` · чернетки `52dde2024` · трекер `e2f8fd704` · шви `580b2fcf2`): гочі #8 · #9 · #35 · #38 · #42 — надгробки; контрактна половина (#14) пішла зрізом W1.

## SSOT Documents — Read These First

| Document | What it covers |
|----------|---------------|
| `CLAUDE.md §1` + `§5`–`§6` | overview (§1); the invariants and cross-domain traps that must be in every prompt (§5–§6) |
| `docs/05_04_Ethereum_L1_State_Anchor.md` | **the anchor's home** — weekly SHA-256 state-root → Ethereum L1, `StateRootAnchor`, the DOUBLE-ANCHOR intent-marker; **§5.1 confirmation lifecycle [ARCH.66]** (`EthereumAnchorConfirmationWorker` poll → confirm/fail/manual_review, `StuckSentAnchorSweeperWorker`, reorg gate), Observability (gas sampler) and the list of what the anchor holds outside its own files after W1; §10 production config (admin = a keyless address) |
| `docs/05_01_Multichain_Architecture.md` | page-remainder: one chain lives — Ethereum L1 (card №10 §1, role table §2, leaf0 mirror §4, anchor ENV + WEB3_STRICT_MODE boot guard §5, worker index §7) |
| `docs/05_02_Proof_of_Growth_Pipeline.md` | living page (⚖️ 2026-12-16): crediting, the mint and the `[DOC.7]` guard inventory left with W1; lives — the trust model, the trust-origin ladder L0/L1/L2, E.60 Merkle witness, SEC.11 dual computation, §Хто контролює ВИБІРКУ [ARCH.111] |
| `docs/05_03_Tokenomics_SCC_and_SFC.md` | page-remainder: SCC, Timelock, Dynamic Tax and the E.64 bucket left with W1; lives — the standing-powers registry (`ANCHOR_ROLE`, the anchor admin, testnet SCC/Timelock roles as a dated record until revoked; carrier `scripts/onchain_role_registry_sync.rb`), the solc One-Home (§Dual Token System, Pragma), `StateRootAnchor` static analysis + `@custom:security-contact` (§Smart Contract Audit Roadmap) |
| `docs/05_05_Slashing_and_Risk_Policy.md` | living page (⚖️ 2026-12-16) — evidence integrity & field validation (the file name keeps «Slashing» until step 3's taxonomy): §1 philosophy (don't punish the victim), §3.2 fabrication taxonomy СЛОВО ⊥ КОЛОНКА ⊥ ФОЛБЕК, §7 Lorenz ≠ the only truth (who controls the SAMPLE), §8 ground-truth protocol; no path to a burn anywhere since W1 |
| `docs/05_06_Governance_and_DAO.md` | page-remainder: §6 — the refutation of algorithmic price with ⛔ «не відбудовувати» (ARCH.17's home); the rest left with W4/W1 |
| `docs/03_05_Hardware_Symmetric_Crypto_and_Security.md` | Edge AES key management / HKDF; AES channel table (§6) |

## Gotchas Not Obvious From Docs

**Bodies live in `gotchas.md` — open it before touching the L1 anchor or the EVM layer it keeps** (a signer,
an RPC client, fee/gas, the anchor's `:manual_review`) **or bringing any on-chain leg back** — the lessons of the removed money path wait there for it.
Below is one generated line per gotcha: the line is the CARRIER, meant to stop you mid-action;
the mechanism, the incident and the bounds are in the companion. Numbering is append-only
(`1a` = suffix insert). ⚠️ The invariants you must have without opening anything are inline in `CLAUDE.md`
§5–§6, prepended to every prompt; this section is the SECOND layer.

<!-- WEB3-GOTCHAS-INDEX:AUTO — generated from gotchas.md by `ruby scripts/guard_craft_index.rb --write`; edit rules THERE, never here -->

1. `WEB3_STRICT_MODE` is belt-and-suspenders, not the switch — the live hardened readers (the `Web3NetworkGuard` boot guard and the Helium-webhook HMAC) fail-closed in prod REGARDLESS of the flag
1a. A monitoring read that MUTATES what it reports is not a probe — both circuit breakers of the (W1-removed) money path had exactly that
1b. `WEB3_STRICT_MODE` is not the switch — but a switch now EXISTS, for the other half of what `production` used to mean
1c. An unconfigured external leg whose «fail-closed raise at call» fires on every event is a retry ladder, not a guard — gate the leg on ACTIVATION, and on IoTeX/W3bstream that shape burned ~85 % of a slot's jobs (which remedy fits depends on the transport — 1e)
1d. The reflex of 1c had a SIBLING it never reached, and the sibling was found by the first live traffic rather than by the sweep that ratified the rule
1e. Правило 1d ПРОГНАНО по всьому дереву 2026-09-04, і воно недорахувало себе: негейтованих ніг лишалось ТРИ, а не одна — але лік у них РІЗНИЙ, бо різнить не форма виразу, а ТРАНСПОРТ
2. `manual_review` — не черга на розгляд, а ГАРД ПОДВІЙНОЇ ДІЇ: трансляція була або могла бути, доля невідома — людська звірка, ніколи авто-резолв
3. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): бінарного пошуку отруєного запису в `batchMint` і dry-run перед ним більше немає
4. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): Dynamic Tax — адмін-ставки податку в DAO-скарбницю на `batchMint` і One-Home предиката `taxing?(token_type)` — більше немає
5. Знято зі зрізом W5 (DOC-T.131, 2026-11-30): Solana-мікровинагороди (лампорти, Ed25519-підпис, ATA за власником) більше не існують
6. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): хелперів партиційного звертання `find_with_partition_pruning`/`where_ids_pruned` більше немає
7. Знято зі зрізом W5 (DOC-T.131, 2026-11-30): батч-виплат Solana з порогом `solana_batch_threshold_usdc` більше немає
8. Знято зі зрізом W2 (DOC-T.131, 2026-12-03): вироку слешингу за positive-A — воріт `Slashing::CauseEvidence` і розміру шкоди за чотирма осями — більше немає
9. Знято зі зрізом W2 (DOC-T.131, 2026-12-03): uplift `penalty_factor` — де-кореляції корельованих сигналів через `max()` і двох предикатів-переліків — більше немає
10. Persist the `:pending` intent BEFORE the on-chain call, and treat `:manual_review` as age-UNBOUNDED — a windowed re-fire is a calendar bug, not a race
11. Сирий поріг, схожий на параметр, — ще не забутий хардкод: судить ПИТАННЯ, на яке він відповідає, а не число й не сусідство в коді
12. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): KYC-гейту мінту за бенефіціаром (`Wallet#kyc_approved_for_minting?`, `hadron_kyc_status`, `crypto_public_address`) більше немає
13. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): аудит-рядка на кожну зміну статусу `BlockchainTransaction` більше немає
14. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): контрактних `slash()`/`slashUpTo()`/`SLASHER_ROLE` і `contextHash` у `TokenSlashed` більше немає
15. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): системного stop-loss мінту (`Treasury::MonitorService`, ґейдж обсягу мінту, Kredis-прапор `mint:circuit_broken:<token>`) і `Web3::Erc20Reader` більше немає
16. The L1 anchor is no longer fire-and-forget, and its poller gates on FINALITY (64 confirmations), not on first receipt (as the W1-removed money path did)
17. Знято зі зрізом W3 (DOC-T.131, 2026-12-02): параметричної страхової виплати (Trigger-1 — наш AI, Trigger-2 — незалежне підтвердження) більше немає
18. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): гаманця з валовим лічильником `wallets.balance` і `available_balance = balance − locked_balance` більше немає
19. Грошовий агрегат має ОДИН дім, і це не `sum(:amount)` — звужуй його СКОУП ланцюжком, не копіюй формулу; а дискримінатор, деривований з чужої колонки, роздає NULL-пастку кожному новому читачеві
20. Одиниця й напрямок грошового рядка не видні з імені колонки — назви ОДИНИЦЮ кожного скаляра, спитай, що позначає НАПРЯМОК, і те саме — про кожен ГАРД на шляху
21. A device-side "neutral" fallback constant landed on the MAXIMUM of the points output — a shipped latent defect (no fleet, no incident), and the fix leaves a NEW wire pair every points consumer must know
22. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): поверхонь «скільки намінтовано» більше немає жодної
23. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): заборони мінту SFC більше немає — немає ні SFC (W4), ні мінт-сервісу, де стояв останній гард
24. Третя вісь грошового рядка — не одиниця й не напрямок, а ВИБІРКА: хто обирає, які дані оракул узагалі побачить
25. Приватний ключ оракула береться ЛИШЕ через seam `Web3::OracleSigner` — інлайновий `Eth::Key.new(priv: ENV[...])` є дефектом, навіть якщо поведінка тотожна
26. Вирок судиться правом ПОДІЇ, а не правом ВИКОНАННЯ — і знаменник шкоди рахує тих, хто СВІДЧИВ
27. Реалістичне захоплення протоколу — АДМІНІСТРАТИВНЕ, тож рахуй не експлойти, а СТОЯЧІ ПОВНОВАЖЕННЯ після деплою
28. Kwarg, якого ПРИЙМАЧ не читає, — оголошення без механізму, і на money-path обидва наші такі kwargʼи були латентні при ЗЕЛЕНИХ спеках
29. Знято зі зрізом W4 (DOC-T.131, 2026-12-03): стелі голосів на актора не існує, бо немає ні `SilkenGovernor`, ні SFC
30. Знято зі зрізом W5 (DOC-T.131, 2026-11-30): субграфа, що деривував природу емісії з префікса `identifier`, більше немає
31. Fee на EVM-клієнті вже СТОЇТЬ, і поставив його гем — тож новий сайт підпису fee не задає, а нова МЕРЕЖА мусить дістати політику, інакше народиться з чужою стелею
31a. `eth_fee_history` — стандартний спосіб читати percentile-чайові — НЕПРИДАТНИЙ через `eth 0.5.17`, і це виміряно, не припущено
31b. ЛІМІТ газу — ДРУГИЙ параметр того самого виклику, і гем обрав його теж. Полагодивши ОДИН параметр, який за нас обрала третя сторона, спитай, які ще параметри ТОГО САМОГО виклику вона обрала
31c. І перевір КЛАСИФІКАТОР помилки окремо від причини — він старіє незалежно
31d. Виміряне fee ОСВІЖУЄТЬСЯ перед підписом, а не живе від народження клієнта — тож transact, що обійшов шов `KeySigner#transact`, поїде з протухлим cap, і про це не почервоніє НІЩО
32. Hardcoded-фолбек на ГРОШОВОМУ шляху існує рівно щоб пережити брак конфіга — і це небезпека, не зручність; тож чесний лік ЗНЯТТЯ, а не перецілення
32a. Знімаючи фолбек, перелічи споживачів за ФОРМОЮ посилання — і не лікуй їх однаково: серед них майже завжди є ЧИТАЛЬНИЙ, якому fail-loud шкідливий
33. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): Cloud-KMS-підписанта мінтера (`Web3::KmsSigner`, `Web3::KmsKey`) більше немає
34. Третя вісь грошового рядка — ВАЛЮТА, і вона ⊥ ТРАНСПОРТУ; агрегат, що читає лише одну з них, підсумовує чужу валюту як свою
35. Знято зі зрізом W2 (DOC-T.131, 2026-12-03): форфейтури нарахованого при достроковому розірванні — і її бази з вікном терміну договору — більше немає
36. Балансовий гард має ЧОТИРИ осі, і кожна ламається окремо: ТЕКСТ (нуль ⊥ вичерпання) · ШКАЛА (літерал ⊥ `SystemParameter`) · ЧИТАБЕЛЬНІСТЬ (чи є чим виміряти) · ВЕЛИЧИНА (операторська підлога ⊥ ціна ЦІЄЇ операції)
37. Батч усередині `ActiveRecord::Base.transaction`: виняток на ОДНОМУ елементі відкочує роботу СУСІДІВ — і природний лік («пом'якшити виклик») лишає дефект живим
38. Знято зі зрізом W2 (DOC-T.131, 2026-12-03): замка доказу Кат-A (закриває лише платформа, служить лише чинному договору й строку дії) більше немає
39. Власність рядка встановлює CLAIM під `FOR UPDATE`, а не лок підписанта і не SELECT кандидатів — тож джоб, що рядка не взяв, не чіпає його НІЯК: ні `fail!`, ні reset у `:pending`, ні rollback
40. Знято зі зрізом W1 (DOC-T.131, 2026-12-04): каскаду `Web3::ResilientClient` і закріплення `nonce` перед ним (`KeySigner#pin_nonce`) більше немає
41. Питання «вузол ВІДПОВІВ про наш запит ⊥ провайдер ЗЛАМАВСЯ» має ОДИН дім — `Web3::NodeAnswer`; нова родина відмов, новий класифікатор чи новий breaker читає ЙОГО, а не пише власну регулярку
42. Знято зі зрізом W2 (DOC-T.131, 2026-12-03): гарантії «одна шкода — один слеш на кластер» (`Slashing::CauseEvidence#live_evidence` · `#claim_verdict!`) більше немає — разом зі слешингом
43. Алгоритмічної ціни SCC НЕМАЄ — bonding curve на «здоровʼї лісу» знято як void за конструкцією, і механізм цінового відкриття, якщо колись знадобиться, є НОВИМ предметом, а не оживленням

<!-- /WEB3-GOTCHAS-INDEX -->

## Common Tasks

- **Anchor stuck in `:sent` / parked in `:manual_review`**: never blind re-broadcast — `nonce` is persisted before `transact`, so a resume re-sends the SAME slot and the de-stuck is an operator same-nonce gas bump; the poller, the sweeper and the sampler → `05_04 §5.1`; gotchas #2 · #10 · #16.
- **Bring back a chain integration** (W5 and W1 left only Ethereum L1): the cut is a verdict, so a new on-chain leg is a new subject for the founder (`01_03 §4`), not a revival. Mechanics when it is ratified: service + worker on `ApplicationWeb3Worker`, a role LITERAL in `Web3::OracleSigner` (#25), a `FeePolicy.network_for` row + the fee ENV pair (#31), the `Web3NetworkGuard` axes and ENV in the Kamal chain, `NodeAnswer` for its node answers (#41); a hardcoded RPC fallback is removed, not retargeted (#32) → canon `05_01` + `CLAUDE.md §2` routing table.
- **Edit / test a contract (`contracts/*.sol` — since W1 only `contracts/StateRootAnchor.sol` + `contracts/script/DeployAnchor.s.sol`)**: Foundry conventions + invariant gates → `04_06 §B.2` п.6/6а (test methodology — its home); spec → `05_04`, roles and solc → the `05_03` registry. 🔴 **Change a SIGNATURE (add/remove a parameter, add an event field) and you owe the canon mirrors in the SAME commit — `ruby scripts/solidity_signature_arity_check.rb` (HARD, `docs.yml`) reds on the docs until you do.** It judges ARITY only, over all of `docs/**`. ⛔ Its declared blind zone is the half that bites: an argument list written with NAMES ONLY — a flow diagram's call, or `transact(contract, "storeStateRoot", …)` where the symbol is a STRING — carries no type token and is invisible to it. Measured 2026-08-26: eight such sites across FIVE docs, all hand-fixed, and widening the gate to reach them was measured at **25% precision and refused**. **So after a signature change, grep the flow diagrams and the `transact(` call sites by hand, corpus-wide — the green gate is a statement about declarations, not about prose.** The CI audit gates live in `.github/workflows/solidity_audit.yml` — each fail-on in its own job, and the `Solidity passed` aggregate IS merge-required on `main` (OPS.15): since W1 — Slither + Aderyn (static) · Foundry tests · gas-snapshot (`forge snapshot --check` vs committed baseline, tolerance 3%, excluding `invariant_` **and `testFuzz_`**) · coverage-floor (deployable contracts ≥90% lines per-file); Halmos, hevm and Medusa left with the SCC contract. Refresh the baseline with the **same** pattern the check uses — `forge snapshot --no-match-test "invariant_|testFuzz_"`. 🔴 **The trigger is "touched a test BODY", NOT "intended a gas change"** (TEST.14, 2026-08-09): every commit that touches test bodies carries its own regen, or the baseline is red BETWEEN commits; and a renamed test hard-fails **regardless of tolerance** (a new key has no baseline to be tolerant about). Magnitudes per axis → `04_06 §B.2` #6 (home — do not restate here). 🔴 The older advice said `--no-match-test "invariant_"`, i.e. keep fuzz rows, and went stale when `00bb766e` excluded them from the check; the tell is cheap and beats any doc: the committed `contracts/.gas-snapshot` carries **zero** `invariant_` and **zero** `testFuzz_` lines, so the WRITE pattern is readable off the artefact itself. Reason lives beside the step in `solidity_audit.yml`.
  Remaining memory-only detail is the founder's local darwin install (venv/brew paths, mac release assets) → `reference_solidity_audit_stack`; the rest of that file's stack facts now stand in git — `CLAUDE.md §8` (naming), `contracts/aderyn.toml` (exclude rationale), `solidity_audit.yml` (hash-pin + snapshot cmd), skill `dependency-update` (`gh api code-scanning` + the 280-char `dismissed_comment` wall).
