// SPDX-License-Identifier: AGPL-3.0-or-later
/*
 * helium_mac.c — [ARCH.34] adapter: Helium_Mac_SendSos поверх vendored
 * LoRaMac-node (LmHandler). Викликач — queen_helium_lorawan_uplink()
 * (main.c), який ВЖЕ тримає всю hard-rule обв'язку сліпоти (IWDG pre/post,
 * повернення вух + ECB, вирок бюджету) — тут лише LoRaWAN-епізод.
 *
 * Модель епізоду (SOS-only профіль, lorawan_conf.h):
 *   Init(раз) → Join OTAA force → тугий цикл LmHandlerProcess+таймери →
 *   Send unconfirmed 12 Б → цикл до TxDone → персист DevNonce.
 * Контекст сесії ЕФЕМЕРНИЙ (fresh join щоепізоду — legal 1.0.4; сесійні
 * ключі народжуються заново). Єдине, що LNS вимагає монотонним МІЖ
 * join'ами, — DevNonce: один u32 у Queen flash_kv (ключ 0x30) через
 * MIB_NVM_CTXS. Без KV-біндінгу епізод деградує: MAC щоепізоду починає з
 * нуля, тож кожен join несе той самий номер, і після першого прийнятого
 * LNS відхиляє решту — і без ребуту теж (residual → 00_07 ARCH.34).
 *
 * IWDG всередині НЕ годуємо свідомо: deadline ≤ 20 с < вікно пса 26.6 с —
 * якщо цикл завис глибше за deadline, пес і МАЄ вкусити (канон 02_05 §6.1).
 */
#include "../helium_sos.h"
#include "../../common/flash_kv.h"
#include "../../common/lora_phy.h"

#include "platform.h"
#include "lorawan_conf.h"
#include "soft_timer.h"
#include "lora_info.h"
#include "LmHandler.h"
#include "LoRaMac.h"
#include "radio.h"

#define HELIUM_SOS_FPORT        2u
#define HELIUM_KV_KEY_DEVNONCE  0x30u /* Queen KV-простір 0x30+ (00_07 ARCH.34) */

/* ── потужність детуру — під тією ж стелею, що P2P Королеви ───────────────
 * MAC рахує провідну як floor(MaxEIRP − 2·індекс − підсилення антени)
 * (RegionCommonComputeTxPower); без підсилення він бере дефолт регіону 2.15 дБі,
 * тож на індексі 0 провідна вийшла б +13 дБм — з 5-dBi антеною Королеви ЕВП
 * 15.85 дБм, понад стелю 25 мВт (certification_roadmap §2.3). Тож MAC знає справжнє підсилення
 * (LORA_PHY_QUEEN_ANTENNA_GAIN_CDBI), а індекс тримає провідну не вище
 * LORA_PHY_TX_POWER_DBM_QUEEN — того самого числа, що в P2P-тракті, бо PA один.
 * Крок індексу EU868 — 2 дБ, тож детур на 1 дБ тихіший за P2P (+9 проти +10).
 * MaxEIRP — EU868_DEFAULT_MAX_EIRP (RegionEU868.h), у сотих дБ. */
#define HELIUM_EU868_MAX_EIRP_CDBM  1600
#define HELIUM_TX_POWER_HEADROOM_CDB \
    ( HELIUM_EU868_MAX_EIRP_CDBM - LORA_PHY_QUEEN_ANTENNA_GAIN_CDBI - LORA_PHY_TX_POWER_DBM_QUEEN * 100 )
#define HELIUM_TX_POWER_INDEX \
    ( HELIUM_TX_POWER_HEADROOM_CDB > 0 ? ( HELIUM_TX_POWER_HEADROOM_CDB + 199 ) / 200 : 0 )
_Static_assert( HELIUM_EU868_MAX_EIRP_CDBM - 200 * HELIUM_TX_POWER_INDEX - LORA_PHY_QUEEN_ANTENNA_GAIN_CDBI
                    <= LORA_PHY_TX_POWER_DBM_QUEEN * 100,
                "LoRaWAN detour conducted power above the Queen's ratified ceiling (00_07 ARCH.34)" );

/* ── стеля ефіру одного епізоду ───────────────────────────────────────────
 * Детур лежить у тій самій смузі 868.0–868.6, що P2P Королеви, а EN 300 220-1
 * п. 5.4.1 міряє робочий цикл на всю смугу — бюджет 1 % у них ОДИН, і веде його
 * tx_duty.h (main.c питає цю стелю до епізоду й списує її після). Епізод —
 * щонайбільше JoinRequest і один unconfirmed uplink на DR_0 (EU868: SF12, BW125,
 * CR 4/5, преамбула 8, CRC — параметри, з якими RegionEU868 сам рахує ефір);
 * FOpts — за стелею LoRaWAN 15 Б, тож стеля ніколи не нижча за справжній ефір. */
#define HELIUM_JOIN_REQUEST_LEN  23u
#define HELIUM_UPLINK_MAX_LEN    ( 13u + 15u + HELIUM_SOS_WIRE_LEN )
#define HELIUM_DR0_SF            12u
#define HELIUM_DR0_BW            0u  /* 125 кГц у кодуванні Radio_s */
#define HELIUM_DR0_CR            1u  /* 4/5 */
#define HELIUM_DR0_PREAMBLE      8u

/* LC1|LC2|LC3 — канали 0..2 EU868 (868.1/.3/.5), `EU868_JOIN_CHANNELS` регіону. */
#define HELIUM_SOS_CHANNELS_MASK ( ( uint16_t )0x0007u )

uint32_t Helium_Mac_Episode_Air_Max_Ms( void )
{
    return Radio.TimeOnAir( MODEM_LORA, HELIUM_DR0_BW, HELIUM_DR0_SF, HELIUM_DR0_CR,
                            HELIUM_DR0_PREAMBLE, false, HELIUM_JOIN_REQUEST_LEN, true )
         + Radio.TimeOnAir( MODEM_LORA, HELIUM_DR0_BW, HELIUM_DR0_SF, HELIUM_DR0_CR,
                            HELIUM_DR0_PREAMBLE, false, HELIUM_UPLINK_MAX_LEN, true );
}

/* ── стан епізоду (single-threaded main loop) ─────────────────────────── */
static uint8_t  g_initialized;
static uint8_t  g_joined;
static uint8_t  g_tx_done;
static FlashKv *g_kv; /* NULL до bench-mount — DevNonce ephemeral */

/* ── джерело часу для soft_timer/systime ──────────────────────────────── */
#if defined(STM32WLE5xx) || defined(USE_HAL_DRIVER)
#include "stm32wlxx_hal.h"
uint32_t Soft_Timer_Now_Ms( void ) { return HAL_GetTick( ); }
/* IRQ справжній; __WFI дрімає між подіями — SysTick (1 кГц, живить
 * HAL_GetTick) будить щомс, тож полінг-таймери НЕ просипають вікна,
 * а 20-секундний епізод не палить ядро даремно. */
#define HELIUM_PUMP_RADIO_HOOK( ) __WFI( )
#else
/* host-збірка: тік і відкладені radio-події (IRQ-сурогат) дає тест-харнес */
extern uint32_t Helium_Test_Tick_Ms( void );
extern void     Helium_Test_Pump_Radio( void );
uint32_t Soft_Timer_Now_Ms( void ) { return Helium_Test_Tick_Ms( ); }
#define HELIUM_PUMP_RADIO_HOOK( ) Helium_Test_Pump_Radio( )
#endif

/* ── LmHandler callbacks ──────────────────────────────────────────────── */
static uint8_t GetBatteryLevel( void ) { return 254u; } /* Queen на LiFePO4-мережі */
static int16_t GetTemperature( void )  { return 0; }

static void GetUniqueId( uint8_t *id )
{
#if defined(STM32WLE5xx) || defined(USE_HAL_DRIVER)
    /* DevEUI з 96-bit HW UID (та сама база, що UNPROV-fallback Queen UID);
     * UID_BASE — CMSIS-константа кремнію, не магічна адреса. */
    const uint8_t *uid = (const uint8_t *)UID_BASE;
    for ( int i = 0; i < 8; i++ ) id[i] = uid[i];
#else
    for ( int i = 0; i < 8; i++ ) id[i] = (uint8_t)( 0xA0u + i );
#endif
}

static void GetDevAddr( uint32_t *devAddr ) { *devAddr = 0u; } /* OTAA: LNS призначить */

// cppcheck-suppress constParameterCallback // ABI LmHandlerCallbacks_t — const зламав би тип поля
static void OnJoinRequest( LmHandlerJoinParams_t *params )
{
    if ( params != NULL && params->Status == LORAMAC_HANDLER_SUCCESS ) {
        g_joined = 1u;
    }
}

/* Кінець кадру — лише підтвердження ДАНИХ (MCPS, після RX-вікон): LmHandler кличе
 * цей самий колбек і на підтвердження JOIN (MLME), і тоді очікування uplink'у
 * виходило б одразу, а main.c обривав би кадр в ефірі (`Radio_Reinit_RawLoRa_868MHz`). */
// cppcheck-suppress constParameterCallback // ABI LmHandlerCallbacks_t — const зламав би тип поля
static void OnTxData( LmHandlerTxParams_t *params )
{
    if ( params != NULL && params->IsMcpsConfirm ) {
        g_tx_done = 1u;
    }
}

/* Решта — свідомі no-op: SOS не приймає downlink-даних (RX-вікна MAC
 * відпрацьовує сам), клас не міняємо, beacon/ClockSync вимкнені конфігом. */
static void OnMacProcess( void ) { }
static void OnNvmDataChange( LmHandlerNvmContextStates_t s ) { ( void )s; }
static void OnRestoreContextRequest( void *nvm, uint32_t n ) { ( void )nvm; ( void )n; }
static void OnStoreContextRequest( void *nvm, uint32_t n ) { ( void )nvm; ( void )n; }
static void OnNetworkParametersChange( CommissioningParams_t *p ) { ( void )p; }
static void OnRxData( LmHandlerAppData_t *d, LmHandlerRxParams_t *p ) { ( void )d; ( void )p; }
static void OnClassChange( DeviceClass_t c ) { ( void )c; }
static void OnBeaconStatusChange( LmHandlerBeaconParams_t *p ) { ( void )p; }
static void OnSysTimeUpdate( void ) { }
static void OnTxPeriodicityChanged( uint32_t p ) { ( void )p; }
static void OnTxFrameCtrlChanged( LmHandlerMsgTypes_t m ) { ( void )m; }
static void OnPingSlotPeriodicityChanged( uint8_t p ) { ( void )p; }
static void OnSystemReset( void ) { }

static LmHandlerCallbacks_t g_callbacks = {
    .GetBatteryLevel              = GetBatteryLevel,
    .GetTemperature               = GetTemperature,
    .GetUniqueId                  = GetUniqueId,
    .GetDevAddr                   = GetDevAddr,
    .OnRestoreContextRequest      = OnRestoreContextRequest,
    .OnStoreContextRequest        = OnStoreContextRequest,
    .OnMacProcess                 = OnMacProcess,
    .OnNvmDataChange              = OnNvmDataChange,
    .OnNetworkParametersChange    = OnNetworkParametersChange,
    .OnJoinRequest                = OnJoinRequest,
    .OnTxData                     = OnTxData,
    .OnRxData                     = OnRxData,
    .OnClassChange                = OnClassChange,
    .OnBeaconStatusChange         = OnBeaconStatusChange,
    .OnSysTimeUpdate              = OnSysTimeUpdate,
    .OnTxPeriodicityChanged       = OnTxPeriodicityChanged,
    .OnTxFrameCtrlChanged         = OnTxFrameCtrlChanged,
    .OnPingSlotPeriodicityChanged = OnPingSlotPeriodicityChanged,
    .OnSystemReset                = OnSystemReset,
};

static uint8_t g_lmh_data_buffer[64]; /* 12 Б SOS + запас MAC-команд */

static LmHandlerParams_t g_params = {
    .ActiveRegion        = LORAMAC_REGION_EU868,
    .DefaultClass        = CLASS_A,
    .AdrEnable           = false,       /* SOS = фіксований DR, не оптимізація */
    .IsTxConfirmed       = LORAMAC_HANDLER_UNCONFIRMED_MSG,
    .TxDatarate          = DR_0,        /* SF12 — максимальний reach до hotspot'а */
    .TxPower             = HELIUM_TX_POWER_INDEX, /* стеля Королеви, не максимум регіону */
    .PublicNetworkEnable = true,
    .DutyCycleEnabled    = true,        /* ETSI EU868 — не обхідний */
    .DataBufferMaxSize   = sizeof g_lmh_data_buffer,
    .DataBuffer          = g_lmh_data_buffer,
    .PingSlotPeriodicity = 0,
    .RxBCTimeout         = 0,
};

/* ── DevNonce persist (MIB_NVM_CTXS → flash_kv) ───────────────────────── */
static LoRaMacNvmData_t *nvm_ctx( void )
{
    MibRequestConfirm_t mib;
    mib.Type = MIB_NVM_CTXS;
    if ( LoRaMacMibGetRequestConfirm( &mib ) != LORAMAC_STATUS_OK ) return NULL;
    return mib.Param.Contexts;
}

static void devnonce_restore( void )
{
    uint32_t stored;
    LoRaMacNvmData_t *nvm = nvm_ctx( );
    if ( nvm == NULL || g_kv == NULL ) return;
    if ( FlashKv_Get32( g_kv, HELIUM_KV_KEY_DEVNONCE, &stored ) ) {
        nvm->Crypto.DevNonce = (uint16_t)stored;
    }
}

/* Єдиний писач журналу Королеви, тож ущільнює він сам: Put32 цього не робить, і на повній
 * сторінці номер мовчки перестав би лягати — кожен новий епізод брав би з Flash старий, а
 * LNS відхиляє такий join як повтор. Стирання лягає на ефір JoinRequest (SF12), до TxDone,
 * тож RX-вікон не зсуває; решта викликів епізоду бачить уже збережене число й не пише. */
static void devnonce_persist( void )
{
    uint32_t stored;
    const LoRaMacNvmData_t *nvm = nvm_ctx( );
    if ( nvm == NULL || g_kv == NULL ) return;
    if ( FlashKv_Get32( g_kv, HELIUM_KV_KEY_DEVNONCE, &stored ) && stored == nvm->Crypto.DevNonce ) return;
    if ( FlashKv_NeedsCompact( g_kv, 2u ) ) ( void )FlashKv_Compact( g_kv ); /* запас — на обидві спроби Put32 */
    ( void )FlashKv_Put32( g_kv, HELIUM_KV_KEY_DEVNONCE, nvm->Crypto.DevNonce );
}

/* Контракт: вказівник живе ДОВШЕ за всі майбутні епізоди — носій мусить
 * бути static/file-scope (локальний = read-after-scope, ASan-знахідка). */
void Helium_Mac_Bind_Nvm( FlashKv *kv )
{
    g_kv = kv;
}

/* ── епізод ───────────────────────────────────────────────────────────── */
static void pump_until( const volatile uint8_t *flag, uint32_t deadline_tick )
{
    while ( !*flag &&
            (int32_t)( Soft_Timer_Now_Ms( ) - deadline_tick ) < 0 ) {
        HELIUM_PUMP_RADIO_HOOK( );
        Soft_Timer_Dispatch( );
        LmHandlerProcess( );
    }
}

int Helium_Mac_SendSos( const uint8_t sos_frame[HELIUM_SOS_WIRE_LEN],
                        uint32_t deadline_ms )
{
    uint32_t deadline_tick = Soft_Timer_Now_Ms( ) + deadline_ms;

    /* ПОВНИЙ пере-Init ЩОЕПІЗОДУ — не латч. Semtech-драйвер тримає ОДИН
     * static-вказівник events: LoRaMacInitialization біндить свою таблицю,
     * а post-episode main.c повертає Queen'ину (Radio_Reinit_RawLoRa —
     * інакше Королева ГЛУХНЕ до Солдатів назавжди, знахідка code-review
     * 2-го епізоду). Отже наступний епізод МУСИТЬ ре-біндити MAC заново;
     * DeInit best-effort (BUSY після deadline-аборту — Init однаково
     * перезбирає MacCtx; стан епізоду не переживає — ephemeral by design). */
    if ( g_initialized ) {
        ( void )LmHandlerDeInit( );
    }
    LoraInfo_Init( );
    if ( LmHandlerInit( &g_callbacks, 0x01000000u ) != LORAMAC_HANDLER_SUCCESS ) {
        return 0;
    }
    if ( LmHandlerConfigure( &g_params ) != LORAMAC_HANDLER_SUCCESS ) {
        return 0;
    }
    g_initialized = 1u;

    /* Обидва слоти: OTAA-join скидає поточне підсилення з ДЕФОЛТНОГО
     * (ResetMacParameters), а Configure щойно записав туди 2.15 регіону.
     * Не прийняв MAC підсилення — епізоду немає: дефолт дав би ЕВП понад стелю. */
    MibRequestConfirm_t gain;
    gain.Type = MIB_DEFAULT_ANTENNA_GAIN;
    gain.Param.DefaultAntennaGain = LORA_PHY_QUEEN_ANTENNA_GAIN_CDBI / 100.0f;
    if ( LoRaMacMibSetRequestConfirm( &gain ) != LORAMAC_STATUS_OK ) {
        return 0;
    }
    gain.Type = MIB_ANTENNA_GAIN;
    gain.Param.AntennaGain = LORA_PHY_QUEEN_ANTENNA_GAIN_CDBI / 100.0f;
    if ( LoRaMacMibSetRequestConfirm( &gain ) != LORAMAC_STATUS_OK ) {
        return 0;
    }
    /* Порт сертифікації (224) — вимкнено: його пакет уміє безперервну несучу з
     * потужністю з downlink'а повз індекс і підсилення вище. SOS-профілю він не
     * потрібен, а EU868 MAC вмикає його за замовчуванням. */
    MibRequestConfirm_t cert;
    cert.Type = MIB_IS_CERT_FPORT_ON;
    cert.Param.IsCertPortOn = false;
    if ( LoRaMacMibSetRequestConfirm( &cert ) != LORAMAC_STATUS_OK ) {
        return 0;
    }

    /* fresh join щоепізоду; DevNonce тягнемо З persist ДО join, назад —
     * ПІСЛЯ (LoRaMacCrypto інкрементить його на кожен JoinRequest). */
    g_joined  = 0u;
    g_tx_done = 0u;
    devnonce_restore( );
    LmHandlerJoin( ACTIVATION_TYPE_OTAA, true );
    /* Persist ОДРАЗУ: на повернення Join nonce вже інкрементнутий, а кадр
     * ще не обов'язково в ефірі — power-cut/IWDG у pump-вікні коштував би
     * спалений-але-незбережений nonce → LNS-відмова наступного join
     * (code-review). Спалити nonce, якого LNS не бачив, — нешкідливо. */
    devnonce_persist( );
    pump_until( &g_joined, deadline_tick );

    if ( !g_joined ) {
        devnonce_persist( ); /* JoinRequest уже спалив DevNonce — зберегти */
        return 0;
    }

    /* Data-uplink — лише на 868.1/.3/.5 (LC1–3, ті самі, що несуть JoinRequest):
     * CFList у JoinAccept вмикає канали мережевого плану (зазвичай 867.1–867.9), а
     * вони лежать поза смугою 868.0–868.6, де детур ділить бюджет 1 % із P2P
     * (`tx_duty.h`) і де стоїть рядок умов НКЕК (certification_roadmap §2.3). */
    static uint16_t sos_channels[6] = { HELIUM_SOS_CHANNELS_MASK };
    MibRequestConfirm_t chans;
    chans.Type = MIB_CHANNELS_MASK;
    chans.Param.ChannelsMask = sos_channels;
    if ( LoRaMacMibSetRequestConfirm( &chans ) != LORAMAC_STATUS_OK ) {
        devnonce_persist( );
        return 0;
    }

    LmHandlerAppData_t app = {
        .Port       = HELIUM_SOS_FPORT,
        .BufferSize = HELIUM_SOS_WIRE_LEN,
        .Buffer     = (uint8_t *)sos_frame,
    };
    /* allowDelayedTx=true: false вбивав би SOS миттєво, щойно duty-cycle
     * попросить зачекати, хоч MAC ще міг би встигнути у вікно; владар часу —
     * deadline_tick, не MAC. Host-звірено (мок-LNS, SF12-TOA): join+uplink
     * влазять у 20-с бюджет — duty-credit'и епізоду СВІЖІ, бо контекст MAC
     * ефемерний (fresh Init); ETSI-паузу МІЖ епізодами тримає SOS-тригер
     * (helium_sos.h), не MAC — bench-звірка на ефірі → 00_07 ARCH.34. */
    if ( LmHandlerSend( &app, LORAMAC_HANDLER_UNCONFIRMED_MSG, true )
         != LORAMAC_HANDLER_SUCCESS ) {
        devnonce_persist( );
        return 0;
    }
    pump_until( &g_tx_done, deadline_tick );

    devnonce_persist( );
    return g_tx_done ? 1 : 0;
}
