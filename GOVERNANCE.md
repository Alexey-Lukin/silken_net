# Project Governance

This document describes how the **Silken Net** software project is governed — how
decisions are made and who makes them.

> **Not to be confused with the on-chain DAO.** This page is about governance of the
> *software project* (this repository). The protocol's *on-chain* parameter governance
> — the SFC DAO / `SilkenGovernor` — was removed by the W4 cut on 2026-12-03, and the 48 h
> `SilkenTimelock` left the repository together with the SCC contract in the W1 cut on
> 2026-12-04. Their testnet deployments are still on-chain, and the roles they granted stay live
> until the operator revokes them at the end of the campaign
> ([`docs/05_04 §11`](docs/05_04_Ethereum_L1_State_Anchor.md), standing-powers registry). No anchor is
> deployed on mainnet yet: the anchor's deploy script leaves it with a keyless admin
> ([`docs/05_04`](docs/05_04_Ethereum_L1_State_Anchor.md) §10), while the testnet anchors deployed
> so far still carry the old wiring (Timelock as admin) — the one the backend points at is
> replaced by a new testnet anchor at the next bring-up. The former governance page (`docs/05_06`) was
> dissolved on 2026-12-16; its one live section — the refutation of algorithmic token pricing —
> now lives in [`docs/05_05`](docs/05_05_Slashing_and_Risk_Policy.md) §7.

## Model — single maintainer (benevolent dictator)

Silken Net is currently led by its founder and sole maintainer, **Oleksii Lukin**
([@Alexey-Lukin](https://github.com/Alexey-Lukin)), who makes all final technical,
architectural and release decisions. This single-maintainer ("benevolent dictator")
model is appropriate for the project's current early stage; as a FLOSS project, anyone
is of course free to fork.

## How decisions are made

- **Day-to-day changes** land via the contribution process in
  [`CONTRIBUTING.md`](CONTRIBUTING.md): fork → topic branch → pull request → review.
- **Review & merge authority:** the maintainer reviews and merges pull requests; review
  ownership is recorded in [`.github/CODEOWNERS`](.github/CODEOWNERS), and `main` is
  protected by required CI status checks.
- **Architecture & specifications** are decided *documentation-first*: the canonical
  design lives in the SSOT docs (`docs/NN_NN_*.md`) and a change in behaviour is agreed
  in the docs before code is written (see
  [`docs/00_06`](docs/00_06_SSOT_Documentation_Standard.md)). Open work and decisions
  are tracked in [`docs/00_07`](docs/00_07_Action_Plan_Tracker.md).
- **Security decisions** follow [`SECURITY.md`](SECURITY.md).
- **Disputes** are resolved by the maintainer.

## Roles

| Role | Who | Responsibility |
|------|-----|----------------|
| Maintainer / Lead | Oleksii Lukin ([@Alexey-Lukin](https://github.com/Alexey-Lukin)) | Final decisions, code review, releases, security response |
| Contributors | anyone | Propose changes via pull requests (see `CONTRIBUTING.md`) |

## Continuity

Silken Net is a fully free/open-source project (AGPL-3.0-or-later code,
CERN-OHL-S-2.0 hardware, CC-BY-SA-4.0 docs). All source, history, issues, pull
requests and releases are public on GitHub, the documentation is mirrored to the
wiki, and the smart contracts/telemetry live on public chains. **Nothing required
to continue the project is held in a private silo.**

Consequently, if the sole maintainer dies, is incapacitated, or otherwise stops
supporting the project, it can continue with minimal interruption: any contributor
can fork the public repository and immediately create/close issues, accept proposed
changes, and cut releases (the release flow — release-please + standard GitHub
Releases — needs no private key), well within a week of confirmed loss of support.
The AGPL-3.0-or-later licence grants every legal right needed to do so; only the
`SilkenNet` trademark and the GitHub *account* are not transferable
by fork, and neither is required to continue the software.

As the project grows beyond a single maintainer, additional maintainers with
direct review/merge/release rights on **this** repository will be added (raising the
bus factor and removing the need to fork on loss of the original maintainer).

## Evolution

As the contributor base grows, the project intends to move toward **shared
maintainership** (multiple maintainers with review/merge rights). Any change to this
governance model is made by the current maintainer and recorded in this file's history.
