# 🌿 Silken Net

[![OpenSSF Best Practices](https://www.bestpractices.dev/projects/13358/badge)](https://www.bestpractices.dev/projects/13358)
[![OpenSSF Scorecard](https://api.securityscorecards.dev/projects/github.com/Alexey-Lukin/silken_net/badge)](https://securityscorecards.dev/viewer/?uri=github.com/Alexey-Lukin/silken_net)

**Silken Net is designing an open radio dendrometer for research groups that now read theirs by hand.** The design target: on a few chosen “witness” trees of a plot, a point dendrometer on a primary cell records how the stem swells and shrinks, keeps every reading in its own memory and sends it over LoRa 868 MHz, encrypted with its own key. Once a week a hash of the data is to go to Ethereum L1, so that a later rewrite would show; it cannot prove that a reading was right, and users need no wallet. The mission behind it: to let the living testify about itself — truthfully, inalienably and reproducibly ([`docs/00_01 §1.1`](docs/00_01_Vision_Mission_and_Roadmap.md)).

> **Українською.** Мене звати Олексій Лукін. Я сам, із ШІ-помічником, роблю відкритий дендрометр — прилад, який записує, як стовбур дерева тоншає вдень, товщає вночі й росте. Готового приладу ще немає. Навесні 2027 року хочу поставити на одну сосну свій записувач поруч із фабричним дендрометром TOMST і за літо їх порівняти; у стовбурі для цього потрібні два невеликі отвори. Ні радіо, ні блокчейну в цьому досліді немає, дані лишаються у файлах. Токенів у проєкті немає. Пишіть мені: hello@silkennet.com.

**Honest state (TRL 3): the product does not exist yet.** It is calculated, not measured in hardware: no node firmware has run on a chip, the build meant for the tree does not record readings yet, the radio is a stub, per-device encryption is not switched on, and neither the radio frame nor the database has a field for the main reading, stem movement. No weekly hash has been confirmed on any network; no buyer has been spoken to. What runs is software: the server on simulated data and the firmware tests on a computer.

**Next, planned for spring 2027: one pine, two instruments.** Our logger (a ready-made board and a generic 10 mm linear potentiometer on our own steel frame, no radio) is to stand beside a reference instrument, a TOMST point dendrometer. From May to August 2027 we compare the two by [a pass/fail rule written before any data](docs/protocols/hardware/pilot_comparison_en.md); that page also says where the rule is weak and what we ask people who measure trees. The pine is not agreed yet.

**No token, no carbon credits, nobody is paid for a tree.** An earlier design had a fuel cell in the tree, a token economy and other blockchains; all of it was cut in November–December 2026. Its test contracts are still on public test networks ([`docs/05_04 §11`](docs/05_04_Ethereum_L1_State_Anchor.md#11-стоячі-повноваження-аудит-і-компілятор)). What was cut and why, in Ukrainian: [`docs/01_03 §4`](docs/01_03_Node_Rulings.md#-4-присуди-перекорінення--свідок-росту--живлення-вузла) and [`docs/00_01 §1`](docs/00_01_Vision_Mission_and_Roadmap.md#-1-місія-the-mission).

**Who “we” are.** One person, Oleksii Lukin, working with an AI agent and paying for all of it from a day job. If you measure trees, tell me what is wrong with the comparison above: hello@silkennet.com.

---

## 📚 Documentation

The documents are in Ukrainian; this README, [`CONTRIBUTING.md`](CONTRIBUTING.md) and [`SECURITY.md`](SECURITY.md) are in English.

> **Start with the [wiki](https://github.com/Alexey-Lukin/silken_net/wiki)**, a copy of the numbered documents in [`docs/`](docs/), refreshed on every push to `main`. Its first page is the index, and their links to each other open there; in GitHub's file view they do not.

- **The node and the pilot in one table:** [`docs/00_01 §3`](docs/00_01_Vision_Mission_and_Roadmap.md#-3-вузол-і-свідок-the-node).
- **Running the software:** [Quick start](#-quick-start), at the end of this page.
- **Everything unfinished — open defects, refused proposals, blockers:** [`docs/00_07`](docs/00_07_Action_Plan_Tracker.md), a very large working file.

---

## 🌍 The scale we build for

Software choices are judged against a trillion trees (10¹²): one that is fine at ten thousand nodes and quietly quadratic at 10¹² is a defect here, even while it passes every test. The trillion is a horizon and a yardstick for code, not a claim: today the system stands at **TRL 3**; no node has run in a forest. The constraint lives in [`docs/00_01 §1.1`](docs/00_01_Vision_Mission_and_Roadmap.md), the readiness of each module in [`docs/00_03 §1`](docs/00_03_TRL_Matrix_HIL_and_Beyond.md).

---

## 🧬 Technology stack

Node firmware: C and mruby on the STM32WLE5. Server: Ruby on Rails, PostgreSQL/PostGIS, Sidekiq. Ethereum contract: Solidity. Calculations and CAD: Python and .NET. The node is designed for plain LoRa; LoRaWAN on the node is put off until the first frame gets through, not rejected. The gateway is a paper design, and the node has no complete schematic yet.

No board is needed to check the firmware: `make -C firmware/test` runs its tests on a computer ([what to install first](CONTRIBUTING.md#getting-the-code)), and CI runs the logger image on [a software model of the chip](tools/firmware/virtual_board/README.md), which is not proof on silicon. Layer by layer: the system map on [the wiki's first page](https://github.com/Alexey-Lukin/silken_net/wiki).

---

## 🤝 Contributing

Bugs and proposals go through [GitHub Issues](https://github.com/Alexey-Lukin/silken_net/issues); vulnerabilities go **privately**, per [`SECURITY.md`](SECURITY.md) — please do not open a public issue for those. The contribution process (fork → branch → PR), the local checks to run before pushing, and the code requirements are in [`CONTRIBUTING.md`](CONTRIBUTING.md). Issues and pull requests in English are welcome even though the canon is Ukrainian.

---

## 📜 Licence and IP posture

SilkenNet is **mission-first and defensive-publication-first**: we deliberately **do not patent** this work. We publish it as prior art so that it stays free for every forest and **cannot be enclosed** by anyone — including us. The canonical statement of that posture is [`00_01 §8`](docs/00_01_Vision_Mission_and_Roadmap.md); the full map of zones and exceptions is [`NOTICE`](NOTICE).

| Zone | Licence | File |
|------|---------|------|
| **Code** (backend / firmware / tooling / IaC) | **GNU AGPL-3.0-or-later** — per-file SPDX | [`LICENSE`](LICENSE) |
| **Smart contracts** (`contracts/*.sol`) | **MIT** — per-file SPDX (on-chain composability and audit tooling) | [`LICENSE`](LICENSE) |
| **Hardware** (node, capsule, fixture and PCB design, the retired gyroid anchor and EBFC included: drawings, laser files, gerbers) | **CERN-OHL-S-2.0** | [`LICENSE-HARDWARE.txt`](LICENSE-HARDWARE.txt) |
| **Documentation** (`docs/**`) | **CC-BY-SA-4.0** | [`LICENSE-DOCS.txt`](LICENSE-DOCS.txt) |

- **Patent non-assertion pledge.** We neither file nor assert patents; the first design (fuel cell, gyroid anchor, radio network) is published as a defensive disclosure — [`docs/protocols/anchor/defensive_disclosure.md`](docs/protocols/anchor/defensive_disclosure.md); today's node is covered only by this public repository.
- **Third-party exceptions.** Two **non-commercial** sets — AlphaFold 3 outputs and an Aggrescan3D run — remain only in this repository's history, under their own terms, **not** CC-BY-SA — see [`NOTICE`](NOTICE). The full dependency inventory is in `THIRD_PARTY_NOTICES`.
- **Trademarks.** SilkenNet™ is reserved for brand protection and is **not** licensed by any of the above.

---

## 🚀 Quick start

### 0. System dependencies

Install these before `bundle install`: Ruby (the version is in [`.ruby-version`](.ruby-version)), PostgreSQL 17, Redis and the two below.

**PostGIS** (required — cluster geometry lives in the database):

```bash
sudo apt-get install -y postgresql-17-postgis-3 postgresql-17-postgis-3-scripts   # Ubuntu / Debian
brew install postgis                                                             # macOS
```

The extension is enabled by `structure.sql` (`CREATE EXTENSION IF NOT EXISTS postgis`), so loading the schema needs no manual step.

**A C toolchain** — several gems compile native extensions on install (e.g. `rbsecp256k1` builds libsecp256k1; `ed25519`, `keccak`, `oj`, `pg_query`, `puma`):

```bash
sudo apt-get install -y build-essential ruby-dev   # Ubuntu / Debian
xcode-select --install                             # macOS
```

### 1. Clone

```bash
git clone https://github.com/Alexey-Lukin/silken_net.git
cd silken_net
bundle install
cp .env.example .env
```

### 2. Environment (`.env`)

The database defaults are `localhost`, `postgres` and `password`; uncomment the `POSTGRES_*` lines if yours differ. For local development and simulated telemetry most other fields can stay empty — `REDIS_URL` (already in the template) and `WEB3_STRICT_MODE=false` are enough, since with the latter the chain boot guard stays off outside production and no real keys are needed. Running the Web3 part against a real network (the weekly Ethereum L1 anchor) needs real credentials; the inventory of which, and where each comes from, is [`docs/06_04` — Secrets Checklist](docs/06_04_Secrets_Checklist.md).

### 3. Database and demo forest

```bash
bin/rails db:create db:schema:load
bin/rails runner "PartitionMaintenanceWorker.new.perform"   # partitions before any data — see note
bin/rails db:seed                                           # demo gateways, trees, keys
```

> **Why three commands and not `db:prepare`.** On an empty database `db:prepare` seeds at once,
> before the partitions exist. `db/seeds.rb` back-dates the "silent tree" to `73.hours.ago`, so on
> the 1st–3rd of a month that row targets the PREVIOUS month, while `db/structure.sql` only carries
> the calendar frozen at dump time. If that month is missing, the row lands in the `_default` leaf
> silently and then blocks `CREATE … PARTITION OF` for it permanently (runbook `docs/06_06` §5.5).
> On `production` the seed refuses to run at all (slot guard; `00_07` OPS.38).

### 4. Run it with simulated telemetry (no physical hardware)

```bash
bin/dev                # Rails + Sidekiq + Tailwind CSS + CoAP listener
bin/forest_simulator   # in another terminal: CoAP packets from 5–15 simulated nodes every 3–8 s
```

Watch the pipeline:

```bash
bin/rails runner "puts TelemetryLog.count"
open http://localhost:3000/sidekiq
tail -f log/development.log | grep -i telemetry
```

### 5. Tests and quality

```bash
bin/rspec                # full suite
bin/rubocop -a           # linter, safe autocorrect — run before every commit
bin/brakeman             # static security analysis
bin/bundler-audit check  # dependency advisories
```

Smart contracts (Foundry):

```bash
cd contracts
npm ci                           # OpenZeppelin + forge-std
forge build --sizes              # compile, report EIP-170 size
forge test -vvv --gas-report
forge coverage --report lcov     # ≥90% floor, enforced in CI
```

Suites live in `contracts/test/*.t.sol` — unit tests of the anchor contract and its deploy script, with static analysis (Slither, Aderyn) in CI; they gate merges into `main`.

### 6. Deploy (Kamal)

Production has never been deployed, and the staging hosts are powered down between verification sessions (`compute_desired_status` in `terraform/posture.auto.tfvars`). The current state and the phased runbook — Terraform and secrets first, staging before production — live in [`docs/06_01`](docs/06_01_Deployment_Kamal_Terraform.md) § DEPLOY-DAY; `kamal setup` is deliberately not part of it. Once those phases are done and the hosts are running, the staging slot is deployed with:

```bash
bin/kamal deploy -d canopy
```

> 🔏 **Signed releases.** The production image mirrored to GHCR carries a Sigstore-signed SLSA build-provenance attestation — verify it before pulling, per [`SECURITY.md`](SECURITY.md): `gh attestation verify oci://ghcr.io/alexey-lukin/silken_net:<tag> --owner Alexey-Lukin`.
