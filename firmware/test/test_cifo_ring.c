// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * test_cifo_ring.c — [ARCH.35 · FW.2] шов «кеш Королеви ⟷ кільце у флеші», наскрізь.
 *
 * Кеш (cifo_cache.h), кільце (flash_ring.c) і шов (cifo_ring.h) — справжні. Модельовані лише ліс, що
 * говорить, LTE, що рветься, і чип: NOR-мок із обривом живлення посеред запису й поганими місцями. Послідовність флашу
 * (world_flush) повторює Flush_Cache_To_Rails; самі виклики в main.c тримає пін цілі `queen`.
 *
 * Оракул памʼятає кожен кадр поіменно: скільки разів його взяв сервер і чи мав він право загинути. Мати таке право
 * кадр може лише двома шляхами — він жив у RAM у мить обриву живлення або кільце відмовило, коли його витісняли.
 *
 * Build: make -C firmware/test cifo_ring
 */
#include <stdio.h>
#include <string.h>

#define FW2_CCM_ENABLED 1
#include "../queen/cifo_ring.h"

static int tests_failed = 0;

#define CHECK(expr) do { if (!(expr)) { \
    printf("  ❌ рядок %d: %s\n", __LINE__, #expr); tests_failed++; return 0; } } while (0)

static uint32_t rng_state;
static uint32_t rnd(uint32_t n) /* xorshift32: прогін відтворюється за зерном */
{
    rng_state ^= rng_state << 13;
    rng_state ^= rng_state >> 17;
    rng_state ^= rng_state << 5;
    return rng_state % n;
}

/* ── Чип ── */
#define MAX_SECTORS 24u
static struct {
    uint8_t  mem[MAX_SECTORS * FLASH_RING_SECTOR_SIZE];
    int      ops_to_cut;   /* -1 — живлення є; 0 — наступна операція запису гине на півдорозі */
    int      dark;         /* живлення зникло: до рестарту чип мовчить */
    int64_t  stuck_addr, refuse_addr;
    uint8_t  stuck_val;
} chip;

static int chip_read(void *io, uint32_t addr, uint8_t *buf, uint32_t len)
{
    (void)io;
    if (chip.dark) return 0;
    memcpy(buf, chip.mem + addr, len);
    if (chip.stuck_addr >= addr && chip.stuck_addr < (int64_t)addr + len) buf[chip.stuck_addr - addr] = chip.stuck_val;
    return 1;
}

static int chip_cut(void)
{
    if (chip.ops_to_cut < 0) return 0;
    if (chip.ops_to_cut-- > 0) return 0;
    chip.dark = 1;
    return 1;
}

static int chip_program(void *io, uint32_t addr, const uint8_t *buf, uint32_t len)
{
    (void)io;
    if (chip.dark || (chip.refuse_addr >= addr && chip.refuse_addr < (int64_t)addr + len)) return 0;
    const int cut = chip_cut();
    if (cut) len = rnd(len + 1u);
    for (uint32_t i = 0; i < len; i++) chip.mem[addr + i] &= buf[i];
    return !cut;
}

static int chip_erase(void *io, uint16_t sector)
{
    (void)io;
    if (chip.dark) return 0;
    const int cut = chip_cut();
    uint8_t *s = chip.mem + (uint32_t)sector * FLASH_RING_SECTOR_SIZE;
    for (uint32_t i = 0; i < FLASH_RING_SECTOR_SIZE; i++) if (!cut || rnd(2u)) s[i] = 0xFFu;
    return !cut;
}

static const FlashRingOps chip_ops = { chip_read, chip_program, chip_erase };

/* ── Світ ── */
#define DIED_IN_RAM  1u   /* живлення зникло, поки кадр був у кеші */
#define DIED_REFUSED 2u   /* кадр витісняли, а кільце відмовило */
#define MAX_FRAMES 40000u
static uint8_t   took[MAX_FRAMES];      /* скільки разів кадр узяв сервер */
static uint8_t   may_die[MAX_FRAMES];   /* DIED_* — з якої причини */
static uint32_t  frames;
static uint16_t  sectors;
static EdgeCache cache[CACHE_MAX_ENTRIES];
static uint8_t   cache_count;
static CifoRing  ring;
static int       broken;                /* рядок, на якому світ зламався */

#define MUST(expr) do { if (!(expr) && !broken) broken = __LINE__; } while (0)

static void make_tail(uint32_t id, uint8_t tail[EDGE_SLOT_PAYLOAD_MAX])
{
    memcpy(tail, &id, sizeof id);
    for (uint32_t i = sizeof id; i < EDGE_SLOT_PAYLOAD_MAX; i++) tail[i] = (uint8_t)(id * 31u + i * 7u);
}

static uint32_t did_of(uint32_t id) { return 0x51000000u + id % 40u; }

static void world_reset(uint32_t seed, uint16_t n_sectors)
{
    rng_state = seed * 2654435761u + 1u;
    memset(&chip, 0, sizeof chip);
    memset(chip.mem, 0xFF, sizeof chip.mem);
    chip.ops_to_cut = -1;
    chip.stuck_addr = chip.refuse_addr = -1;
    memset(took, 0, sizeof took);
    memset(may_die, 0, sizeof may_die);
    memset(cache, 0, sizeof cache);
    memset(&ring, 0, sizeof ring);
    cache_count = 0;
    frames = 0;
    broken = 0;
    sectors = n_sectors;
    MUST(FlashRing_Mount(&ring.ring, &chip_ops, NULL, sectors));
}

static uint32_t id_in(const EdgeCache *s) { uint32_t id; memcpy(&id, s->payload, sizeof id); return id; }

/* Живлення зникло й вернулось: RAM порожня, кільце читає себе з флешу. */
static void world_reboot(void)
{
    for (int i = 0; i < CACHE_MAX_ENTRIES; i++) if (cache[i].is_active == 1u) may_die[id_in(&cache[i])] = DIED_IN_RAM;
    memset(cache, 0, sizeof cache);
    cache_count = 0;
    chip.dark = 0;
    chip.ops_to_cut = -1;
    memset(&ring, 0, sizeof ring);
    MUST(FlashRing_Mount(&ring.ring, &chip_ops, NULL, sectors));
}

static void spill_hook(EdgeCache *victim)
{
    const uint32_t before = FlashRing_Count(&ring.ring);
    if (victim->is_active == 1u) MUST(ring.inflight == 0u);  /* пишемо лише без перелитих */
    Cifo_Ring_Spill(&ring, victim);
    if (victim->is_active == 1u && FlashRing_Count(&ring.ring) == before) may_die[id_in(victim)] = DIED_REFUSED;
}

static uint32_t world_hear(void)
{
    const uint32_t id = frames++;
    uint8_t tail[EDGE_SLOT_PAYLOAD_MAX];
    make_tail(id, tail);
    (void)Cifo_Upsert(cache, &cache_count, did_of(id), tail, (int8_t)(-40 - (int)rnd(80u)), 0, EDGE_FMT_CCM_AIR, spill_hook);
    return id;
}

static void server_takes(const uint8_t *batch, uint16_t len)
{
    MUST(len % FLASH_RING_RECORD_SIZE == 0u);
    for (uint16_t at = 0; at + FLASH_RING_RECORD_SIZE <= len; at = (uint16_t)(at + FLASH_RING_RECORD_SIZE)) {
        uint32_t id;
        uint8_t tail[EDGE_SLOT_PAYLOAD_MAX];
        memcpy(&id, &batch[at + 5u], sizeof id);
        MUST(id < frames);
        if (id >= frames) return;
        make_tail(id, tail);
        MUST(memcmp(tail, &batch[at + 5u], sizeof tail) == 0);
        MUST((((uint32_t)batch[at] << 24) | ((uint32_t)batch[at + 1u] << 16) | ((uint32_t)batch[at + 2u] << 8) | batch[at + 3u]) == did_of(id));
        if (took[id] < 255u) took[id]++;
    }
}

/* batches_ok — скільки батчів LTE ще пропустить. Повертає 1, коли доїхав увесь кеш. */
static int world_flush(uint32_t batches_ok)
{
    static uint8_t pdu[FLUSH_PDU_MAX];
    int ok;
    do {
        ok = batches_ok > 0u;
        if (ok) {
            uint8_t packed;
            batches_ok--;
            server_takes(pdu, Cifo_Pack_Batch(cache, &cache_count, EDGE_FMT_CCM_AIR, pdu, &packed));
            Cifo_Ring_Delivered(&ring, Cifo_Release_Batch(cache, &cache_count, packed));
        }
    } while (ok && cache_count > 0u);
    if (ok) Cifo_Ring_Refill(&ring, cache, &cache_count);
    else    Cifo_Ring_Park(&ring, cache, &cache_count);
    return ok;
}

/* Облік шва: лічильники кажуть правду, а перелиті слоти — саме початок кільця. */
static void world_audit(void)
{
    uint32_t k = 0;
    if (chip.dark) return;
    for (int i = 0; i < CACHE_MAX_ENTRIES; i++) {
        uint8_t want[FLASH_RING_RECORD_SIZE], got[FLASH_RING_RECORD_SIZE];
        if (cache[i].is_active != 2u) continue;
        (void)Cifo_Write_Record(&cache[i], want);
        MUST(FlashRing_Read_Tail(&ring.ring, k++, got) && memcmp(want, got, sizeof got) == 0);
    }
    MUST(k == ring.inflight);
    MUST(cache_count == Cifo_Count_Active(cache));
}

static void world_drain(void)
{
    for (uint32_t i = 0; i < 4u * MAX_SECTORS * FLASH_RING_SLOTS_PER_SECTOR / CACHE_MAX_ENTRIES; i++) {
        (void)world_flush(99u);
        if (cache_count == 0u && FlashRing_Count(&ring.ring) == 0u) return;
    }
    MUST(!"бэклог не вичерпується");
}

/* Година лісу за годиною: LTE то є, то ні; `crash` — ще й рестарти, здебільшого посеред запису у флеш. */
static void world_live(uint32_t steps, int crash)
{
    uint32_t outage = 0, since_flush = 0;
    for (uint32_t t = 0; t < steps && !broken; t++) {
        const uint32_t id = world_hear();
        since_flush++;
        if (outage > 0u) outage--; else if (rnd(400u) == 0u) outage = 100u + rnd(900u);
        if (cache_count >= CACHE_MAX_ENTRIES - FLUSH_HEADROOM || since_flush > 20u + rnd(20u)) {
            const int ok = world_flush(outage ? rnd(8u) == 0u : 99u);
            since_flush = 0;
            if (ok) MUST(took[id] > 0u);   /* живий кадр не чекає за бэклогом */
        }
        if (crash && chip.ops_to_cut < 0 && rnd(300u) == 0u) chip.ops_to_cut = (int)rnd(12u);
        if (chip.dark || (crash && rnd(2000u) == 0u)) world_reboot();
        if (t % 7u == 0u) world_audit();
    }
}

static int test_slot_survives_the_flash(void)
{
    static const int8_t rssi[] = { 0, -1, -77, -127, -128 };
    for (unsigned i = 0; i < sizeof rssi; i++) {
        EdgeCache in, out;
        uint8_t rec[FLASH_RING_RECORD_SIZE];
        memset(&in, 0, sizeof in);
        memset(&out, 0xA5, sizeof out);
        in.uid = 0xDEADBE00u + i;
        in.rssi = rssi[i];
        in.snr = -7;
        in.is_active = 1u;
        in.fmt = EDGE_FMT_CCM_AIR;
        make_tail(i, in.payload);
        CHECK(Cifo_Write_Record(&in, rec) == FLASH_RING_RECORD_SIZE);
        Cifo_Ring_Load_Slot(rec, &out);
        CHECK(out.uid == in.uid && out.rssi == in.rssi && memcmp(out.payload, in.payload, sizeof in.payload) == 0);
        CHECK(out.fmt == EDGE_FMT_CCM_AIR && out.is_active == 2u && out.snr == 0);
    }
    return 1;
}

static int test_every_frame_arrives_exactly_once(void)
{
    uint32_t spilled = 0;
    for (uint32_t seed = 1; seed <= 60u; seed++) {
        world_reset(seed, MAX_SECTORS);
        world_live(4000u, 0);
        spilled += FlashRing_Count(&ring.ring);
        world_drain();
        if (broken) printf("  зерно %u, рядок %d\n", seed, broken);
        CHECK(!broken);
        for (uint32_t id = 0; id < frames; id++) CHECK(took[id] == 1u);
    }
    CHECK(spilled > 0u);   /* прогін, де кільце не працювало, нічого не доводить */
    return 1;
}

/* Спільне для рестартів і поганих місць: загинути має право лише названий кадр. */
static int nothing_lost_unnamed(uint32_t seed, uint32_t *dups)
{
    world_drain();
    if (broken) printf("  зерно %u, рядок %d\n", seed, broken);
    CHECK(!broken);
    for (uint32_t id = 0; id < frames; id++) {
        if (took[id] == 0u && !may_die[id]) printf("  зерно %u: кадр %u зник\n", seed, id);
        CHECK(took[id] > 0u || may_die[id]);
        *dups += took[id] > 1u;
    }
    return 1;
}

static int test_power_cut_repeats_but_never_loses(void)
{
    uint32_t dups = 0;
    for (uint32_t seed = 1; seed <= 80u; seed++) {
        world_reset(seed, MAX_SECTORS);
        world_live(4000u, 1);
        if (chip.dark || chip.ops_to_cut >= 0) world_reboot();
        CHECK(nothing_lost_unnamed(seed, &dups));
    }
    CHECK(dups > 0u);      /* обривів між доставкою і списанням не траплялось — прогін порожній */
    return 1;
}

static int test_bad_place_costs_a_place(void)
{
    uint32_t dups = 0;
    for (uint32_t seed = 1; seed <= 120u; seed++) {
        world_reset(seed, 6u);
        const int64_t at = (int64_t)rnd(6u * FLASH_RING_SECTOR_SIZE);
        if (seed % 3u == 0u) chip.refuse_addr = at;
        else { chip.stuck_addr = at; chip.stuck_val = (uint8_t)(seed % 3u == 1u ? 0x00u : 0xFFu); }
        /* Заголовки й бітмапи — один байт зі ста: половину прогонів — саме туди. */
        if (seed % 2u == 0u) {
            const int64_t meta = at - at % (int64_t)FLASH_RING_SECTOR_SIZE + (int64_t)rnd(FLASH_RING_DATA_OFF);
            if (chip.refuse_addr >= 0) chip.refuse_addr = meta; else chip.stuck_addr = meta;
        }
        /* Обриви LTE коротші за кільце, а кіл багато: погане місце зустрічають щоразу. */
        for (uint32_t lap = 0; lap < 25u && !broken; lap++) {
            for (uint32_t k = 0; k < 300u; k++) {
                (void)world_hear();
                if (cache_count >= CACHE_MAX_ENTRIES - FLUSH_HEADROOM) (void)world_flush(0u);
            }
            world_audit();
            if (lap % 4u == 3u) world_reboot();
            world_drain();
        }
        CHECK(nothing_lost_unnamed(seed, &dups));
        uint32_t refused = 0;
        for (uint32_t id = 0; id < frames; id++) refused += may_die[id] == DIED_REFUSED;
        CHECK(refused <= 25u);        /* щонайбільше раз на коло; кільце, що стало, відмовляло б тисячам */
    }
    return 1;
}

static int test_full_ring_drops_only_the_oldest(void)
{
    const uint16_t n = 4u;
    world_reset(7u, n);
    for (uint32_t i = 0; i < 3000u; i++) {
        (void)world_hear();
        if (cache_count >= CACHE_MAX_ENTRIES - FLUSH_HEADROOM) (void)world_flush(0u);
    }
    world_audit();
    world_drain();
    CHECK(!broken);
    uint32_t first = 0;
    while (first < frames && took[first] == 0u) first++;
    CHECK(first > 0u && frames - first >= (n - 1u) * FLASH_RING_SLOTS_PER_SECTOR);
    for (uint32_t id = first; id < frames; id++) CHECK(took[id] == 1u);
    return 1;
}

static int test_silent_chip_leaves_the_cache_as_it_was(void)
{
    /* Кільця немає або чип мовчить: Королева живе, як до нього, — недоставлене лежить у RAM. */
    world_reset(3u, 4u);
    for (int i = 0; i < 20; i++) (void)world_hear();
    chip.dark = 1;
    CHECK(!world_flush(0u));
    CHECK(cache_count == 20u && Cifo_Count_Active(cache) == 20u);
    memset(&ring, 0, sizeof ring);            /* mount не вдався */
    CHECK(!world_flush(0u));
    CHECK(cache_count == 20u);
    CHECK(world_flush(99u));
    for (uint32_t id = 0; id < 20u; id++) CHECK(took[id] == 1u);
    CHECK(!broken);
    return 1;
}

int main(void)
{
    static const struct { const char *name; int (*run)(void); } tests[] = {
        { "test_slot_survives_the_flash",                 test_slot_survives_the_flash },
        { "test_every_frame_arrives_exactly_once",        test_every_frame_arrives_exactly_once },
        { "test_power_cut_repeats_but_never_loses",       test_power_cut_repeats_but_never_loses },
        { "test_bad_place_costs_a_place",                 test_bad_place_costs_a_place },
        { "test_full_ring_drops_only_the_oldest",         test_full_ring_drops_only_the_oldest },
        { "test_silent_chip_leaves_the_cache_as_it_was",  test_silent_chip_leaves_the_cache_as_it_was },
    };
    int passed = 0;
    printf("[ARCH.35 · FW.2] cifo_ring.h — кеш Королеви ⟷ кільце у флеші, наскрізь\n");
    for (unsigned i = 0; i < sizeof tests / sizeof tests[0]; i++) {
        const int ok = tests[i].run();
        printf("  %-58s %s\n", tests[i].name, ok ? "✅" : "❌");
        passed += ok;
    }
    printf("  %d passed, %d failed\n", passed, tests_failed);
    return tests_failed == 0 ? 0 : 1;
}
