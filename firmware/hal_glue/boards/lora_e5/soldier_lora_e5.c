// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * soldier_lora_e5.c — [FW.46 ⚖️ делеговано 2026-10-06] образ Солдата для bench-carrier
 * LoRa-E5 mini (STM32WLE5JC). Рукописний, а не bench-.ioc: армінг WUT мусить стати
 * закоміченою ревʼюйованою функцією (SEC.15), а регенерований .ioc її не дає за
 * побудовою. Підстава, ціна й найслабша ланка присуду — docs/03_01 §12.4; пін-мапа
 * mini — docs/03_01, «Пін-мапа LoRa-E5 mini».
 *
 * Як hal_check-обгортка, цей TU включає soldier/main.c ДОСЛІВНО й докладає тіла
 * MX_*-ініцій у той самий TU (у main.c вони static). Але тут тіла справжні: кожна
 * периферія, якої цикл торкається до першого сну, налаштована, бо заглушка, що лишає
 * хендл порожнім, перетворила б читання POST через SWD на перегони з петлею скидів.
 * Перший зріз — самотест CCM/sym на кремнії (збірка з CCM_SELFTEST, RUNBOOK 2.1–2.2).
 * ⊕ [FW.70 ⚖️ 2026-11-26] Цей TU лінкує кілька образів — набір дефайнів у firmware/CMakeLists.txt:
 * логер пілота soldier_lora_e5 (без бенч-POST-ів), образ-самотест soldier_lora_e5_selftest
 * (CCM_SELFTEST · BME280_SELFTEST, без логера) і доказ лінку гейтованих гілок soldier_lora_e5_gated.
 * ⊕ [FW.70 ⚖️ 2026-11-29] Четвертий — soldier_lora_e5_radio: образ дня першого кадру зі справжнім SubGHz-драйвером
 * (гілка SILKEN_REAL_RADIO нижче, конфігурація — radio/radio_conf.h), RUNBOOK 2.1a. ⛔ Лише на плату «2 — друга». На
 * кремнії не бігло.
 * ⊕ [FW.70 ⚖️ 2026-12-23] Пʼятий — soldier_lora_e5_cycle: логер із власним циклом на таймері
 * пробудження (FW70_LOGGER_CYCLE_ENABLED). На кремнії не бігло — приймає його RUNBOOK §6, крок (8).
 * ⊕ [FW.49 · FW.70, 2026-12-24] Шостий — soldier_lora_e5_cycle_lse: той самий логер, а RTC — від кварцу
 * модуля (FW70_LOGGER_LSE_ENABLED), із відступом на LSI. На кремнії не бігло — RUNBOOK 4.1–4.3.
 * ⊕ [FW.70 · ARCH.28, 2026-12-24] Сьомий — soldier_lora_e5_torn: стенд обривів запису Flash (common/torn_bench.h),
 * RUNBOOK §6, крок (6). ⛔ Не на плату дерева. На кремнії не бігло.
 *
 * Межі першого зрізу — свідомі, не дефекти:
 *  · такт — MSI 48 МГц без LSE: клок-дерево вузла з LSE — board-freeze, а армінг WUT —
 *    функція SEC.15, не ця нога;
 *  · RTC — на LSI: календар і backup-регістри DR живуть, точність LSI — відсотки, для
 *    POST байдуже. ⚠️ Джерело RTC живе в backup-домені: перший образ із LSE на тій самій
 *    платі змінить його, і HAL при цьому скидає домен разом із DR0..DR19 (шостий образ робить це сам — руки
 *    rtc_source.h нижче);
 *  · WUT не армиться (крім пʼятого й шостого образів): після POST цикл засинає в STOP2 без джерела пробудження, і IWDG
 *    (≈ 32 с) перезапускає плату, якщо option byte IWDG_STOP його не заморозив
 *    (RUNBOOK 1.2). Результат POST переживає скид лише з option-бітом SRAM_RST = 1
 *    (RUNBOOK 1.2) — його читають SWD-ом у режимі під скидом, до startup (RUNBOOK 2.1);
 *  · радіо — заглушка: radio.c без radio_conf.h не компілюється (board-freeze), а зрізам
 *    без радіо воно не потрібне. Send віддає OK, решта нічого не робить (у четвертому образі —
 *    справжній драйвер, але з пасткою до першого звернення: факти модуля звірені лише за столом);
 *  · GPIO не налаштовано: цикл до сну пінів не торкається — окрім BME280: ключ на PB10 і
 *    I2C2 (HW.32, нижче) для CCM-кадру, бенч-POST BME280_SELFTEST (RUNBOOK 2.2б) і логера; і ще
 *    два споживачі логера (FW.70, нижче): консоль USART2 на PA2/PA3 лише у вікні на старті (в образах із
 *    власним циклом далі на PA2 блимає вогник) та датчик дендрометра — ключ збудження PA0 і входи
 *    АЦП PB3/PB4 (образ-самотест логера не несе);
 *    у четвертому образі — ще RF-перемикач модуля на PA4/PA5 (хуки RBI_* нижче).
 *
 * ⊕ [FW.70 ⚖️ 2026-11-25] Образ — носій логера П3: журнал на сторінках 104-121 (тому FLASH
 * лінкер-карти кінчається перед сторінкою 104), консоль UART на старті, MPU-розкладка
 * логера (діє, коли MPU увімкнено — SEC.21; прошивані образи сьогодні без MPU), драйвер датчика
 * дендрометра з виміром у консолі (M). Цикл запису на період WUT — за гейтом, пʼятий і шостий образи вище.
 */
/* [HW.32] Ключ живлення BME280 на стенді — PB10 (D10, J1-11): вільний на mini, суто цифровий
 * і не JTAG-пін, тож після скиду це вхід без підтяжки, і pull-down 1 МΩ макетки тримає ключ
 * вимкненим (гоча firmware #16 (d); ⚖️ делеговано — 00_07 HW.32). Мусить стояти ДО main.c. */
#define BME280_PWR_GPIO_Port GPIOB
#define BME280_PWR_Pin       GPIO_PIN_10
/* [FW.70] Датчик дендрометра пілота (клас KTR-10, common/pot_dendro.h). Збудження — PA0 (D0, J1-17):
 * не JTAG, тож після скиду пін високоімпедансний і доріжка не живиться до першого виміру (гоча
 * firmware #16 (d)). Повзунок — PB3 (A3, J1-20) = ADC_IN2, верх доріжки — PB4 (A4, J1-21) = ADC_IN3:
 * канали — пін-бюджет docs/03_01 (DS13105, ряд «АЦП-входи»; той самий кристал, тож і в JC), а
 * pinctrl STM32WLE5JC у Zephyr hal_stm32 каже те саме; PA0 і PA9 в АЦП не заведені. PB3/PB4 — JTAG-піни:
 * після скиду PB4 підтягнуто вгору, PB3 — без підтяжки (RM0461 §8.3.1), тож до MX_Pot_Init, мілісекунди
 * старту, підтяжка PB4 живить доріжку — струм, не вимір. Обидва входи мусять стояти на одному порту: проба
 * обриву (Pot_Hal_Open) читає їх одним IDR.
 * Мусить стояти ДО main.c. */
#define POT_EXC_GPIO_Port     GPIOA
#define POT_EXC_Pin           GPIO_PIN_0
#define POT_ADC_GPIO_Port     GPIOB
#define POT_ADC_Pins          (GPIO_PIN_3 | GPIO_PIN_4)
#define POT_WIPER_ADC_CHANNEL ADC_CHANNEL_2
#define POT_EXC_ADC_CHANNEL   ADC_CHANNEL_3
/* [FW.70 ⚖️ 2026-12-31] Вогник логера — у вилці порту зчитування, анодом на TX консолі: PA2 через 1 кОм коробки, катод —
 * GND. Консоль живе лише у вікні на старті (там її спокій світить суцільно), далі ніжка вільна. Мусить стояти ДО main.c. */
#define LOGGER_LED_GPIO_Port  GPIOA
#define LOGGER_LED_Pin        GPIO_PIN_2
#include "../../../soldier/main.c"
#include <errno.h>
#ifdef SILKEN_REAL_RADIO
#include "radio_conf.h"   /* справжній драйвер — hal_glue/boards/lora_e5/radio/ */
#endif

/* ── Такт ────────────────────────────────────────────────────────────────── */
void SystemClock_Config(void)
{
    RCC_OscInitTypeDef osc = {0};
    RCC_ClkInitTypeDef clk = {0};

    // 48 МГц — Range 1 і два такти очікування Flash (RM0461).
    if (HAL_PWREx_ControlVoltageScaling(PWR_REGULATOR_VOLTAGE_SCALE1) != HAL_OK) Error_Handler();

    osc.OscillatorType      = RCC_OSCILLATORTYPE_MSI | RCC_OSCILLATORTYPE_LSI;
    osc.MSIState            = RCC_MSI_ON;
    osc.MSICalibrationValue = RCC_MSICALIBRATION_DEFAULT;
    osc.MSIClockRange       = RCC_MSIRANGE_11;   // 48 МГц — референсне клок-дерево CubeWL
    osc.LSIState            = RCC_LSI_ON;        // RTC (нижче) і IWDG
    osc.LSIDiv              = RCC_LSI_DIV1;
    osc.PLL.PLLState        = RCC_PLL_NONE;
    if (HAL_RCC_OscConfig(&osc) != HAL_OK) Error_Handler();

    clk.ClockType      = RCC_CLOCKTYPE_HCLK3 | RCC_CLOCKTYPE_HCLK | RCC_CLOCKTYPE_SYSCLK |
                         RCC_CLOCKTYPE_PCLK1 | RCC_CLOCKTYPE_PCLK2;
    clk.SYSCLKSource   = RCC_SYSCLKSOURCE_MSI;
    clk.AHBCLKDivider  = RCC_SYSCLK_DIV1;
    clk.APB1CLKDivider = RCC_HCLK_DIV1;
    clk.APB2CLKDivider = RCC_HCLK_DIV1;
    clk.AHBCLK3Divider = RCC_SYSCLK_DIV1;
    if (HAL_RCC_ClockConfig(&clk, FLASH_LATENCY_2) != HAL_OK) Error_Handler();
}

/* ── Периферія циклу ─────────────────────────────────────────────────────── */
static void MX_GPIO_Init(void) { /* цикл до сну пінів не торкається */ }

static void MX_ADC_Init(void)
{
    hadc.Instance                   = ADC;
    hadc.Init.ClockPrescaler        = ADC_CLOCK_SYNC_PCLK_DIV4;   // 12 МГц, без ядерного такту
    hadc.Init.Resolution            = ADC_RESOLUTION_12B;
    hadc.Init.DataAlign             = ADC_DATAALIGN_RIGHT;
    hadc.Init.ScanConvMode          = ADC_SCAN_DISABLE;           // лише ранг 1 — Soldier_Adc_Read
    hadc.Init.EOCSelection          = ADC_EOC_SINGLE_CONV;
    hadc.Init.LowPowerAutoWait      = DISABLE;
    hadc.Init.LowPowerAutoPowerOff  = DISABLE;
    hadc.Init.ContinuousConvMode    = DISABLE;
    hadc.Init.NbrOfConversion       = 1;
    hadc.Init.DiscontinuousConvMode = DISABLE;
    hadc.Init.ExternalTrigConv      = ADC_SOFTWARE_START;
    hadc.Init.ExternalTrigConvEdge  = ADC_EXTERNALTRIGCONVEDGE_NONE;
    hadc.Init.DMAContinuousRequests = DISABLE;
    hadc.Init.Overrun               = ADC_OVR_DATA_OVERWRITTEN;
    // 160.5 такту на 12 МГц ≈ 13 мкс — із запасом понад мінімуми вибірки внутрішніх
    // каналів (датчик температури, VREFINT — DS13105).
    hadc.Init.SamplingTimeCommon1   = ADC_SAMPLETIME_160CYCLES_5;
    hadc.Init.SamplingTimeCommon2   = ADC_SAMPLETIME_160CYCLES_5;
    hadc.Init.OversamplingMode      = DISABLE;
    // Тригер — раз на цикл, тобто довше за tIdle паспорта: HAL вимагає тоді LOW.
    hadc.Init.TriggerFrequencyMode  = ADC_TRIGGER_FREQ_LOW;
    if (HAL_ADC_Init(&hadc) != HAL_OK) Error_Handler();
}

#if BME280_ALWAYS_ON
static int Sense_Sda(void *io) { (void)io; return HAL_GPIO_ReadPin(GPIOA, GPIO_PIN_15) == GPIO_PIN_SET; }
static void Sense_Scl(void *io, int level)
{
    (void)io;
    HAL_GPIO_WritePin(GPIOB, GPIO_PIN_15, level ? GPIO_PIN_SET : GPIO_PIN_RESET);
    HAL_Delay(1u);
}
#endif

/* [HW.32] I2C2 стенда (PB15 SCL · PA15 SDA, підтяжки R15/R16 на платі mini) і ключ BME280 у нулі:
 * рівень спершу, вихід потім, щоб сенсор ані миті не отримав живлення без запиту.
 * BME280_ALWAYS_ON: PB10 не чіпаємо, натомість звільняємо SDA, доки піни ще не віддано шині. */
static void MX_I2C_Sense_Init(void)
{
    GPIO_InitTypeDef g = {0};
    __HAL_RCC_GPIOB_CLK_ENABLE();
#if BME280_ALWAYS_ON
    if (hi2c_sense.Instance != NULL) __HAL_I2C_DISABLE(&hi2c_sense);   // спершу майстер відпускає лінії сам
    __HAL_RCC_GPIOA_CLK_ENABLE();
    HAL_GPIO_WritePin(GPIOB, GPIO_PIN_15, GPIO_PIN_SET);
    g.Pin   = GPIO_PIN_15;
    g.Mode  = GPIO_MODE_OUTPUT_OD;
    g.Pull  = GPIO_NOPULL;
    g.Speed = GPIO_SPEED_FREQ_LOW;
    HAL_GPIO_Init(GPIOB, &g);        // PB15 — SCL
    g.Mode  = GPIO_MODE_INPUT;
    HAL_GPIO_Init(GPIOA, &g);        // PA15 — SDA
    Bme280_Free_Sda(NULL, Sense_Sda, Sense_Scl);
    hi2c_sense.State = HAL_I2C_STATE_RESET;   // інакше HAL_I2C_Init не верне піни шині (MspInit)
#else
    HAL_GPIO_WritePin(BME280_PWR_GPIO_Port, BME280_PWR_Pin, GPIO_PIN_RESET);
    g.Pin   = BME280_PWR_Pin;
    g.Mode  = GPIO_MODE_OUTPUT_PP;
    g.Pull  = GPIO_NOPULL;           // pull-down 1 МΩ — на макетці (02_04 §3.4)
    g.Speed = GPIO_SPEED_FREQ_LOW;
    HAL_GPIO_Init(BME280_PWR_GPIO_Port, &g);
#endif

    hi2c_sense.Instance              = I2C2;
    // 100 кГц від PCLK1 48 МГц: PRESC 11 (крок 250 нс) · SCLL 19 → 5.0 мкс · SCLH 15 → 4.0 мкс ·
    // SDADEL 2 → 0.5 мкс · SCLDEL 4 → 1.25 мкс — мінімуми standard-mode I²C (tLOW ≥ 4.7 мкс,
    // tHIGH ≥ 4.0 мкс, tSU;DAT ≥ 0.25 мкс) виконано; поля — регістр I2C_TIMINGR (RM0461).
    hi2c_sense.Init.Timing           = 0xB0420F13u;
    hi2c_sense.Init.OwnAddress1      = 0;
    hi2c_sense.Init.AddressingMode   = I2C_ADDRESSINGMODE_7BIT;
    hi2c_sense.Init.DualAddressMode  = I2C_DUALADDRESS_DISABLE;
    hi2c_sense.Init.OwnAddress2      = 0;
    hi2c_sense.Init.OwnAddress2Masks = I2C_OA2_NOMASK;
    hi2c_sense.Init.GeneralCallMode  = I2C_GENERALCALL_DISABLE;
    hi2c_sense.Init.NoStretchMode    = I2C_NOSTRETCH_DISABLE;
    if (HAL_I2C_Init(&hi2c_sense) != HAL_OK) Error_Handler();
}

#if FW70_LOGGER_ENABLED
/* [FW.70] Консоль логера — USART2 на PA2 (TX2, J1-13) · PA3 (RX2, J1-14), 115200 8N1 — той самий
 * канал FT232BL, що в docs/03_01 («Канал 2»). Вікно — на старті (Logger_Boot, main.c). */
static int MX_Console_Uart_Init(void)
{
    huart_console.Instance                    = USART2;
    huart_console.Init.BaudRate               = 115200;
    huart_console.Init.WordLength             = UART_WORDLENGTH_8B;
    huart_console.Init.StopBits               = UART_STOPBITS_1;
    huart_console.Init.Parity                 = UART_PARITY_NONE;
    huart_console.Init.Mode                   = UART_MODE_TX_RX;
    huart_console.Init.HwFlowCtl              = UART_HWCONTROL_NONE;
    huart_console.Init.OverSampling           = UART_OVERSAMPLING_16;
    huart_console.Init.OneBitSampling         = UART_ONE_BIT_SAMPLE_ENABLE;
    huart_console.Init.ClockPrescaler         = UART_PRESCALER_DIV1;
    huart_console.AdvancedInit.AdvFeatureInit = UART_ADVFEATURE_NO_INIT;
    return HAL_UART_Init(&huart_console) == HAL_OK;
}

/* [FW.70] Датчик дендрометра (піни — блок POT_* угорі): ключ збудження в нулі (рівень спершу, вихід
 * потім — доріжка ані миті не живиться без запиту). Входи повзунка й верху доріжки — через
 * HAL_GPIO_DeInit, а не HAL_GPIO_Init в аналоговому режимі: Init у цьому режимі PUPDR не пише
 * (вендорний stm32wlxx_hal_gpio.c), тож скидова підтяжка PB4 лишилась би записаною. В аналоговому
 * режимі її вимикає залізо (RM0461 §8.3.12), але DeInit гасить PUPDR явно — без зайвого припущення. */
static void MX_Pot_Init(void)
{
    GPIO_InitTypeDef g = {0};
    __HAL_RCC_GPIOA_CLK_ENABLE();
    __HAL_RCC_GPIOB_CLK_ENABLE();
    HAL_GPIO_WritePin(POT_EXC_GPIO_Port, POT_EXC_Pin, GPIO_PIN_RESET);
    g.Pin   = POT_EXC_Pin;
    g.Mode  = GPIO_MODE_OUTPUT_PP;
    g.Pull  = GPIO_NOPULL;
    g.Speed = GPIO_SPEED_FREQ_LOW;
    HAL_GPIO_Init(POT_EXC_GPIO_Port, &g);
    HAL_GPIO_DeInit(POT_ADC_GPIO_Port, POT_ADC_Pins);
}
#endif

static void MX_IWDG_Init(void)
{
    hiwdg.Instance       = IWDG;
    hiwdg.Init.Prescaler = IWDG_PRESCALER_256;
    hiwdg.Init.Window    = IWDG_WINDOW_DISABLE;
    hiwdg.Init.Reload    = 4095;   // LSI 32 кГц / 256 × 4096 ≈ 32.8 с — найдовше вікно
    if (HAL_IWDG_Init(&hiwdg) != HAL_OK) Error_Handler();
}

static void MX_RNG_Init(void)
{
    hrng.Instance                 = RNG;
    hrng.Init.ClockErrorDetection = RNG_CED_ENABLE;
    if (HAL_RNG_Init(&hrng) != HAL_OK) Error_Handler();
}

#if FW70_LOGGER_LSE_ENABLED
/* [FW.49 · FW.70] Руки rtc_source.h: порядок і правила — там. Error_Handler — лише за мертвого LSI: журнал
 * мусить писати, хоч би що сталося з кварцом. */
static void Rtc_Wipe(void)   // гасить і сам LSE (RM0461 §6.1.3)
{
    __HAL_RCC_BACKUPRESET_FORCE();
    __HAL_RCC_BACKUPRESET_RELEASE();
    // Скид домену вмикає внутрішній тампер LSE (§31.6.1), і зупинка кварцу через нього стирає DR0..DR19 (ES0506
    // §2.6.4), а з ними SRAM2 (RM0461 Table 2), де в нас стек. Чи діє він без LSECSS, довідник не каже.
    (void)HAL_RTCEx_DeactivateInternalTamper(&hrtc, RTC_INT_TAMPER_3);
}

/* 1 — календар іде. HAL чекає такту RTC, лише доки рік у календарі 00, тож хід судимо самі: погашений RSF вертає
 * копія календаря, а її робить кожен такт RTC (§30.3.10). */
static uint8_t Rtc_Ticks(void)
{
    __HAL_RTC_WRITEPROTECTION_DISABLE(&hrtc);
    const uint8_t ticks = HAL_RTC_WaitForSynchro(&hrtc) == HAL_OK;
    __HAL_RTC_WRITEPROTECTION_ENABLE(&hrtc);
    return ticks;
}

/* RTC від `source`: 1 — календар іде. */
static uint8_t Rtc_Run(uint32_t source, uint32_t synch_prediv)
{
    // Не HAL_RCCEx_PeriphCLKConfig: міняючи джерело, він сам скидає домен, повертає LSEON і чекає LSERDY.
    __HAL_RCC_RTC_CONFIG(source);
    __HAL_RCC_RTC_ENABLE();
    hrtc.Init.SynchPrediv = synch_prediv;
    return HAL_RTC_Init(&hrtc) == HAL_OK && Rtc_Ticks();
}

static uint8_t Rtc_Run_Lse(void)
{
    // RTC, що вже йде від кварцу, HAL_RTC_Init не чіпає: за року 00 він входить в INIT на кожному старті, а той починає
    // секунду наново (§30.3.9), і зайві скиди виводили б живий кварц за ±200 ppm зчитувача. Стеля: дільника й формату
    // годин чужого домену на кварці теж не звіряємо — читати їх звідси не дає гейт SEC.42, — тож після чужого образу
    // перший старт — із POR (RUNBOOK 4.1).
    const uint8_t kept = READ_BIT(RCC->BDCR, RCC_BDCR_RTCSEL | RCC_BDCR_RTCEN) == (RCC_RTCCLKSOURCE_LSE | RCC_BDCR_RTCEN);
    // Привід — до LSEON, бо за LSEON = 1 його можна лише зменшити (§6.2.5), і найвищий: CL і ESR кварцу модуля
    // паспорт не дає (docs/03_01, пін-мапа mini), а запас коштує ≈ 0.4 мкА (DS13105 Table 60).
    __HAL_RCC_LSEDRIVE_CONFIG(RCC_LSEDRIVE_HIGH);
    __HAL_RCC_LSE_CONFIG(RCC_LSE_ON_RTC_ONLY);
    // Типовий старт — 2 с (там само), чекаємо до LSE_STARTUP_TIMEOUT; пес уже йде. Хід питаємо весь цей строк, а не
    // раз: після просідання живлення LSERDY може стояти, доки кварц лише розгойдується.
    const uint32_t t0 = HAL_GetTick();
    do {
        HAL_IWDG_Refresh(&hiwdg);
        if (__HAL_RCC_GET_FLAG(RCC_FLAG_LSERDY) &&
            (kept ? Rtc_Ticks() : Rtc_Run(RCC_RTCCLKSOURCE_LSE, 255u))) return 1u;   // 32 768 / 128 / 256 = 1 Гц
        HAL_Delay(10u);
    } while (HAL_GetTick() - t0 < LSE_STARTUP_TIMEOUT);
    return 0u;
}
static void Rtc_Mark_Lse_Dead(void) { HAL_RTCEx_BKUPWrite(&hrtc, RTC_BKP_DR17, SILKEN_RTC_LSE_DEAD_MAGIC); }
static void Rtc_Run_Lsi(void) { if (!Rtc_Run(RCC_RTCCLKSOURCE_LSI, 249u)) Error_Handler(); }
static const SilkenRtcOps rtc_ops = {
    .wipe = Rtc_Wipe, .run_lse = Rtc_Run_Lse, .mark_dead = Rtc_Mark_Lse_Dead, .run_lsi = Rtc_Run_Lsi };
#endif

static void MX_RTC_Init(void)
{
    hrtc.Instance            = RTC;
    hrtc.Init.HourFormat     = RTC_HOURFORMAT_24;
    hrtc.Init.AsynchPrediv   = 127;
    hrtc.Init.SynchPrediv    = 249;                     // LSI 32 кГц / 128 / 250 = 1 Гц
    hrtc.Init.OutPut         = RTC_OUTPUT_DISABLE;
    hrtc.Init.OutPutRemap    = RTC_OUTPUT_REMAP_NONE;
    hrtc.Init.OutPutPolarity = RTC_OUTPUT_POLARITY_HIGH;
    hrtc.Init.OutPutType     = RTC_OUTPUT_TYPE_OPENDRAIN;
    hrtc.Init.OutPutPullUp   = RTC_OUTPUT_PULLUP_NONE;
    hrtc.Init.BinMode        = RTC_BINARY_NONE;         // календар BCD — Wall_Seconds_Now
    hrtc.Init.BinMixBcdU     = RTC_BINARY_MIX_BCDU_0;
#if FW70_LOGGER_LSE_ENABLED
    HAL_PWR_EnableBkUpAccess();
    __HAL_RCC_RTCAPB_CLK_ENABLE();                      // ознаку в DR17 читаємо ще до вибору джерела
    // Домен чужого образу може вести від кварцу лише двійковий лічильник, без календаря (RM0461 §30.3.4), а RTC, що вже
    // йде від кварцу, старт не переставляє — тож такий для нас ще не кварц.
    Silken_Rtc_Start(__HAL_RTC_GET_BINARY_MODE(&hrtc) == RTC_BINARY_NONE ? Soldier_Rtc_Source() : SILKEN_RTC_LSI, &rtc_ops);
#else
    if (HAL_RTC_Init(&hrtc) != HAL_OK) Error_Handler();
#endif
}

#ifndef SILKEN_REAL_RADIO
/* Радіо — заглушка нижче. Після скиду MCU радіо тримає власний скид (RCC_CSR.RFRST = 1,
 * RM0461 Rev 11 §6.4.31; відпускає його лише HAL_SUBGHZ_Init), і цей образ його не
 * відпускає — тому логер на дереві не висить у STDBY_RC (гоча firmware #24). Хто
 * відпустить скид і заговорить із радіо, той мусить його й приспати. */
static void MX_SUBGHZ_Init(void) { }
#else
/* [FW.70 ⚖️ founder 2026-11-29] Образ дня першого кадру soldier_lora_e5_radio (RUNBOOK 2.1a): справжній SubGHz-драйвер
 * замість заглушки. Він передає на кожному старті, тож радіо будить лише на платі, яку до того готували: пастку фактів
 * знято на час її збірки (radio/radio_conf.h) і ключ кластера записано. Логер, прошитий ним помилково, KEYB не має — і
 * мовчить. Читання volatile, а не #if: інакше компілятор викинув би решту тіла, і лінк міряв би менше, ніж несе драйвер. */
static volatile const uint8_t lora_e5_radio_facts_verified = LORA_E5_RADIO_FACTS_VERIFIED;
static void MX_SUBGHZ_Init(void)
{
    if (!lora_e5_radio_facts_verified ||
        !Flash_Key_Present((const uint32_t *)FLASH_BCAST_KEY_ADDR, FLASH_BCAST_KEY_MAGIC, FLASH_BCAST_KEY_WORDS)) Error_Handler();
    hsubghz.Init.BaudratePrescaler = SUBGHZSPI_BAUDRATEPRESCALER_4;
    if (HAL_SUBGHZ_Init(&hsubghz) != HAL_OK) Error_Handler();
}
#endif

/* ── MSP: такти периферії, яких main.c не вмикає ─────────────────────────── */
// Вектор PVD і його NVIC тут СВІДОМО відсутні: обидва тримає main.c (FW.69).
void HAL_CRYP_MspInit(CRYP_HandleTypeDef *h)
{
    (void)h;
    __HAL_RCC_AES_CLK_ENABLE();   // MX_CRYP_Init (main.c) такту не вмикає
}

void HAL_ADC_MspInit(ADC_HandleTypeDef *h)
{
    (void)h;
    __HAL_RCC_ADC_CLK_ENABLE();
}

void HAL_I2C_MspInit(I2C_HandleTypeDef *h)
{
    GPIO_InitTypeDef g = {0};
    RCC_PeriphCLKInitTypeDef clk = {0};
    if (h->Instance != I2C2) return;
    clk.PeriphClockSelection = RCC_PERIPHCLK_I2C2;
    clk.I2c2ClockSelection   = RCC_I2C2CLKSOURCE_PCLK1;   // 48 МГц — під нього пораховано TIMINGR
    if (HAL_RCCEx_PeriphCLKConfig(&clk) != HAL_OK) Error_Handler();
    __HAL_RCC_GPIOA_CLK_ENABLE();
    __HAL_RCC_GPIOB_CLK_ENABLE();
    g.Mode      = GPIO_MODE_AF_OD;
    g.Pull      = GPIO_NOPULL;
    g.Speed     = GPIO_SPEED_FREQ_LOW;
    g.Alternate = GPIO_AF4_I2C2;
    g.Pin       = GPIO_PIN_15;
    HAL_GPIO_Init(GPIOB, &g);   // PB15 — SCL
    HAL_GPIO_Init(GPIOA, &g);   // PA15 — SDA (після скиду JTDI; AF4 знімає з нього JTAG)
    __HAL_RCC_I2C2_CLK_ENABLE();
}

#if FW70_LOGGER_ENABLED
void HAL_UART_MspInit(UART_HandleTypeDef *h)
{
    GPIO_InitTypeDef g = {0};
    RCC_PeriphCLKInitTypeDef clk = {0};
    if (h->Instance != USART2) return;
    clk.PeriphClockSelection = RCC_PERIPHCLK_USART2;
    // Від HSI16, не від MSI: поза 0…85 °C MSI може відійти до −8…+6 % (DS13105 Table 63), а приймач
    // терпить ≤ 3.88 % (RM0461 Table 233, один відлік на біт) — взимку консоль могла б не відповісти.
    // HSI16 живе лише у вікні консолі. Не встав — лишаємось на PCLK1: журнал мусить писати й без неї.
    RCC_OscInitTypeDef hsi = {0};
    hsi.OscillatorType      = RCC_OSCILLATORTYPE_HSI;
    hsi.HSIState            = RCC_HSI_ON;
    hsi.HSICalibrationValue = RCC_HSICALIBRATION_DEFAULT;
    hsi.PLL.PLLState        = RCC_PLL_NONE;
    clk.Usart2ClockSelection = HAL_RCC_OscConfig(&hsi) == HAL_OK ? RCC_USART2CLKSOURCE_HSI
                                                                 : RCC_USART2CLKSOURCE_PCLK1;
    (void)HAL_RCCEx_PeriphCLKConfig(&clk);
    __HAL_RCC_USART2_CLK_ENABLE();
    __HAL_RCC_GPIOA_CLK_ENABLE();
    g.Pin       = GPIO_PIN_2 | GPIO_PIN_3;
    g.Mode      = GPIO_MODE_AF_PP;
    g.Pull      = GPIO_PULLUP;      // без адаптера RX висить угору, а не ловить шум
    g.Speed     = GPIO_SPEED_FREQ_LOW;
    g.Alternate = GPIO_AF7_USART2;
    HAL_GPIO_Init(GPIOA, &g);
}

void HAL_UART_MspDeInit(UART_HandleTypeDef *h)
{
    if (h->Instance != USART2) return;
    __HAL_RCC_USART2_CLK_DISABLE();
    __HAL_RCC_HSI_DISABLE();
    HAL_GPIO_DeInit(GPIOA, GPIO_PIN_2 | GPIO_PIN_3);   // назад в аналог — найменший витік у сні
}
#endif

void HAL_RNG_MspInit(RNG_HandleTypeDef *h)
{
    (void)h;
    RCC_PeriphCLKInitTypeDef p = {0};
    p.PeriphClockSelection = RCC_PERIPHCLK_RNG;
    p.RngClockSelection    = RCC_RNGCLKSOURCE_MSI;   // скидний PLLQ мовчить: PLL не вмикається
    if (HAL_RCCEx_PeriphCLKConfig(&p) != HAL_OK) Error_Handler();
    __HAL_RCC_RNG_CLK_ENABLE();
    // Набір із AN4230 Rev 15, Table 3 (STM32WLx, такт 48 МГц): HAL_RNG_Init міняє в CR лише CED і CONDRST, а
    // HTCR пише сам, тож без цього рядка шумове джерело йшло б на дефолтах скиду (RM0461 §20.7.1).
    RNG->CR = RNG_CR_CONDRST | 0x00F00D00u;
}

void HAL_RNG_MspDeInit(RNG_HandleTypeDef *h)
{
    (void)h;
    __HAL_RCC_RNG_CLK_DISABLE();
}

#if !FW70_LOGGER_LSE_ENABLED   // з кварцом джерело вибирають руки rtc_source.h вище
void HAL_RTC_MspInit(RTC_HandleTypeDef *h)
{
    (void)h;
    RCC_PeriphCLKInitTypeDef p = {0};
    p.PeriphClockSelection = RCC_PERIPHCLK_RTC;
    p.RTCClockSelection    = RCC_RTCCLKSOURCE_LSI;
    if (HAL_RCCEx_PeriphCLKConfig(&p) != HAL_OK) Error_Handler();
    __HAL_RCC_RTC_ENABLE();
    __HAL_RCC_RTCAPB_CLK_ENABLE();
}
#endif

/* ── Переривання, яких main.c не визначає ────────────────────────────────── */
void SysTick_Handler(void) { HAL_IncTick(); }               // без нього HAL-таймаути не спливають

/* ── Купа для newlib (mruby): від `end` до стек-резерву лінкер-карти ─────── */
extern char end;
extern char _estack;
extern char __stack_reserve__;
volatile uint32_t g_sbrk_highwater = 0;   // SWD: скільки купи справді взято (фіт у 64 КБ)

void *_sbrk(int incr)
{
    static char *brk;
    if (brk == NULL) brk = &end;
    const char *limit = (const char *)((uintptr_t)&_estack - (uintptr_t)&__stack_reserve__);
    if (brk + incr > limit) { errno = ENOMEM; return (void *)-1; }
    char *prev = brk;
    brk += incr;
    if ((uint32_t)(brk - &end) > g_sbrk_highwater) g_sbrk_highwater = (uint32_t)(brk - &end);
    return prev;
}

#ifdef SILKEN_REAL_RADIO
/* ── Радіо — справжній драйвер (образ дня першого кадру, шапка radio/radio_conf.h) ───── */
#include "radio_driver.h"   /* SUBGRF_*Register · SUBGRF_*DeviceErrors · SUBGHZ_SMPSC0R · SMPS_CLK_DET_ENABLE */
/* RADIO_INIT: перший виклик SUBGRF_Init. Помилки радіо чистимо ДО SetTcxoMode — з TCXO XoscStart
 * защіпається вже при скиді (свідок lora_e5_radio_dev_errors нижче). */
void Silken_Radio_Subghz_Init(void) { MX_SUBGHZ_Init(); SUBGRF_ClearDeviceErrors(); }

/* Затримка, безпечна в перериванні (гоча firmware #21 ⊕): у потоці — HAL_Delay, у перериванні
 * чи з вимкненими перериваннями SysTick не тікає, тож рахуємо такти. Число тактів на оберт — оцінка, не вимір. */
void Silken_Radio_Delay_Ms(uint32_t ms)
{
    if (__get_IPSR() == 0u && __get_PRIMASK() == 0u) { HAL_Delay(ms); return; }
    for (volatile uint32_t n = ms * (SystemCoreClock / 8000u); n != 0u; n--) { }
}

/* Джерело часу мʼякого таймера драйвера (queen/lorawan_glue/soft_timer). Диспетчера ніхто не
 * кличе: програмні TX/RX-таймаути драйвера в цьому образі не спрацьовують — вузол чекає кінця
 * ефіру сам (Lora_Phy_Send, гоча firmware #20), а таймаути — нога bring-up на кремнії. */
uint32_t Soft_Timer_Now_Ms(void) { return HAL_GetTick(); }

void HAL_SUBGHZ_MspInit(SUBGHZ_HandleTypeDef *h)
{
    (void)h;
    __HAL_RCC_SUBGHZSPI_CLK_ENABLE();
    /* Пріоритет і маскування переривання радіо перед сном (гочі firmware #24 · #26) — bring-up; там само:
     * PVD із вищим пріоритетом може витіснити HAL_SUBGHZ_IRQHandler посеред транзакції, і тоді
     * Radio.Standby()/Sleep() рятівника відпадуть через HAL_BUSY. */
    HAL_NVIC_SetPriority(SUBGHZ_Radio_IRQn, 1, 0);
    HAL_NVIC_EnableIRQ(SUBGHZ_Radio_IRQn);
}
void SUBGHZ_Radio_IRQHandler(void) { HAL_SUBGHZ_IRQHandler(&hsubghz); }

/* Хуки плати для модуля Wio-E5-LE (кошик пілота — 00_07 FW.70). ФАКТ-ЗА-СТОЛОМ (2026-11-30): кожен
 * значенням зі свого джерела, але стенд radio-phy (00_07 FW.61) їх ще не приймав — тому пастка
 * в radio/radio_conf.h стоїть. Джерела й сила кожного — docs/03_01, пін-мапа mini, абзац «RF-тракт».
 *  · перемикач: PA4 = CTRL1, PA5 = CTRL2, усередині модуля (назовні паспорт Wio-E5-LE V1.1 їх не
 *    виводить); стани OFF 00 · RX 10 · RFO_LP 11 · RFO_HP 01 — BSP Seeed для LoRa-E5 mini;
 *  · плече RFO_LP зі стелею 14 дБм: паспорт LE — «14dBm max» і 26 мА на 14 дБм разом із MCU, тобто
 *    LP зі SMPS (DS13105 табл. 29: 23.5 мА радіо); стан `11` для LP-плеча LE розрізнив ефірний
 *    тест спільноти (форум MySensors), а що HP на LE не розведено — лише слово спільноти (HP на LE
 *    ніхто не пробував);
 *  · DCDC є: паспорт LE — прийом 6.7 мА разом із MCU, а саме радіо на LDO бере 8.90 мА. */
#define LORA_E5_RF_SW_CTRL1_Pin GPIO_PIN_4   /* GPIOA */
#define LORA_E5_RF_SW_CTRL2_Pin GPIO_PIN_5   /* GPIOA */
/* CLKDE до старту SMPS: DS13105 §3.9.1 «Danger: Before enabling the SMPS, the SMPS clock detection
 * must be enabled» (RM0461 §4.10.57 звужує — docs/protocols/hardware/rf_frontend_forks.md §5 п. 4).
 * Драйвер макроса не кличе. SetRegulatorMode (RadioInit, після RBI_Init) лише ВИБИРАЄ DCDC: SMPS
 * працює в XOSC/FS/RX/TX, тобто вперше — після теплого сну, яким RadioInit закінчується, а чи
 * переживає SMPSC0R теплий сон, у дереві не сказано. Тому CLKDE — і в RBI_Init, і в RBI_ConfigRFSwitch
 * на кожному RX/LP: драйвер кличе його перед SetRx/SetTx/SetCad, а якщо радіо спить, це читання
 * регістра його й будить (HAL перевіряє готовність). Калібрування образу на першому SetChannel
 * цим не покрите. */
/* Свідки для стенда radio-phy — читаються по SWD під скидом, як POST (RUNBOOK 2.1 і §6; лише з
 * SRAM_RST = 1 — RUNBOOK 1.2: стирання знищує й сентинел); сентинел
 * 0xFFFF = «не записано» (жодне справжнє значення його не дає — у RadioError_t біти 9..15 порожні,
 * регістр восьмибітний):
 *  · помилки радіо після калібрування в SUBGRF_Init. З TCXO прапорець XoscStart защіпається вже при
 *    скиді живлення радіо й тримається до ClearDeviceErrors, тож Silken_Radio_Subghz_Init чистить
 *    помилки ДО SetTcxoMode — і знімок у RBI_Init бачить лише старт TCXO. Fields.XoscStart = 1
 *    (біт 5 значення, 0x0020) — TCXO не стартував за RF_WAKEUP_TIME при TCXO_CTRL_VOLTAGE;
 *  · SMPSC0R, прочитаний ДО повторного CLKDE, — лише ПЕРШЕ таке читання після першого теплого сну
 *    (сон приходить через RBI_ConfigRFSwitch(OFF) — його кличе тільки SUBGRF_SetSleep). Біт 6 —
 *    регістр сон пережив, і повторний запис лише пояс. */
volatile RadioError_t lora_e5_radio_dev_errors = { .Value = 0xFFFF };
volatile uint16_t     lora_e5_smpsc0r_seen     = 0xFFFF;
static volatile uint8_t lora_e5_slept;
static void Lora_E5_Smps_Clock_Detect(void)
{
    if (RBI_IsDCDC() == 1) {
        uint8_t v = SUBGRF_ReadRegister(SUBGHZ_SMPSC0R);
        if (lora_e5_slept && lora_e5_smpsc0r_seen == 0xFFFF) lora_e5_smpsc0r_seen = v;
        SUBGRF_WriteRegister(SUBGHZ_SMPSC0R, v | SMPS_CLK_DET_ENABLE);
    }
}
int32_t RBI_Init(void)
{
    GPIO_InitTypeDef g = {0};
    __HAL_RCC_GPIOA_CLK_ENABLE();
    /* ODR — ДО перемикання в вихід: перемикач не бачить жодного проміжного стану. */
    HAL_GPIO_WritePin(GPIOA, LORA_E5_RF_SW_CTRL1_Pin | LORA_E5_RF_SW_CTRL2_Pin, GPIO_PIN_RESET);
    g.Pin   = LORA_E5_RF_SW_CTRL1_Pin | LORA_E5_RF_SW_CTRL2_Pin;
    g.Mode  = GPIO_MODE_OUTPUT_PP;
    g.Pull  = GPIO_NOPULL;
    g.Speed = GPIO_SPEED_FREQ_LOW;
    HAL_GPIO_Init(GPIOA, &g);
    lora_e5_radio_dev_errors.Value = SUBGRF_GetDeviceErrors().Value;
    lora_e5_slept = 0;   /* OFF до RBI_Init (PVD на старті) — ще не той сон, після якого міряємо */
    Lora_E5_Smps_Clock_Detect();
    return 0;
}
int32_t RBI_ConfigRFSwitch(RBI_Switch_TypeDef config)
{
    uint32_t set = 0;   /* OFF 00 */
    int32_t ret = 0;
    switch (config) {
    case RBI_SWITCH_RX:     set = LORA_E5_RF_SW_CTRL1_Pin;                           break;
    case RBI_SWITCH_RFO_LP: set = LORA_E5_RF_SW_CTRL1_Pin | LORA_E5_RF_SW_CTRL2_Pin; break;
    case RBI_SWITCH_RFO_HP: ret = -1;                    break;  /* HP на LE, за спільнотою, не розведено — лишити OFF */
    default:                                             break;
    }
    if (set != 0) Lora_E5_Smps_Clock_Detect();
    else if (config == RBI_SWITCH_OFF) lora_e5_slept = 1;   /* OFF — лише з SUBGRF_SetSleep */
    /* Один запис BSRR: обидва піни міняються разом, тож LP 11 → OFF 00 не проходить крізь 01. */
    const uint32_t both = LORA_E5_RF_SW_CTRL1_Pin | LORA_E5_RF_SW_CTRL2_Pin;
    GPIOA->BSRR = set | ((both & ~set) << 16);
    return ret;
}
int32_t RBI_GetTxConfig(void) { return RBI_CONF_RFO_LP; }
int32_t RBI_IsTCXO(void) { return 1; }   /* TCXO в LE — за спільнотою й аналогією з LoRa-E5 (паспорт LE малює «XTAL»); напруга й час старту — radio/radio_conf.h */
int32_t RBI_IsDCDC(void) { return 1; }
int32_t RBI_GetRFOMaxPowerConfig(RBI_RFOMaxPowerConfig_TypeDef config)
{
    /* LP: стеля модуля LE 14 дБм — з нею драйвер бере свою гілку SetPaConfig(0x04, 0x00, 0x01, 0x01)
     * (radio_driver.c, SUBGRF_SetTxParams). HP: при RBI_CONF_RFO_LP драйвер цієї гілки не кличе;
     * 22 — стеля кристала, не модуля. */
    return (config == RBI_RFO_LP_MAXPOWER) ? 14 : 22;
}
#else
/* ── Радіо — заглушка: усі поля Radio_s, бо порожнє поле — виклик за NULL ── */
static void           Stub_Init(RadioEvents_t *e) { (void)e; }
static RadioState_t   Stub_GetStatus(void) { return RF_IDLE; }
static void           Stub_SetModem(RadioModems_t m) { (void)m; }
static void           Stub_SetChannel(uint32_t f) { (void)f; }
static bool           Stub_IsChannelFree(uint32_t f, uint32_t bw, int16_t rssi, uint32_t t)
{ (void)f; (void)bw; (void)rssi; (void)t; return true; }
static uint32_t       Stub_Random(void) { return 0u; }
static void           Stub_SetRxConfig(RadioModems_t m, uint32_t bw, uint32_t dr, uint8_t cr,
                                       uint32_t bwafc, uint16_t pre, uint16_t st, bool fix,
                                       uint8_t len, bool crc, bool fh, uint8_t hp, bool iq,
                                       bool cont)
{ (void)m; (void)bw; (void)dr; (void)cr; (void)bwafc; (void)pre; (void)st; (void)fix;
  (void)len; (void)crc; (void)fh; (void)hp; (void)iq; (void)cont; }
static void           Stub_SetTxConfig(RadioModems_t m, int8_t pw, uint32_t fdev, uint32_t bw,
                                       uint32_t dr, uint8_t cr, uint16_t pre, bool fix,
                                       bool crc, bool fh, uint8_t hp, bool iq, uint32_t to)
{ (void)m; (void)pw; (void)fdev; (void)bw; (void)dr; (void)cr; (void)pre; (void)fix;
  (void)crc; (void)fh; (void)hp; (void)iq; (void)to; }
static bool           Stub_CheckRfFrequency(uint32_t f) { (void)f; return true; }
static uint32_t       Stub_TimeOnAir(RadioModems_t m, uint32_t bw, uint32_t dr, uint8_t cr,
                                     uint16_t pre, bool fix, uint8_t len, bool crc)
{ (void)m; (void)bw; (void)dr; (void)cr; (void)pre; (void)fix; (void)len; (void)crc; return 0u; }
static radio_status_t Stub_Send(uint8_t *b, uint8_t n) { (void)b; (void)n; return RADIO_STATUS_OK; }
static void           Stub_Void(void) { }
static void           Stub_Rx(uint32_t t) { (void)t; }
static void           Stub_SetTxContinuousWave(uint32_t f, int8_t p, uint16_t t) { (void)f; (void)p; (void)t; }
static int16_t        Stub_Rssi(RadioModems_t m) { (void)m; return 0; }
static void           Stub_Write(uint16_t a, uint8_t d) { (void)a; (void)d; }
static uint8_t        Stub_Read(uint16_t a) { (void)a; return 0u; }
static void           Stub_WriteRegisters(uint16_t a, uint8_t *b, uint8_t n) { (void)a; (void)b; (void)n; }
static void           Stub_ReadRegisters(uint16_t a, uint8_t *b, uint8_t n) { (void)a; (void)b; (void)n; }
static void           Stub_SetMaxPayloadLength(RadioModems_t m, uint8_t n) { (void)m; (void)n; }
static void           Stub_SetPublicNetwork(bool e) { (void)e; }
static uint32_t       Stub_GetWakeupTime(void) { return 0u; }
static void           Stub_SetRxDutyCycle(uint32_t rx, uint32_t sl) { (void)rx; (void)sl; }
static void           Stub_TxCw(int8_t p) { (void)p; }
static int32_t        Stub_RxGeneric(GenericModems_t m, RxConfigGeneric_t *c, uint32_t cont, uint32_t st)
{ (void)m; (void)c; (void)cont; (void)st; return 0; }
static int32_t        Stub_TxGeneric(GenericModems_t m, TxConfigGeneric_t *c, int8_t p, uint32_t t)
{ (void)m; (void)c; (void)p; (void)t; return 0; }
static int32_t        Stub_TxLong(uint16_t n, uint32_t t, void (*cb)(uint8_t **, uint8_t))
{ (void)n; (void)t; (void)cb; return 0; }
static int32_t        Stub_RxLong(uint8_t b, uint32_t t, void (*cb)(uint8_t *, uint8_t))
{ (void)b; (void)t; (void)cb; return 0; }
static radio_status_t Stub_LrFhssSetCfg(const radio_lr_fhss_cfg_params_t *c) { (void)c; return RADIO_STATUS_OK; }
static radio_status_t Stub_LrFhssToa(const radio_lr_fhss_time_on_air_params_t *p, uint32_t *ms)
{ (void)p; *ms = 0u; return RADIO_STATUS_OK; }

const struct Radio_s Radio = {
    .Init = Stub_Init, .GetStatus = Stub_GetStatus, .SetModem = Stub_SetModem,
    .SetChannel = Stub_SetChannel, .IsChannelFree = Stub_IsChannelFree, .Random = Stub_Random,
    .SetRxConfig = Stub_SetRxConfig, .SetTxConfig = Stub_SetTxConfig,
    .CheckRfFrequency = Stub_CheckRfFrequency, .TimeOnAir = Stub_TimeOnAir, .Send = Stub_Send,
    .Sleep = Stub_Void, .Standby = Stub_Void, .Rx = Stub_Rx, .StartCad = Stub_Void,
    .SetTxContinuousWave = Stub_SetTxContinuousWave, .Rssi = Stub_Rssi, .Write = Stub_Write,
    .Read = Stub_Read, .WriteRegisters = Stub_WriteRegisters, .ReadRegisters = Stub_ReadRegisters,
    .SetMaxPayloadLength = Stub_SetMaxPayloadLength, .SetPublicNetwork = Stub_SetPublicNetwork,
    .GetWakeupTime = Stub_GetWakeupTime, .IrqProcess = Stub_Void, .RxBoosted = Stub_Rx,
    .SetRxDutyCycle = Stub_SetRxDutyCycle, .TxPrbs = Stub_Void, .TxCw = Stub_TxCw,
    .RadioSetRxGenericConfig = Stub_RxGeneric, .RadioSetTxGenericConfig = Stub_TxGeneric,
    .TransmitLongPacket = Stub_TxLong, .ReceiveLongPacket = Stub_RxLong,
    .LrFhssSetCfg = Stub_LrFhssSetCfg, .LrFhssGetTimeOnAirInMs = Stub_LrFhssToa,
};
#endif /* SILKEN_REAL_RADIO */
