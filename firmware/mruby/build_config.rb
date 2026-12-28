# SPDX-License-Identifier: AGPL-3.0-or-later
# firmware/mruby/build_config.rb — [FW.46] SilkenNet mruby build configuration.
#
# Builds:
#   `rake`                    → HOST (full `default` box) → bin/mrbc for codegen.
#   `SILKEN_MIN_HOST=1 rake`  → HOST with the MINIMAL gembox → libmruby.a for the
#                               C bytecode-VM harness (firmware/test/test_bytecode_vm.c).
#   `SILKEN_ARM_BUILD=1 rake` → arm-none-eabi (Cortex-M4F) MINIMAL libmruby.a —
#                               the firmware VM; footprint via arm-none-eabi-size.
#
# CRITICAL INVARIANTS (mruby 4.0.0 — verified against doc/mruby4.0.md + source):
#
#  • [FW.19 / FW.7] mrb_float MUST stay 64-bit double. NEVER define
#    MRB_USE_FLOAT32 (the flag is `MRB_USE_FLOAT32` in mruby ≥3.0 — the old
#    `MRB_USE_FLOAT` name is dead). Today's growth points survive
#    float32 on every input, but an OTA contract may bring a formula that does not,
#    and OTA never replaces the VM (docs/03_04 §7.3, 00_07 FW.19). The Float chain of
#    firmware/sim/parity_core.h is what turns red. Default (flag unset) → double. ✓
#
#  • NEVER enable MRB_WORD_BOXING / MRB_NAN_BOXING on the 32-bit MCU. On 32-bit
#    a word can't hold a 64-bit double, so word boxing has NO inline float — every
#    double would be heap-allocated (RFloat) → GC thrash on the ~KB heap.
#    ⚠ mruby 4.0 DEFAULTS to MRB_WORD_BOXING (mrbconf.h) — NOT no-boxing as this
#    file claimed until 2026-06-11. On a 64-bit host word boxing still inlines
#    doubles (looks clean!), on ARM32 it cost ~20 KB of transient RFloats per
#    call of the former Lorenz contract — caught live by the FW.55 QEMU fit-gate. The pin
#    below is therefore EXPLICIT: MRB_NO_BOXING → doubles inline on both widths.
#    (mruby 4.0.0 also moved method tables to .rodata + fixed several 32-bit
#     NO_BOXING bugs — strictly better than 3.x for this target.)

# Minimal on-device gem set. The mruby CORE already provides everything
# ccm_contract.rb needs: Float/Integer arithmetic, round (src/numeric.c),
# String#getbyte. The ONLY extra is Comparable#clamp (mruby-compar-ext) — kept for
# future OTA contracts, which cannot bring a gem with them. NO stdio / IO / stdlib /
# math — the stock `default-no-stdio` box is ~254 KB .text, OVER the 256 KB
# STM32WLE5JC Flash; this set is a fraction.
SILKEN_MIN_GEMS = lambda do |conf|
  conf.cc.defines << 'MRB_NO_STDIO'      # STM32 has no filesystem
  # [FW.55] mruby's own MCU profile: heap pages 256 objects (default 1024 ≈
  # tens of KB per page — the QEMU fit-gate caught mrb_open NOT fitting the
  # 64 KB WLE5 SRAM), no method cache, small khash. Math/ABI untouched —
  # parity dump stays byte-exact (gate re-proves on every CI run).
  conf.cc.defines << 'MRB_CONSTRAINED_BASELINE_PROFILE'
  # [FW.19/FW.55] EXPLICIT no-boxing pin (4.0 default = WORD_BOXING — see ⚠ above).
  conf.cc.defines << 'MRB_NO_BOXING'
  conf.gem core: 'mruby-compar-ext'      # Comparable#clamp — the only non-core need
  # [FW.19] No MRB_USE_FLOAT32 → mrb_float stays double.
end

# Host build (full default box) — produces bin/mrbc for tools/firmware/gen_bytecode.sh.
MRuby::Build.new do |conf|
  conf.toolchain
  conf.gembox 'default'
end

# Host build with the MINIMAL gembox — proves the minimal set actually RUNS the
# committed bytecode on the host (the real device VM path: mrb_load_irep).
if ENV['SILKEN_MIN_HOST'] == '1'
  MRuby::Build.new('host-min') do |conf|
    conf.toolchain
    SILKEN_MIN_GEMS.call(conf)
  end
end

# ARM cross with the MINIMAL gembox — the firmware VM; footprint via size.
if ENV['SILKEN_ARM_BUILD'] == '1'
  MRuby::CrossBuild.new('arm-none-eabi') do |conf|
    conf.toolchain :gcc

    prefix = ENV['ARM_PREFIX'] || 'arm-none-eabi-'
    conf.cc.command       = "#{prefix}gcc"
    conf.cxx.command      = "#{prefix}g++"
    conf.linker.command   = "#{prefix}gcc"
    conf.archiver.command = "#{prefix}ar"

    # WLE5 БЕЗ FPU (сімейство STM32WL) → soft-float: увесь float — __aeabi_*.
    cpu   = %w[-mcpu=cortex-m4 -mfloat-abi=soft -mthumb]
    flags = cpu + %w[-Os -ffunction-sections -fdata-sections]
    conf.cc.flags  = [ flags ]
    conf.cxx.flags = [ flags ]

    SILKEN_MIN_GEMS.call(conf)
  end
end
