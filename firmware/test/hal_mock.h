// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * hal_mock.h — Minimal STM32 HAL stubs for host-based unit testing.
 *
 * This header provides just enough type definitions and function stubs
 * so that firmware logic can be compiled with gcc on x86/x64.
 * Only pure-logic functions are tested — no hardware interaction.
 */
#ifndef HAL_MOCK_H
#define HAL_MOCK_H

#include <stdint.h>
#include <string.h>
#include <stdlib.h>

/* ── Basic HAL types ───────────────────────────────────────────────── */
typedef int HAL_StatusTypeDef;
#define HAL_OK   0
#define HAL_ERROR 1
#define HAL_TIMEOUT 3

typedef struct { void* Instance; int dummy; } ADC_HandleTypeDef;
typedef struct { int dummy; } IWDG_HandleTypeDef;
typedef struct {
    void* Instance;
    int dummy;
} RNG_HandleTypeDef;
typedef struct { int dummy; } RTC_HandleTypeDef;
typedef struct { int dummy; } SUBGHZ_HandleTypeDef;
typedef struct { int dummy; } UART_HandleTypeDef;
typedef struct { int dummy; } PWR_PVDTypeDef;

typedef struct {
    void* Instance;
    struct {
        int DataType;
        int KeySize;
        uint32_t* pKey;
        int Algorithm;
        uint32_t* pInitVect;  /* CBC IV. Для CCM НЕ використовується — WL бере нонс із B0. */
        /* [FW.2 / ARCH.42] CCM-поля — ДЗЕРКАЛО справжнього WL CRYP_ConfigTypeDef
         * (stm32wlxx_hal_cryp.h): B0 = форматований 16B-блок, Header/HeaderSize = блок B1
         * (довжина AAD + AAD), width-unit'и = семантика Size-параметрів. Як ці слова читає
         * залізо — блок «AES за RM0461» нижче.
         * WL-флоу двофазний: HAL_CRYP_Encrypt/Decrypt (payload) →
         * HAL_CRYPEx_AESCCM_GenerateAuthTAG (тег окремо); AESCCM_Encrypt/
         * Decrypt як у F4/F7/L4 у WL-HAL НЕ ІСНУЮТЬ. */
        uint32_t* B0;
        uint32_t* Header;
        uint32_t HeaderSize;   /* одиниця = HeaderWidthUnit */
        uint32_t DataWidthUnit;
        uint32_t HeaderWidthUnit;
    } Init;
    /* Регістр CR: режим, розмір ключа й тип даних блок бере ЗВІДСИ, а не з Init, — їх защіпає
     * лише HAL_CRYP_Init. Пропущений Init на платі дає байти минулого режиму, і тут теж. */
    struct { int DataType, KeySize, Algorithm; } CR;
    uint32_t ErrorCode;
} CRYP_HandleTypeDef;

/* ── Constants ─────────────────────────────────────────────────────── */
#define RNG             ((void*)0x58001000UL) /* RNG peripheral base (mock) */
#define CRYP_DATATYPE_32B   0
#define CRYP_DATATYPE_8B    2   /* байтопотік — тип усіх наших режимів (cryp_hal.h) */
#define HAL_CRYP_ERROR_NONE 0u
#define __HAL_CRYP_DISABLE(h) ((void)(h))
#define CRYP_KEYSIZE_256B   1   /* CoAP-канал AES-256 (Queen↔Rails) */
#define CRYP_KEYSIZE_128B   2   /* LoRa-канал AES-128 (Soldier↔Queen) — post-ARCH.42 Variant B */
#define CRYP_AES_ECB        0
#define CRYP_AES_CBC        1
#define CRYP_AES_CCM        2   /* FW.2 target: AES-128-CCM з 8-byte MIC (post-ARCH.42) */
#define CRYP_DATAWIDTHUNIT_WORD    0x00000000U
#define CRYP_DATAWIDTHUNIT_BYTE    0x00000001U
#define CRYP_HEADERWIDTHUNIT_WORD  0x00000000U
#define CRYP_HEADERWIDTHUNIT_BYTE  0x00000001U

#define PWR_PVDLEVEL_7              7
#define PWR_PVD_MODE_IT_RISING_FALLING 0
#define PWR_STOPENTRY_WFI           0

#define LL_ADC_RESOLUTION_12B 12

/* RTC Backup Registers (STM32WLE5 supports DR0-DR19, 20 registers total) */
#define RTC_BKP_DR0  0
#define RTC_BKP_DR1  1
#define RTC_BKP_DR2  2
#define RTC_BKP_DR3  3
#define RTC_BKP_DR4  4
#define RTC_BKP_DR5  5
#define RTC_BKP_DR6  6
#define RTC_BKP_DR7  7
#define RTC_BKP_DR8  8
#define RTC_BKP_DR9  9
#define RTC_BKP_DR10 10
#define RTC_BKP_DR11 11
#define RTC_BKP_DR12 12
#define RTC_BKP_DR13 13
#define RTC_BKP_DR14 14
#define RTC_BKP_DR15 15
/* [FW.6] Lorenz state persistence registers */
#define RTC_BKP_DR16 16
#define RTC_BKP_DR17 17
#define RTC_BKP_DR18 18
#define RTC_BKP_DR19 19

/* ── Stub functions (no-ops) ───────────────────────────────────────── */
static inline int  HAL_Init(void) { return HAL_OK; }
static inline void SystemClock_Config(void) {}
static inline void MX_GPIO_Init(void) {}
static inline void MX_ADC_Init(void) {}
static inline void MX_IWDG_Init(void) {}
static inline void MX_RNG_Init(void) {}
static inline void MX_RTC_Init(void) {}
static inline void MX_SUBGHZ_Init(void) {}
static inline void MX_USART1_UART_Init(void) {}
static inline int  HAL_CRYP_Init(CRYP_HandleTypeDef *h) {
    h->CR.DataType  = h->Init.DataType;
    h->CR.KeySize   = h->Init.KeySize;
    h->CR.Algorithm = h->Init.Algorithm;
    h->ErrorCode    = HAL_CRYP_ERROR_NONE;
    return HAL_OK;
}
static inline int  HAL_RNG_Init(RNG_HandleTypeDef *h) { (void)h; return HAL_OK; }
static inline int  HAL_RNG_DeInit(RNG_HandleTypeDef *h) { (void)h; return HAL_OK; }

/* RCC clock control stubs (for peripheral power management) */
#define __HAL_RCC_CRYP_CLK_DISABLE() ((void)0)
#define __HAL_RCC_CRYP_CLK_ENABLE()  ((void)0)
/* RCC CRYP peripheral reset stubs (for FW.16 ECB restore recovery) */
#define __HAL_RCC_CRYP_FORCE_RESET()   ((void)0)
#define __HAL_RCC_CRYP_RELEASE_RESET() ((void)0)

static inline void HAL_Delay(uint32_t ms) { (void)ms; }
static inline uint32_t HAL_GetTick(void) { return 0; }

static inline void HAL_PWR_ConfigPVD(PWR_PVDTypeDef *c) { (void)c; }
static inline void HAL_PWR_EnablePVD(void) {}
static inline void HAL_PWR_EnableBkUpAccess(void) {}
static inline void HAL_SuspendTick(void) {}
static inline void HAL_ResumeTick(void) {}
static inline void HAL_PWREx_EnterSTOP2Mode(int m) { (void)m; }

/* [FW.6] Functional RTC Backup Register mock — stores/retrieves values for testing state persistence */
#define RTC_BKP_REGISTER_COUNT 20
static uint32_t _rtc_bkp_regs[RTC_BKP_REGISTER_COUNT] = {0};

static inline uint32_t HAL_RTCEx_BKUPRead(RTC_HandleTypeDef *h, int r) {
    (void)h;
    if (r >= 0 && r < RTC_BKP_REGISTER_COUNT) return _rtc_bkp_regs[r];
    return 0;
}
static inline void HAL_RTCEx_BKUPWrite(RTC_HandleTypeDef *h, int r, uint32_t v) {
    (void)h;
    if (r >= 0 && r < RTC_BKP_REGISTER_COUNT) _rtc_bkp_regs[r] = v;
}
static inline void _rtc_bkp_reset_all(void) {
    memset(_rtc_bkp_regs, 0, sizeof(_rtc_bkp_regs));
}

static inline void HAL_IWDG_Refresh(IWDG_HandleTypeDef *h) { (void)h; }

static inline int HAL_RNG_GenerateRandomNumber(RNG_HandleTypeDef *h, uint32_t *v) { (void)h; *v = 42; return HAL_OK; }

static inline int HAL_ADC_Start(ADC_HandleTypeDef *h) { (void)h; return HAL_OK; }
static inline int HAL_ADC_Stop(ADC_HandleTypeDef *h) { (void)h; return HAL_OK; }
static inline int HAL_ADC_PollForConversion(ADC_HandleTypeDef *h, uint32_t t) { (void)h; (void)t; return HAL_OK; }
static inline uint32_t HAL_ADC_GetValue(ADC_HandleTypeDef *h) { (void)h; return 3000; }
static inline void HAL_ADCEx_Calibration_Start(ADC_HandleTypeDef *h) { (void)h; }

/* ── [FW.2 · ARCH.42] AES за RM0461 ─────────────────────────────────────
 *
 * Мок рахує те, що за RM0461 порахує блок із тими самими словами в Init, а не те, чого
 * хотів викликач (кремнію це не атестує — він наш). Правила — RM0461 розділ 21, шапка вендорського stm32wlxx_hal_cryp.c і
 * приклади ST (перелік — common/cryp_hal.h):
 *   · ключ, IV і B0 — слова ЯК ЧИСЛА, старший байт перший: перестановка DATATYPE
 *     регістрів KEYR/IVR не зачіпає;
 *   · дані й AAD — за DATATYPE (8B — байтопотік; 32B на LE — кожне слово навпаки);
 *   · AAD — рівно Init.Header: довжини (блок B1) HAL не додає;
 *   · хвіст останнього слова відкритого тексту йде в MIC як є: HAL його не маскує.
 * Криве звернення тут не HAL_ERROR, а байти, що не зійдуться з OpenSSL, — рівно як на
 * платі. ⚠️ До 2026-12-24 мок передавав OpenSSL готові нонс, AAD і ключ, тож чотири
 * хиби звернення до CRYP були зелені в кожному тесті й червоніли б лише на стенді.
 *
 * Enable per-test: #define HAL_MOCK_CCM_ENABLED / HAL_MOCK_SYM_ENABLED ДО включення
 * hal_mock.h; бінарник лінкує -lcrypto. */
#if defined(HAL_MOCK_CCM_ENABLED) || defined(HAL_MOCK_SYM_ENABLED)
#include <openssl/evp.h>

/* Слова → байти так, як їх бере регістр: старший байт числа — перший. */
static inline void _cryp_mock_reg_bytes(uint8_t *bytes, const uint32_t *words, int n_words) {
    for (int i = 0; i < n_words; i++) {
        bytes[4 * i]     = (uint8_t)(words[i] >> 24);
        bytes[4 * i + 1] = (uint8_t)(words[i] >> 16);
        bytes[4 * i + 2] = (uint8_t)(words[i] >> 8);
        bytes[4 * i + 3] = (uint8_t)(words[i]);
    }
}

/* Слово, яке викликач поклав у DINR (або забере з DOUTR), ⟷ байти блока AES. */
static inline uint32_t _cryp_mock_data_word(const CRYP_HandleTypeDef *h, uint32_t w) {
    uint32_t rev = (w >> 24) | ((w >> 8) & 0xFF00u) | ((w << 8) & 0xFF0000u) | (w << 24);
    return h->CR.DataType == CRYP_DATATYPE_8B ? rev : w;
}

static inline int _cryp_mock_key_len(const CRYP_HandleTypeDef *h) {
    return h->CR.KeySize == CRYP_KEYSIZE_256B ? 32 : 16;
}
#endif

#ifdef HAL_MOCK_CCM_ENABLED
#define CCM_MOCK_MAX_WORDS 16u

static uint32_t _ccm_mock_tag[4];
static int      _ccm_mock_tag_valid = 0;

/* Один блок AES-ECB шифруванням — єдине, що бере з OpenSSL уся арифметика CCM нижче. */
static inline int _ccm_mock_block(const CRYP_HandleTypeDef *h, const uint8_t in[16], uint8_t out[16]) {
    uint8_t key[32];
    int len = 0;
    _cryp_mock_reg_bytes(key, h->Init.pKey, _cryp_mock_key_len(h) / 4);
    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return 0;
    int ok = EVP_EncryptInit_ex(ctx, _cryp_mock_key_len(h) == 32 ? EVP_aes_256_ecb() : EVP_aes_128_ecb(),
                                NULL, key, NULL);
    EVP_CIPHER_CTX_set_padding(ctx, 0);
    ok &= EVP_EncryptUpdate(ctx, out, &len, in, 16);
    EVP_CIPHER_CTX_free(ctx);
    return ok && len == 16;
}

static inline int _ccm_mock_mac(const CRYP_HandleTypeDef *h, uint8_t x[16], const uint8_t block[16]) {
    uint8_t t[16];
    for (int i = 0; i < 16; i++) t[i] = x[i] ^ block[i];
    return _ccm_mock_block(h, t, x);
}

/* Payload-фаза: Init (B0 з IVR) → Header (DINR) → Payload (DINR/DOUTR), як CRYP_AESCCM_Process. */
static inline int _ccm_mock_payload(CRYP_HandleTypeDef *h, int encrypt,
                                    uint32_t *in, uint16_t size_bytes, uint32_t *out) {
    uint8_t b0[16], x[16], ctr[16], ks[16], blk[16], res[16];
    /* Будь-яка спроба інвалідовує тег ПОПЕРЕДНЬОЇ операції ДО перевірок — інакше
     * провалений виклик лишав би його живим. */
    _ccm_mock_tag_valid = 0;
    if (!h || !in || !out || !h->Init.B0 || !h->Init.pKey) return HAL_ERROR;
    /* Байтові Size — контракт усіх наших викликів; у словах HAL читав би поза буфером. */
    if (h->Init.DataWidthUnit != CRYP_DATAWIDTHUNIT_BYTE) return HAL_ERROR;
    if (h->Init.HeaderWidthUnit != CRYP_HEADERWIDTHUNIT_BYTE) return HAL_ERROR;
    if (size_bytes == 0 || size_bytes > 4u * CCM_MOCK_MAX_WORDS) return HAL_ERROR;
    if (h->Init.HeaderSize > 4u * CCM_MOCK_MAX_WORDS) return HAL_ERROR;

    _cryp_mock_reg_bytes(b0, h->Init.B0, 4);
    if (!_ccm_mock_block(h, b0, x)) return HAL_ERROR;
    const int q = (b0[0] & 7) + 1;              /* ширина лічильника = q із прапорців B0 */
    memcpy(ctr, b0, 16);
    ctr[0] = b0[0] & 7u;
    memset(&ctr[16 - q], 0, (size_t)q);

    for (uint32_t off = 0; off < h->Init.HeaderSize; off += 16u) {
        uint32_t w[4] = {0};
        for (uint32_t i = 0; i < 4u && off + 4u * i < h->Init.HeaderSize; i++) {
            uint32_t v = h->Init.Header[off / 4u + i];
            uint32_t left = h->Init.HeaderSize - (off + 4u * i);
            if (left < 4u) v &= (1u << (8u * left)) - 1u;   /* маска HAL для DATATYPE_8B */
            w[i] = _cryp_mock_data_word(h, v);
        }
        _cryp_mock_reg_bytes(blk, w, 4);
        if (!_ccm_mock_mac(h, x, blk)) return HAL_ERROR;
    }

    const uint32_t n_words = (size_bytes + 3u) / 4u;
    for (uint32_t off = 0; off < n_words; off += 4u) {
        uint32_t w[4] = {0};
        for (uint32_t i = 0; i < 4u && off + i < n_words; i++) w[i] = _cryp_mock_data_word(h, in[off + i]);
        _cryp_mock_reg_bytes(blk, w, 4);
        for (int i = 15; i >= 16 - q; i--) if (++ctr[i]) break;
        if (!_ccm_mock_block(h, ctr, ks)) return HAL_ERROR;
        for (int i = 0; i < 16; i++) res[i] = blk[i] ^ ks[i];
        uint8_t plain[16];
        memcpy(plain, encrypt ? blk : res, 16);
        const uint32_t valid = size_bytes - 4u * off;
        if (!encrypt && valid < 16u) memset(&plain[valid], 0, 16u - valid);  /* NPBLB — лише на розшифруванні */
        if (!_ccm_mock_mac(h, x, plain)) return HAL_ERROR;
        for (uint32_t i = 0; i < 4u && off + i < n_words; i++) {
            uint32_t v = ((uint32_t)res[4 * i] << 24) | ((uint32_t)res[4 * i + 1] << 16) |
                         ((uint32_t)res[4 * i + 2] << 8) | res[4 * i + 3];
            out[off + i] = _cryp_mock_data_word(h, v);
        }
    }

    memset(&ctr[16 - q], 0, (size_t)q);          /* тег = X ⊕ E(A0) */
    if (!_ccm_mock_block(h, ctr, ks)) return HAL_ERROR;
    for (int i = 0; i < 4; i++) {
        uint32_t v = ((uint32_t)(x[4 * i] ^ ks[4 * i]) << 24) | ((uint32_t)(x[4 * i + 1] ^ ks[4 * i + 1]) << 16) |
                     ((uint32_t)(x[4 * i + 2] ^ ks[4 * i + 2]) << 8) | (uint32_t)(x[4 * i + 3] ^ ks[4 * i + 3]);
        _ccm_mock_tag[i] = _cryp_mock_data_word(h, v);
    }
    _ccm_mock_tag_valid = 1;
    return HAL_OK;
}

/* Тег-фаза: повний 16-байтний блок, як справжній WL HAL; MIC — його перші 8 байт.
 * На decrypt HAL тегу НЕ звіряє — вирок виносить викликач. const у сигнатурі — wart
 * справжнього HAL-прототипу (він теж пише). */
static inline int HAL_CRYPEx_AESCCM_GenerateAuthTAG(CRYP_HandleTypeDef *h,
                                                    const uint32_t *AuthTag,
                                                    uint32_t Timeout) {
    (void)Timeout;
    if (!h || !AuthTag) return HAL_ERROR;
    if (!_ccm_mock_tag_valid) return HAL_ERROR; /* тег без payload-фази = помилка порядку */
    _ccm_mock_tag_valid = 0;
    memcpy((void *)(uintptr_t)AuthTag, _ccm_mock_tag, sizeof _ccm_mock_tag);
    return HAL_OK;
}
#endif /* HAL_MOCK_CCM_ENABLED */

/* AES без крипти: копіює дані. Дефолт для сюїт, яким шифр не потрібен; справжній AES за
 * RM0461 вмикають HAL_MOCK_SYM_ENABLED (ECB/CBC, нижче) і HAL_MOCK_CCM_ENABLED (CCM). */
#ifndef HAL_MOCK_SYM_ENABLED
static inline int HAL_CRYP_Encrypt(CRYP_HandleTypeDef *h, uint32_t *in, uint16_t sz,
                                    uint32_t *out, uint32_t to) {
    (void)to;
#ifdef HAL_MOCK_CCM_ENABLED
    if (h->CR.Algorithm == CRYP_AES_CCM) return _ccm_mock_payload(h, 1, in, sz, out);
#endif
    (void)h;
    memcpy(out, in, sz * 4);
    return HAL_OK;
}
static inline int HAL_CRYP_Decrypt(CRYP_HandleTypeDef *h, uint32_t *in, uint16_t sz,
                                    uint32_t *out, uint32_t to) {
    (void)to;
#ifdef HAL_MOCK_CCM_ENABLED
    if (h->CR.Algorithm == CRYP_AES_CCM) return _ccm_mock_payload(h, 0, in, sz, out);
#endif
    (void)h;
    memcpy(out, in, sz * 4);
    return HAL_OK;
}
#endif /* !HAL_MOCK_SYM_ENABLED */

static inline int HAL_UART_Transmit(UART_HandleTypeDef *h, uint8_t *d, uint16_t s, uint32_t t) {
    (void)h; (void)d; (void)s; (void)t; return HAL_OK;
}
static inline int HAL_UART_Receive(UART_HandleTypeDef *h, uint8_t *d, uint16_t s, uint32_t t) {
    (void)h; (void)d; (void)s; (void)t; return HAL_TIMEOUT;
}

/* Radio driver stub */
typedef struct {
    void (*Init)(void*);
    void (*SetChannel)(uint32_t);
    void (*Send)(uint8_t*, uint8_t);
    void (*Rx)(uint32_t);
    void (*Sleep)(void);
} RadioDriver_t;

static inline void radio_init_stub(void* p) { (void)p; }
static inline void radio_set_channel_stub(uint32_t f) { (void)f; }
static inline void radio_send_stub(uint8_t *b, uint8_t s) { (void)b; (void)s; }
static inline void radio_rx_stub(uint32_t t) { (void)t; }
static inline void radio_sleep_stub(void) {}

static RadioDriver_t Radio = {
    .Init = radio_init_stub,
    .SetChannel = radio_set_channel_stub,
    .Send = radio_send_stub,
    .Rx = radio_rx_stub,
    .Sleep = radio_sleep_stub
};

/* System reset stub */
static inline void NVIC_SystemReset(void) {}

/* Interrupt-mask stubs */
#define __disable_irq() ((void)0)
#define __enable_irq()  ((void)0)

/* Flash stubs for OTA */
static inline void Write_OTA_Contract_To_Flash(const uint8_t* d, uint16_t s, uint32_t v) { (void)d; (void)s; (void)v; }

/* ── [FW.1 + ARCH.42] Flash Key Region Mock ─────────────────────────── */
/*
 * Simulates the Protected Flash Sector at FLASH_KEY_ADDR (0x0803E000).
 * Post-ARCH.42 layout (LoRa AES-128, 16 bytes):
 *   [magic:4][key[0]:4][key[1]:4][key[2]:4][key[3]:4] = 5 × uint32_t = 20 bytes
 * Pre-ARCH.42 layout was 9 × uint32_t = 36 bytes (AES-256).
 *
 * Mock allocates 9 words for backward-compat (test fixtures provide uint32_t[8]
 * keys, але Load_AES_Key читає лише перші FLASH_KEY_WORDS=4 слова).
 *
 * Tests set _mock_flash_key_region[] directly, then call Load_AES_Key()
 * which reads from (const uint32_t *)FLASH_KEY_ADDR.
 * The FLASH_KEY_ADDR macro is redefined below to point to this array.
 */
#define MOCK_FLASH_KEY_REGION_WORDS  9  /* 1 magic + up to 8 key words (Load_AES_Key reads first 4) */
static uint32_t _mock_flash_key_region[MOCK_FLASH_KEY_REGION_WORDS] = {0};

static inline void _mock_flash_key_reset(void) {
    memset(_mock_flash_key_region, 0xFF, sizeof(_mock_flash_key_region));
}

/* Write a valid provisioned key into the mock Flash region */
static inline void _mock_flash_key_provision(uint32_t magic, const uint32_t key[8]) {
    _mock_flash_key_region[0] = magic;
    for (int i = 0; i < 8; i++) {
        _mock_flash_key_region[1 + i] = key[i];
    }
}

/* ── [FW.2 (в)] Flash Broadcast Key (KEYB) Region Mock ────────────────
 * Cluster control-plane ключ двоключової моделі — стор. 125 на кремнії
 * (FLASH_BCAST_KEY_ADDR = FLASH_OTA_KEY_ADDR + 40, dw-aligned). Тест
 * переозначує адресу на цей масив; Load_Broadcast_Key читає [magic:1][key:4].
 */
#define MOCK_FLASH_BCAST_REGION_WORDS  5  /* 1 magic + 4 key words (AES-128) */
static uint32_t _mock_flash_bcast_region[MOCK_FLASH_BCAST_REGION_WORDS] = {0};

static inline void _mock_flash_bcast_reset(void) {
    memset(_mock_flash_bcast_region, 0xFF, sizeof(_mock_flash_bcast_region));
}

static inline void _mock_flash_bcast_provision(uint32_t magic, const uint32_t key[4]) {
    _mock_flash_bcast_region[0] = magic;
    for (int i = 0; i < 4; i++) {
        _mock_flash_bcast_region[1 + i] = key[i];
    }
}

/* Error_Handler mock — trackable for tests */
static int _mock_error_handler_called = 0;
static inline void _mock_error_handler_reset(void) { _mock_error_handler_called = 0; }

/* ── [SEC.11 / FW.30] Flash Lorenz Seed Region Mock ───────────────── */
/*
 * Simulates the Protected Flash Sector at FLASH_SEED_ADDR (FLASH_KEY_ADDR + 20, post-ARCH.42 AES-128).
 * Layout: [magic:4][seed[0]:4][seed[1]:4]...[seed[7]:4] = 9 × uint32_t = 36 bytes.
 */
#define MOCK_FLASH_SEED_REGION_WORDS 9  /* 1 magic + 8 seed words */
static uint32_t _mock_flash_seed_region[MOCK_FLASH_SEED_REGION_WORDS] = {0};

static inline void _mock_flash_seed_reset(void) {
    memset(_mock_flash_seed_region, 0xFF, sizeof(_mock_flash_seed_region));
}

static inline void _mock_flash_seed_provision(uint32_t magic, const uint32_t seed[8]) {
    _mock_flash_seed_region[0] = magic;
    for (int i = 0; i < 8; i++) {
        _mock_flash_seed_region[1 + i] = seed[i];
    }
}

/* ── [SEC.11 / FW.30] RTC Date/Time Mock for cold-start derivation ── */
typedef struct { uint8_t Hours; uint8_t Minutes; uint8_t Seconds; } RTC_TimeTypeDef;
typedef struct { uint8_t Date; uint8_t Month; uint8_t Year; /* years since 2000 */ } RTC_DateTypeDef;
#define RTC_FORMAT_BIN 0

/* Mock date: 2026-05-02 → Year=26, Month=5, Date=2 */
static uint8_t _mock_rtc_year  = 26;
static uint8_t _mock_rtc_month = 5;
static uint8_t _mock_rtc_date  = 2;

static inline int HAL_RTC_GetTime(RTC_HandleTypeDef *h, RTC_TimeTypeDef *t, int fmt) {
    (void)h; (void)fmt;
    t->Hours = 12; t->Minutes = 0; t->Seconds = 0;
    return HAL_OK;
}
static inline int HAL_RTC_GetDate(RTC_HandleTypeDef *h, RTC_DateTypeDef *d, int fmt) {
    (void)h; (void)fmt;
    d->Year = _mock_rtc_year; d->Month = _mock_rtc_month; d->Date = _mock_rtc_date;
    return HAL_OK;
}

/* ── [ARCH.42] ECB/CBC-мок ──────────────────────────────────────
 * Справжній AES через EVP, слова — за правилами блока «AES за RM0461» вище:
 * ключ і IV числами, дані за DATATYPE (sz — у 32-бітних словах, як у STM32 HAL).
 * Enable per-test: #define HAL_MOCK_SYM_ENABLED BEFORE including hal_mock.h
 * (вимикає passthrough-пару вище). */
#ifdef HAL_MOCK_SYM_ENABLED

static inline const EVP_CIPHER *_sym_mock_cipher(const CRYP_HandleTypeDef *h) {
    if (h->CR.Algorithm == CRYP_AES_ECB && h->CR.KeySize == CRYP_KEYSIZE_128B)
        return EVP_aes_128_ecb();
    if (h->CR.Algorithm == CRYP_AES_CBC && h->CR.KeySize == CRYP_KEYSIZE_256B)
        return EVP_aes_256_cbc();
    if (h->CR.Algorithm == CRYP_AES_CBC && h->CR.KeySize == CRYP_KEYSIZE_128B)
        return EVP_aes_128_cbc();
    return NULL;
}

static inline int _sym_mock_run(CRYP_HandleTypeDef *h, int encrypt,
                                uint32_t *in, uint16_t sz_words, uint32_t *out) {
    const EVP_CIPHER *cipher = _sym_mock_cipher(h);
    if (!cipher || !in || !out) return HAL_ERROR;
    if (h->Init.DataWidthUnit == CRYP_DATAWIDTHUNIT_BYTE) sz_words = (uint16_t)((sz_words + 3u) / 4u);  /* sz тоді — байти: блок обрізано */

    uint8_t key[32], iv[16] = {0};
    _cryp_mock_reg_bytes(key, h->Init.pKey, _cryp_mock_key_len(h) / 4);
    if (h->CR.Algorithm != CRYP_AES_ECB) {
        if (!h->Init.pInitVect) return HAL_ERROR;
        _cryp_mock_reg_bytes(iv, h->Init.pInitVect, 4);
    }

    EVP_CIPHER_CTX *ctx = EVP_CIPHER_CTX_new();
    if (!ctx) return HAL_ERROR;
    int ok = EVP_CipherInit_ex(ctx, cipher, NULL, key, iv, encrypt);
    EVP_CIPHER_CTX_set_padding(ctx, 0);  /* firmware зеро-паддить сам */

    int len = 0;
    for (uint16_t off = 0; ok && off < sz_words; off = (uint16_t)(off + 4u)) {
        uint32_t w[4] = {0};
        uint8_t  blk[16], res[32];
        for (int i = 0; i < 4 && off + i < sz_words; i++) w[i] = _cryp_mock_data_word(h, in[off + i]);
        _cryp_mock_reg_bytes(blk, w, 4);
        ok &= EVP_CipherUpdate(ctx, res, &len, blk, 16) && len == 16;
        for (int i = 0; ok && i < 4 && off + i < sz_words; i++) {
            uint32_t v = ((uint32_t)res[4 * i] << 24) | ((uint32_t)res[4 * i + 1] << 16) |
                         ((uint32_t)res[4 * i + 2] << 8) | res[4 * i + 3];
            out[off + i] = _cryp_mock_data_word(h, v);
        }
    }
    EVP_CIPHER_CTX_free(ctx);
    return ok ? HAL_OK : HAL_ERROR;
}

static inline int HAL_CRYP_Encrypt(CRYP_HandleTypeDef *h, uint32_t *in, uint16_t sz,
                                    uint32_t *out, uint32_t to) {
    (void)to;
#ifdef HAL_MOCK_CCM_ENABLED
    if (h->CR.Algorithm == CRYP_AES_CCM) return _ccm_mock_payload(h, 1, in, sz, out);
#endif
    return _sym_mock_run(h, 1, in, sz, out);
}
static inline int HAL_CRYP_Decrypt(CRYP_HandleTypeDef *h, uint32_t *in, uint16_t sz,
                                    uint32_t *out, uint32_t to) {
    (void)to;
#ifdef HAL_MOCK_CCM_ENABLED
    if (h->CR.Algorithm == CRYP_AES_CCM) return _ccm_mock_payload(h, 0, in, sz, out);
#endif
    return _sym_mock_run(h, 0, in, sz, out);
}
#endif /* HAL_MOCK_SYM_ENABLED */

#endif /* HAL_MOCK_H */
