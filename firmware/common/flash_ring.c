// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * flash_ring.c — [ARCH.35] sector-based ring на SPI NOR (дизайн — flash_ring.h).
 *
 * Інваріанти, на яких тримається безпека при обриві живлення й поганих комірках:
 *   1. Слот видимий лише після used-біта, а той лягає ПІСЛЯ даних, перечитаних і звірених.
 *      Голова не йде зі слота, доки не знає, що він невидимий (leave_slot): чип міг записати
 *      й відповісти «ні», і такий слот, лишений позаду, стояв би в черзі записом, якого лічба
 *      не знає. Після старту голова стає за ОСТАННІМ записаним слотом, а не на першому
 *      вільному: дірка посеред сектора не сміє сховати записів за собою.
 *   2. Доставка — consumed-біт (1→0, без erase): mount не воскрешає підтвердженого.
 *   3. Erase сектора — тільки на вході head'а у нього; до того старі дані лежать неторкані.
 *   4. Сектор дійсний лише з магією й контролем номера: магія гасне ДО стирання й лягає
 *      останньою, після номера. Обірване стирання лишає сектор у будь-якому стані (модель — як
 *      у журналі логера; що лишає W25Q32, скаже стенд), і під живою магією воно воскрешало б
 *      списане.
 *   5. Номер росте на 1 з кожним кроком голови, вдалим чи ні, тож місце сектора каже, який
 *      номер там мусить стояти (seq_at). Сектор, що не стерся, несе номер минулого кола — і
 *      жодна прогулянка його не бачить. Голову mount бере за найбільшим номером, тому номер і
 *      несе контроль: одна зіпсована комірка в ньому інакше ховала б усе кільце.
 */
#include "flash_ring.h"

#include <string.h>

/* Скільки поганих місць один Append обходить сам. Далі — відмова: стирання триває сотні
 * мілісекунд, а викликач годує пса. */
#define APPEND_TRIES 4u
/* Скільки секторів поспіль голова переступає, не відкривши жодного. Далі винен не сектор, а чип, і
 * кожен крок списував би з пам'яті історію, яка у флеші ще жива. Стелі: у повному кільці затинка чипа
 * коштує до восьми найстаріших секторів, а вісім мертвих секторів поспіль спиняють кільце — кеш тоді
 * живе, як без нього. */
#define OPEN_FAILS_MAX 8u

static uint32_t sector_base(uint16_t sector)
{
    return (uint32_t)sector * FLASH_RING_SECTOR_SIZE;
}

static uint32_t slot_addr(uint16_t sector, uint16_t slot)
{
    return sector_base(sector) + FLASH_RING_DATA_OFF + (uint32_t)slot * FLASH_RING_RECORD_SIZE;
}

static uint16_t next_sector(const FlashRing *r, uint16_t sector)
{
    return (uint16_t)((sector + 1u) % r->n_sectors);
}

/* Номер, який мусить стояти в цьому секторі (інваріант 5). */
static uint32_t seq_at(const FlashRing *r, uint16_t sector)
{
    return r->head_seq - (uint32_t)((r->head_sector + r->n_sectors - sector) % r->n_sectors);
}

static uint32_t header_seq(const uint8_t *hdr)
{
    return (uint32_t)hdr[4] | ((uint32_t)hdr[5] << 8) | ((uint32_t)hdr[6] << 16) | ((uint32_t)hdr[7] << 24);
}

static void make_header(uint8_t hdr[FLASH_RING_HDR_SIZE], uint32_t seq)
{
    const uint16_t check = (uint16_t)~(seq ^ (seq >> 16));
    hdr[0] = (uint8_t)(FLASH_RING_MAGIC & 0xFFu);
    hdr[1] = (uint8_t)(FLASH_RING_MAGIC >> 8);
    hdr[2] = (uint8_t)check;
    hdr[3] = (uint8_t)(check >> 8);
    for (uint8_t i = 0; i < 4u; i++) hdr[4u + i] = (uint8_t)(seq >> (8u * i));
}

static int header_ok(const uint8_t *hdr)
{
    uint8_t want[FLASH_RING_HDR_SIZE];
    make_header(want, header_seq(hdr));
    return memcmp(want, hdr, sizeof(want)) == 0;
}

/* Заголовок із бітмапами одним читанням. 1 — сектор на своєму місці; 0 — чужий, битий чи порожній;
 * -1 — чип не відповів. */
static int load_sector(const FlashRing *r, uint16_t sector, uint8_t head[FLASH_RING_DATA_OFF])
{
    if (!r->ops->read(r->io, sector_base(sector), head, FLASH_RING_DATA_OFF)) return -1;
    return header_ok(head) && header_seq(head) == seq_at(r, sector);
}

/* Біт слота в бітмапі: 0 = подія сталась (NOR: програмуємо 1→0). */
static int bit_clear(const uint8_t *head, uint32_t bmp_off, uint16_t slot)
{
    return (head[bmp_off + slot / 8u] & (uint8_t)(1u << (slot % 8u))) == 0u;
}

static int slot_pending(const uint8_t *head, uint16_t slot)
{
    return bit_clear(head, FLASH_RING_USED_OFF, slot) && !bit_clear(head, FLASH_RING_CONS_OFF, slot);
}

/* Байт із єдиним нулем — NOR лишає решту бітів неторканими. */
static int program_bit(const FlashRing *r, uint16_t sector, uint32_t bmp_off, uint16_t slot)
{
    uint8_t byte = (uint8_t)~(1u << (slot % 8u));
    return r->ops->program(r->io, sector_base(sector) + bmp_off + slot / 8u, &byte, 1u);
}

static int all_erased(const uint8_t *buf, uint32_t len)
{
    for (uint32_t i = 0; i < len; i++)
        if (buf[i] != 0xFFu) return 0;
    return 1;
}

int FlashRing_Mount(FlashRing *r, const FlashRingOps *ops, void *io,
                    uint16_t n_sectors)
{
    if (!r || !ops || n_sectors < 2u) return 0;
    memset(r, 0, sizeof(*r));
    r->ops = ops;
    r->io = io;
    r->n_sectors = n_sectors;
    r->head_seq = 1u; /* цілинний флеш: перший Append стирає й підписує сектор 0 */

    /* Прохід 1: head — найбільший номер. */
    for (uint16_t s = 0; s < n_sectors; s++) {
        uint8_t hdr[FLASH_RING_HDR_SIZE];
        if (!ops->read(io, sector_base(s), hdr, sizeof(hdr))) return 0;
        if (header_ok(hdr) && (!r->head_open || header_seq(hdr) > r->head_seq)) {
            r->head_seq    = header_seq(hdr);
            r->head_sector = s;
            r->head_open   = 1;
        }
    }

    /* Прохід 2: від head'а вглиб; tail — найстаріший сектор із недоставленим. */
    for (uint16_t i = 0; r->head_open && i < n_sectors; i++) {
        const uint16_t s = (uint16_t)((r->head_sector + n_sectors - i) % n_sectors);
        uint8_t head[FLASH_RING_DATA_OFF];
        const int live = load_sector(r, s, head);
        if (live < 0) return 0;
        if (!live) continue;
        for (uint16_t k = FLASH_RING_SLOTS_PER_SECTOR; k-- > 0u;) {
            if (s == r->head_sector && r->head_slot == 0u && bit_clear(head, FLASH_RING_USED_OFF, k))
                r->head_slot = (uint16_t)(k + 1u);
            if (!slot_pending(head, k)) continue;
            r->count++;
            r->tail_sector = s;
            r->tail_slot   = k;
        }
    }

    r->mounted = 1;
    return 1;
}

/* FIFO-drop сектора, на який наступає голова; у флеші його гасить її ж open_sector. */
static int drop_oldest_sector(FlashRing *r)
{
    uint8_t head[FLASH_RING_DATA_OFF];
    const int live = load_sector(r, r->tail_sector, head);
    if (live < 0) return 0;
    for (uint16_t s = r->tail_slot; live && s < FLASH_RING_SLOTS_PER_SECTOR; s++)
        if (slot_pending(head, s) && r->count > 0u) r->count--;
    r->tail_sector = next_sector(r, r->tail_sector);
    r->tail_slot   = 0;
    return 1;
}

static int step_head(FlashRing *r)
{
    const uint16_t next = next_sector(r, r->head_sector);
    if (r->count > 0u && next == r->tail_sector && !drop_oldest_sector(r)) return 0;
    r->head_sector = next;
    r->head_seq++;
    r->head_slot = 0;
    r->head_open = 0;
    return 1;
}

/* Стерти head-сектор і підписати його номером. 1 — готовий; 0 — комірки не тримають; -1 — чип відмовив. */
static int open_sector(FlashRing *r)
{
    static const uint8_t dead[2] = { 0u, 0u };
    const uint32_t base = sector_base(r->head_sector);
    uint8_t hdr[FLASH_RING_HDR_SIZE];
    uint8_t head[FLASH_RING_DATA_OFF];
    make_header(hdr, r->head_seq);

    if (!r->ops->program(r->io, base, dead, sizeof(dead)) ||
        !r->ops->erase_sector(r->io, r->head_sector) ||
        !r->ops->read(r->io, base, head, sizeof(head)))
        return -1;
    if (!all_erased(head, sizeof(head))) return 0;

    if (!r->ops->program(r->io, base + 4u, &hdr[4], 4u) || !r->ops->program(r->io, base, hdr, 4u) ||
        !r->ops->read(r->io, base, head, FLASH_RING_HDR_SIZE))
        return -1;
    if (memcmp(head, hdr, sizeof(hdr)) != 0) return 0;

    r->head_open  = 1;
    r->open_fails = 0;
    return 1;
}

/* Дані → звірка → used-біт → звірка (інваріант 1). 1 — запис у кільці; 0 — слот його не взяв, і *next каже,
 * звідки пробувати далі: біт, що не ліг, псує весь свій байт, тож решті слотів у ньому не краще. */
static int write_slot(const FlashRing *r, const uint8_t rec[FLASH_RING_RECORD_SIZE], uint16_t *next)
{
    const uint32_t addr = slot_addr(r->head_sector, r->head_slot);
    uint8_t back[FLASH_RING_RECORD_SIZE];
    uint8_t head[FLASH_RING_DATA_OFF];

    *next = (uint16_t)(r->head_slot + 1u);
    if (!r->ops->program(r->io, addr, rec, FLASH_RING_RECORD_SIZE) ||
        !r->ops->read(r->io, addr, back, sizeof(back)) || memcmp(back, rec, sizeof(back)) != 0)
        return 0;

    *next = (uint16_t)((r->head_slot | 7u) + 1u);
    return program_bit(r, r->head_sector, FLASH_RING_USED_OFF, r->head_slot) &&
           load_sector(r, r->head_sector, head) > 0 && slot_pending(head, r->head_slot);
}

/* Лишити слот позаду. 0 — чип не відповів, чи слот ще видно: голова стоїть, а доки вона тут, прогулянки
 * його не бачать. */
static int leave_slot(FlashRing *r, uint16_t next)
{
    uint8_t head[FLASH_RING_DATA_OFF];
    const int live = load_sector(r, r->head_sector, head);
    if (live < 0) return 0;
    if (live && slot_pending(head, r->head_slot) &&
        !program_bit(r, r->head_sector, FLASH_RING_CONS_OFF, r->head_slot))
        return 0;
    r->head_slot = next;
    return 1;
}

int FlashRing_Append(FlashRing *r, const uint8_t rec[FLASH_RING_RECORD_SIZE])
{
    if (!r || !r->mounted || !rec) return 0;

    for (uint8_t tries = 0; tries < APPEND_TRIES;) {
        if (r->head_slot >= FLASH_RING_SLOTS_PER_SECTOR && !step_head(r)) return 0;
        if (!r->head_open) {
            const int opened = open_sector(r);
            if (opened <= 0) {
                /* Далі ступить уже наступна спроба: крок уперед коштує найстарішого сектора. */
                if (r->open_fails < OPEN_FAILS_MAX && ++r->open_fails < OPEN_FAILS_MAX)
                    r->head_slot = FLASH_RING_SLOTS_PER_SECTOR;
                if (opened < 0 || r->open_fails >= OPEN_FAILS_MAX) return 0;
                tries++;
                continue;
            }
        }

        /* Порваний обривом слот — не спроба: стирати нічого, а кілька обривів поспіль лишають їх низку,
         * і Королева, що встигає один запис за старт, інакше не минула б її ніколи. */
        uint8_t probe[FLASH_RING_RECORD_SIZE];
        uint16_t next = (uint16_t)(r->head_slot + 1u);
        if (!r->ops->read(r->io, slot_addr(r->head_sector, r->head_slot), probe, sizeof(probe))) return 0;
        if (all_erased(probe, sizeof(probe))) {
            if (write_slot(r, rec, &next)) {
                if (r->count++ == 0u) {
                    r->tail_sector = r->head_sector;
                    r->tail_slot   = r->head_slot;
                }
                r->head_slot++;
                return 1;
            }
            tries++;
        }
        if (!leave_slot(r, next)) return 0;
    }
    /* Стільки місць поспіль — вада сектора, а не слота. */
    if (r->head_open) r->head_slot = FLASH_RING_SLOTS_PER_SECTOR;
    return 0;
}

/* idx-тий недоставлений від tail. 1 — є; 0 — кільце коротше, ніж каже count (сектор перестав
 * читатись): count виправлено, інакше черга стояла б, чекаючи записів, яких немає; -1 — чип не відповів. */
static int find_pending(FlashRing *r, uint32_t idx, uint16_t *out_sector, uint16_t *out_slot)
{
    uint32_t seen = 0;
    uint16_t sector = r->tail_sector;
    for (uint16_t i = 0; i < r->n_sectors; i++) {
        uint8_t head[FLASH_RING_DATA_OFF];
        const int live = load_sector(r, sector, head);
        if (live < 0) return -1;
        const uint16_t end = (sector == r->head_sector) ? r->head_slot : FLASH_RING_SLOTS_PER_SECTOR;
        for (uint16_t s = (i == 0u) ? r->tail_slot : 0u; live && s < end; s++) {
            if (!slot_pending(head, s)) continue;
            if (seen++ == idx) {
                *out_sector = sector;
                *out_slot   = s;
                return 1;
            }
        }
        if (sector == r->head_sector) break;
        sector = next_sector(r, sector);
    }
    r->count = seen;
    return 0;
}

int FlashRing_Read_Tail(FlashRing *r, uint32_t idx,
                        uint8_t out[FLASH_RING_RECORD_SIZE])
{
    if (!r || !r->mounted || !out || idx >= r->count) return 0;

    uint16_t sector, slot;
    if (find_pending(r, idx, &sector, &slot) <= 0) return 0;
    return r->ops->read(r->io, slot_addr(sector, slot), out, FLASH_RING_RECORD_SIZE);
}

int FlashRing_Consume(FlashRing *r, uint32_t n)
{
    if (!r || !r->mounted || n > r->count) return 0;

    int durable = 1;
    for (; n > 0u; n--) {
        uint16_t sector, slot;
        if (find_pending(r, 0u, &sector, &slot) <= 0) return 0;
        /* Не лягло — однаково йдемо далі: сервер запис уже має, а стати на ньому означало б
         * возити його кожним флашем. */
        if (!program_bit(r, sector, FLASH_RING_CONS_OFF, slot)) durable = 0;
        r->tail_sector = sector;
        r->tail_slot   = (uint16_t)(slot + 1u);
        r->count--;
    }
    return durable;
}

uint32_t FlashRing_Count(const FlashRing *r)
{
    return (r && r->mounted) ? r->count : 0u;
}
