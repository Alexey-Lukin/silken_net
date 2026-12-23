// SPDX-License-Identifier: AGPL-3.0-or-later
/* flash_ota.c — [FW.52-г · SEC.20] OTA contract blob writer. Деталі — flash_ota.h. */
#include <stddef.h>
#include "flash_ota.h"
#include "silken_crc.h"

/* Doubleword образу сторінки: байти тіла, далі — 0xFF, як стертий Flash (LE: data[off] → молодший). */
static uint64_t Contract_Image_Dw(const uint8_t *data, uint16_t size, uint32_t off)
{
    uint64_t dw = 0xFFFFFFFFFFFFFFFFull;
    for (uint32_t b = 0u; b < 8u && off + b < size; b++) {
        dw &= ~(0xFFull << (8u * b));
        dw |= (uint64_t)data[off + b] << (8u * b);
    }
    return dw;
}

static uint32_t Contract_Crc_Bytes(uint32_t crc, uint64_t v, uint8_t bytes)
{
    for (uint8_t b = 0u; b < bytes; b++) crc = Silken_Crc32_Step(crc, (uint8_t)(v >> (8u * b)));
    return crc;
}

int Flash_Contract_Page_Valid(const FlashKvOps *ops, void *io, uint32_t page_bytes,
                              const volatile uint32_t *unreadable, uint32_t *version)
{
    if (!ops || !ops->read_dw || !unreadable || page_bytes < 2u * OTA_CONTRACT_TRAILER_BYTES) return 0;
    const uint32_t before      = *unreadable;
    const uint32_t trailer_off = page_bytes - OTA_CONTRACT_TRAILER_BYTES;
    uint32_t crc = SILKEN_CRC32_INIT;
    for (uint32_t off = 0u; off < trailer_off; off += 8u) {
        const uint64_t dw = ops->read_dw(io, off);
        if (off == 0u && (uint32_t)dw != OTA_CONTRACT_MAGIC) return 0;
        crc = Contract_Crc_Bytes(crc, dw, 8u);
    }
    const uint64_t trailer = ops->read_dw(io, trailer_off);
    const uint32_t ver     = (uint32_t)trailer;
    crc = ~Contract_Crc_Bytes(crc, ver, 4u);
    if (*unreadable != before || crc != (uint32_t)(trailer >> 32)) return 0;
    if (version) *version = ver;
    return 1;
}

int Flash_Write_Contract(const FlashKvOps *ops, void *io, uint32_t page_bytes,
                         const volatile uint32_t *unreadable,
                         const uint8_t *data, uint16_t size, uint32_t version)
{
    if (!ops || !ops->erase_page || !ops->program_dw || !ops->read_dw || !unreadable || !data) return 0;
    if (size < 4u || page_bytes < 2u * OTA_CONTRACT_TRAILER_BYTES) return 0;
    const uint32_t trailer_off = page_bytes - OTA_CONTRACT_TRAILER_BYTES;
    if (size > trailer_off) return 0;
    if (!ops->erase_page(io, OTA_CONTRACT_PAGE)) return 0;

    uint32_t crc = SILKEN_CRC32_INIT;
    for (uint32_t off = 0u; off < trailer_off; off += 8u) {
        const uint64_t dw = Contract_Image_Dw(data, size, off);
        crc = Contract_Crc_Bytes(crc, dw, 8u);
        if (off > 0u && off < size && !ops->program_dw(io, off, dw)) return 0;
    }
    crc = ~Contract_Crc_Bytes(crc, version, 4u);
    if (!ops->program_dw(io, trailer_off, ((uint64_t)crc << 32) | version)) return 0;
    if (!ops->program_dw(io, 0u, Contract_Image_Dw(data, size, 0u))) return 0;  /* RITE — LAST */

    uint32_t landed = 0u;
    return Flash_Contract_Page_Valid(ops, io, page_bytes, unreadable, &landed) && landed == version;
}

int Flash_Contract_Install(const FlashKvOps *ops, void *io, uint32_t page_bytes,
                           const volatile uint32_t *unreadable,
                           const uint8_t *data, uint16_t size, uint32_t version,
                           FlashContractMayTry may_try, void *ctx)
{
    for (uint8_t attempt = 0u; attempt < OTA_CONTRACT_WRITE_TRIES; attempt++) {
        if (may_try && !may_try(ctx, attempt)) return 0;
        if (Flash_Write_Contract(ops, io, page_bytes, unreadable, data, size, version)) return 1;
    }
    return 0;
}

int Flash_Contract_Boot_Usable(const FlashKvOps *ops, void *io, uint32_t page_bytes,
                               const volatile uint32_t *unreadable, uint32_t *version)
{
    /* Порожні аргументи — помилка викликача, не вирок сторінці: нічого не стираємо. */
    if (!ops || !ops->read_dw || !unreadable || page_bytes < 2u * OTA_CONTRACT_TRAILER_BYTES) return 0;
    if ((uint32_t)ops->read_dw(io, 0u) != OTA_CONTRACT_MAGIC) return 0;   /* RITE немає — сторінки не чіпаємо */
    if (Flash_Contract_Page_Valid(ops, io, page_bytes, unreadable, version)) return 1;
    /* Стираємо лише те, що не сходиться ДВІЧІ поспіль: разовий збій контракту не коштує. */
    if (Flash_Contract_Page_Valid(ops, io, page_bytes, unreadable, NULL)) return 0;
    if (ops->erase_page) (void)ops->erase_page(io, OTA_CONTRACT_PAGE);     /* порвана: дотерти */
    return 0;
}
