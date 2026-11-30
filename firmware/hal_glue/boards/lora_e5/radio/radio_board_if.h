// SPDX-License-Identifier: AGPL-3.0-or-later
#ifndef SILKEN_LORA_E5_RADIO_BOARD_IF_H
#define SILKEN_LORA_E5_RADIO_BOARD_IF_H
/*
 * radio_board_if.h — [FW.70 ⚖️ founder 2026-11-29] хуки плати, які кличе вендорний
 * radio_driver.c. Імена й значення — контракт самого драйвера (звірено grep'ом по його
 * викликах), не копія ST-файла. Тіла — у soldier_lora_e5.c під SILKEN_REAL_RADIO; факти
 * модуля Wio-E5-LE в них звірені за столом, стендом — ні (образ-доказ лінку — шапка
 * radio_conf.h).
 */
#include <stdint.h>

typedef enum {
    RBI_SWITCH_OFF    = 0,
    RBI_SWITCH_RX     = 1,
    RBI_SWITCH_RFO_LP = 2,
    RBI_SWITCH_RFO_HP = 3,
} RBI_Switch_TypeDef;

typedef enum {
    RBI_RFO_LP_MAXPOWER = 0,
    RBI_RFO_HP_MAXPOWER = 1,
} RBI_RFOMaxPowerConfig_TypeDef;

#define RBI_CONF_RFO_LP_HP 0
#define RBI_CONF_RFO_LP    1
#define RBI_CONF_RFO_HP    2

int32_t RBI_Init( void );
int32_t RBI_ConfigRFSwitch( RBI_Switch_TypeDef config );
int32_t RBI_GetTxConfig( void );
int32_t RBI_IsTCXO( void );
int32_t RBI_IsDCDC( void );
int32_t RBI_GetRFOMaxPowerConfig( RBI_RFOMaxPowerConfig_TypeDef config );

#endif /* SILKEN_LORA_E5_RADIO_BOARD_IF_H */
