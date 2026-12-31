---
name: ml-engineering
description: "Use when working on the silken_net ML surface — the TinyML acoustic model + log-mel DSP front-end (firmware/common/logmel*, tools/ml/), model training / dataset / INT8 export, or golden-vector parity. ⛔ The backend Rumale stress-index ML was REMOVED 2026-09-05 (У-ВЕЙ) — the skill records where it went and why; do not hunt for it in the tree. Operational playbook for the tools/ml `silken_ml` package, the three-impl parity model, and the local-verify recipes; routes to the 03_03 canon, does not restate the contract. Examples: \"edit the log-mel contract\", \"regenerate the firmware mel tables\", \"add a TinyML training step\", \"why does Compute_LogMel diverge\", \"set up the ML env\"."
---

# ML Engineering (`silken_ml` + edge TinyML)

> ⚠️ **The Soldier has no acoustic sensor since 2026-09-29** — the piezo is cut (⚖️ founder, `docs/02_01 §6`, `00_07` HW.30). The model, the INT8 runtime and the log-mel contract stay an asset with NO on-device carrier; the candidate carrier is a Queen microphone (`00_07` HW.52 — conditional, gated on the real-time decision). Don’t build for a Soldier audio path: there is none.

The *executable playbook* for the project's machine-learning surface. This skill is
the **HOW**; it does **not** restate the feature contract or track state — those live
elsewhere (below). The whole point is the parity invariant: **train-side features ==
on-device features, proven, not hoped.**

## 📖 Read first — SSOT, do NOT restate here

| Source | Owns |
|---|---|
| `docs/03_03_TinyML_Acoustic_Inference.md §3.4` | **Log-mel feature contract** (SR / n_fft / mel / HTK / DC-removal / periodic-Hann / tol). The values live here; everything else mirrors. |
| `docs/03_03_TinyML_Acoustic_Inference.md §3.2/§4/§10` | DSP-path decision (Path B log-mel), model architecture (Path B, 5-class), Mongabay fauna (biodiversity = 2-й D-MRV вимір, both/and — не заміна carbon; носія на Солдаті немає з HW.30 — можливий носій — мікрофон Королеви, `00_07` HW.52). |
| `tools/ml/README.md` | Package layout, the three-impl parity diagram, the local-verify recipes, the deferred stack. |
| `docs/00_06_SSOT_Documentation_Standard.md §2` | Canonical-home registry — the contract's home + its C/python mirrors + drift guard. |
| `docs/00_06_SSOT_Documentation_Standard.md §0` | 🚦 Validation Gate — LLM proposes a *hypothesis*, it does NOT compute physics; no code until the spec is approved. (Moved from the dissolved method page 2026-08-10.) |
| `docs/03_01_Firmware_Lifecycle_and_DMA.md §12.4` | **Firmware ARM cross-compile build** (FW.46) — CMake, pinned submodules (`firmware/extern/`), mrbc bytecode, toolchain pin, footprint, mruby `double`/NO_BOXING/minimal-gembox invariants. |

**State** lives in the tracker, not here and not in memory: open ML work = `docs/00_07` — since HW.30 (2026-09-29) the Soldier carries no model (`FW.4` family archived); the possible carrier is `HW.52` (Queen mic, 🌿), fauna `E.59` (archived 2026-10-12 with its revival frame); the dataset has no carrier (`UNI.13a` archived 2026-10-12 with its revival recipe). Memory carries the LESSONS, not the queue — `[[project_03_baseline_tinyml_model]]` (router; its own lesson is the float-softmax ⊥ int8-dequant calibration gap — what shipped + why lives in `tools/ml/docs/baseline_model_program.md`), `[[project_00a_tracker_self_errors]]` (⚠️ **not a queue** — a registry of where the tracker was wrong about its OWN items; do not read it for «what's next». Described, not quoted: a quotation of another file's wording rots on that file's next edit — this one did, 20 minutes after it was written), plus `[[feedback_no_volatile_counts]]`, `[[feedback_comment_style]]`.

## Core invariant — three implementations, one definition, proven equal

```
             03_03 §3.4  (contract SSOT, hash-stamped)
   librosa  ≡  pure-stdlib  ≡  C Compute_LogMel
 (training)   (fast local)    (firmware/common/logmel.c)
      └ parity 1e-6 ┘   └─ golden vectors, tol 1e-3 ─┘
```

- `silken_ml.dsp.logmel_librosa` — canonical, what a future ML partner trains on (numpy + librosa).
- `silken_ml.dsp.logmel_stdlib` — dependency-free; the fast local oracle; **generates the golden vectors**.
- `firmware/common/logmel.c` — on-device; consumes the generated tables; matched to the goldens.

`silken_ml.codegen.emit_c` emits the committed `firmware/common/logmel_*.h` (Hann, mel-bank, golden) and stamps the **contract hash** into each — a silent edit on any side turns a gate red. **No ML partner yet → we own the contract end-to-end and verify it locally.**

## Layered verification — fast (no conda) vs full (conda)

| Want | Run | Needs |
|---|---|---|
| C front-end ≡ goldens (tol 1e-3) | `make -C firmware/test logmel` | gcc only |
| C model ≡ silken_ml int-ref (class-exact + softmax; the Soldier decision smoke tests left with HW.30) | `make -C firmware/test audio_model` | gcc only |
| committed tables == contract | `python3 tools/ml/scripts/check_firmware_tables.py` | stdlib `python3` |
| regenerate tables after a contract change | `python3 -m silken_ml.codegen.emit_c` (`PYTHONPATH=tools/ml/src`) | stdlib |
| committed model header == committed run | `python tools/ml/scripts/check_model_header.py` | conda `silken_ml` (TF — `extract_params` reads the tflite through `tf.lite.Interpreter`) |
| **librosa ≡ stdlib** parity (1e-6) + full suite | `pytest tools/ml/tests` | conda `silken_ml` |
| canonical regen idempotence | `silken-ml-gen-logmel --check` | conda `silken_ml` |

Set up the heavy env once: `mamba env create -f tools/ml/environment.yml && mamba run -n silken_ml pip install -e tools/ml`.

**CI:** `ci.yml › firmware_test` is light (gcc + the stdlib table check + the bytecode stamp check — no conda); `ci.yml › firmware_arm_build` is the heavy ARM gate (toolchain + submodules: cross-compile + bytecode regen-diff + VM harness + FFT parity); `ml_smoke.yml` is heavy/path-filtered (micromamba-cached: pytest + the librosa parity gate + `emit_c --check` + `check_model_header.py` [FW.4]). ⚠️ Take that job's path-filter from the workflow, not from here — it moved twice on 2026-09-10.

## ARM cross-compile + bytecode (FW.46)

Firmware build canon — `03_01 §12.4` (CMake, pinned submodules, toolchain
pin, footprint, mruby invariants). `git submodule update --init --recursive`
first. **No ARM toolchain in this env by default** — pin Arm GNU 13.2.Rel1
(ARM tarball or apt `gcc-arm-none-eabi`); CI installs it. Operational recipes:

| Want | Run | Needs |
|---|---|---|
| cross-compile owned code (logmel.c) + `arm-none-eabi-size` | `cmake -B firmware/build -S firmware --toolchain $PWD/firmware/cmake/arm-none-eabi.cmake -DCMSISCORE=$PWD/firmware/extern/CMSIS_6/CMSIS/Core && cmake --build firmware/build --target size` (toolchain path **must be absolute** — cmake resolves it vs the build dir) | arm-gcc, cmake |
| regenerate the bytecode mirror after editing the contract (`ccm_contract.rb` · `metabolic_core.rb`) | `tools/firmware/gen_bytecode.sh` then commit `firmware/common/ccm_bytecode.h` | ruby+rake (builds host mrbc) |
| bytecode mirror == source (light / deep) | `python3 tools/firmware/check_bytecode.py` / `tools/firmware/gen_bytecode.sh --check` | stdlib / +mrbc |
| minimal VM runs the committed bytecode | `tools/firmware/run_bytecode_vm.sh` | host cc + ruby |
| CMSIS RFFT packing == goldens (host, no board) | `cmake -B firmware/build-host -S firmware -DSILKEN_HOST_PARITY=ON -DHOST=ON -DCMSISCORE=… && ctest --test-dir firmware/build-host` | host cc, cmake |
| CMSIS path on the real M4 ISA + stack high-water (QEMU mps2-an386, soft-float = WLE5 ABI; same check core `firmware/sim/logmel_parity_core.h`) | `firmware/scripts/qemu_logmel.sh` (local = cross-build + honest skip; CI `REQUIRE_QEMU=1`) | arm-gcc, cmake, qemu-system-arm |

**mruby gotchas** (canon `03_01 §12.4` + `firmware/extern/mruby/doc/mruby4.0.md`): float flag is
`MRB_USE_FLOAT32` (renamed from `MRB_USE_FLOAT`); never enable WORD/NAN boxing
on 32-bit (no inline float → heap-thrash); minimal gembox = core +
`mruby-compar-ext` only. The committed bytecode was a placeholder stub before
FW.46 — `gen_bytecode.sh` produces the real compiled `ccm_contract.rb`. Editing
a log-mel param OR the bytecode logic touches the contract dance AND these gates.

## Changing the contract (the One-Home dance)

Editing a log-mel parameter touches **three homes** — keep them in lockstep:

1. **`03_03 §3.4`** (owner) — edit the value via the `ssot-maintenance` skill; run `docs:check_refs`.
2. **`tools/ml/.../dsp/contract.py`** + **`firmware/common/logmel_contract.h`** — mirror the value.
3. **Regenerate** `firmware/common/logmel_*.h` (`emit_c`), **re-pin** the hash in `tools/ml/tests/test_contract_hash.py`, **re-run** `make -C firmware/test logmel` + `pytest`.

The `contract_hash` + `emit_c --check` catch any side left behind. **Audit inbound cross-refs to 03_03** when you change the input shape / preprocessing — drift-linters catch owned *values*, not "the same fact in other words" (e.g. "512 raw input" or "MFCC" prose elsewhere); that's a manual sweep.

## The baseline acoustic model + INT8 export (FW.4 — landed)

`silken_ml.{data,models,train,export}` are **filled** (no longer scaffolds): a self-owned
ESC-50 per-frame baseline (40 log-mel → hidden → 5, INT8). Method + honesty home is
`tools/ml/docs/baseline_model_program.md`; TF lives in the `silken_ml` env (PTQ + parity only).

**Runtime = a fixed-topology INT8 forward pass in pure C** (host≡ARM, the `logmel.c` idiom), zero new
vendoring — **NOT TFLM**. 🔑 TFLM is an *interpreter that delegates to CMSIS-NN* on Cortex-M (two layers,
not alternatives — a common category-error in the docs); its ~16-20 KB Flash + 4 KB SRAM framework sits on
TOP of the arena → marginal on the post-FW.55 budget (38 KB mruby → a ~7-15 KB arena ceiling) → documented
as a fallback only IF OTA-graph-flexibility is needed AND a measured footprint fits. The per-frame contract
`Run_Inference(float[40], float*)` keeps `MODEL_INPUT_SIZE=40` exact so a partner model = a drop-in header swap.

**Export pipeline** (`silken_ml.export`): fold Normalization→fc1 → INT8 PTQ (`TFLiteConverter`,
real-log-mel representative set) → extract per-channel params → **QUANTIZATION-PARITY gate**
(numpy int-ref == TFLite interpreter; `raise` if `argmax_mismatch≠0 || max|Δlogit|>1`) → emit
`firmware/soldier/silken_net_audio_model.h` (pure-C gemmlowp forward pass) + the host golden.

| Want | How (`silken_ml` env) |
|---|---|
| full retrain → header (re-quantizes; may churn weights) | `from silken_ml.export import build_from_run; build_from_run('tools/ml/models/registry/<run>')` |
| **banner/golden-only re-emit, ZERO weight churn** | `extract_params(<run>/model_int8.tflite) + emit_header(p, prov)` / `emit_golden(p, X)` — the committed `.tflite` is the deterministic anchor; `git diff` the `.h` must show banner-only |
| C model ≡ int-ref (class-exact + softmax) | `make -C firmware/test audio_model` (gcc) |

✅ **Freshness gate shipped 2026-09-10 [FW.4]** — `python tools/ml/scripts/check_model_header.py` (`ml_smoke.yml`, conda) compares the committed `silken_net_audio_model.h` BYTE-FOR-BYTE against a regen from the newest committed registry run: `extract_params` over the committed `model_int8.tflite` for the arrays, `reproducibility.json` + `export_report.json` for the provenance line, their `run_id`s cross-checked. Mutation-verified on the header arm. 🔒 **The GOLDEN stayed out of scope, and that is a measured boundary rather than an omission:** `emit_golden` needs the held-out vectors from `parity_test.npz`, and `tools/ml/.gitignore` excludes `*.npz` on purpose — the input does not exist in a CI checkout at all (learned by reddening CI with the first version, which had been scoped off `ls` instead of `git ls-files`). **So re-emitting is STILL a two-file act — the `.h` now has a machine double, its goldens do not, and only the host test that consumes them stands behind those.** Declared ceilings → `00_06 §3` row «model header freshness»; state → `00_07` FW.4.

`emit_golden` auto-selects **per-predicted-class** coverage (round-robin so the n_golden cap never
drops a class → ≥1 frame of every class; the Soldier decision smoke tests that consumed the cavitation/chainsaw frames left with HW.30, and per-class coverage stays for the parity itself).

**Registry provenance** (`tools/ml/.gitignore`): commit the SMALL provenance (`reproducibility` /
`export_report` / `data_manifest` `.json` + `model_int8.tflite` + `norm_stats.npz`) so the header's
`run`/`data-manifest` hashes are auditable + the header re-emittable; heavy/regenerable artifacts
(`model.keras`, PTQ `*.npz`, TF SavedModel temp) stay ignored.

**Honesty (don't conflate the two halves):** per-class field-validity is canon in `03_03 §4.2` —
silence + cavitation are **synthetic placeholders**; baseline accuracy is a **pipeline-integrity**
metric, NOT field accuracy. ⚠️ cavitation is deeper than "not validated" — it's an **audible-proxy,
not the real signal**: true xylem-cavitation acoustic emission is ultrasonic 25–150 kHz (Tyree&Dixon
1983; `UNI.11`), **beyond this chain's 16 kHz / Nyquist-8**, so `gen_cavitation` synthesises 5–8 kHz
clicks *under the Nyquist ceiling*, not from physics — the class trains a low-freq structural proxy,
never true AE (real detection needs a dedicated high-rate channel / v3). A future partner CNN is a
drop-in header swap — the only consumer of the model header today is the host test (`03_03 §3.4`).

## Two ML domains — keep the boundary

- **Edge TinyML** (this package): acoustic 5-class model (the landed baseline is a per-frame FC 40→16→5, `03_03 §4`) + log-mel front-end + INT8 export → C. Python + firmware C.
- 🔴 **Its TRAINING SET has a population question, and getting it wrong poisons in the direction of HEALTH** [ARCH.84, measured 2026-08-17]. `AiInsight` rows are POLYMORPHIC: tree-level rows carried the feature vector (the vector itself went with the removed ML layer — next bullet; the lesson stays because it guards the NEXT trainer, and `AiInsight.stress_training_set` is still a live scope with a spec) (`average_temperature` + `reasoning[max_acoustic]` — ⚠️ **TWO features since 2026-09-05**, not four: `avg_z` was pulled because it read our own seed, not the tree (E.64/E.52; Lorenz itself is gone since 2026-12-28) and `avg_vcap` as a degenerate VDDA proxy (FW.50/ARCH.99); the ARCH.84 mechanism is unchanged, only the vector's ARITY), cluster-level rows carry **none of it** — they are averages. The trainer selected `daily_health_summary.where.not(stress_index: nil)` with no `analyzable_type` filter, so every cluster row entered as **`[0.0, 0.0]`** — 0 °C, zero acoustics — labelled from the cluster mean. Measured at runtime; on a three-tree cluster that is a **quarter** of the set. **The direction is what makes it expensive: on a healthy forest the label is `0`, so the classifier learns that all-zero readings mean HEALTH — i.e. a dead sensor reads as a healthy tree.** Home of the set is now the scope `AiInsight.stress_training_set` (a rake task has no spec, so a filter written inline would have had no witness at all). **Reflex for any Ruby-side ML input: ask which ROWS the table holds, not which columns — a polymorphic table mixes subjects, and the missing ones arrive as zeros rather than as errors.**
- **Backend stress-index ML — ⛔ ЗНЯТО 2026-09-05 (У-ВЕЙ, `00_07` E.52), НЕ шукай його в дереві.** Були `lib/tasks/ai_train.rake` + ML-гілка `InsightGeneratorService#calculate_stress_index` (Rumale RandomForest, `silken_forest.marshal`). Підстава — не «не дописали», а вимір: після гігієни фіч (E.64 зняв `avg_z` — похідну від нашого ж зерна — і `avg_vcap` як вироджений VDDA-проксі) легітимних входів лишилось НУЛЬ — `max_acoustic` не має апаратного джерела (акустики на Солдаті немає з HW.30, ARCH.102), `avg_temp` евристика відкинула як погодний конфаунд. ⚠️ Гейт навколо тренера розглянуто й відхилено як процесний шар. ⏳ Повертається на ПЕРШОМУ польовому кадрі з прямим сигналом (`sap_flow` — лише після вимірювача сокоруху в BOM і wire-ревізії, ARCH.102; TWD дендрометра — HW.59; `vpd_index` — конфаундер, не прямий сигнал). ⊥ **Це НЕ стосується TinyML-акустики** — вона актив без носія на Солдаті (HW.30), і GA-оптимізація порогів (опційний self-owned апгрейд, `03_03 §10.5`) стосується САМЕ її, не бекенду.

## Gotchas (hard-won)

- **Float literals**: `%.9g` of a whole number drops the point → `0f` is an *invalid octal constant* in C. The codegen forces a `.`/`e` (`c_float`). Don't hand-edit generated headers.
- **Host DFT accumulates in double** *on purpose* — it's a reference for the table/pipeline test; naive float32 DFT (O(N) error) is worse-conditioned than the device `arm_rfft_fast_f32` and its log-floor noise on silent bands over-reads error. On-target float32 FFT parity is **STM32-bench-gated**, not host.
- **Periodic Hann, not `arm_hanning_f32`** (that one is symmetric, denom N−1) → use the precomputed table.
- **conda `soundfile`** is pulled transitively by `librosa` — don't pin it by name (the conda-forge name bites).
- 🔴 **`environment.yml` installs from CONDA, so a floor verified against a PyPI release is safe only once conda-forge serves that version — and «it doesn't» must be asked of the CHANNEL, never of a local resolver's cached index** (re-measured 2026-09-13). The 2026-08-24 rollback of `librosa>=1.0` stood on a stale local index: conda-forge had served 1.0.0 since 2026-08-11. Nor was the lane ever green on an old env: `ml_smoke`'s `setup-micromamba` keys its cache on the spec file's sha256 with no restore-keys, so every floor edit resolves cold, and `ML passed` has run on `librosa 1.0.0` since that very rollback. The floor is `>=1.0` since 2026-09-13. Reflex whenever you touch a floor here: `mamba create -f tools/ml/environment.yml --dry-run` against the committed spec, and check any NEGATIVE against `api.anaconda.org/package/conda-forge/<pkg>` plus the first CI resolve log.
- 🗄️ **Since HW.30 (2026-09-29) nothing measures acoustics, the frame carries no such byte, and the `acoustic_events` column stays NULL; the lesson below is kept for its pattern.** **`acoustic_events` counted BOTH critical classes, and a backend money-comment said otherwise** [ARCH.102, measured 2026-08-16]: the firmware counter increments on class 2 (cavitation) AND class 3 (chainsaw), in the CRITICAL and WARNING zones alike — the three increment sites are mutually exclusive `if/else if` branches, so ≤1 per wake. ⚠️ **The `InsightGeneratorService` term that used to stand on that false premise is GONE** — the acoustic-stress contribution and its «CAVITATION only … NEVER slashes a forester» comment were both removed 2026-08-16 with the ARCH.101/102 verdict («a CLAIM WITH NO MEASURER is removed, not calibrated»); `grep -r acoustic_stress app/ lib/` returns zero. ⛔ Do not reinstate it on the theory that it was «merely inert»: the removal rested on «a claim with no measurer», not on inertness. The old argument «the heuristic ceiling (0.6 against the 0.83 slash threshold) protects the forester» is void twice over — since 2026-10-10 `calculate_stress_index` returns `nil` without a direct signal (E.64 (Б)), and the slashing verdict itself was cut with W2 (2026-12-03). And no "insect" class exists at all (the 5 are silence·wind·cavitation·chainsaw·fauna, and cavitation itself is the audible proxy above), so the count can honestly claim "detector hits since the last successful uplink" — never WHICH threat, and never insects. Downstream threshold verdicts + wire semantics → `00_07` ARCH.102 + skill `telemetry-pipeline` #12.
- **`.c` comments**: Ukrainian + the file's poetic house style (`[[feedback_comment_style]]`).
- **No commit/push** unless asked; verify the diff scope before any commit (Ruby side).

## Keep this skill bounded

This file is the **method**. The contract values → `03_03 §3.4`; the package details →
`tools/ml/README.md`; state/backlog → `00_07` (FW.4 archived with HW.30; carrier → HW.52). If you're tempted to paste a parameter or a
file-line here, it belongs in one of those homes — that discipline is what the skill enforces.
