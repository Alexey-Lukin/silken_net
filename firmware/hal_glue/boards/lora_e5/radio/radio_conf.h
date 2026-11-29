// SPDX-License-Identifier: AGPL-3.0-or-later
#ifndef SILKEN_LORA_E5_RADIO_CONF_H
#define SILKEN_LORA_E5_RADIO_CONF_H
/*
 * radio_conf.h — [FW.70 ⚖️ founder 2026-11-29] конфігурація вендорного SubGHz-драйвера
 * (firmware/extern/subghz-phy) для bench-carrier LoRa-E5 mini. Народжена за контрактом
 * Conf/radio_conf_template.h цього submodule, а не копією з Projects/ ST (ліцензія —
 * docs/03_01 §12.5), і за гочею firmware #21: значення — не з шаблону.
 *
 * ⚠️ ОБРАЗ-ДОКАЗ ЛІНКУ, НЕ ДЛЯ ПРОШИВКИ. Його єдиний споживач — таргет
 * soldier_lora_e5_radio: він дає число (розмір драйвера в нашому лінку) і ловить
 * посилання без дефініції. Факти модуля нижче позначені «ЗАГЛУШКА-ФАКТ» — для варіанта
 * LE, що в кошику, вони не звірені ні паспортом, ні стендом. Доки
 * LORA_E5_RADIO_FACTS_VERIFIED = 0, MX_SUBGHZ_Init образу падає в Error_Handler до
 * першого звернення до радіо (soldier_lora_e5.c): прошитий помилково, образ не передасть.
 * Плата вузла має власну ногу й власні значення — 00_07 FW.46.
 */
#include <string.h>
#include "stm32wlxx_hal.h"
#include "mw_log_conf.h"
#include "radio_board_if.h"

/* Без #ifndef навмисно: пастку знімає правка ЦЬОГО файла поруч із заглушками, а не -D у збірці. */
#define LORA_E5_RADIO_FACTS_VERIFIED 0

extern SUBGHZ_HandleTypeDef hsubghz;
void Silken_Radio_Subghz_Init(void);
void Silken_Radio_Delay_Ms(uint32_t ms);

#define XTAL_FREQ               ( 32000000UL )
/* ЗАГЛУШКА-ФАКТ: напруга живлення TCXO модуля. 1.7 В — те, що несуть робочі BSP для
 * LoRa-E5 (docs/protocols/hardware/rf_frontend_forks.md §2.2); для LE не звірено. */
#define TCXO_CTRL_VOLTAGE       TCXO_CTRL_1_7V
/* Одиниця — мілісекунди (драйвер зсуває << 6 у кванти 15.625 мкс). Шаблон ST ставить
 * 1 мс — менше за старт TCXO (гоча firmware #21). ЗАГЛУШКА-ФАКТ: 5 мс — оцінка Zephyr
 * для модуля LoRa-E5 (firmware/common/lora_phy.h), на кремнії не зміряна. */
#define RF_WAKEUP_TIME          ( 5UL )
/* Діє лише коли RBI_IsDCDC() = 1; сьогодні хук плати каже 0 (ЗАГЛУШКА-ФАКТ там само). */
#define DCDC_ENABLE             ( 1UL )

#define CRITICAL_SECTION_BEGIN( )                     \
    uint32_t primask_bit = __get_PRIMASK( );          \
    __disable_irq( )
#define CRITICAL_SECTION_END( ) __set_PRIMASK( primask_bit )

#define RADIO_INIT                          Silken_Radio_Subghz_Init
/* НЕ HAL_Delay: PVD-колбек кличе Radio.Sleep() з переривання, де SysTick не витісняє,
 * і HAL_Delay не повернувся б (гоча firmware #21 ⊕). */
#define RADIO_DELAY_MS                      Silken_Radio_Delay_Ms
#define RADIO_MEMSET8( dest, value, size )  memset( ( dest ), ( value ), ( size ) )
#define RADIO_MEMCPY8( dest, src, size )    memcpy( ( dest ), ( src ), ( size ) )

/* Вендорні дефолти обох — 1 (radio.c). Вузол ні Sigfox, ні узагальненої конфігурації не кличе:
 * без них образ менший, і число лінку — ціна того, що вузлу справді потрібне. */
#define RADIO_SIGFOX_ENABLE         0
#define RADIO_GENERIC_CONFIG_ENABLE 0

#define DBG_GPIO_RADIO_RX( set_rst )
#define DBG_GPIO_RADIO_TX( set_rst )

#endif /* SILKEN_LORA_E5_RADIO_CONF_H */
