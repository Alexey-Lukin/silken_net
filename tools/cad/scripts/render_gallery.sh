#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# Build the committed presentation gallery (docs/images/cad/) — deterministic, re-runnable.
#
#   CEM-native drawings → SVG (vector; GitHub renders them inline from the blob).
#   ⛔ `wiki:sync` does NOT carry these, and this header said it did until 2026-09-11 — a fabricated
#   mechanism, measured: `lib/tasks/wiki.rake` copies an image only where a canon doc EMBEDS it as
#   `![…](…)`, and no canon doc embeds docs/images/cad. Want them on the wiki: embed one first.
#   PicoGK native 3D renders → TGA → PNG (presentation-sized; GitHub raster)
#
# The SSOT stays cem/*.json + the .cs generators — these are PUBLISHED snapshots for fundraising /
# README / wiki, not source of truth (regenerate any time). STL stays gitignored (too big).
#
# Render is viewer-window-gated (PicoGK opens a GL window + screenshots it): macOS desktop OK; a
# headless/CI box needs a display (xvfb) or the f3d fallback on the STL.
#
# Usage:  tools/cad/scripts/render_gallery.sh
set -euo pipefail
export PATH="$HOME/.dotnet:$PATH"
cd "$(dirname "$0")/.."                                  # → tools/cad
GAL="../../docs/images/cad"; mkdir -p "$GAL"
run() { dotnet run --project src/SilkenCad -- "$@" >/dev/null; }

# Stamp the provenance the drawing itself asks for. Without this the script — which is the PRESCRIBED
# way to republish the gallery — guarantees every published sheet carries `UNTRACKED (set CAD_REV=…)`,
# i.e. the one artefact an outsider reads is the one with no revision on it. `--dirty` is not decoration:
# a gallery built from an uncommitted tree must say so rather than name a commit it does not match.
export CAD_REV="${CAD_REV:-$(git rev-parse --short HEAD 2>/dev/null || echo UNTRACKED)$(git diff --quiet 2>/dev/null || echo -dirty)}"

echo "▸ drawings (SVG)…"
for c in ti_coin cathode_flange zone2_sleeve; do
  run draw "cem/$c.json"
  cp "out/$c.drawing.svg" "$GAL/$c.drawing.svg"
done
# mechanical_lock.zone1/.zone3.json carry an UNDERSCORE `name`
# (mechanical_lock_zone1), so the output-artefact stem (out/<name>.*) does not equal
# the manifest filename stem — unlike the loop above.
for c in mechanical_lock.zone1 mechanical_lock.zone3; do
  run draw "cem/$c.json"
done
cp out/mechanical_lock_zone1.drawing.svg "$GAL/mechanical_lock_zone1.drawing.svg"
cp out/mechanical_lock_zone3.drawing.svg "$GAL/mechanical_lock_zone3.drawing.svg"

# ⚠️ The renders are NOT byte-deterministic (a viewer screenshot), so this step churns PNGs even when no
# geometry moved. The drawings above are pure string/entity build and ARE deterministic. If you only
# changed `Drawing.cs` or a CEM's notes, run just the drawings loop and `git checkout` any PNG noise —
# committing a re-render that means nothing costs review attention on the one diff that does mean something.
echo "▸ 3D renders (PicoGK → TGA)…"
RENDERS="ti_coin cathode_flange anchor_assembly"
for c in $RENDERS; do
  run render "cem/$c.json"
done

echo "▸ TGA → PNG (presentation-sized 1600px)…"
# Only what THIS run rendered: `out/` also collects private frames (`section`, a radome render), and a glob here published them.
for c in $RENDERS; do
  sips -s format png -Z 1600 "out/$c.tga" --out "$GAL/$c.png" >/dev/null    # macOS; CI: magick convert
done

echo "▸ gallery → docs/images/cad/"
ls -la "$GAL"
