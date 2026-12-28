// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * flash_ring.h — [ARCH.35] sector-based ring телеметрії на SPI NOR W25Q32JV.
 *
 * Навіщо: CIFO EdgeCache (50 RAM-слотів) переповнюється за десятки хвилин при
 * 100 Soldiers/Queen без uplink'а — евікшн мовчки губить телеметрію лісу.
 * Ring = overflow tier L1 (06_08 §1.2): спіл при евікшні/провалі flush'а,
 * drain FIFO при відновленні uplink'а.
 *
 * Дизайн (02_05 §2.1):
 *   • NOR не вміє 0→1 без erase, erase — цілим сектором 4 КБ → ring
 *     обертається ПО СЕКТОРАХ; повний ring → FIFO-drop найстарішого сектора.
 *   • Слот = wire-запис батча CCM-ери (DID:4 BE + |RSSI| + хвіст ефіру):
 *     його складає той самий Cifo_Write_Record, що й батч (queen/cifo_ring.h).
 *     Розкладку сектора й магію виведено з FLASH_RING_RECORD_SIZE: нова ширина
 *     запису — одна правка тут, а сектори старої ширини читаються як порожні.
 *   • In-band заголовок сектора замість RTC-покажчиків: ті гинуть з VBAT і вміють
 *     розійтися зі вмістом флешу. Заголовок [magic|seq] + два NOR-бітмапи
 *     (used/consumed, програмуються 1→0 БЕЗ erase) роблять ring самоописовим:
 *     mount-scan відновлює head/tail/count після будь-якого знеструмлення.
 *   • Consume (підтверджена доставка) = consumed-біт: durable без erase, mount не воскрешає.
 *   • Запис перечитують. Погану комірку чи сектор переступають і пишуть у
 *     наступне місце, тож одна вада коштує місця, а не кільця.
 *
 * Розкладка сектора (4096 Б; числа — для запису 31 Б):
 *   [0..7]     hdr: magic u16 LE | контроль номера u16 LE | seq u32 LE
 *   [8..24]    used-бітмап     (біт 0 = слот записано)
 *   [25..41]   consumed-бітмап (біт 0 = слот доставлено)
 *   [42..4071] 130 слотів
 *
 * One-Home: firmware і host-тести компілюють цей самий код; залізні
 * примітиви ізольовано у FlashRingOps (host — RAM-мок з NOR-семантикою
 * 1→0 + обриви живлення й погані комірки; MCU — SPI W25Q32 у queen/main.c,
 * gated ARCH35_RING_ENABLED). Канон: 02_05 §2.1 + 06_08 §1.2 + 00_07 ARCH.35.
 */
#ifndef SILKEN_FLASH_RING_H
#define SILKEN_FLASH_RING_H

#include <stdint.h>

/* Залізні примітиви. addr — байтовий зсув від бази ring-регіону.
 * program — NOR-семантика (лише 1→0). Повертають 1 = успіх.
 * ⛔ read каже 1 лише тоді, коли чип справді відповів: німий на SPI читається як самі 0xFF без жодної
 * помилки, а для кільця це порожній сектор. */
typedef struct {
    int (*read)(void *io, uint32_t addr, uint8_t *buf, uint32_t len);
    int (*program)(void *io, uint32_t addr, const uint8_t *buf, uint32_t len);
    int (*erase_sector)(void *io, uint16_t sector);
} FlashRingOps;

#define FLASH_RING_SECTOR_SIZE      4096u
#define FLASH_RING_RECORD_SIZE      31u   /* wire-запис батча (03_05 §2.1); рівність QUEEN_CCM_RECORD_LEN тримає cifo_ring.h */
#define FLASH_RING_HDR_SIZE         8u
/* Слот коштує свої байти плюс два біти в бітмапах. */
#define FLASH_RING_SLOTS_PER_SECTOR ((FLASH_RING_SECTOR_SIZE - FLASH_RING_HDR_SIZE) * 8u / (FLASH_RING_RECORD_SIZE * 8u + 2u))
#define FLASH_RING_BMP_BYTES        ((FLASH_RING_SLOTS_PER_SECTOR + 7u) / 8u)
#define FLASH_RING_USED_OFF         FLASH_RING_HDR_SIZE
#define FLASH_RING_CONS_OFF         (FLASH_RING_USED_OFF + FLASH_RING_BMP_BYTES)
#define FLASH_RING_DATA_OFF         (FLASH_RING_CONS_OFF + FLASH_RING_BMP_BYTES)
#define FLASH_RING_MAGIC            (0xA300u | FLASH_RING_RECORD_SIZE)
_Static_assert(FLASH_RING_DATA_OFF + FLASH_RING_SLOTS_PER_SECTOR * FLASH_RING_RECORD_SIZE <= FLASH_RING_SECTOR_SIZE,
               "останній слот вилазить у чужий сектор");
_Static_assert(FLASH_RING_RECORD_SIZE < 0xFFu, "ширина запису мусить вміститись у байт магії");

/* W25Q32JV: 4 МБ / 4 КБ = 1024 сектори. Host-тести передають менше,
 * щоб ганяти wrap швидко; це параметр mount'а, не компайл-константа. */
#define FLASH_RING_W25Q32_SECTORS   1024u

typedef struct {
    const FlashRingOps *ops;
    void               *io;
    uint16_t            n_sectors;
    uint16_t            head_sector; /* сектор, куди пишемо */
    uint16_t            head_slot;   /* наступний слот head'а */
    uint16_t            tail_sector; /* звідси вглиб усе вже доставлено; чинне, доки count > 0 */
    uint16_t            tail_slot;
    uint32_t            head_seq;    /* номер head-сектора: +1 на кожен крок голови */
    uint32_t            count;       /* used && !consumed записи */
    uint8_t             head_open;   /* head-сектор стерто й підписано своїм номером */
    uint8_t             open_fails;  /* скільки секторів поспіль не відкрились */
    uint8_t             mounted;
} FlashRing;

/* 1 = успіх / знайдено; 0 = відмова. */
int      FlashRing_Mount(FlashRing *r, const FlashRingOps *ops, void *io,
                         uint16_t n_sectors);
/* Відмова — запису в кільці немає. Погане місце наступний виклик минає, німий чип — перепитує. */
int      FlashRing_Append(FlashRing *r, const uint8_t rec[FLASH_RING_RECORD_SIZE]);
/* idx — позиція від tail серед недоставлених (0 = найстаріший). */
int      FlashRing_Read_Tail(FlashRing *r, uint32_t idx,
                             uint8_t out[FLASH_RING_RECORD_SIZE]);
/* Підтвердження доставки n найстаріших (FIFO). 0 — чип відмовив посеред списання: частина цих записів
 * приїде вдруге, найпізніше після ребуту. */
int      FlashRing_Consume(FlashRing *r, uint32_t n);
uint32_t FlashRing_Count(const FlashRing *r);

#endif /* SILKEN_FLASH_RING_H */
