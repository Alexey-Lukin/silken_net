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
 * Power-cut safety: magic-doubleword (несе "RITE" у `data[0..3]`) програмиться
 * ОСТАННІМ. Перерваний запис лишає dw[0] стертим, порваним чи нечитабельним
 * (ECC double error → NMI, common/flash_eccd.h) → повного RITE boot не бачить →
 * fallback на вбудований контракт ери (`ccm_bytecode` · `lorenz_bytecode`, FW.66 S4)
 * (безпечно). Для обірваного ПРОГРАМУВАННЯ повний magic стоїть лише над цілим тілом —
 * запис, що дійшов до magic, повний. Обірване СТИРАННЯ цього не тримає: воно може лишити
 * старий magic над напівстертим тілом — Flash_Contract_Page_Readable ↓.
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

/* Пише data[0..size] у contract-сторінку (попередньо стерши її), power-cut-safe
 * (magic-dw останнім). `ops`/`io` — як у flash_kv (`byte_off` від бази сторінки).
 * 1 = успіх; 0 = відмова erase/program АБО size < 4 (немає місця під magic). */
int Flash_Write_Contract(const FlashKvOps *ops, void *io, const uint8_t *data, uint16_t size);

/* [SEC.20] Чи читається сторінка контракту цілком — питання старту ДО того, як VM візьме тіло
 * сирим вказівником. Повний RITE ще не означає ціле тіло: обірване СТИРАННЯ сторінки може
 * лишити його над dw, що читаються з ECC double error, а сире читання такого dw — NMI поза
 * перевіреним читанням, тобто петля до пса на кожному старті (flash_eccd.h).
 * Прохід читає кожен повний dw перших `page_bytes` через ops->read_dw і звіряє лічильник
 * нечитабельних читань носія до й після (MCU: silken_flash_eccd_hits). Нульовий dw у тілі
 * байткоду законний, тож «0 = нечитабельне» тут не ознака — судить лише лічильник.
 * 1 — жодного нечитабельного dw; 0 — хоч один, порожні аргументи або `page_bytes` < 8
 * (тоді — вбудований контракт).
 * Стеля: dw, що читається сміттям БЕЗ ECC-помилки, прохід не бачить, і VM його теж не
 * ловить напевно: mruby звіряє заголовок RITE (ідентифікатор, версії) і межі довжин секцій,
 * цілісності тіла — ні, тож таке тіло може дати VM_ERROR, а може зависнути чи впасти до того,
 * як лічильник збоїв устигне зрости (нога 00_07 SEC.20). */
int Flash_Contract_Page_Readable(const FlashKvOps *ops, void *io, uint32_t page_bytes,
                                 const volatile uint32_t *unreadable);

/* [SEC.20] Вердикт старту: чи брати контракт із Flash. 1 — dw0 несе RITE і сторінка читається
 * цілком; 0 — вбудований контракт. Сторінку під RITE, що не прочиталась ДВІЧІ поспіль, старт
 * дотирає (ops->erase_page): порваний dw дає ECC-помилку на кожному читанні, а разовий збій чи
 * чужий ECCD, приписаний вікну перевіреного читання (flash_eccd.h: адресу помилки обробник не
 * звіряє), — ні; після одного непрочитання старт лише лишається на вбудованому контракті.
 * Чому стирати, а не чекати наступного запису OTA: нечитабельний dw під RITE найімовірніше
 * лишило обірване стирання, і наступний старт міг би прочитати ті самі комірки вже без
 * ECC-помилки — і віддати VM порване тіло (стеля Flash_Contract_Page_Readable ↑). Вендор таких
 * рядків теж не лишає: EE_Init у X-CUBE-EEPROM перечитує рядки своїх сторінок, «to delete
 * corrupted lines detectable through NMI».
 * Ціна, названа вголос: (1) стійка ECC-помилка на dw, якого стирання не рвало (дефект комірки —
 * питання стенду, RM0461 не прочитано), коштує валідного контракту: версія спалена, лік — новий
 * OTA; (2) саме дотирання може обірватись і лишити тіло, що читається сміттям без ECC-помилки
 * (та сама стеля); (3) стирання, що повернуло успіх, але лишило dw0 (знос), повторюється кожним
 * стартом — у Standby-збірці кожним пробудженням. Без RITE (сторінка стерта, dw0 порваний чи
 * нечитабельний) і за порожніх аргументів сторінки не чіпає; відмова стирання нічого не міняє —
 * наступний старт спробує знову. */
int Flash_Contract_Boot_Usable(const FlashKvOps *ops, void *io, uint32_t page_bytes,
                               const volatile uint32_t *unreadable);

#endif /* SILKEN_FLASH_OTA_H */
