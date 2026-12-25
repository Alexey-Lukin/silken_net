// SPDX-License-Identifier: AGPL-3.0-or-later
#ifndef SILKEN_LORA_E5_RADIO_CONF_H
#define SILKEN_LORA_E5_RADIO_CONF_H
/*
 * radio_conf.h — [FW.70 ⚖️ founder 2026-11-29] конфігурація вендорного SubGHz-драйвера
 * (firmware/extern/subghz-phy) для bench-carrier LoRa-E5 mini. Народжена за контрактом
 * Conf/radio_conf_template.h цього submodule, а не копією з Projects/ ST (ліцензія —
 * docs/03_01 §12.5), і за гочею firmware #21: значення — не з шаблону.
 *
 * ⚠️ ЛИШЕ ДЛЯ ДНЯ ПЕРШОГО КАДРУ, НА ПЛАТУ «2 — ДРУГА» (RUNBOOK 2.1a). Єдиний споживач — таргет
 * soldier_lora_e5_radio: щопушу він дає число (розмір драйвера в нашому лінку) і ловить
 * посилання без дефініції. Факти модуля Wio-E5-LE, що в кошику, звірено ЗА СТОЛОМ
 * 2026-11-30 («ФАКТ-ЗА-СТОЛОМ» — тут і в хуках RBI_* у soldier_lora_e5.c; джерела й сила —
 * docs/03_01, пін-мапа mini, рядок «RF-тракт»); час старту TCXO лишився «ЗАГЛУШКА-ФАКТ».
 * Жоден не прийнятий стендом, тож доки LORA_E5_RADIO_FACTS_VERIFIED = 0, MX_SUBGHZ_Init
 * образу падає в Error_Handler до першого звернення до радіо: прошитий помилково, образ не
 * передасть. Пастку знімають лише на час збірки дня (рядок — RUNBOOK §0, «Образ дня першого
 * кадру»), у дереві вона стоїть, доки ці факти не прийме стенд radio-phy (00_07 FW.61):
 * старт TCXO, CLKDE після теплого сну, потужність на виході LP-плеча й струм живлення
 * (RUNBOOK §6, `[bench:radio-phy]`).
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
/* ФАКТ-ЗА-СТОЛОМ, найслабший: напруга живлення TCXO модуля — 1.7 В. Паспорт Wio-E5-LE її не
 * називає; він лише велить лишати PB0 (ніжка 28) плаваючим — так само, як паспорт LoRa-E5; що PB0
 * живить TCXO, кажуть BSP Seeed для LoRa-E5 mini і README Erlkoenig90/WioE5-Demo. 1.7 В — Zephyr
 * lora-e5.dtsi для LoRa-E5 (docs/protocols/hardware/rf_frontend_forks.md §2.2, [S10]) і обидва
 * відкриті проєкти під LE. TCXO, що не стартує за RF_WAKEUP_TIME, видно полем XoscStart у
 * SUBGRF_GetDeviceErrors(); драйвер помилок не читає й не чистить, тож хуки плати чистять їх перед
 * SetTcxoMode і знімають у RBI_Init, наприкінці SUBGRF_Init, — свідок lora_e5_radio_dev_errors
 * (soldier_lora_e5.c). Номіналу TCXO прохід не доводить. */
#define TCXO_CTRL_VOLTAGE       TCXO_CTRL_1_7V
/* Одиниця — мілісекунди (драйвер зсуває << 6 у кванти 15.625 мкс). Шаблон ST ставить
 * 1 мс — менше за старт TCXO (гоча firmware #21). ЗАГЛУШКА-ФАКТ: 5 мс — оцінка Zephyr
 * для модуля LoRa-E5 (firmware/common/lora_phy.h), на кремнії не зміряна. */
#define RF_WAKEUP_TIME          ( 5UL )
/* Діє лише коли RBI_IsDCDC() = 1 — так каже хук плати (ФАКТ-ЗА-СТОЛОМ, soldier_lora_e5.c); CLKDE
 * ставлять хуки — у RBI_Init і перед кожним RX/TX (чому двічі — коментар над помічником там само). */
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
