#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# 00_flash.sh — [bench] прошивка .elf/.bin через STM32_Programmer_CLI.
# Той самий бінарник, що у SEC.3 pipeline (шим-інтеграція довела оркестрацію,
# не семантику CLI; тут — фізичний SWD). Без --execute лише друкує план
# (узгоджено з dry-run-філософією factory:flash).
#
#   firmware/scripts/bench/00_flash.sh --elf build/soldier.elf [--execute]
#   firmware/scripts/bench/00_flash.sh --bin fw.bin --addr 0x08000000 --execute
set -euo pipefail

CLI="${STM32_PROGRAMMER_CLI:-STM32_Programmer_CLI}"
ELF=""; BIN=""; ADDR="0x08000000"; EXECUTE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --elf)     ELF="$2"; shift 2;;
    --bin)     BIN="$2"; shift 2;;
    --addr)    ADDR="$2"; shift 2;;
    --execute) EXECUTE=1; shift;;
    *) echo "невідомий аргумент: $1"; exit 2;;
  esac
done

[ -n "$ELF$BIN" ] || { echo "потрібен --elf або --bin"; exit 2; }

# Кожен виклик CLI — окремий процес, тож `-c` несе КОЖЕН рядок: з'єднання
# між процесами не живе, а «disconnect» окремим рядком не існує.
CONNECT="-c port=SWD mode=UR"
# Станція з кількома ST-LINK: без `sn=` кожен рядок бере зонд index 0 заново (UM2237) —
# той самий STLINK_SN, що й конвеєр (FactoryFlashing::CommandBuilder.connect); лише
# алфанумерика, бо рядок іде в eval.
if [ -n "${STLINK_SN:-}" ]; then
  [[ "$STLINK_SN" =~ ^[0-9A-Za-z]{1,64}$ ]] || { echo "STLINK_SN: лише алфанумерика"; exit 2; }
  CONNECT="$CONNECT sn=$STLINK_SN"
fi
# STLINK-V3 без `freq=` бере SWD 8000 кГц (`STM32_Programmer_CLI -h`); з'єднання падає на
# довгих дротах — нижча частота, напр. SWD_FREQ_KHZ=1000 (не виміряно; RUNBOOK §6, «День плати mini», (2)).
if [ -n "${SWD_FREQ_KHZ:-}" ]; then
  [[ "$SWD_FREQ_KHZ" =~ ^[1-9][0-9]{0,4}$ ]] || { echo "SWD_FREQ_KHZ: додатне число кГц"; exit 2; }
  CONNECT="$CONNECT freq=$SWD_FREQ_KHZ"
fi

cmds=()
if [ -n "$ELF" ]; then
  cmds+=("$CLI $CONNECT -w \"$ELF\" -v")
else
  cmds+=("$CLI $CONNECT -w \"$BIN\" $ADDR -v")
fi

if [ "$EXECUTE" != "1" ]; then
  echo "— план (без --execute нічого не виконується) —"
  printf '[plan] %s\n' "${cmds[@]}"
  exit 0
fi

command -v "$CLI" >/dev/null 2>&1 || { echo "❌ $CLI відсутній у PATH"; exit 1; }
for c in "${cmds[@]}"; do
  echo "▶ $c"
  eval "$c"
done
echo "✅ flash + verify завершено — тепер RST на платі: прошивка її не запускає (крок просить зняти все живлення — RST його не замінить)"
