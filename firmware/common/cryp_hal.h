// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * cryp_hal.h — [FW.2 · ARCH.42 · FW.17] як НАШІ байти лягають у блок AES у CCM, CBC і ECB.
 *
 * Один прохід CCM і один прохід CBC — ними ходять усі: аплінк Солдата, відкриття адресної
 * команди (downlink_ccm_open.h), розбір Королеви, конверт CoAP в обидва боки і їхні вектори
 * самотесту. Тому POST на платі міряє той самий код, що летить у поле. ECB LoRa — без IV і без
 * заголовка, тож блоки HAL шифрує прямо, а конфігурацію під них ставить Silken_Ecb128_Init: вона
 * одна в MX_CRYP_Init обох прошивок, у Restore_ECB_Mode Королеви й у самотесті.
 *
 * Правила (RM0461 розділ 21; те саме — шапка вендорського stm32wlxx_hal_cryp.c і приклади ST:
 * STM32CubeWL CRYP_AESModes для NUCLEO-WL55JC, STM32CubeL5 CRYP_GCM_GMAC_CCM_Modes):
 *   1. Ключ, IV і B0 — СЛОВА, де перший байт — старший (KEYR3 = K[127:96], IVR3 = IV[127:96]).
 *      DATATYPE цих регістрів не зачіпає, тож memcpy байтів у uint32_t кладе на Cortex-M4 кожне
 *      слово навпаки. Ключі з Flash уже слова (FW.30), а IV, нонс і вектори самотесту — байти:
 *      їх несе Silken_Cryp_Words.
 *   2. Дані й AAD у нас — байтопотік, тому DATATYPE_8B (вибір наш, залізо вміє й інші). За 32B
 *      блок бере слово як число, а прочитане з памʼяті little-endian — байтами навпаки проти
 *      OpenSSL.
 *   3. AAD у CCM — блок B1: попереду довжина [a]16 (Build_CCM_B1). HAL пише в DINR рівно
 *      Init.Header і довжини НЕ додає.
 *   4. Хвіст останнього слова відкритого тексту — нулі: на шифруванні HAL його не маскує, і
 *      сміття зі стеку пішло б у MIC.
 *
 * ⚠️ До 2026-12-24 правила ламали так: IV і B0 — байтами в кожному CCM і CBC; B1 без довжини — в
 * кожному CCM; 32B — в ECB і CBC; сміття у хвості — в аплінку Солдата. Самотест ніс перші три й
 * ключ байтами, а четвертої не побачив би: свій буфер він обнуляв. Знайдено прогоном образу
 * самотесту на моделі чипа (docs/03_05 §2.1).
 *
 * ⚠️ Збій блока HAL ховає: HAL_CRYP_Encrypt у CBC віддає HAL_OK і після тайм-ауту (слід — лише
 * ErrorCode), а блок лишається з EN = 1, за якого запис режиму ігнорується, — тож наступний
 * MX_CRYP_Init не повернув би ECB. Обидва проходи судять ErrorCode і гасять блок самі.
 *
 * Header-only; HAL (або мок) викликач включає ДО цього файлу. `hcryp` інжектується, як у
 * ccm_selftest.h. Після проходу CRYP лишається з ключем і режимом виклику, а Init — без
 * вказівників на цей стек і з width-unit'ами WORD: MX_CRYP_Init їх не чіпає, а бойовий ECB
 * передає Size у словах, тож липкий BYTE обрізав би кожен блок до слова. Базову лінію ECB
 * повертає викликач (MX_CRYP_Init · Restore_ECB_Mode — firmware-скіл, гоча 1; пін — make ccm).
 */
#ifndef SILKEN_CRYP_HAL_H
#define SILKEN_CRYP_HAL_H

#include <stdint.h>
#include <string.h>

#include "lora_ccm.h"

/* Тип даних УСІХ режимів — п. 2 шапки. ⚠️ Солдат і Королева мусять мати один: образ із 32B
 * ECB-кадру образу з 8B не прочитає — шити разом. */
#define SILKEN_CRYP_DATATYPE CRYP_DATATYPE_8B

/* На БЛОК. Блок AES рахує за одиниці мкс, а тайм-аут HAL діє на кожен блок окремо: із секундами
 * мертвий блок на батчі Королеви пережив би вікно пса. */
#define SILKEN_CRYP_TIMEOUT_MS 10u

/* Байти → слова для KEYR/IVR — п. 1 шапки. */
static inline void Silken_Cryp_Words(uint32_t *words, const uint8_t *bytes, uint32_t n_words) {
    for (uint32_t i = 0; i < n_words; i++) {
        words[i] = ((uint32_t)bytes[4u * i] << 24) | ((uint32_t)bytes[4u * i + 1u] << 16) |
                   ((uint32_t)bytes[4u * i + 2u] << 8) | (uint32_t)bytes[4u * i + 3u];
    }
}

/* Вирок проходу: HAL_OK лише без сліду в ErrorCode; на збої блок погашено (шапка). */
// cppcheck-suppress shadowVariable
static inline HAL_StatusTypeDef Silken_Cryp_Verdict(CRYP_HandleTypeDef *hcryp, HAL_StatusTypeDef status) {
    if (status == HAL_OK && hcryp->ErrorCode == HAL_CRYP_ERROR_NONE) return HAL_OK;
    __HAL_CRYP_DISABLE(hcryp);
    return HAL_ERROR;
}

/* Базова лінія LoRa: AES-128-ECB ключем виклику. Ставить усе, що лишає по собі прохід CBC: сам
 * режим без розміру й ключа — це 256-бітний ключ CoAP у LoRa (width-unit'и й вказівники CCM той
 * прохід вертає сам). Size в ECB-викликах HAL — у словах. */
// cppcheck-suppress shadowVariable
static inline HAL_StatusTypeDef Silken_Ecb128_Init(CRYP_HandleTypeDef *hcryp, uint32_t key_w[4]) {
    hcryp->Init.DataType  = SILKEN_CRYP_DATATYPE;
    hcryp->Init.Algorithm = CRYP_AES_ECB;
    hcryp->Init.KeySize   = CRYP_KEYSIZE_128B;
    hcryp->Init.pKey      = key_w;
    hcryp->Init.pInitVect = NULL;
    return HAL_CRYP_Init(hcryp);
}

/* AES-256-CBC магістралі CoAP. iv — 16 байт рівно в тому порядку, в якому вони їдуть на
 * дроті; n_words — кратне 4. */
// cppcheck-suppress shadowVariable
static inline HAL_StatusTypeDef Silken_Cbc256_Run(CRYP_HandleTypeDef *hcryp, uint32_t key_w[8],
                                                  int encrypt, const uint8_t iv[16],
                                                  uint32_t *in, uint32_t *out, uint16_t n_words) {
    uint32_t iv_w[4];
    Silken_Cryp_Words(iv_w, iv, 4u);
    hcryp->Init.DataType  = SILKEN_CRYP_DATATYPE;
    hcryp->Init.Algorithm = CRYP_AES_CBC;
    hcryp->Init.KeySize   = CRYP_KEYSIZE_256B;
    hcryp->Init.pKey      = key_w;
    hcryp->Init.pInitVect = iv_w;
    HAL_StatusTypeDef status = HAL_CRYP_Init(hcryp);
    if (status == HAL_OK) {
        status = encrypt ? HAL_CRYP_Encrypt(hcryp, in, n_words, out, SILKEN_CRYP_TIMEOUT_MS)
                         : HAL_CRYP_Decrypt(hcryp, in, n_words, out, SILKEN_CRYP_TIMEOUT_MS);
    }
    hcryp->Init.pInitVect = NULL;
    return Silken_Cryp_Verdict(hcryp, status);
}

/* AES-128-CCM: payload-фаза + тег-фаза. aad_len 1..FW2_CCM_AAD_LEN, len 1..FW2_CCM_PLAINTEXT_LEN
 * (стелі аплінкові: довший кадр у цій прошивці не літає). mic — ОБЧИСЛЕНИЙ тег в обидва боки:
 * на розшифруванні WL HAL його не звіряє, вирок виносить викликач (Fw2_Ccm_Tag_Equal). */
// cppcheck-suppress shadowVariable
static inline HAL_StatusTypeDef Silken_Ccm_Run(CRYP_HandleTypeDef *hcryp, uint32_t key_w[4],
                                               int encrypt, const uint8_t nonce[FW2_CCM_NONCE_LEN],
                                               const uint8_t *aad, uint8_t aad_len,
                                               const uint8_t *in, uint8_t *out, uint8_t len,
                                               uint8_t mic[FW2_CCM_MIC_LEN]) {
    if (aad_len == 0u || aad_len > FW2_CCM_AAD_LEN || len == 0u || len > FW2_CCM_PLAINTEXT_LEN) {
        return HAL_ERROR;
    }
    uint8_t  b0[FW2_CCM_B0_LEN];
    uint32_t b0_w[FW2_CCM_B0_LEN / 4u];
    uint32_t b1_w[(FW2_CCM_B1_MAX + 3u) / 4u] = {0};
    uint32_t in_w[(FW2_CCM_PLAINTEXT_LEN + 3u) / 4u] = {0};
    uint32_t out_w[(FW2_CCM_PLAINTEXT_LEN + 3u) / 4u];
    uint32_t tag_w[4];  /* WL HAL пише повний блок, MIC — його перші 8 байт */

    Build_CCM_B0_From_Nonce(nonce, len, b0);
    Silken_Cryp_Words(b0_w, b0, FW2_CCM_B0_LEN / 4u);
    const uint8_t b1_len = Build_CCM_B1(aad, aad_len, (uint8_t *)b1_w);
    memcpy(in_w, in, len);

    hcryp->Init.DataType        = SILKEN_CRYP_DATATYPE;
    hcryp->Init.Algorithm       = CRYP_AES_CCM;
    hcryp->Init.KeySize         = CRYP_KEYSIZE_128B;
    hcryp->Init.pKey            = key_w;
    hcryp->Init.B0              = b0_w;
    hcryp->Init.Header          = b1_w;
    hcryp->Init.HeaderSize      = b1_len;
    hcryp->Init.DataWidthUnit   = CRYP_DATAWIDTHUNIT_BYTE;
    hcryp->Init.HeaderWidthUnit = CRYP_HEADERWIDTHUNIT_BYTE;
    HAL_StatusTypeDef status = HAL_CRYP_Init(hcryp);
    if (status == HAL_OK) {
        status = encrypt ? HAL_CRYP_Encrypt(hcryp, in_w, len, out_w, SILKEN_CRYP_TIMEOUT_MS)
                         : HAL_CRYP_Decrypt(hcryp, in_w, len, out_w, SILKEN_CRYP_TIMEOUT_MS);
    }
    if (status == HAL_OK) status = HAL_CRYPEx_AESCCM_GenerateAuthTAG(hcryp, tag_w, SILKEN_CRYP_TIMEOUT_MS);

    hcryp->Init.B0              = NULL;
    hcryp->Init.Header          = NULL;
    hcryp->Init.HeaderSize      = 0;
    hcryp->Init.DataWidthUnit   = CRYP_DATAWIDTHUNIT_WORD;
    hcryp->Init.HeaderWidthUnit = CRYP_HEADERWIDTHUNIT_WORD;
    status = Silken_Cryp_Verdict(hcryp, status);
    if (status != HAL_OK) return status;

    memcpy(out, out_w, len);
    memcpy(mic, tag_w, FW2_CCM_MIC_LEN);
    return HAL_OK;
}

#endif /* SILKEN_CRYP_HAL_H */
