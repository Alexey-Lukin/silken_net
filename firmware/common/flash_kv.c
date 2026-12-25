// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * flash_kv.c — [ARCH.28 шлях A] імплементація журнального KV (див. flash_kv.h).
 *
 * Інваріанти, на яких стоїть відновлення після power-cut; кожен судить модель
 * сторінки — firmware/test/test_flash_kv_model.c:
 *   I1. Елемент — один dw. Обірване програмування лишає dw, що читається
 *       стертим, сміттям (його ловить crc16 і мовчки скіпає) або з ECC double
 *       error — тоді на WL NMI, і перевірене читання віддає 0
 *       (common/flash_eccd.h), а 0 не є ні записом, ні заголовком, ні стертим.
 *       Курсор запису стає ЗА останнім нестертим dw: дірка посередині (dw, що
 *       після обриву чи відмови читається 0xFF…FF) не ховає новіших записів.
 *       Такий dw на WL може виглядати стертим, а запису не приймати чи прийняти
 *       хибно: наш висновок з RM0461 §3.3.8 (програмуються 72 біти разом з ECC,
 *       а нестертий dw дає PROGERR); судить стенд обривів. Тож чи запис ліг, каже
 *       лише перечитане, не HAL (kv_program).
 *   I2. FINI-заголовок програмиться ОСТАННІМ — сторінка без FINI ніколи
 *       не стає авторитетною.
 *   I3. Стара сторінка стирається лише ПІСЛЯ FINI нової. Обрив того стирання
 *       може лишити валідні заголовки на обох: ціла тоді лише та, чия seq
 *       вища, — вона й виграє. Відмова стирання голови не міняє: RAM стає на
 *       нову сторінку ДО нього, а Mount через сусідку не здається.
 *   I4. Одне хибне читання — не вирок: kv_read читає двічі, а розійшлось —
 *       судить третє. Нуль замість справного dw міг би дати запізнілий NMI чужого
 *       порваного: це припущення, судить його стенд обривів (стелі flash_eccd.h).
 *       Глю, віддаючи нуль, скидає кеш даних, — тож повтор іде у Flash. Сміття
 *       без ECC-помилки повтор узяв би з кешу тим самим (RM0461 §3.3.5); звідки
 *       йому взятись у справному dw, не знаємо.
 * Стелі:
 *   · мертвий dw ЗАГОЛОВКА (0 чи 1) спиняє ущільнення на свою сторінку: журнал
 *     заповнюється й замовкає, підтверджене ціле, а кожна спроба коштує двох
 *     стирань. Так само — пара мертвих dw поспіль у тілі. Поодинокий dw тіла
 *     оминають, хоч би якого він роду: не бере запису — лягає наступний слот;
 *     не стирається — його гасять нулем (kv_page_ready), а ціна — ще одне
 *     стирання на кожне ущільнення сюди;
 *   · погашений нуль курсору не тримає, а порваний запис за стертим dw виглядає
 *     так само: HAL відмовив справному dw, наступний запис урвав скид, і той
 *     читається аж із другого старту — підтверджене губиться (проба — 21 із
 *     6356 таких збігів; межа лічильника кадрів від цього назад не йде);
 *   · FINI, який обрив лишив читатись через раз (чи буває таке, лічить стенд
 *     обривів — передостаннє число `#T`): Mount, заставши дві валідні, одразу переносить журнал на свіжу
 *     сторінку, та другий обрив посеред перенесення губить усе. На першому
 *     форматі другої валідної немає, тож немає й перенесення.
 */
#include <string.h>

#include "flash_kv.h"
#include "silken_crc.h"

#define KV_PAGE_MAGIC 0x534B5631u /* "SKV1" */
#define KV_FINI_MAGIC 0x46494E49u /* "FINI" */
#define KV_REC_FLAGS  0xA5u
#define KV_ERASED_DW  0xFFFFFFFFFFFFFFFFull
#define KV_HDR_DWS    2u
_Static_assert(KV_REC_FLAGS != 0u && KV_PAGE_MAGIC != 0u && KV_FINI_MAGIC != 0u,
               "[FW.70] 0 = нечитабельний dw (flash_eccd.h) — прапорці й магії ненульові");

/* ── Пакування ──────────────────────────────────────────────────────── */

static uint16_t kv_crc16(uint32_t value, uint8_t key, uint8_t flags)
{
    uint8_t b[6] = {
        (uint8_t)(value >> 24), (uint8_t)(value >> 16),
        (uint8_t)(value >> 8),  (uint8_t)value,
        key, flags
    };
    return Silken_Crc16_Ccitt(b, sizeof b);
}

static uint64_t kv_pack_rec(uint8_t key, uint32_t value)
{
    uint16_t crc = kv_crc16(value, key, KV_REC_FLAGS);
    return ((uint64_t)value << 32) | ((uint64_t)key << 24) |
           ((uint64_t)KV_REC_FLAGS << 16) | crc;
}

static int kv_unpack_rec(uint64_t dw, uint8_t *key, uint32_t *value)
{
    if (dw == KV_ERASED_DW) return 0;
    uint8_t  k     = (uint8_t)(dw >> 24);
    uint8_t  flags = (uint8_t)(dw >> 16);
    uint16_t crc   = (uint16_t)dw;
    uint32_t v     = (uint32_t)(dw >> 32);
    if (flags != KV_REC_FLAGS) return 0;
    if (crc != kv_crc16(v, k, flags)) return 0;
    if (k < FLASH_KV_KEY_MIN || k > FLASH_KV_KEY_MAX) return 0;
    *key = k;
    *value = v;
    return 1;
}

static uint64_t kv_pack_hdr(uint32_t magic, uint16_t seq)
{
    uint8_t b[6] = {
        (uint8_t)(magic >> 24), (uint8_t)(magic >> 16),
        (uint8_t)(magic >> 8),  (uint8_t)magic,
        (uint8_t)(seq >> 8),    (uint8_t)seq
    };
    uint16_t crc = Silken_Crc16_Ccitt(b, sizeof b);
    return ((uint64_t)magic << 32) | ((uint64_t)seq << 16) | crc;
}

static int kv_unpack_hdr(uint64_t dw, uint32_t expect_magic, uint16_t *seq)
{
    if (dw == KV_ERASED_DW) return 0;
    uint32_t magic = (uint32_t)(dw >> 32);
    uint16_t s     = (uint16_t)(dw >> 16);
    if (magic != expect_magic) return 0;
    if (dw != kv_pack_hdr(magic, s)) return 0;
    *seq = s;
    return 1;
}

/* ── Доступ до сторінок ─────────────────────────────────────────────── */

static uint32_t kv_off(const FlashKv *kv, uint8_t page, uint16_t dw_idx)
{
    return ((uint32_t)page * kv->page_dws + dw_idx) * 8u;
}

/* I4: двічі однаково — так і є, розійшлось — судить третє. */
static uint64_t kv_read(const FlashKv *kv, uint8_t page, uint16_t dw_idx)
{
    const uint32_t off = kv_off(kv, page, dw_idx);
    const uint64_t dw = kv->ops->read_dw(kv->io, off);
    return kv->ops->read_dw(kv->io, off) == dw ? dw : kv->ops->read_dw(kv->io, off);
}

/* Запрограмувати. Відповідь HAL — не доказ ні в той бік, ні в той: dw, який лише читався стертим, міг лягти
 * хибно, а FINI, що ліг попри «ні», стерли б — і обрив того стирання лишив би заголовок із вищою seq над
 * напівстертим тілом. Кеш даних після запису скидає глю: інакше перечитування віддало б бажане, а не записане
 * (RM0461 §3.3.8). Хибне гасять нулем — єдиним, що WL бере поверх записаного (там само): FINI невдалого ущільнення,
 * прочитавшись згодом, вищою seq поховав би все, що підтверджено після нього. Гасять лише своє, як logj_put журналу. */
static int kv_program(const FlashKv *kv, uint8_t page, uint16_t dw_idx, uint64_t dw)
{
    const int took = kv->ops->program_dw(kv->io, kv_off(kv, page, dw_idx), dw);
    if (kv_read(kv, page, dw_idx) == dw) return 1;
    if (took) (void)kv->ops->program_dw(kv->io, kv_off(kv, page, dw_idx), 0u);
    return 0;
}

/* Дописати елемент. Курсор рухається й на відмові (як logj_put журналу логера): dw міг лишитись недописаним, а
 * поверх записаного WL бере лише нуль, тож кожен наступний запис падав би в те саме місце. Одна повторна
 * спроба — у наступному слоті. */
static int kv_append(const FlashKv *kv, uint8_t page, uint16_t *idx, uint8_t key, uint32_t value)
{
    const uint64_t rec = kv_pack_rec(key, value);
    for (uint8_t attempt = 0; attempt < 2u && *idx < kv->page_dws; attempt++) {
        if (kv_program(kv, page, (*idx)++, rec)) return 1;
    }
    return 0;
}

/* Стан сторінки: 0 = не авторитетна, 1 = повна валідна (SKV1+FINI). */
static int kv_page_valid(const FlashKv *kv, uint8_t page, uint16_t *seq)
{
    uint16_t s0 = 0, s1 = 0;
    if (!kv_unpack_hdr(kv_read(kv, page, 0), KV_PAGE_MAGIC, &s0)) return 0;
    if (!kv_unpack_hdr(kv_read(kv, page, 1), KV_FINI_MAGIC, &s1)) return 0;
    if (s0 != s1) return 0;
    *seq = s0;
    return 1;
}

/* Курсор — за останнім нестертим dw (I1). Нуль, перед яким стерте, — погашений dw, що не стирається (kv_page_ready):
 * курсору він не тримає, інакше кожен старт лишав би від сторінки тільки хвіст за ним. */
static uint16_t kv_scan_write_idx(const FlashKv *kv, uint8_t page)
{
    for (uint16_t i = kv->page_dws; i > KV_HDR_DWS; i--) {
        const uint64_t dw = kv_read(kv, page, (uint16_t)(i - 1u));
        if (dw == KV_ERASED_DW || (dw == 0u && kv_read(kv, page, (uint16_t)(i - 2u)) == KV_ERASED_DW)) continue;
        return i;
    }
    return KV_HDR_DWS;
}

/* ── API ────────────────────────────────────────────────────────────── */

int FlashKv_Mount(FlashKv *kv, const FlashKvOps *ops, void *io, uint16_t page_dws)
{
    if (!kv || !ops || page_dws <= KV_HDR_DWS) return 0;
    kv->ops = ops;
    kv->io = io;
    kv->page_dws = page_dws;

    uint16_t seq0 = 0, seq1 = 0;
    const int v0 = kv_page_valid(kv, 0, &seq0);
    const int v1 = kv_page_valid(kv, 1, &seq1);

    if (v0 && v1) {
        /* Power-cut після FINI нової, до erase старої: вища seq виграє.
         * (u16-wrap тут не страшний: 10k endurance ≪ 65535 поколінь.) */
        kv->active = (uint8_t)((seq1 > seq0) ? 1 : 0);
        kv->seq = kv->active ? seq1 : seq0;
    } else if (v0 || v1) {
        kv->active = (uint8_t)(v1 ? 1 : 0);
        kv->seq = v1 ? seq1 : seq0;
        /* Сусідка без FINI = обірваний compact → прибрати недобудову: прочитайся її FINI згодом, вища seq поховала
         * б усе, записане відтоді. Чистої не чіпати: у Standby (FW.54) старт — кожне пробудження. */
        uint8_t other = (uint8_t)(1u - kv->active);
        if (kv_read(kv, other, 0) != KV_ERASED_DW) (void)kv->ops->erase_page(kv->io, other);
    } else {
        /* Перше життя (або подвійна руїна): формат сторінки 0 — те саме ущільнення, лише порожнього, — з його
         * повторами: одна відмова не сміє лишити вузол без журналу до скиду. Не взялась і з ними (мертвий
         * заголовок) — формат другої: інакше журнал мовчав би від першого дня. */
        kv->active = 1;
        kv->seq = 0;
        kv->write_idx = KV_HDR_DWS;
        if (FlashKv_Compact(kv)) return 1;
        kv->active = 0;
        return FlashKv_Compact(kv);
    }

    kv->write_idx = kv_scan_write_idx(kv, kv->active);
    /* Обрив застав дві валідні — може, і посеред самого FINI, а тоді він читається через раз. Доки читається,
     * перенести журнал на стару сторінку: ущільнення стирає спершу її, тоді сумнівну. */
    if (v0 && v1) (void)FlashKv_Compact(kv);
    return 1;
}

int FlashKv_Get32(const FlashKv *kv, uint8_t key, uint32_t *out)
{
    if (!kv || !out) return 0;
    int found = 0;
    /* Прямий скан, останній валідний виграє — O(сторінка), без RAM-індексу
     * (RAM Солдата дорожча за лічені сотні читань flash). */
    for (uint16_t i = KV_HDR_DWS; i < kv->write_idx; i++) {
        uint8_t k; uint32_t v;
        if (kv_unpack_rec(kv_read(kv, kv->active, i), &k, &v) && k == key) {
            *out = v;
            found = 1;
        }
    }
    return found;
}

int FlashKv_Put32(FlashKv *kv, uint8_t key, uint32_t val)
{
    if (!kv) return 0;
    if (key < FLASH_KV_KEY_MIN || key > FLASH_KV_KEY_MAX) return 0;
    return kv_append(kv, kv->active, &kv->write_idx, key, val);   /* повна сторінка — 0, спершу Compact */
}

uint16_t FlashKv_FreeSlots(const FlashKv *kv)
{
    return (uint16_t)(kv->page_dws - kv->write_idx);
}

/* Чи можна складати журнал на цій сторінці: стерта вся. Перевірка дешевша за зайвий erase: у ping-pong steady-state
 * ціль уже чиста, і пропуск вдвічі ріже wear. Нестертий dw тіла після вдалого стирання (erased) — знос, який
 * повториться й наступного разу, тож сторінки він не бракує: його гасять нулем, єдиним, що WL бере поверх записаного
 * (RM0461 §3.3.8), і запис його обмине. Не гасити не можна: старий запис, який він тримає, переграв би новіший. */
static int kv_page_ready(const FlashKv *kv, uint8_t page, int erased)
{
    for (uint16_t i = 0; i < kv->page_dws; i++) {
        uint8_t k; uint32_t v;
        if (kv_read(kv, page, i) == KV_ERASED_DW) continue;
        if (!erased || i < KV_HDR_DWS) return 0;
        (void)kv->ops->program_dw(kv->io, kv_off(kv, page, i), 0u);
        if (kv_unpack_rec(kv_read(kv, page, i), &k, &v)) return 0;
    }
    return 1;
}

/* Скласти на чистій dst живі ключі й FINI: 1 = сторінка авторитетна, *dst_idx — перший вільний dw. */
static int kv_build_page(const FlashKv *kv, uint8_t dst, uint16_t new_seq, uint16_t *dst_idx)
{
    if (!kv_program(kv, dst, 0, kv_pack_hdr(KV_PAGE_MAGIC, new_seq))) return 0;

    /* Скан із кінця: перша зустріч ключа = найсвіжіше значення; бачені
     * ключі — у бітмапі на стеку (256 біт = 32 Б, нуль RAM-статики). */
    uint8_t  seen[32];
    memset(seen, 0, sizeof seen);
    *dst_idx = KV_HDR_DWS;

    for (uint16_t i = kv->write_idx; i > KV_HDR_DWS; i--) {
        uint8_t k; uint32_t v;
        if (!kv_unpack_rec(kv_read(kv, kv->active, (uint16_t)(i - 1u)), &k, &v)) continue;
        if (seen[k >> 3] & (uint8_t)(1u << (k & 7u))) continue;
        seen[k >> 3] |= (uint8_t)(1u << (k & 7u));
        if (!kv_append(kv, dst, dst_idx, k, v)) return 0;
    }
    /* I2: FINI останнім — лише тепер нова сторінка авторитетна. */
    return kv_program(kv, dst, 1, kv_pack_hdr(KV_FINI_MAGIC, new_seq));
}

int FlashKv_Compact(FlashKv *kv)
{
    if (!kv) return 0;
    const uint8_t  old = kv->active, dst = (uint8_t)(1u - old);
    const uint16_t new_seq = (uint16_t)(kv->seq + 1u);
    uint16_t       dst_idx = KV_HDR_DWS;

    /* Перша спроба — без стирання: ціль зазвичай уже чиста. Далі — завжди зі стиранням: недописане вдруге не
     * програмують, а dw, який лише читається стертим (слід обірваного стирання), рятує тільки воно. */
    for (uint8_t attempt = 0; attempt < 3u; attempt++) {
        const int erased = attempt && kv->ops->erase_page(kv->io, dst);
        if (!kv_page_ready(kv, dst, erased) || !kv_build_page(kv, dst, new_seq, &dst_idx)) continue;
        /* I3: RAM — на нову сторінку ДО стирання старої: інакше, відмов воно, записи йшли б туди, куди Mount
         * уже не дивиться. */
        kv->active = dst;
        kv->seq = new_seq;
        kv->write_idx = dst_idx;
        (void)kv->ops->erase_page(kv->io, old);
        return 1;
    }
    return 0;
}
