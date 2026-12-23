// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * flash_ota.h — [FW.52-г] OTA contract blob writer for STM32WLE5JC.
 *
 * Навіщо: Soldier збирає OTA mruby-байткод у `ota_buffer`, звіряє CRC32 і
 * Ed25519-печатку (FW.23), тоді мусить ЗАПИСАТИ його у contract-сторінку Flash, щоб boot
 * magic-check (RITE @ MRUBY_CONTRACT_FLASH_ADDR) завантажив його наступним
 * reset'ом. Без цього запису OTA нефункціональний end-to-end — зібраний
 * байткод ніколи не доходить до Flash (раніше `Write_OTA_Contract_To_Flash`
 * був порожнім hal_mock-стабом).
 *
 * [SEC.20] Формат сторінки (⚖️ founder 2026-12-23, 03_01 §2.3): тіло від початку, стерті байти,
 * а в останньому doubleword'і — контрольне слово [CRC32:32 | версія:32]. Сума — над усією
 * сторінкою перед словом і над версією, тож вона судить і тіло, і стертість решти. Порядок
 * запису: тіло → контрольне слово → doubleword із "RITE" ОСТАННІМ → перечитати сторінку тією
 * самою функцією, якою її судить старт (Flash_Contract_Page_Valid). Одна перевірка відповідає
 * на три питання: чи запис удався, чи ціле тіло перед VM і яка версія справді лежить.
 * Перерваний запис повного "RITE" не лишає, а обірване чи зношене СТИРАННЯ, що лишило старий
 * "RITE" над чужим тілом, не сходиться сумою → вбудований контракт ери (`ccm_bytecode` ·
 * `lorenz_bytecode`, FW.66 S4). Сума — проти порваних і зношених комірок, не проти атакера:
 * справжність тіла довела печатка Ed25519 до запису, а хто пише в сторінку, перерахує й SHA.
 *
 * One-Home: firmware і host-тести компілюють цей самий код; залізні примітиви
 * ізольовано у `FlashKvOps` (host = RAM + fault-injection, MCU = HAL_FLASH при
 * HAL-фазі). Канон: 03_02 §5 (OTA) + 03_01 §2.3 + 00_07 FW.52.
 */
#ifndef SILKEN_FLASH_OTA_H
#define SILKEN_FLASH_OTA_H

#include <stdint.h>
#include "flash_kv.h"  /* FlashKvOps (read_dw / program_dw / erase_page) */

/* Contract-сторінка: 0x0803F000 на STM32WLE5JC (256 КБ Flash, 2 КБ сторінки
 * → сторінка 126). Значення = дзеркало MRUBY_CONTRACT_FLASH_ADDR у main.c. */
#define OTA_CONTRACT_PAGE  126u
#define OTA_CONTRACT_MAGIC 0x45544952u  /* "RITE" little-endian */

#define OTA_CONTRACT_TRAILER_BYTES 8u   /* [CRC32:32 | версія:32] — останній dw сторінки */
#define OTA_CONTRACT_WRITE_TRIES   3u   /* перший запис і до двох повторів із RAM */

/* `page_bytes` — розмір сторінки; `unreadable` — лічильник нечитабельних читань носія (MCU:
 * silken_flash_eccd_hits): ops->read_dw віддає dw з ECC double error як 0 і крокує його. */

/* [SEC.20] Чи сторінка несе цілий контракт: повний RITE, жодного нечитабельного dw і сума, що
 * сходиться з контрольним словом. 1 — так, `*version` (якщо не NULL) — версія зі слова; 0 — ні
 * або порожні аргументи. */
int Flash_Contract_Page_Valid(const FlashKvOps *ops, void *io, uint32_t page_bytes,
                              const volatile uint32_t *unreadable, uint32_t *version);

/* Один запис: стерти, запрограмувати, перечитати. 1 — сторінка доведено несе саме цю версію;
 * 0 — відмова erase/program, незбіг при перечитуванні, size < 4 (немає місця під magic) або
 * тіло, що не лишає місця контрольному слову (тоді сторінки не чіпає). */
int Flash_Write_Contract(const FlashKvOps *ops, void *io, uint32_t page_bytes,
                         const volatile uint32_t *unreadable,
                         const uint8_t *data, uint16_t size, uint32_t version);

/* [SEC.20] Встановлення: до OTA_CONTRACT_WRITE_TRIES записів із того самого RAM-буфера, без ефіру.
 * `may_try(ctx, attempt)` — дозвіл перед кожною спробою (0-ва — перша): руки оновлюють пса й
 * відмовляють повтору за просілого живлення; NULL — дозволено. 1 — доведено, 0 — ні.
 * ⚠️ Приплив версії викликач палить в ОБОХ випадках (03_06 §4): інакше невдале перше оновлення
 * мовчало б, а версії між старою й цією лишались би прийнятними для повтору. Повтор рятує від
 * випадкових збоїв; за стійкого дефекту сторінки лишаються вбудований контракт і біт reverted. */
typedef int (*FlashContractMayTry)(void *ctx, uint8_t attempt);
int Flash_Contract_Install(const FlashKvOps *ops, void *io, uint32_t page_bytes,
                           const volatile uint32_t *unreadable,
                           const uint8_t *data, uint16_t size, uint32_t version,
                           FlashContractMayTry may_try, void *ctx);

/* [SEC.20] Вердикт старту: чи брати контракт із Flash. 1 — сторінка ціла (`*version` — її
 * версія); 0 — вбудований контракт. Сторінку під RITE, що не зійшлась ДВІЧІ поспіль, старт
 * дотирає (ops->erase_page): порвана не сходиться на кожному читанні, а разовий збій чи чужий
 * ECCD, приписаний вікну перевіреного читання (flash_eccd.h: адресу помилки обробник не
 * звіряє), — ні; після одного незбігу старт лише лишається на вбудованому контракті.
 * Чому стирати, а не чекати наступного запису OTA: комірки після обірваного стирання читаються
 * щоразу інакше, а вендор таких рядків теж не лишає — EE_Init у X-CUBE-EEPROM перечитує рядки
 * своїх сторінок, «to delete corrupted lines detectable through NMI».
 * Ціна, названа вголос: (1) стійка помилка читання dw, якого стирання не рвало (дефект комірки —
 * питання стенду), коштує валідного контракту: версія спалена, лік — новий OTA; (2) стирання,
 * що повернуло успіх, але лишило dw0 (знос), повторюється кожним стартом — у Standby-збірці
 * кожним пробудженням; (3) суму всієї сторінки старт рахує щоразу, але лише під RITE — вузол
 * без OTA її не платить. Без RITE і за порожніх аргументів сторінки не чіпає; відмова стирання
 * нічого не міняє — наступний старт спробує знову. */
int Flash_Contract_Boot_Usable(const FlashKvOps *ops, void *io, uint32_t page_bytes,
                               const volatile uint32_t *unreadable, uint32_t *version);

#endif /* SILKEN_FLASH_OTA_H */
