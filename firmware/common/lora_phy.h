// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * lora_phy.h — [FW.61] Базлайн raw-LoRa P2P PHY-профілю Soldier↔Queen
 * (One-Home: обидві прошивки, HAL-глю та host-тести компілюють ЦЕЙ набір —
 * без копій; модель airtime над ним — tools/firmware/lora_airtime.rb).
 *
 * ЧОМУ цей файл існує. Semtech-драйвер модуляції НЕ дефолтить: `RadioInit`
 * (extern/subghz-phy/radio_driver/radio.c) ставить лише таймери/IRQ і
 * `SUBGRF_SetTxParams(RFO_LP, 0, …)` — тобто НИЗЬКОПОТУЖНИЙ PA на 0 дБм;
 * справжню потужність пише виключно `RadioSetTxConfig`, а SF/BW/CR/преамбулу
 * — `RadioSetTxConfig`/`RadioSetRxConfig`. Доти baseline-виклику не було
 * ЖОДНОГО (panic-шлях не рахується: він сам живе за `ARCH26_CAD_ENABLED`,
 * який у бойовій збірці нуль). Це сусід гочі «відновлюй базлайн», а не її
 * інстанс: ВІДНОВЛЮВАТИ БУЛО НІКУДИ — базлайн не існував як стан
 * (`firmware`-скіл гоча #1, нога «б»).
 *
 * Друга половина, дорожча за потужність: `SubgRf.RxContinuous` виставляє
 * ЛИШЕ `RadioSetRxConfig`, а `RadioInit` кладе його у `false`. Отже
 * Королевине «завжди слухає» (03_02 §1 — основа Проблеми Рандеву) без
 * цього виклику є RX-SINGLE, хоч би що казав `Radio.Rx(LORA_RX_INFINITE)`.
 *
 * Дім НОМІНАЛІВ — канон 03_05 §2.1 (профіль + airtime-таблиця); дім
 * енерго-сценарію, з якого взято SF і потужність, — 02_03 §9.8 Сценарій C
 * (+14 дБм @ SF9; його запас — там, не тут). Цей заголовок є
 * оголошеним ДЗЕРКАЛОМ канону для компілятора; розходження ловить
 * `ruby tools/firmware/lora_airtime.rb --assert` (HARD у docs.yml).
 *
 * ⚠️ LDRO (LowDatarateOptimize) тут НЕ константа й не наш вибір: драйвер
 * виводить його сам — `1` лише при (BW125 ∧ SF∈{11,12}) або (BW250 ∧ SF12),
 * тобто при SF9/BW125 він `0`. Будь-яка формула airtime, що вшиває LDRO=1
 * (знаменник `4·(SF−2)` замість `4·SF`), описує НЕ наш тракт.
 *
 * ⚠️ ДВА виклики ділять ОДНУ пару структур драйвера (`SubgRf.Modulation
 * Params` / `SubgRf.PacketParams`). ⛔ Але ПОРЯДОК між ними НЕ є інваріантом,
 * і доти цей коментар стверджував протилежне: `RadioSetTxConfig` не пише
 * `SubgRf.RxContinuous` взагалі (його виставляє лише `RadioSetRxConfig`), а
 * решту полів обидва пишуть ОДНАКОВО — тож переставити їх безпечно. TX-перед-RX
 * лишається КОНВЕНЦІЄЮ заради однакової форми на двох вузлах, не вимогою
 * заліза. Справжня вимога порядку одна: sync word ПЕРШИМ (він кличе SetModem
 * усередині себе).
 *
 * ⚠️ Регуляторна половина закрита цим файлом по потужності Королеви (assert у
 * блоці TX) і по смузі каналу (assert у блоці каналу); умова «антена до 2 дБі»
 * й ЕВП Солдата без обраної антени лишаються відкритими (00_07 FW.61 · ARCH.24),
 * робочий цикл Королеви тримає queen/tx_duty.h. Тут — те, що програмує
 * прошивка; чи це дозволено в ефірі, кажуть ті пункти.
 */

#ifndef SILKEN_LORA_PHY_H
#define SILKEN_LORA_PHY_H

#include <stdint.h>

/* ── Канал ──────────────────────────────────────────────────────────────
 * 868.2 МГц — raw-LoRa P2P (⚖️ делеговано 2026-09-27, certification_roadmap
 * §3.2): займана смуга 868.1375–868.2625 МГц лежить ЦІЛКОМ у 868.0–868.6 —
 * рядок 104 умов НКЕК і смуга презумпції EN 300 220-2 у Переліку стандартів.
 * ⛔ Не повертати 868.0: його займана смуга 867.9375–868.0625 нижньою половиною
 * виходить за обидві межі (assert нижче це й ловить).
 * ⛔ НЕ 868.1/.3/.5: то канали LoRaWAN-детуру Королеви (ARCH.34), і саме тому
 * після кожного детуру `Radio_Reinit_RawLoRa_868MHz()` вертає PHY сюди. Ціна
 * 868.2 — перекриття по 25 кГц із каналами 868.1 і 868.3 (sync word різний,
 * тож чужий кадр не декодується; втрата SNR на прийомі не зміряна — стенд). */
#define LORA_PHY_FREQ_HZ               868200000u

/* ── Модуляція (Semtech-кодування аргументів SetTx/SetRxConfig) ──────── */
/* datarate: SF9 — Сценарій C 02_03 §9.8. */
#define LORA_PHY_SF                    9u
/* bandwidth: 0 = 125 кГц (1 = 250, 2 = 500). */
#define LORA_PHY_BW                    0u
#define LORA_PHY_BW_HZ                 125000u
/* Займана смуга — у межах 868.0–868.6 МГц (рядок 104 НКЕК · презумпція
 * EN 300 220-2). Зсув частоти чи ширини, що виводить емісію за смугу, —
 * помилка компіляції в обох прошивках і host-тестах, а не питання уважності. */
_Static_assert(LORA_PHY_FREQ_HZ - LORA_PHY_BW_HZ / 2u >= 868000000u &&
               LORA_PHY_FREQ_HZ + LORA_PHY_BW_HZ / 2u <= 868600000u,
               "LoRa P2P occupied band outside 868.0-868.6 MHz (00_07 ARCH.24)");
/* coderate: 1 = 4/5 (2 = 4/6, 3 = 4/7, 4 = 4/8). Це й є FEC LoRa: окремого кодера поверх не
 * будуємо — 03_05 §2.1 ⛔, скіл firmware #28; 4/8 коштує ×1.6 символів навантаження. */
#define LORA_PHY_CR                    1u
/* bandwidthAfc — FSK-поле; для LoRa драйвер його ігнорує. */
#define LORA_PHY_BW_AFC                0u

/* T_sym = 2^SF / BW. При SF9/BW125 = 4096 мкс — та сама величина, на якій
 * стоїть CAD-преамбульна математика (cad_sniff.h тримає static-assert). */
#define LORA_PHY_T_SYM_US              (((1u << LORA_PHY_SF) * 1000000u) / LORA_PHY_BW_HZ)

/* Sync word: `false` = LoRa PRIVATE (0x1424). ⛔ Не оздоба й не дефолт —
 * це ЄДИНИЙ вимір PHY, який LoRaWAN-детур міняє НЕЗВОРОТНО для нас:
 * `LoRaMac` кличе `Radio.SetPublicNetwork(true)` → у чіп їде 0x3444, а
 * `Radio.Init` скидає лише RAM-прапорець (`SubgRf.PublicNetwork`), регістр
 * не чіпаючи. `RadioSetModem` переписує слово ЛИШЕ коли `Current !=
 * Previous` — після `Init` вони рівні, тож пропускає. Отже без явного
 * виклику Королева лишилась би слухати публічним словом, а Солдати шлють
 * приватним: вуха відкриті, тракт чужий. */
#define LORA_PHY_PUBLIC_NETWORK        false

/* ── Пакет ──────────────────────────────────────────────────────────────
 * Преамбула 8 симв — вона ж ЦІЛЬ обов'язкового відновлення після
 * PANIC-TX (cad_sniff.h `CAD_PREAMBLE_DEFAULT_SYMBOLS`, 02_03 §9.10 п.4). */
#define LORA_PHY_PREAMBLE_SYMBOLS      8u
/* fixLen=0 → explicit header (довжина їде в ефір; Королева маршрутизує
 * кадри ЗА ДОВЖИНОЮ — 16B control ⊥ 30B air ⊥ climate, 03_05 §2.1). */
#define LORA_PHY_FIX_LEN               false
#define LORA_PHY_CRC_ON                true
#define LORA_PHY_IQ_INVERTED           false
#define LORA_PHY_FREQ_HOP_ON           false
#define LORA_PHY_HOP_PERIOD            0u

/* ── TX ─────────────────────────────────────────────────────────────────
 * Потужність — друге поле профілю, що РІЗНИТЬСЯ між вузлами (⚖️ founder
 * 2026-09-24, 00_07 FW.61), тож шов бере її аргументом, як RX — rxContinuous:
 *   Солдат   +14 дБм — Сценарій C (02_03 §9.6/§9.8). ⛔ НЕ +22: той сценарій
 *     списано (негативний енергобаланс, 02_03 §9.5).
 *   Королева +10 дБм — стеля ЕВП НКЕК для SRD 868.0–868.6 МГц при її 5-dBi
 *     антені (assert нижче). Вона здебільшого ПРИЙМАЄ, а стеля ЕВП на прийом
 *     не діє, тож підсилення антени лишається на всьому uplink; ціна — −4 дБ
 *     downlink (OTA · beacon · CMD). [transitional] остаточне число — після
 *     виміру ЕВП на стенді (00_07 FW.61, 👤 radio-bench). */
#define LORA_PHY_TX_POWER_DBM_SOLDIER  14
#define LORA_PHY_TX_POWER_DBM_QUEEN    10

/* ЕВП = провідна + підсилення антени − 2.15 (дБі → дБд), у сотих дБ, щоб
 * лишитись у цілих: 10 + 5 − 2.15 = 12.85 дБм, запас ≈ 1.1 дБ під незвірений
 * допуск PA. Підсилення — дзеркало 02_05 §7 (антена 5 dBi), стеля — постанова
 * НКЕК № 361 (25 мВт = 13.98 дБм ЕВП, certification_roadmap §2). ⚠️ Втрати
 * кабелю не віднімаються (у дереві не специфіковані), тож оцінка консервативна.
 * ⛔ Assert судить лише ПОТУЖНІСТЬ: умову «антена до 2 дБі» рядка 104 тієї ж
 * постанови він не бачить — який із рядків наш, розсуджує НКЕК (00_07 ARCH.24). */
#define LORA_PHY_QUEEN_ANTENNA_GAIN_CDBI 500
#define LORA_PHY_SRD_ERP_MAX_CDBM        1398
_Static_assert(LORA_PHY_TX_POWER_DBM_QUEEN * 100 + LORA_PHY_QUEEN_ANTENNA_GAIN_CDBI - 215
                   <= LORA_PHY_SRD_ERP_MAX_CDBM,
               "Queen ERP above the NKEK SRD ceiling 13.98 dBm (00_07 FW.61)");

/* Солдат: антени ще не обрано (00_07 HW.17), тож assert судить пару «потужність ×
 * СТЕЛЯ вимоги до антени» — 2 дБі з вимог 02_01 §5.2 (який рядок постанови НКЕК
 * наш — ARCH.24, як і в Королеви): 14 + 2 − 2.15 = 13.85 дБм. Запас лише 0.13 дБ,
 * і незвірений допуск PA його з'їсть — число дає вимір ЕВП на стенді (00_07 FW.61).
 * Обраної антени assert не бачить (її судять HFSS/VNA), а підняти потужність
 * Солдата чи саму стелю без перерахунку тепер не вийде. */
#define LORA_PHY_SOLDIER_ANTENNA_GAIN_MAX_CDBI 200
_Static_assert(LORA_PHY_TX_POWER_DBM_SOLDIER * 100 + LORA_PHY_SOLDIER_ANTENNA_GAIN_MAX_CDBI - 215
                   <= LORA_PHY_SRD_ERP_MAX_CDBM,
               "Soldier ERP above the NKEK SRD ceiling 13.98 dBm at the antenna gain ceiling (00_07 HW.17)");
/* timeout драйвера, мс. [transitional] 0 успадковано з panic-шляху й
 * означає «без програмного TX-таймауту» — TX закриває TxDone-IRQ. Числа
 * тут не вигадуємо: скільки має бути, каже вимір TxDone-латентності на
 * кремнії → 00_07 FW.61 (👤 radio-bench). */
#define LORA_PHY_TX_TIMEOUT_MS         0u

/* Запас після ефіру кадру, мс — скільки ще чекати ПОНАД `Radio.TimeOnAir`,
 * перш ніж дати радіо наступну команду (`lora_phy_apply.h` `Lora_Phy_Send`).
 * Кадр стартує не в мить `Radio.Send`, а після пробудження TCXO: ≤ 2 мс у
 * NT2016SF вузла (02_01 §3.1 поз. 16), ~5 мс у модулі LoRa-E5 Королеви
 * (оцінка Zephyr — скіл firmware гоча #21 і docs/protocols/hardware/rf_frontend_forks.md; з трекера FW.46 вона пішла 2026-09-29), плюс мілісекундна гранулярність HAL_Delay.
 * Ціна запасу — стільки ж запізнюється вухо Солдата після власного TX; рефлекс
 * Королеви, що стартує раніше, втрачає ≤ 10 мс своєї 32.8-мс преамбули.
 * [transitional] точний кінець дає TxDone-IRQ, який жодна прошивка ще не
 * реєструє; його латентність — вимір стенда (00_07 FW.61, 👤 radio-bench). */
#define LORA_PHY_TX_GUARD_MS           10u

/* ── RX ─────────────────────────────────────────────────────────────────
 * symbTimeout=0 → `SUBGRF_SetLoRaSymbNumTimeout(0)` = символьний таймаут
 * вимкнено (потрібне саме для безперервного слухання). payloadLen для
 * LoRa-RX драйвер ігнорує (ставить `MaxPayloadLength`) — 0 як маркер. */
#define LORA_PHY_RX_SYMB_TIMEOUT       0u
#define LORA_PHY_RX_PAYLOAD_LEN        0u
/* Найдовший кадр, який приймач має взяти (явний заголовок несе справжню довжину сам). Вертає його після
 * кожного власного кадру `Lora_Phy_Listen` — чому, див. там. */
#define LORA_PHY_RX_MAX_LEN            255u

/* rxContinuous — ЄДИНЕ поле профілю, що різниться між вузлами, і різниця
 * несуча:
 *   Королева — `true`: always-on listener, апаратний `SUBGRF_SetRx(0xFFFFFF)`
 *     (03_02 §1, Проблема Рандеву);
 *   Солдат — `false`: обмежене RX-вікно `Radio.Rx(LORA_RX_TIMEOUT_MS)`,
 *     бо вухо коштує енергії (02_03 §9.6). */
#define LORA_PHY_RX_CONTINUOUS_QUEEN   true
#define LORA_PHY_RX_CONTINUOUS_SOLDIER false

#endif /* SILKEN_LORA_PHY_H */
