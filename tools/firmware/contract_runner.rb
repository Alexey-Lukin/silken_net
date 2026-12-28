# SPDX-License-Identifier: AGPL-3.0-or-later
# frozen_string_literal: true

# [FW.57 F4 · FW.66 S4] Isolated runner for the REAL firmware contract.
#
# Loads ONLY the device sources (no Rails, no Bundler — the contract is dependency-free) and runs
# them as a subprocess, so spec/services/silken_net/growth_points_spec.rb compares the REAL contract's
# status byte to the backend mirror DIRECTLY — instead of against a hand-copied re-implementation
# that can silently drift while both "parity" sides still agree.
#
# Protocol: {"ccm_cases":["<14 plaintext bytes, hex>", ...]} on stdin → [status_byte, ...] on stdout.

require "json"
require_relative "../../firmware/bio_contracts/metabolic_core"
require_relative "../../firmware/bio_contracts/ccm_contract"

$stdout.write(JSON.generate(JSON.parse($stdin.read).fetch("ccm_cases").map { |hex| ccm_state([ hex ].pack("H*")) }))
