#!/usr/bin/env bash
# SPDX-License-Identifier: AGPL-3.0-or-later
# 01_option_bytes.sh — [bench] option bytes чеклист SEC.15 + SEC.2.
#
#   IWDG_SW=1   (IWDG software-керований — наш MX_IWDG_Init)
#   IWDG_STOP=0 (SEC.15: ЗАМОРОЗИТИ пса у STOP2 — інакше reset кожні ~26-32 с
#                сну → втрата SRAM/mruby/ota_buffer щоциклу)
#   IWDG_STDBY=0 (узгоджено зі STOP2-політикою)
#   RDP         (SEC.2: R&D = 1; Level 2 — НЕЗВОРОТНІЙ, лише свідомо --rdp 2)
#               --rdp бере НОМЕР рівня, а CLI — СИРИЙ байт поля (UM2237: «-ob
#               OptByte=<value>»), тож 0/1/2 → 0xAA/0xBB/0xCC (OB_RDP_LEVEL_* у
#               stm32wlxx_hal_flash.h; будь-який інший байт кремній читає як L1).
#               0/1 — дзеркало FactoryFlashing::CommandBuilder::RDP_OPTION_BYTE; байт L2
#               живе лише тут: конвеєр L2 не палить (SEC.2, ⚖️ founder 2026-09-28) —
#               це крок 7 процедури 03_05 §3.6, після self-test і WRP.
#
#   firmware/scripts/bench/01_option_bytes.sh [--rdp 0|1|2] [--execute]
set -euo pipefail

CLI="${STM32_PROGRAMMER_CLI:-STM32_Programmer_CLI}"
RDP=""; EXECUTE=0

while [ $# -gt 0 ]; do
  case "$1" in
    --rdp)     RDP="$2"; shift 2;;
    --execute) EXECUTE=1; shift;;
    *) echo "невідомий аргумент: $1"; exit 2;;
  esac
done

case "$RDP" in
  "") RDP_BYTE="";;
  0)  RDP_BYTE="0xAA"; echo "⚠️  L1 → L0 = регресія з масовим стиранням Flash (ключі теж).";;
  1)  RDP_BYTE="0xBB";;
  2)  RDP_BYTE="0xCC";;
  *)  echo "--rdp: 0 | 1 | 2 (номер рівня), отримано: $RDP"; exit 2;;
esac

if [ "$RDP" = "2" ]; then
  echo "⚠️  RDP Level 2 НЕЗВОРОТНІЙ (SEC.2 rollout: R&D→Pilot→Mass; спершу жертовний чип)."
  echo "    На bench-дні L2 НЕ потрібен. Продакшн-шлях — процедура 03_05 §3.6 (чекліст, WRP → [BOOT_LOCK] → L2),"
  echo "    а цей скрипт її не виконує: WRP не ставить і чекліста не перевіряє (00_07 SEC.2)."
  echo "    Підтвердження: набери RDP2 і Enter."
  read -r confirm
  [ "$confirm" = "RDP2" ] || { echo "скасовано"; exit 1; }
fi

# Кожен виклик CLI — окремий процес, тож `-c` несе КОЖЕН рядок (дзеркало —
# FactoryFlashing::CommandBuilder::CONNECT).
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
cmds+=("$CLI $CONNECT -ob IWDG_SW=1 IWDG_STOP=0 IWDG_STDBY=0")
[ -n "$RDP_BYTE" ] && cmds+=("$CLI $CONNECT -ob RDP=$RDP_BYTE")
# Після L2 SWD мертвий назавжди — дамп option bytes уже нічим прочитати.
[ "$RDP" != "2" ] && cmds+=("$CLI $CONNECT -ob displ")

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
echo "✅ option bytes застосовано — дамп '-ob displ' вище = артефакт у bench_artifacts/"
