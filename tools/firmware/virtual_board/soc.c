// SPDX-License-Identifier: AGPL-3.0-or-later
// soc.c — периферія STM32WLE5JC, якої торкаються наші образи. Джерела
// поведінки: RM0461 Rev 11, errata ES0506 Rev 5, DS13105, вендорні HAL і
// CMSIS-заголовок (firmware/extern); посилання — при місці. Звернення, якого
// модель не знає, друкується, а не ковтається.
#include "soc.h"
#include "bits.h"
#include <math.h>
#include <stdarg.h>
#include <stdlib.h>
#include <string.h>

Soc S;

double soc_seconds(void) { return (double)S.t / (double)U_HZ; }
void soc_log(const char *fmt, ...) {
  if (S.quiet)
    return;
  va_list ap;
  va_start(ap, fmt);
  fprintf(stderr, "[%14.6f pc=%08x] ", soc_seconds(), S.cpu.r[15]);
  vfprintf(stderr, fmt, ap);
  fputc('\n', stderr);
  va_end(ap);
}
static void violation(const char *fmt, ...) {
  S.n_violation++;
  if (S.n_violation > 200)
    return;
  va_list ap;
  va_start(ap, fmt);
  fprintf(stderr, "[%14.6f pc=%08x lr=%08x] ⚠ ПОРУШЕННЯ: ", soc_seconds(),
          S.cpu.r[15], S.cpu.r[14]);
  vfprintf(stderr, fmt, ap);
  fputc('\n', stderr);
  va_end(ap);
}
static uint32_t xr(void) {
  uint32_t x = S.rnd;
  x ^= x << 13;
  x ^= x >> 17;
  x ^= x << 5;
  return S.rnd = x;
}
static double uni(void) { return (double)xr() / 4294967296.0; }
const char *soc_cause_name(int c) {
  static const char *n[] = {"?", "POR", "NRST", "IWDG", "SOFT", "STANDBY"};
  return n[c];
}

static void sched(void);

// ── такт ───────────────────────────────────────────────────────────────────
static const uint32_t msi_u[16] = {1920, 960, 480, 240, 192, 96, 48, 24,
                                   12,   8,   6,   4,   4,   4,  4,  4};
#define RCCR(o) S.rcc[(o) / 4]
static uint32_t msi_range(void) {
  return (RCCR(0) & RCC_CR_MSIRGSEL) ? (RCCR(0) >> 4) & 15
                                     : (RCCR(0x94) >> 8) & 15;
}
static uint32_t ahb_div(uint32_t f) {
  static const uint16_t d[16] = {1, 3, 5, 1,  1,  6,   10,  32,
                                 2, 4, 8, 16, 64, 128, 256, 512};
  return d[f & 15];
}
static void clk_update(void) {
  uint32_t sw = RCCR(8) & 3, u;
  if (sw == 0)
    u = msi_u[msi_range()];
  else if (sw == 1)
    u = 12;
  else {
    violation("SYSCLK від джерела %u — модель його не має", sw);
    u = 4;
  }
  S.upc = u * ahb_div(RCCR(8) >> 4);
  uint32_t ws = S.facr & 7, need = S.upc >= 11 ? 0
                                   : S.upc >= 6
                                       ? 1
                                       : 2; // Range 1: ≤18, ≤36, ≤48 МГц
  if (ws < need)
    violation("такти очікування Flash: %u за %.1f МГц", ws, 192.0 / S.upc);
}
static uint32_t pclk1_u(void) {
  static const uint8_t d[8] = {1, 1, 1, 1, 2, 4, 8, 16};
  return S.upc * d[(RCCR(8) >> 8) & 7];
}
static uint32_t ker_u(uint32_t sel) { // такт ядра периферії за RCC_CCIPR: PCLK1
                                      // · SYSCLK · HSI16 · LSE; 0 — такту немає
  if (sel == 0)
    return pclk1_u();
  if (sel == 1)
    return S.upc / ahb_div(RCCR(8) >> 4);
  if (sel == 2)
    return (RCCR(0) & (RCC_CR_HSION | RCC_CR_HSIKERON)) ? 12 : 0;
  return 0;
}
static double ker_err(uint32_t sel) {
  return sel == 2 ? 1.0 : S.env.msi;
} // HSI16 тут ідеальний, MSI — ні
static double lsi_u(void) { return (double)U_HZ / S.env.lsi_hz; }
static int lsi_on(void) {
  return (RCCR(0x94) & RCC_CSR_LSION) || S.wd_on ||
         ((S.bdcr & RCC_BDCR_RTCEN) && ((S.bdcr >> 8) & 3) == 2);
}

// ── RTC ────────────────────────────────────────────────────────────────────
static int rtc_src(void) { return (S.bdcr >> 8) & 3; }
static int rtc_ck(void) { // чи тактується RTC
  if (!(S.bdcr & RCC_BDCR_RTCEN))
    return 0;
  if (rtc_src() == 2)
    return lsi_on();
  if (rtc_src() == 1) // «the LSE crystal output clock signal is not released
                      // until this bit is set» (§6.2.5); без коливань — нічого
    return S.env.lse_hz > 0 && (S.bdcr & RCC_BDCR_LSERDY);
  return 0;
}
static double rtcclk_u(void) {
  return rtc_src() == 1 && S.env.lse_hz > 0 ? (double)U_HZ / S.env.lse_hz
                                            : lsi_u();
}
static double rtc_sec_u(void) {
  return rtcclk_u() * (((S.rtc_prer >> 16) & 0x7F) + 1.0) *
         ((S.rtc_prer & 0x7FFF) + 1.0);
}
static int bin_only(void) { // «The time and date calendar BCD registers are
                            // not functional» — §30.3.4, BIN = 01
  return (S.rtc_icsr_cfg & RTC_ICSR_BIN) == RTC_ICSR_BIN_0;
}
static int64_t cal_now_s(uint64_t t, double *sub) {
  if (S.rtc_init || !rtc_ck() || bin_only()) {
    if (sub)
      *sub = 0;
    return S.cal_frozen_s;
  }
  if (t < S.cal_base_t) {
    if (sub)
      *sub = 0;
    return S.cal_base_s;
  } // перші такти після INIT
  double e = (double)(t - S.cal_base_t) / rtc_sec_u();
  int64_t n = (int64_t)floor(e + 1e-9);
  if (sub)
    *sub = e - (double)n;
  return S.cal_base_s + n;
}
static void cal_rebase(int64_t s) {
  S.cal_base_s = s;
  S.cal_base_t = S.t;
  S.cal_frozen_s = s;
}
int64_t soc_calendar_unix(void) { return cal_now_s(S.t, NULL) + 946684800; }
static uint32_t bcd(uint32_t v) { return (v / 10) << 4 | v % 10; }
static uint32_t unbcd(uint32_t v) { return (v >> 4) * 10 + (v & 15); }
static void civil(int64_t s, int *Y, int *M, int *D, int *h, int *m, int *sec,
                  int *wd) {
  int64_t days = s / 86400, r = s % 86400;
  if (r < 0) {
    r += 86400;
    days--;
  }
  *h = (int)(r / 3600);
  *m = (int)(r / 60 % 60);
  *sec = (int)(r % 60);
  *wd = (int)((days + 5) % 7) + 1; // 2000-01-01 — субота = 6
  int64_t z = days + 10957 + 719468, era = z / 146097, doe = z - era * 146097;
  int64_t yoe = (doe - doe / 1460 + doe / 36524 - doe / 146096) / 365,
          doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
  int64_t mp = (5 * doy + 2) / 153;
  *D = (int)(doy - (153 * mp + 2) / 5 + 1);
  *M = (int)(mp < 10 ? mp + 3 : mp - 9);
  *Y = (int)(yoe + era * 400 + (*M <= 2));
}
static int64_t uncivil(int Y, int M, int D, int h, int m, int s) {
  int64_t y = Y - (M <= 2), era = y / 400, yoe = y - era * 400;
  int64_t doy = (153 * (M + (M > 2 ? -3 : 9)) + 2) / 5 + D - 1,
          doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
  return (era * 146097 + doe - 719468 - 10957) * 86400 + h * 3600 + m * 60 + s;
}
static uint32_t tr_of(int64_t s) {
  int Y, M, D, h, m, x, w;
  civil(s, &Y, &M, &D, &h, &m, &x, &w);
  return bcd((uint32_t)h) << 16 | bcd((uint32_t)m) << 8 | bcd((uint32_t)x);
}
static uint32_t dr_of(int64_t s) {
  int Y, M, D, h, m, x, w;
  civil(s, &Y, &M, &D, &h, &m, &x, &w);
  return bcd((uint32_t)(Y - 2000) % 100) << 16 | (uint32_t)w << 13 |
         bcd((uint32_t)M) << 8 | bcd((uint32_t)D);
}
static int64_t
shadow(double *sub) { // тінь: стара, доки не синхронізувалась після сну
  if (S.t >= S.shadow_ok_t)
    return cal_now_s(S.t, sub);
  if (sub)
    *sub = S.shadow_sub;
  return S.shadow_s;
}
static void wut_plan(void) {
  S.wut_next = S.wut_left = NEVER;
  if (!(S.rtc_cr & RTC_CR_WUTE) || !rtc_ck() || S.rtc_init)
    return;
  uint32_t ck = S.rtc_cr & 7, n = (S.rtc_wutr & 0xFFFF) + 1;
  double per;
  if (ck >= 4) { // ck_spre: такти — межі секунд календаря
    double sub;
    (void)cal_now_s(S.t, &sub);
    double k = (double)n + (ck >= 6 ? 65536.0 : 0.0);
    per = (k - sub + (double)(xr() & 1)) *
          rtc_sec_u(); // перший WUTF — до WUT + 2 (RM0461 §28.6)
  } else
    per = (double)n * rtcclk_u() * (double)(16 >> ck);
  S.wut_next = S.t + (uint64_t)per;
}
static void rtc_reclock(int was, int64_t s) { // такт RTC зʼявився чи зник
  if (was == rtc_ck())
    return;
  cal_rebase(s);
  if (was) { // лічильник WUT стоїть, де стояв; WUTWF, що не встиг, чекає такту
    if (S.wut_next != NEVER)
      S.wut_left = S.wut_next - S.t;
    S.wut_next = NEVER;
    if (S.t < S.wutwf_t)
      S.wutwf_t = NEVER;
    return;
  }
  // WUTWF «is set up to 1 ck_apre + 1 RTCCLK cycles after WUTE bit is cleared»
  // (§30.3.9). Скільки по поверненні такту, довідник не каже — беремо стільки ж
  if (S.wutwf_t == NEVER)
    S.wutwf_t = S.t + (uint64_t)(129 * rtcclk_u());
  if (S.rtc_init) { // INIT чекав на такт: INITF встає «around 2 RTCCLK cycles»
    S.rtc_initf_t = S.t + (uint64_t)(2 * rtcclk_u()); // (§30.3.9)
    return;                                           // решта — вихід з INIT
  }
  if (S.rsf_cleared)
    S.rsf_t = S.shadow_ok_t = S.t + (uint64_t)(2 * rtcclk_u());
  if (S.wut_left == NEVER)
    wut_plan();
  else {
    S.wut_next = S.t + S.wut_left;
    S.wut_left = NEVER;
  }
}
// ── LSE ────────────────────────────────────────────────────────────────────
// До LSERDY: розгойдування (DS13105 Table 60, tSU(LSE): типово 2 с, найбільшого
// паспорт не дає) і 4096 тактів (RM0461 Table 49). Повторний старт рахуємо
// повним: чи він коротший, довідник не каже. Кварц тут найважчий, якого паспорт
// ще дозволяє (Gmcritmax 2.70 µA/V, Table 60), тож іде він лише на приводі
// LSEDRV = 11. З LSEBYP такт чекають на OSC32_IN (§6.2.5), а модуль його не
// виводить: PC14 внутрішній.
static void lse_start(void) {
  S.lse_t = S.env.lse_hz > 0 && !(S.bdcr & RCC_BDCR_LSEBYP) &&
                    (~S.bdcr & RCC_BDCR_LSEDRV) == 0
                ? S.t + SEC(S.env.lse_start_s + 4096.0 / S.env.lse_hz)
                : NEVER;
}
// «The LSE failure detection (LSE clock stopped) event connected to the
// internal tamper 3 … duly erases … the backup registers and other device
// secrets» — ES0506 §2.6.4; секрети — ще й SRAM2 (RM0461 Table 2, Table 207).
// Чи стежить він без LSECSS, не каже ніхто, тож беремо гірше: стежить завжди.
// Порушення — бо в SRAM2 стек: чи пережив би це образ, вирішив би компілятор.
// ITAMP3NOER (TAMP_CR3) модель не читає.
static void lse_lost(void) {
  if (!(S.tamp_cr1 & TAMP_CR1_ITAMP3E))
    return;
  memset(S.bkp, 0, sizeof S.bkp);
  memset(S.sram + 0x8000, 0, 0x8000);
  violation("LSE став за ITAMP3E = 1 — backup-регістри й SRAM2 стерто");
}
static void irq_lines(void) {
  // RTC WUT → IRQ3, РІВЕНЬ: доки WUTF стоїть, вихід з обробника веде в нього ж.
  // Маска EXTI IMR20 потрібна лише для виходу зі Stop 2
  if ((S.rtc_sr & RTC_SR_WUTF) && (S.rtc_cr & RTC_CR_WUTIE)) {
    if (!S.cpu.active[16 + 3])
      cpu_set_pend(&S.cpu, 16 + 3);
  }
}

// ── скид ───────────────────────────────────────────────────────────────────
static void adc_reset(void) {
  S.a_isr = S.a_ier = S.a_cr = S.a_cfgr1 = S.a_cfgr2 = S.a_smpr = S.a_dr =
      S.a_calfact = S.a_ccr = 0;
  S.a_chselr = 0;
  S.a_state = 0;
  S.a_ev = NEVER;
  S.a_offset = S.env.adc_offset * (xr() & 1 ? 1 : -1);
  S.a_cal_ok = 0;
}
static void usart_reset(void) {
  S.u_cr1 = S.u_cr2 = S.u_cr3 = S.u_brr = S.u_presc = S.u_isr_err = 0;
  S.u_rxne = 0;
  S.u_tx_busy = S.u_tx_hold = 0;
  S.u_tx_done = NEVER;
}
// Ведений, якого кинули посеред байта, тримає SDA низько, доки не дістане 9
// тактів SCL або не втратить живлення. На розтягуванні (байт дійшов, RXDR не
// прочитано) SDA вже в майстра — RM0461 §32.4.7.
static void sda_abandon(void) {
  if (!S.env.bme_powered_by_pin && S.i_state == 3 && !S.sda_stuck) {
    S.sda_stuck = 1;
    S.scl_edges = 0;
    soc_log("I2C2: читання кинуто посеред байта — SDA тримають у нулі");
  }
}
static void i2c_reset(void) {
  sda_abandon();
  S.i_cr1 = S.i_cr2 = S.i_oar1 = S.i_oar2 = S.i_timing = S.i_timeout = 0;
  S.i_isr = I2C_ISR_TXE;
  S.i_state = 0;
  S.i_ev = NEVER;
}
static void rng_reset(void) {
  S.r_cr = 0x00800000;
  S.r_sr = 0;
  S.r_htcr = 0x00005A4E;
  S.r_ev = NEVER;
}
static void aes_reset(void) {
  memset(S.aes, 0, sizeof S.aes);
  S.aes_in = S.aes_out = 0;
  S.aes_ev = NEVER;
  S.aes_dk = 0;
}

static uint64_t soc_mut_bump(void);
static void bme_power(int on);
static void pa2_watch(void) {
  int m = (S.gpio[0][0] >> 4) & 3, out = m == 1;
  int hi = out && (S.gpio[0][5] & 4), tx = m == 2;
  if (tx && !S.pa2_tx) {
    S.pa2_tx_n++;
    S.pa2_tx_from = S.t;
  } else if (!tx && S.pa2_tx)
    S.pa2_tx_sum += S.t - S.pa2_tx_from;
  S.pa2_tx = tx;
  if (hi && !S.pa2_hi) {
    S.pa2_n++;
    S.pa2_from = S.t;
  } else if (!hi && S.pa2_hi && S.t - S.pa2_from > S.pa2_max)
    S.pa2_max = S.t - S.pa2_from;
  S.pa2_low += out && !hi;
  S.pa2_hi = hi;
}
void soc_reset(int cause) {
  soc_mut_bump();
  S.n_resets++;
  S.last_reset = cause;
  S.power_lost = 0;
  S.cut_at_op = -1;
  uint32_t fl =
      cause == 5
          ? 0
          : RCC_CSR_PINRSTF; // 5 — вихід зі Standby: прапорців скиду не додає
  if (cause == 1)
    fl |= RCC_CSR_BORRSTF;
  if (cause == 3)
    fl |= RCC_CSR_IWDGRSTF;
  if (cause == 4)
    fl |= RCC_CSR_SFTRSTF;
  if (cause == 1)
    S.csr_flags = 0;
  S.csr_flags |= fl;
  uint32_t csr_keep = cause == 1 ? 0 : RCCR(0x94) & (RCC_CSR_LSIPRE);
  memset(S.rcc, 0, sizeof S.rcc);
  RCCR(0) = 0x63;
  RCCR(8) = 0x00070000;
  RCCR(0x94) = 0x0000C600 & ~0xFF000000u;
  RCCR(0x94) |= csr_keep;
  RCCR(0x4C) = 0;
  RCCR(0x50) = 0x02080000;
  RCCR(0x108) = 0x00030000;
  memset(S.pwr, 0, sizeof S.pwr);
  if (cause == 5)
    S.pwr[0x88 / 4] |= PWR_EXTSCR_C1SBF;
  S.pwr[0] = 0x200;
  S.pwr[0x14 / 4] = PWR_SR2_REGLPS | PWR_SR2_FLASHRDY | PWR_SR2_LDORDY;
  S.facr = 0x600;
  S.fsr = S.env.optverr ? FLASH_SR_OPTVERR : 0;
  S.fcr = FLASH_CR_LOCK | FLASH_CR_OPTLOCK;
  S.feccr = 0;
  S.nmi_t = NEVER;
  S.fkey = S.fokey = 0;
  S.fpg_have = 0;
  memset(S.exti, 0, sizeof S.exti);
  memset(S.gpio, 0, sizeof S.gpio);
  S.gpio[0][0] = 0xABFFFFFF;
  S.gpio[1][0] = 0xFFFFFEBF;
  S.gpio[2][0] = 0xFC003FFF;
  S.gpio[7][0] = 0x000000C0;
  S.gpio[0][3] = 0x64000000;
  S.gpio[1][3] = 0x00000100;
  pa2_watch();
  memset(S.reg, 0, sizeof S.reg);
  adc_reset();
  usart_reset();
  i2c_reset();
  rng_reset();
  aes_reset();
  S.wd_on = 0;
  S.wd_pr = 0;
  S.wd_rlr = 0xFFF;
  S.wd_win = 0xFFF;
  S.wd_unlock = 0;
  S.wd_deadline = NEVER;
  S.wd_sr_until = 0;
  S.rtc_init = 0;
  S.dr_locked = 0;
  // тінь після системного скиду — дефолт, доки RSF
  S.shadow_s = 0;
  S.shadow_sub = 0;
  S.rsf_cleared = 1;
  S.rsf_t = NEVER;
  S.shadow_ok_t = NEVER;
  if (rtc_ck()) {
    S.shadow_ok_t = S.t + (uint64_t)(2 * rtcclk_u());
    S.rsf_t = S.shadow_ok_t;
  }
  if (S.env.bme_powered_by_pin)
    S.b_on = 0;
  else
    bme_power(1);
  if (cause == 1)
    S.sda_stuck = 0;
  clk_update();
  cpu_reset(&S.cpu);
  S.stop_in = 0;
  sched(); // WUT іде крізь системний скид: домен резервний
  soc_log("── СКИД %s ──", soc_cause_name(cause));
}
void soc_power_on(void) {
  S.t_last_por = S.t;
  if (S.env.sram_random_on_por)
    for (size_t i = 0; i < sizeof S.sram; i += 4) {
      uint32_t v = xr();
      memcpy(S.sram + i, &v, 4);
    }
  if (!S.env.vbat_separate) {
    S.bdcr = 0;
    S.lse_t = NEVER;
    S.rtc_prer = 0x007F00FF;
    S.rtc_wutr = 0xFFFF;
    S.rtc_cr = 0;
    S.rtc_sr = 0;
    S.rtc_icsr_cfg = 0;
    S.tamp_cr1 = 0xFFFF0000u;
    S.wut_left = NEVER;
    memset(S.bkp, 0, sizeof S.bkp);
    S.rtc_unlock = 0;
    S.cal_base_s = S.cal_frozen_s = 0;
    S.cal_base_t = S.t;
    S.wut_next = NEVER;
    S.wutwf_t = 0;
  }
  memset(S.b_reg, 0, sizeof S.b_reg);
  S.b_on = 0;
  S.power_lost = 0;
  soc_reset(1);
}

// ── BME280 ─────────────────────────────────────────────────────────────────
// Калібрувальні коефіцієнти — приклад Bosch (BST-BME280-DS002, §8.1-подібні
// числа); H — типові.
static const int32_t bT1 = 27504, bT2 = 26435, bT3 = -1000;
static const int32_t bP[10] = {0,   36477, -10685, 3024,   2855,
                               140, -7,    15500,  -14600, 6000};
static double bme_t_of(int32_t adc) {
  double v1 = (adc / 16384.0 - bT1 / 1024.0) * bT2,
         v2 = (adc / 131072.0 - bT1 / 8192.0);
  v2 = v2 * v2 * bT3;
  return (v1 + v2) / 5120.0;
}
static void bme_power(int on) {
  if (on == S.b_on)
    return;
  S.b_on = on;
  S.b_on_t = S.t;
  if (on) {
    memset(S.b_reg, 0, sizeof S.b_reg);
    S.b_reg[0xD0] = 0x60;
    S.b_reg[0xF7] = 0x80;
    S.b_reg[0xFA] = 0x80;
    S.b_reg[0xFD] = 0x80;
    uint8_t *c = &S.b_reg[0x88];
#define P16(i, v)                                                              \
  c[i] = (uint8_t)(v), c[(i) + 1] = (uint8_t)((uint32_t)(v) >> 8)
    P16(0, bT1);
    P16(2, bT2);
    P16(4, bT3);
    for (int i = 1; i < 10; i++)
      P16(4 + 2 * i, bP[i]);
    S.b_reg[0xA1] = 75;
    S.b_reg[0xE1] = 360 & 0xFF;
    S.b_reg[0xE2] = 360 >> 8;
    S.b_reg[0xE3] = 0;
    S.b_reg[0xE4] = 323 >> 4;
    S.b_reg[0xE5] = (323 & 15) | (50 & 15) << 4;
    S.b_reg[0xE6] = 50 >> 4;
    S.b_reg[0xE7] = 30;
    S.b_meas_t = 0;
  }
}
static void bme_finish(void) {
  int32_t lo = 0, hi = 1 << 20;
  while (hi - lo > 1) {
    int32_t m = (lo + hi) / 2;
    if (bme_t_of(m) < S.env.temp_c)
      lo = m;
    else
      hi = m;
  }
  int32_t T = lo, P = 415148, H = 26000;
  if (!((S.b_reg[0xF4] >> 5) & 7))
    T = 0x80000;
  if (!((S.b_reg[0xF4] >> 2) & 7))
    P = 0x80000;
  if (!(S.b_reg[0xF2] & 7))
    H = 0x8000;
  S.b_reg[0xF7] = (uint8_t)(P >> 12);
  S.b_reg[0xF8] = (uint8_t)(P >> 4);
  S.b_reg[0xF9] = (uint8_t)(P << 4);
  S.b_reg[0xFA] = (uint8_t)(T >> 12);
  S.b_reg[0xFB] = (uint8_t)(T >> 4);
  S.b_reg[0xFC] = (uint8_t)(T << 4);
  S.b_reg[0xFD] = (uint8_t)(H >> 8);
  S.b_reg[0xFE] = (uint8_t)H;
  S.b_reg[0xF4] &= (uint8_t)~3u;
  S.b_reg[0xF3] &= (uint8_t)~8u;
  S.b_meas_t = 0;
}
static void bme_tick(void) {
  if (S.b_meas_t && S.t >= S.b_meas_t)
    bme_finish();
}
static uint8_t bme_rd(void) {
  bme_tick();
  uint8_t v = S.b_reg[S.b_ptr];
  if (S.b_ptr == 0xF3 && S.t < S.b_on_t + MS(1.2))
    v |= 1;
  S.b_ptr++;
  return v;
}
static void bme_wr(uint8_t v) {
  if (S.b_first) {
    S.b_ptr = v;
    S.b_first = 0;
    return;
  }
  uint8_t a = S.b_ptr;
  S.b_ptr++; // пара (адреса, дані) — драйвер шле по одній
  if (a == 0xF4) {
    S.b_reg[a] = v;
    if ((v & 3) == 1 || (v & 3) == 2) {
      static const int os[8] = {0, 1, 2, 4, 8, 16, 16, 16};
      double ms = 1.0 + 2.0 * os[(v >> 5) & 7] +
                  (((v >> 2) & 7) ? 2.0 * os[(v >> 2) & 7] + 0.5 : 0) +
                  ((S.b_reg[0xF2] & 7) ? 2.0 * os[S.b_reg[0xF2] & 7] + 0.5 : 0);
      S.b_meas_t = S.t + MS(ms);
      S.b_reg[0xF3] |= 8;
    }
  } else if (a == 0xF2 || a == 0xF5)
    S.b_reg[a] = v;
  else if (a == 0xE0 && v == 0xB6) {
    S.b_on = 0;
    bme_power(1);
  }
}
static int pin_af(int port, int pin, uint32_t af,
                  int od) { // пін справді віддано периферії: MODER = AF, номер
                            // AF, для I2C — відкритий стік
  uint32_t m = (S.gpio[port][0] >> 2 * pin) & 3,
           a = (S.gpio[port][8 + pin / 8] >> 4 * (pin & 7)) & 15;
  return m == 2 && a == af && (!od || ((S.gpio[port][1] >> pin) & 1));
}
static int bme_ack(uint32_t a7) {
  return pin_af(1, 15, 4, 1) && pin_af(0, 15, 4, 1) && S.env.bme_present &&
         S.b_on && (int)a7 == S.env.bme_addr && S.t >= S.b_on_t + MS(0.5);
}

// ── I2C2 ───────────────────────────────────────────────────────────────────
static uint64_t i2c_bit(void) {
  uint32_t t = S.i_timing, pr = (t >> 28) + 1;
  uint32_t n = pr * (((t & 0xFF) + 1) + (((t >> 8) & 0xFF) + 1)) + 6;
  return (uint64_t)n * ker_u((RCCR(0x88) >> 14) & 3);
}
static void i2c_ev(void) {
  uint32_t cr2 = S.i_cr2;
  S.i_ev = NEVER;
  switch (S.i_state) {
  case 1: // START + адреса завершились
    if (!bme_ack((cr2 >> 1) & 0x7F)) {
      S.i_isr |= I2C_ISR_NACKF;
      S.i_state = 9;
      S.i_ev = S.t + i2c_bit();
      return;
    } // STOP сам
    S.i_dir = (cr2 >> 10) & 1;
    S.i_left = (cr2 >> 16) & 0xFF;
    if (!S.i_dir)
      S.b_first = 1;
    if (S.i_dir) {
      S.i_state = 3;
      S.i_ev = S.t + 9 * i2c_bit();
    } else {
      S.i_state = 2;
      S.i_isr |= I2C_ISR_TXIS | I2C_ISR_TXE;
    }
    break;
  case 4: // байт передано
    bme_wr(S.i_tx);
    S.i_left--;
    if (S.i_left > 0) {
      S.i_state = 2;
      S.i_isr |= I2C_ISR_TXIS | I2C_ISR_TXE;
    } else
      goto done;
    break;
  case 3: // байт прийнято
    if (S.i_isr & I2C_ISR_RXNE) {
      S.i_state = 5;
      return;
    } // розтягування такту: чекаємо читання
    S.i_rx = bme_rd();
    S.i_isr |= I2C_ISR_RXNE;
    S.i_left--;
    if (S.env.berr_every && ++S.i_rx_n % S.env.berr_every == 0) {
      S.i_isr |= I2C_ISR_BERR;
      soc_log("I2C2: хибний BERR на байті %d", S.i_rx_n);
    }
    if (S.i_left > 0)
      S.i_ev = S.t + 9 * i2c_bit();
    else
      goto done;
    break;
  case 9:
    S.i_isr |= I2C_ISR_STOPF;
    S.i_isr &= ~I2C_ISR_BUSY;
    S.i_state = 0;
    break;
  default:
    break;
  }
  return;
done:
  if (cr2 & I2C_CR2_RELOAD) {
    S.i_isr |= I2C_ISR_TCR;
    S.i_state = 6;
  } else if (cr2 & I2C_CR2_AUTOEND) {
    S.i_state = 9;
    S.i_ev = S.t + 2 * i2c_bit();
  } else {
    S.i_isr |= I2C_ISR_TC;
    S.i_state = 6;
  }
}
static uint32_t i2c_rd(uint32_t o) {
  switch (o) {
  case 0:
    return S.i_cr1;
  case 4:
    return S.i_cr2;
  case 8:
    return S.i_oar1;
  case 0xC:
    return S.i_oar2;
  case 0x10:
    return S.i_timing;
  case 0x14:
    return S.i_timeout;
  case 0x18:
    return S.i_isr;
  case 0x24:
    S.i_isr &= ~I2C_ISR_RXNE;
    if (S.i_state == 5) {
      S.i_state = 3;
      S.i_ev = S.t + 1;
    }
    return S.i_rx;
  case 0x28:
    return S.i_tx;
  }
  soc_log("I2C read +%x", o);
  return 0;
}
static void i2c_wr(uint32_t o, uint32_t v) {
  switch (o) {
  case 0:
    if (!(v & 1) && (S.i_cr1 & 1)) {
      sda_abandon();
      S.i_isr = I2C_ISR_TXE;
      S.i_state = 0;
      S.i_ev = NEVER;
      S.i_cr2 &= ~(I2C_CR2_START | I2C_CR2_STOP | I2C_CR2_NACK);
    }
    S.i_cr1 = v;
    break;
  case 4: {
    uint32_t st = v & I2C_CR2_START;
    S.i_cr2 = v & ~(I2C_CR2_START | I2C_CR2_STOP);
    if (S.i_isr & I2C_ISR_TCR && ((v >> 16) & 0xFF)) {
      S.i_isr &= ~I2C_ISR_TCR;
      S.i_left = (v >> 16) & 0xFF;
      S.i_state = S.i_dir ? 3 : 2;
      if (S.i_dir)
        S.i_ev = S.t + 9 * i2c_bit();
      else
        S.i_isr |= I2C_ISR_TXIS;
    }
    if (st) {
      if (!(S.i_cr1 & 1)) {
        violation("I2C START за PE = 0");
        break;
      }
      S.i_isr &= ~(I2C_ISR_TC | I2C_ISR_TCR | I2C_ISR_TXIS);
      S.i_isr |= I2C_ISR_BUSY;
      if (S.sda_stuck || !i2c_bit()) {
        S.i_state = 0;
        S.i_ev = NEVER;
        break;
      } // шина стоїть: ні адреси, ні NACK
      S.i_state = 1;
      S.i_ev = S.t + 10 * i2c_bit();
    }
    if (v & I2C_CR2_STOP) {
      S.i_state = 9;
      S.i_ev = S.t + 2 * i2c_bit();
    }
    break;
  }
  case 8:
    S.i_oar1 = v;
    break;
  case 0xC:
    S.i_oar2 = v;
    break;
  case 0x10:
    S.i_timing = v;
    break;
  case 0x14:
    S.i_timeout = v;
    break;
  case 0x18:
    if (v & 1)
      S.i_isr |= I2C_ISR_TXE;
    break; // запис TXE = скидання TXDR
  case 0x1C:
    S.i_isr &= ~(v & (I2C_ISR_ADDR | I2C_ISR_NACKF | I2C_ISR_STOPF |
                      I2C_ISR_BERR | I2C_ISR_ARLO | I2C_ISR_OVR));
    break;
  case 0x28:
    S.i_tx = (uint8_t)v;
    if (S.i_isr & I2C_ISR_TXIS) {
      S.i_isr &= ~(I2C_ISR_TXIS | I2C_ISR_TXE);
      S.i_state = 4;
      S.i_ev = S.t + 9 * i2c_bit();
    }
    break;
  default:
    soc_log("I2C write +%x = %08x", o, v);
  }
}

// ── USART2 ─────────────────────────────────────────────────────────────────
static uint64_t uart_char(void) {
  static const uint16_t pd[16] = {1, 2, 4, 6, 8, 10, 12, 16, 32, 64, 128, 256};
  return (uint64_t)S.u_brr * pd[S.u_presc & 15] * ker_u((RCCR(0x88) >> 2) & 3) *
         10;
}
static void uart_ev(void) {
  if (S.u_tx_busy && S.t >= S.u_tx_done) {
    if (S.tx && pin_af(0, 2, 7, 0))
      S.tx(S.u_tx_shift);
    if (S.u_tx_hold) {
      S.u_tx_shift = S.u_tx_holdb;
      S.u_tx_hold = 0;
      S.u_tx_done += uart_char();
    } else {
      S.u_tx_busy = 0;
      S.u_tx_done = NEVER;
    }
  }
  if (S.rx_h != S.rx_t && S.t >= S.rx_next) {
    uint8_t b = S.rxq[S.rx_h];
    S.rx_h = (S.rx_h + 1) & 0xFFFF;
    S.rx_next = S.t + US(86.8);
    uint32_t uck = (RCCR(0x88) >> 2) & 3;
    if ((S.u_cr1 & 5) == 5 && pin_af(0, 3, 7, 0) && ker_u(uck)) {
      if (S.u_brr) {
        double my = ker_err(uck) * (double)U_HZ / ((double)uart_char() / 10.0);
        if (fabs(my / 115200.0 - 1) > 0.0333) /* RM0461 Table 233 */ {
          b ^= 0x55;
          S.u_isr_err |= USART_ISR_FE;
        }
      }
      if (S.u_rxne)
        S.u_isr_err |= USART_ISR_ORE;
      else {
        S.u_rdr = b;
        S.u_rxne = 1;
      }
    } // вікно закрите — байт пропав, як на дроті
  }
}
void soc_feed(const char *s, int n) {
  if (S.rx_h == S.rx_t && S.rx_next < S.t + US(86.8))
    S.rx_next = S.t + US(86.8);
  for (int i = 0; i < n; i++) {
    S.rxq[S.rx_t] = (uint8_t)s[i];
    S.rx_t = (S.rx_t + 1) & 0xFFFF;
  }
  sched();
}
static uint32_t uart_rd(uint32_t o) {
  switch (o) {
  case 0:
    return S.u_cr1;
  case 4:
    return S.u_cr2;
  case 8:
    return S.u_cr3;
  case 0xC:
    return S.u_brr;
  case 0x2C:
    return S.u_presc;
  case 0x1C: {
    uint32_t v = S.u_isr_err;
    if (S.u_rxne)
      v |= USART_ISR_RXNE_RXFNE;
    if (!S.u_tx_hold)
      v |= USART_ISR_TXE_TXFNF;
    if (!S.u_tx_busy)
      v |= USART_ISR_TC;
    int uck = ker_u((RCCR(0x88) >> 2) & 3) != 0;
    if (uck && (S.u_cr1 & 9) == 9)
      v |= USART_ISR_TEACK;
    if (uck && (S.u_cr1 & 5) == 5)
      v |= USART_ISR_REACK;
    return v;
  }
  case 0x24:
    S.u_rxne = 0;
    return S.u_rdr;
  case 0x10:
  case 0x14:
    return 0;
  }
  soc_log("USART2 read +%x", o);
  return 0;
}
static void uart_wr(uint32_t o, uint32_t v) {
  switch (o) {
  case 0:
    if ((S.u_cr1 & 1) && !(v & 1) && S.u_tx_busy) {
      violation("USART2 вимкнено посеред символу");
      S.u_tx_busy = S.u_tx_hold = 0;
      S.u_tx_done = NEVER;
    }
    S.u_cr1 = v;
    if (!(v & 1)) {
      S.u_rxne = 0;
      S.u_isr_err = 0;
    }
    break;
  case 4:
    S.u_cr2 = v;
    break;
  case 8:
    S.u_cr3 = v;
    break;
  case 0xC:
    S.u_brr = v & 0xFFFF;
    break;
  case 0x2C:
    S.u_presc = v;
    break;
  case 0x14:
  case 0x10:
    break;
  case 0x18:
    if (v & (1u << 3))
      S.u_rxne = 0;
    break;
  case 0x20:
    S.u_isr_err &= ~v;
    break;
  case 0x28:
    if ((S.u_cr1 & 9) != 9) {
      violation("USART2 TDR без UE/TE");
      break;
    }
    if (!S.u_tx_busy) {
      S.u_tx_busy = 1;
      S.u_tx_shift = (uint8_t)v;
      S.u_tx_done = S.t + uart_char();
    } else if (!S.u_tx_hold) {
      S.u_tx_hold = 1;
      S.u_tx_holdb = (uint8_t)v;
    } else
      violation("USART2 TDR поверх незабраного байта");
    break;
  default:
    soc_log("USART2 write +%x = %08x", o, v);
  }
}

// ── АЦП ────────────────────────────────────────────────────────────────────
static int pin_out(int port, int pin) {
  return ((S.gpio[port][0] >> 2 * pin) & 3) == 1 &&
         ((S.gpio[port][5] >> pin) & 1);
}
static uint32_t adc_volt(int ch) {
  double v = 0, vd = S.env.vdda;
  int exc = pin_out(0, 0); // PA0 — ключ збудження
  static uint64_t taken; // вибірок датчика від старту моделі
  int cut = S.env.pot_cut;
  if ((ch == 2 || ch == 3) && S.env.pot_flick_every &&
      ++taken % (uint64_t)S.env.pot_flick_every == 0)
    cut |= S.env.pot_flick;
  double top = !exc      ? 0
               : cut & 6 ? vd // струму немає — і падіння на резисторі теж
                         : vd * S.env.pot_r_track /
                               (S.env.pot_r_track + S.env.pot_r_series + 35.0);
  if (ch == 13)
    v = (S.a_ccr & ADC_CCR_VREFEN) ? 1.212 : 0;
  else if (ch == 12)
    v = (S.a_ccr & ADC_CCR_TSEN) ? (0.76 + 0.0025 * (S.env.temp_c - 30)) : 0;
  else if (ch == 14)
    v = vd / 3;
  else if (ch == 2 || ch == 3) {
    int pin = ch == 2 ? 3 : 4;
    if (((S.gpio[1][0] >> 2 * pin) & 3) != 3)
      violation("АЦП читає PB%d не в аналоговому режимі", pin);
    v = ch == 3                          ? top
        : (cut & 1) || (cut & 6) == 6    ? 0.4 * vd // висить: рівень умовний
        : cut & 2                        ? 0
        : cut & 4                        ? top
                                         : top * S.env.pot_frac;
  } else
    violation("АЦП: канал %d без джерела", ch);
  double q = v / vd * 4096.0 + S.a_offset + (uni() * 2 - 1) * S.env.noise_lsb;
  int c = (int)floor(q + 0.5);
  return (uint32_t)(c < 0 ? 0 : c > 4095 ? 4095 : c);
}
static double adc_clk_u(void) {
  uint32_t m = S.a_cfgr2 >> 30;
  if (m == 1)
    return 2.0 * pclk1_u();
  if (m == 2)
    return 4.0 * pclk1_u();
  if (m == 3)
    return pclk1_u();
  uint32_t sel = (RCCR(0x88) >> 28) & 3;
  if (!sel)
    return -1; // асинхронний такт без джерела
  return 12.0;
}
static int adc_next_ch(void) {
  if (S.a_cfgr1 & ADC_CFGR1_CHSELRMOD) {
    if (S.a_rank >= 8)
      return -1;
    int q = (int)(S.a_chselr >> 4 * S.a_rank) & 15;
    return q == 15 ? -1 : q;
  }
  int k = 0;
  for (int i = 0; i < 18; i++)
    if (S.a_chselr >> i & 1) {
      if (k == S.a_rank)
        return i;
      k++;
    }
  return -1;
}
static uint64_t adc_conv_t(int ch) {
  static const double smp[8] = {1.5, 3.5, 7.5, 12.5, 19.5, 39.5, 79.5, 160.5};
  double s =
      smp[((S.a_smpr >> (8 + ch)) & 1) ? (S.a_smpr >> 4) & 7 : S.a_smpr & 7];
  if (ch == 13 || ch == 12) {
    double us = s * adc_clk_u() / 192.0;
    if (us < (ch == 13 ? 4.0 : 5.0))
      violation("вибірка внутрішнього каналу %d лише %.1f мкс", ch, us);
  }
  return (uint64_t)((s + 12.5) * adc_clk_u());
}
static void adc_ev(void) {
  S.a_ev = NEVER;
  if (S.a_state == 1) {
    S.a_cr &= ~ADC_CR_ADCAL;
    S.a_isr |= ADC_ISR_EOCAL;
    S.a_calfact = 0x40 + (xr() % 3);
    S.a_offset = (uni() - 0.5) * 1.0;
    S.a_cal_ok = 1;
    S.a_state = 0;
  } else if (S.a_state == 2) {
    S.a_isr |= ADC_ISR_ADRDY;
    S.a_state = 0;
  } else if (S.a_state == 3) {
    S.a_cr &= ~(ADC_CR_ADEN | ADC_CR_ADDIS);
    S.a_isr &= ~ADC_ISR_ADRDY;
    S.a_state = 0;
  } else if (S.a_state == 4) {
    int ch = adc_next_ch();
    if (S.a_isr & ADC_ISR_EOC)
      S.a_isr |= ADC_ISR_OVR;
    S.a_dr = adc_volt(ch);
    S.a_isr |= ADC_ISR_EOC | ADC_ISR_EOSMP;
    S.a_rank++;
    int n = adc_next_ch();
    if (n >= 0)
      S.a_ev = S.t + adc_conv_t(n);
    else {
      S.a_isr |= ADC_ISR_EOS;
      S.a_state = 0;
      S.a_cr &= ~ADC_CR_ADSTART;
    }
  }
}
static uint32_t adc_rd(uint32_t o) {
  switch (o) {
  case 0:
    return S.a_isr;
  case 4:
    return S.a_ier;
  case 8:
    return S.a_cr;
  case 0xC:
    return S.a_cfgr1;
  case 0x10:
    return S.a_cfgr2;
  case 0x14:
    return S.a_smpr;
  case 0x20:
    return 0x0FFF0000;
  case 0x24:
    return 0x0FFF0000;
  case 0x2C:
    return 0x0FFF0000;
  case 0x28:
    return S.a_chselr;
  case 0x40:
    S.a_isr &= ~ADC_ISR_EOC;
    return S.a_dr;
  case 0xB4:
    return S.a_calfact;
  case 0x308:
    return S.a_ccr;
  case 0xA0:
  case 0xA4:
    return 0;
  }
  soc_log("ADC read +%x", o);
  return 0;
}
static void adc_wr(uint32_t o, uint32_t v) {
  double ck = adc_clk_u();
  switch (o) {
  case 0:
    S.a_isr &= ~v;
    break;
  case 4:
    S.a_ier = v;
    break;
  case 8:
    if ((v & ADC_CR_ADVREGEN) && !(S.a_cr & ADC_CR_ADVREGEN)) {
      S.a_cr |= ADC_CR_ADVREGEN;
      S.a_vreg_t = S.t;
    }
    if (!(v & ADC_CR_ADVREGEN) && (S.a_cr & ADC_CR_ADVREGEN) &&
        !(v & (ADC_CR_ADCAL | ADC_CR_ADEN | ADC_CR_ADSTART | ADC_CR_ADDIS |
               ADC_CR_ADSTP)))
      S.a_cr &= ~ADC_CR_ADVREGEN;
    if (v & ADC_CR_ADCAL) {
      if (S.a_cr & ADC_CR_ADEN)
        violation("ADCAL за ADEN = 1");
      if (S.t < S.a_vreg_t + US(20))
        violation("ADCAL за %.1f мкс після ADVREGEN (треба 20)",
                  (double)(S.t - S.a_vreg_t) / 192.0);
      S.a_cr |= ADC_CR_ADCAL;
      S.a_state = 1;
      S.a_ev = ck < 0 ? NEVER : S.t + (uint64_t)(82 * ck);
    }
    if ((v & ADC_CR_ADEN) && !(S.a_cr & ADC_CR_ADEN)) {
      if (S.t < S.a_vreg_t + US(20))
        violation("ADEN за %.1f мкс після ADVREGEN",
                  (double)(S.t - S.a_vreg_t) / 192.0);
      S.a_cr |= ADC_CR_ADEN;
      S.a_state = 2;
      S.a_ev = ck < 0 ? NEVER : S.t + US(1);
    }
    if ((v & ADC_CR_ADSTART) && !(S.a_cr & ADC_CR_ADSTART)) {
      if (!(S.a_isr & ADC_ISR_ADRDY) || !(S.a_cr & ADC_CR_ADEN))
        violation("ADSTART без ADRDY");
      if (!S.a_cal_ok)
        violation("ADSTART без калібрування після скиду чи Stop 2");
      S.a_cr |= ADC_CR_ADSTART;
      S.a_state = 4;
      S.a_rank = 0;
      int ch = adc_next_ch();
      if (ch < 0) {
        violation("ADSTART з порожньою послідовністю");
        S.a_cr &= ~ADC_CR_ADSTART;
        S.a_state = 0;
      } else
        S.a_ev = ck < 0 ? NEVER : S.t + adc_conv_t(ch);
    }
    if (v & ADC_CR_ADSTP) {
      S.a_cr &= ~(ADC_CR_ADSTART | ADC_CR_ADSTP);
      if (S.a_state == 4) {
        S.a_state = 0;
        S.a_ev = NEVER;
      }
    }
    if ((v & ADC_CR_ADDIS) && (S.a_cr & ADC_CR_ADEN)) {
      S.a_cr |= ADC_CR_ADDIS;
      S.a_state = 3;
      S.a_ev = S.t + US(0.3);
    }
    break;
  case 0xC:
    S.a_cfgr1 = v;
    break;
  case 0x10:
    S.a_cfgr2 = v;
    break;
  case 0x14:
    S.a_smpr = v;
    break;
  case 0x20:
  case 0x24:
  case 0x2C:
  case 0xA0:
  case 0xA4:
    break;
  case 0x28:
    S.a_chselr = v;
    S.a_isr |= ADC_ISR_CCRDY;
    break;
  case 0xB4:
    S.a_calfact = v;
    break;
  case 0x308:
    S.a_ccr = v;
    break;
  default:
    soc_log("ADC write +%x = %08x", o, v);
  }
}

// ── Flash ──────────────────────────────────────────────────────────────────
// Частка операції, що встигла до обриву; 1 — операція дійшла кінця. Рвуть двоє: сценарій (`cut`, живлення) і пес, чий
// строк припав на саму операцію, — скид посеред неї лишає вміст «not guaranteed» (RM0461 §3.3.6).
static double op_done(uint64_t dur) {
  S.flash_ops++;
  if (S.cut_at_op >= 0 && S.flash_ops - 1 == S.cut_at_op) {
    S.power_lost = 1;
    return S.cut_frac;
  }
  if (S.wd_deadline >= S.t + dur) {
    S.t += dur; // код у тій самій Flash — ядро стоїть
    return 1;
  }
  double f = S.wd_deadline > S.t ? (double)(S.wd_deadline - S.t) / (double)dur : 0;
  S.t = S.wd_deadline > S.t ? S.wd_deadline : S.t;
  return f;
}
static void flash_program(uint32_t off, uint32_t lo, uint32_t hi) {
  uint32_t olo, ohi;
  memcpy(&olo, S.flash + off, 4);
  memcpy(&ohi, S.flash + off + 4, 4);
  if ((olo & ohi) != 0xFFFFFFFFu && (lo | hi)) {
    S.fsr |= FLASH_SR_PROGERR;
    violation("PROGERR: dw %08x не стертий (%08x%08x)", off, ohi, olo);
    return;
  }
  if (S.dead_dw[off / 8] == 1 && (lo | hi)) { // стертий на вигляд, та не для блока запису: прапорець той самий, і
    S.fsr |= FLASH_SR_PROGERR;                // нуль — той самий виняток (RM0461 §3.3.8)
    return;
  }
  if (S.dead_dw[off / 8] == 3) // три біти лишаються одиницями: SEC-DED буває бачить у цьому одну помилку й «виправляє» її
    lo |= 0x7000;
  S.n_dw++;
  double f = op_done(US(82)); // <0.2 — стертий, <0.5 — ECC-помилка, інакше цілий
  if (f < 1) {
    if (f >= 0.2 &&
        f < 0.5) { // недописаний dw. Код (72,64): ≈ 28 % випадкових слів
                   // читаються як «одна помилка, виправлено» — сміттям без ECCD
      uint32_t m = xr(), r = xr() & 255;
      lo |= m;
      hi |= xr();
      memcpy(S.flash + off, &lo, 4);
      memcpy(S.flash + off + 4, &hi, 4);
      if (r >= 72)
        S.ecc_bad[off / 8] = 1;
      else if (r)
        S.ecc_one[off / 8] = 1;
    } else if (f >= 0.5) {
      memcpy(S.flash + off, &lo, 4);
      memcpy(S.flash + off + 4, &hi, 4);
    }
    return;
  }
  memcpy(S.flash + off, &lo, 4);
  memcpy(S.flash + off + 4, &hi, 4);
  S.ecc_bad[off / 8] = S.dead_dw[off / 8] == 2; // прапорця «лягло не те» §3.3.8 не має — скаже лише читання
  S.ecc_one[off / 8] = S.dead_dw[off / 8] == 3;
  S.fsr |= (S.fcr & FLASH_CR_EOPIE) ? FLASH_SR_EOP : 0;
}
static void flash_erase(uint32_t pg) {
  S.n_erase++;
  S.page_erases[pg]++;
  double f = op_done(MS(22));
  if (f < 1) {
    if (f >= 0.2)
      for (uint32_t i = 0; i < 2048; i += 8) {
        uint32_t a, b;
        memcpy(&a, S.flash + pg * 2048 + i, 4);
        memcpy(&b, S.flash + pg * 2048 + i + 4, 4);
        if (f >= 0.8)
          a = b = 0xFFFFFFFFu;
        else {
          a |= xr();
          b |= xr();
        }
        memcpy(S.flash + pg * 2048 + i, &a, 4);
        memcpy(S.flash + pg * 2048 + i + 4, &b, 4);
        S.ecc_bad[(pg * 2048 + i) / 8] = (a & b) != 0xFFFFFFFFu && (xr() & 1);
      }
    return;
  }
  memset(S.flash + pg * 2048, 0xFF, 2048);
  memset(S.ecc_bad + pg * 256, 0, 256);
  memset(S.ecc_one + pg * 256, 0, 256);
}
static uint32_t fl_rd(uint32_t o) {
  switch (o) {
  case 0:
    return S.facr;
  case 0x10:
    return S.fsr;
  case 0x14:
    return S.fcr;
  case 0x18:
    return S.feccr;
  case 0x20:
    return S.foptr;
  case 0x24:
  case 0x28:
  case 0x2C:
  case 0x30:
  case 0x34:
  case 0x38:
    return 0xFFFFFFFFu;
  case 8:
  case 0xC:
    return 0;
  }
  soc_log("FLASH read +%x", o);
  return 0;
}
static void fl_wr(uint32_t o, uint32_t v) {
  switch (o) {
  case 0:
    S.facr = v;
    clk_update();
    break;
  case 8:
    if (v == 0x45670123u)
      S.fkey = 1;
    else if (v == 0xCDEF89ABu && S.fkey == 1) {
      S.fcr &= ~FLASH_CR_LOCK;
      S.fkey = 0;
    } else {
      violation("FLASH KEYR %08x", v);
      S.fkey = 9;
    }
    break;
  case 0xC:
    break;
  case 0x10:
    S.fsr &= ~v;
    break;
  case 0x14:
    if (S.fcr & FLASH_CR_LOCK) {
      if (!(v & FLASH_CR_LOCK))
        violation("FLASH CR під замком");
      break;
    }
    S.fcr = v & ~FLASH_CR_STRT;
    if (v & FLASH_CR_STRT) {
      if (S.fsr & 0xC3FA) {
        S.fsr |= FLASH_SR_PGSERR;
        violation("стирання зі старими помилками SR=%08x", S.fsr);
        break;
      }
      if (v & FLASH_CR_PER)
        flash_erase((v >> 3) & 0x7F);
      else
        violation("STRT без PER");
    }
    break;
  case 0x18:
    S.feccr = (S.feccr & ~0x01000000u) | (v & 0x01000000u);
    if (v & FLASH_ECCR_ECCD)
      S.feccr &= ~(FLASH_ECCR_ECCD | 0x1FFFFu);
    if (v & FLASH_ECCR_ECCC)
      S.feccr &= ~FLASH_ECCR_ECCC;
    break;
  default:
    soc_log("FLASH write +%x = %08x", o, v);
  }
}

// ── RCC / PWR ──────────────────────────────────────────────────────────────
static uint32_t rcc_rd(uint32_t o) {
  if (o >= 0x110) {
    soc_log("RCC read +%x", o);
    return 0;
  }
  uint32_t v = RCCR(o);
  if (o == 0x90)
    return S.bdcr;
  if (o == 0x94) {
    v = (v & 0x00FFFFFFu) | S.csr_flags;
    if (lsi_on())
      v |= RCC_CSR_LSIRDY;
    else
      v &= ~RCC_CSR_LSIRDY;
  }
  return v;
}
static void rcc_wr(uint32_t o, uint32_t v) {
  if (o >= 0x110) {
    soc_log("RCC write +%x", o);
    return;
  }
  switch (o) {
  case 0:
    v &= ~(RCC_CR_MSIRDY | RCC_CR_HSIRDY | RCC_CR_HSIKERDY | RCC_CR_HSERDY |
           RCC_CR_PLLRDY);
    if ((v & RCC_CR_MSION) || !(RCCR(8) & 3))
      v |= RCC_CR_MSION | RCC_CR_MSIRDY;
    if (v & RCC_CR_HSION)
      v |= RCC_CR_HSIRDY;
    if (v & RCC_CR_HSIKERON)
      v |= RCC_CR_HSIKERDY; // «not set when HSI16 is enabled by HSIKERON» —
                            // RM0461 §6.4.1
    if (v & RCC_CR_HSEON) {
      violation("HSE увімкнено — модель його не має");
    }
    if (v & RCC_CR_PLLON) {
      violation("PLL увімкнено — модель його не має");
    }
    RCCR(0) = v;
    clk_update();
    break;
  case 8:
    RCCR(8) = (v & ~(RCC_CFGR_SWS | 0)) | ((v & 3) << 2) | RCC_CFGR_HPREF |
              RCC_CFGR_PPRE1F | RCC_CFGR_PPRE2F;
    clk_update();
    break;
  case 0x90:
    if (!(S.pwr[0] & PWR_CR1_DBP)) {
      violation("BDCR пишуть за DBP = 0");
      break;
    }
    if (v & RCC_BDCR_BDRST) {
      S.bdcr = RCC_BDCR_BDRST;
      S.rtc_prer = 0x007F00FF;
      S.rtc_wutr = 0xFFFF;
      S.rtc_cr = 0;
      S.rtc_sr = 0;
      memset(S.bkp, 0, sizeof S.bkp);
      S.rtc_unlock = 0;
      cal_rebase(0);
      S.wut_next = S.wut_left = NEVER;
      S.lse_t = NEVER; // «only affects the LSE oscillator, the RTC, the backup
                       // registers and» BDCR — §6.1.3
      S.rtc_init = 0;  // ICSR теж: скидне значення 0x07 — без INIT, INITF, RSF
      S.rtc_icsr_cfg = 0; // і BIN, а WUTWF = 1 (§30.6.4)
      S.wutwf_t = 0;
      S.rsf_cleared = 1;
      S.tamp_cr1 = 0xFFFF0000u; // внутрішні тампери знову ввімкнено (§31.6.1)
      S.rsf_t = S.shadow_ok_t = NEVER;
      soc_log("СКИД backup-домену");
      break;
    }
    {
      int was = rtc_ck();
      int64_t s = cal_now_s(S.t, NULL);
      uint32_t old = S.bdcr;
      if ((S.bdcr & RCC_BDCR_RTCSEL) && ((v ^ S.bdcr) & RCC_BDCR_RTCSEL)) {
        violation("RTCSEL міняють без BDRST");
        v = (v & ~RCC_BDCR_RTCSEL) | (S.bdcr & RCC_BDCR_RTCSEL);
      }
      if ((old & v & RCC_BDCR_LSEON) &&
          (v & RCC_BDCR_LSEDRV) > (old & RCC_BDCR_LSEDRV)) {
        // §6.2.5: «the drive capability can not be increased if LSEON = 1»
        violation("LSEDRV піднімають за LSEON = 1 — привід лишився старий");
        v = (v & ~RCC_BDCR_LSEDRV) | (old & RCC_BDCR_LSEDRV);
      }
      if (((v ^ old) & RCC_BDCR_LSEBYP) &&
          (old & (RCC_BDCR_LSEON | RCC_BDCR_LSERDY))) {
        // §6.4.30: «only when the external 32 kHz oscillator is disabled»
        violation("LSEBYP пишуть за живого LSE — пропав");
        v ^= RCC_BDCR_LSEBYP;
      }
      S.bdcr = (v & ~(RCC_BDCR_LSERDY | RCC_BDCR_LSESYSRDY)) |
               (old & RCC_BDCR_LSERDY);
      if (v & ~old & RCC_BDCR_LSEON)
        lse_start();
      if (old & ~v & RCC_BDCR_LSEON) { // LSERDY «goes low after six LSE clock
        S.lse_t = NEVER; // cycles» (§6.4.30): мертвий кварц їх не дасть; живому
        if (S.env.lse_hz > 0) { // цих 0.2 мс не рахуємо
          S.bdcr &= ~RCC_BDCR_LSERDY;
          if (old & RCC_BDCR_LSERDY)
            lse_lost();
        }
      }
      rtc_reclock(was, s);
    }
    break;
  case 0x94:
    if (v & RCC_CSR_RMVF)
      S.csr_flags = 0;
    RCCR(0x94) = v & 0x007FFFFFu & ~RCC_CSR_LSIRDY;
    break;
  case 0x108:
    RCCR(o) = (v & 0xFF) | 0x00030000;
    break;
  case 0x28:
  case 0x2C:
  case 0x30:
  case 0x38:
  case 0x3C:
  case 0x40:
  case 0x44: // скиди периферії
    if (o == 0x38 && (v & RCC_APB1RSTR1_I2C2RST))
      i2c_reset();
    if (o == 0x38 && (v & RCC_APB1RSTR1_USART2RST))
      usart_reset();
    if (o == 0x40 && (v & RCC_APB2RSTR_ADCRST))
      adc_reset();
    RCCR(o) = v;
    break;
  default:
    RCCR(o) = v;
  }
}
static uint32_t pwr_rd(uint32_t o) { return o < 0x100 ? S.pwr[o / 4] : 0; }
static void pwr_wr(uint32_t o, uint32_t v) {
  if (o >= 0x100)
    return;
  if (o == 0x10 || o == 0x14)
    return;
  if (o == 0x18) {
    S.pwr[0x10 / 4] &= ~v;
    return;
  }
  S.pwr[o / 4] = v;
}

// ── RTC / TAMP ─────────────────────────────────────────────────────────────
static uint32_t rtc_rd(uint32_t o) {
  double sub;
  switch (o) {
  case 0: {
    int64_t s = shadow(&sub);
    if (S.t < S.shadow_ok_t && !S.rtc_init)
      violation("RTC TR читають до RSF (тінь застигла)");
    S.dr_latch = dr_of(s);
    S.dr_locked = 1;
    return tr_of(s);
  }
  case 4: {
    if (S.dr_locked) {
      S.dr_locked = 0;
      return S.dr_latch;
    }
    int64_t s = shadow(NULL);
    return dr_of(s);
  }
  case 8: {
    int64_t s = shadow(&sub);
    if (!S.dr_locked) {
      S.dr_latch = dr_of(s);
      S.dr_locked = 1;
    }
    uint32_t ps = S.rtc_prer & 0x7FFF;
    return ps - (uint32_t)(sub * (ps + 1));
  }
  case 0xC: {
    uint32_t v = S.rtc_icsr_cfg;
    if (S.rtc_init) {
      v |= RTC_ICSR_INIT;
      if (S.t >= S.rtc_initf_t)
        v |= RTC_ICSR_INITF;
    }
    int Y, M, D, h, m, x, w;
    civil(cal_now_s(S.t, NULL), &Y, &M, &D, &h, &m, &x, &w);
    if (Y != 2000)
      v |= RTC_ICSR_INITS;
    if (S.t >= S.rsf_t || !S.rsf_cleared)
      v |= RTC_ICSR_RSF;
    if (!(S.rtc_cr & RTC_CR_WUTE) && S.t >= S.wutwf_t) // стоїть і без такту
      v |= RTC_ICSR_WUTWF;
    return v;
  }
  case 0x10:
    return S.rtc_prer;
  case 0x14:
    return S.rtc_wutr;
  case 0x18:
    return S.rtc_cr;
  case 0x24:
    return 0;
  case 0x28:
    return 0;
  case 0x2C:
    return 0;
  case 0x40:
  case 0x44:
  case 0x48:
  case 0x4C:
    return 0;
  case 0x50:
    return S.rtc_sr;
  case 0x54:
    return (S.rtc_sr & RTC_SR_WUTF) && (S.rtc_cr & RTC_CR_WUTIE)
               ? RTC_MISR_WUTMF
               : 0;
  }
  soc_log("RTC read +%x", o);
  return 0;
}
static void rtc_wr(uint32_t o, uint32_t v) {
  if (o == 0x24) {
    if (v == 0xCA)
      S.rtc_wpkey = 1;
    else if (v == 0x53 && S.rtc_wpkey) {
      S.rtc_unlock = 1;
      S.rtc_wpkey = 0;
    } else {
      S.rtc_unlock = 0;
      S.rtc_wpkey = 0;
    }
    return;
  }
  if (o == 0x5C) {
    if (!(S.pwr[0] & PWR_CR1_DBP)) {
      violation("RTC SCR за DBP = 0 — пропав");
      return;
    }
    S.rtc_sr &= ~v;
    return;
  }
  int prot = !S.rtc_unlock || !(S.pwr[0] & PWR_CR1_DBP);
  if (o == 0xC && !(v & RTC_ICSR_RSF) &&
      !((v ^ (S.rtc_init ? RTC_ICSR_INIT : 0)) & RTC_ICSR_INIT)) {
    // лише гасіння RSF: RM дозволяє під замком писати RSF? HAL відмикає —
    // відмикаємо й ми
    if (prot) {
      violation("RSF гасять під замком");
      return;
    }
    S.rsf_cleared = 1;
    S.rsf_t = rtc_ck() ? S.t + (uint64_t)((1.0 + uni()) * rtcclk_u()) : NEVER;
    if (S.shadow_ok_t != NEVER && S.shadow_ok_t > S.t) {
      if (S.rsf_t < S.shadow_ok_t)
        S.rsf_t = S.shadow_ok_t;
    } else if (S.shadow_ok_t == NEVER)
      S.shadow_ok_t = S.rsf_t;
    return;
  }
  if (prot) {
    violation("RTC +%x пишуть під замком (DBP=%d)", o,
              (int)!!(S.pwr[0] & PWR_CR1_DBP));
    return;
  }
  switch (o) {
  case 0:
  case 4:
    if (!S.rtc_init) {
      violation("TR/DR поза INIT");
      return;
    }
    {
      int Y, M, D, h, m, x, w;
      civil(S.cal_frozen_s, &Y, &M, &D, &h, &m, &x, &w);
      if (o == 0) {
        h = (int)unbcd((v >> 16) & 0x3F);
        m = (int)unbcd((v >> 8) & 0x7F);
        x = (int)unbcd(v & 0x7F);
      } else {
        Y = 2000 + (int)unbcd((v >> 16) & 0xFF);
        M = (int)unbcd((v >> 8) & 0x1F);
        D = (int)unbcd(v & 0x3F);
      }
      S.cal_frozen_s = uncivil(Y, M, D, h, m, x);
    }
    break;
  case 0xC:
    S.rtc_icsr_cfg = v & 0x1F00;
    if ((v & RTC_ICSR_INIT) && !S.rtc_init) {
      S.cal_frozen_s = cal_now_s(S.t, NULL);
      S.rtc_init = 1;
      if (S.wut_next != NEVER)
        S.wut_left = S.wut_next - S.t;
      S.wut_next = NEVER;
      S.rtc_initf_t = rtc_ck() ? S.t + (uint64_t)(2 * rtcclk_u()) : NEVER;
    } else if (!(v & RTC_ICSR_INIT) && S.rtc_init) {
      S.rtc_init = 0;
      S.cal_base_s = S.cal_frozen_s;
      S.cal_base_t = S.t + (uint64_t)(4 * rtcclk_u());
      S.rsf_cleared = 1;
      S.rsf_t = S.shadow_ok_t =
          rtc_ck() ? S.t + (uint64_t)(6 * rtcclk_u()) : NEVER;
      if (S.wut_left != NEVER)
        S.wut_next =
            (S.rtc_cr & 4)
                ? S.cal_base_t +
                      (uint64_t)(ceil((double)S.wut_left / rtc_sec_u() - 1e-6) *
                                 rtc_sec_u())
                : S.t + S.wut_left;
      S.wut_left = NEVER;
    }
    if (!(v & RTC_ICSR_RSF))
      S.rsf_cleared = 1;
    break;
  case 0x10:
    if (!S.rtc_init) {
      violation("PRER поза INIT");
      return;
    }
    S.rtc_prer = v;
    break;
  case 0x14:
    if (S.rtc_cr & RTC_CR_WUTE || S.t < S.wutwf_t) {
      violation("WUTR за WUTWF = 0 — пропав");
      return;
    }
    S.rtc_wutr = v;
    break;
  case 0x18: {
    uint32_t was = S.rtc_cr;
    if ((was & RTC_CR_WUTE) && (v & RTC_CR_WUTE) && ((was ^ v) & 7))
      violation("WUCKSEL за WUTE = 1");
    S.rtc_cr = v;
    if ((was & RTC_CR_WUTE) && !(v & RTC_CR_WUTE))
      S.wutwf_t =
          rtc_ck()
              ? S.t + (uint64_t)(((was & 4) ? 129.0
                                            : (double)(16 >> (was & 3)) + 1.0) *
                                 rtcclk_u())
              : NEVER;
    if ((was ^ v) & RTC_CR_WUTE)
      wut_plan();
    break;
  }
  case 0x28:
  case 0x2C:
  case 0x40:
  case 0x44:
  case 0x48:
  case 0x4C:
    break;
  default:
    soc_log("RTC write +%x = %08x", o, v);
  }
}

// ── IWDG / RNG ─────────────────────────────────────────────────────────────
static double wd_period(void) {
  return (S.wd_rlr + 1.0) * (double)(4u << (S.wd_pr > 6 ? 6 : S.wd_pr)) *
         lsi_u();
}
static void wd_kick(void) {
  if (S.wd_on && S.wd_last_kick) {
    uint64_t g = S.t - S.wd_last_kick;
    if (g > S.max_kick_gap) {
      S.max_kick_gap = g;
      S.max_kick_pc = S.cpu.r[14];
    }
  }
  S.wd_last_kick = S.t;
  S.wd_deadline = S.wd_on ? S.t + (uint64_t)wd_period() : NEVER;
}
static uint32_t wd_rd(uint32_t o) {
  switch (o) {
  case 0:
    return 0;
  case 4:
    return S.wd_pr;
  case 8:
    return S.wd_rlr;
  case 0xC:
    return S.t < S.wd_sr_until ? 7 : 0;
  case 0x10:
    return S.wd_win;
  }
  return 0;
}
static void wd_wr(uint32_t o, uint32_t v) {
  switch (o) {
  case 0:
    if (v == 0xCCCC) {
      S.wd_on = 1;
      wd_kick();
    } else if (v == 0xAAAA) {
      wd_kick();
      S.wd_unlock = 0;
    } else if (v == 0x5555)
      S.wd_unlock = 1;
    break;
  case 4:
    if (!S.wd_unlock)
      violation("IWDG PR під замком");
    S.wd_pr = v & 7;
    S.wd_sr_until = S.t + (uint64_t)(5 * lsi_u());
    break;
  case 8:
    if (!S.wd_unlock)
      violation("IWDG RLR під замком");
    S.wd_rlr = v & 0xFFF;
    S.wd_sr_until =
        S.t +
        (uint64_t)(5.0 * (double)(4u << (S.wd_pr > 6 ? 6 : S.wd_pr)) * lsi_u());
    break;
  case 0x10:
    S.wd_win = v & 0xFFF;
    S.wd_sr_until = S.t + (uint64_t)(5 * lsi_u());
    wd_kick();
    break;
  }
}
static int rng_ck(void) {
  uint32_t s = (RCCR(0x88) >> 30) & 3;
  return s == 3 ? 1 : s == 1 ? 1 : 0;
} // 3 — MSI, 1 — LSI; PLL/LSE не йдуть
static uint32_t rng_rd(uint32_t o) {
  switch (o) {
  case 0:
    return S.r_cr;
  case 4:
    return S.r_sr;
  case 0x10:
    return S.r_htcr;
  case 8: {
    if (!(S.r_sr & RNG_SR_DRDY))
      violation("RNG DR без DRDY");
    S.r_sr &= ~RNG_SR_DRDY;
    S.r_ev = S.t + US(5);
    return xr();
  }
  }
  return 0;
}
static void rng_wr(uint32_t o, uint32_t v) {
  if (o == 0) {
    S.r_cr = v;
    if ((v & RNG_CR_RNGEN) && !(v & RNG_CR_CONDRST)) {
      if (((RCCR(0x88) >> 30) & 3) == 1)
        S.r_sr |= RNG_SR_CECS |
                  RNG_SR_CEIS; /* LSI: такт заповільний, 32 кГц проти порога */
      else if (rng_ck())
        S.r_ev = S.t + US(40);
    } else {
      S.r_sr &= ~RNG_SR_DRDY;
      S.r_ev = NEVER;
    }
  } else if (o == 4)
    S.r_sr &= v | RNG_SR_DRDY;
  else if (o == 0x10)
    S.r_htcr = v;
}

// ── AES (RM0461 розділ 21: ECB · CBC · CTR · CCM; GCM — зупинка вголос) ─────
static const uint8_t *sbox(void) {
  static uint8_t s[256];
  static int ok;
  if (!ok) {
    uint8_t p = 1, q = 1;
    do {
      p = (uint8_t)(p ^ (p << 1) ^ ((p & 0x80) ? 0x1B : 0));
      q ^= (uint8_t)(q << 1);
      q ^= (uint8_t)(q << 2);
      q ^= (uint8_t)(q << 4);
      if (q & 0x80)
        q ^= 0x09;
      uint8_t x =
          (uint8_t)(q ^ (uint8_t)(q << 1 | q >> 7) ^
                    (uint8_t)(q << 2 | q >> 6) ^ (uint8_t)(q << 3 | q >> 5) ^
                    (uint8_t)(q << 4 | q >> 4));
      s[p] = x ^ 0x63;
    } while (p != 1);
    s[0] = 0x63;
    ok = 1;
  }
  return s;
}
static void aes_enc(const uint8_t *key, int klen, const uint8_t *in,
                    uint8_t *out) {
  const uint8_t *sb = sbox();
  int nk = klen / 4, nr = nk + 6;
  uint8_t w[240];
  memcpy(w, key, (size_t)klen);
  uint8_t rc = 1;
  for (int i = nk; i < 4 * (nr + 1); i++) {
    uint8_t t[4];
    memcpy(t, w + 4 * (i - 1), 4);
    if (i % nk == 0) {
      uint8_t x = t[0];
      t[0] = sb[t[1]] ^ rc;
      t[1] = sb[t[2]];
      t[2] = sb[t[3]];
      t[3] = sb[x];
      rc = (uint8_t)(rc << 1 ^ (rc & 0x80 ? 0x1B : 0));
    } else if (nk > 6 && i % nk == 4)
      for (int k = 0; k < 4; k++)
        t[k] = sb[t[k]];
    for (int k = 0; k < 4; k++)
      w[4 * i + k] = w[4 * (i - nk) + k] ^ t[k];
  }
  uint8_t s[16];
  for (int i = 0; i < 16; i++)
    s[i] = in[i] ^ w[i];
  for (int r = 1; r <= nr; r++) {
    uint8_t t[16];
    for (int i = 0; i < 16; i++)
      t[i] = sb[s[(i + 4 * (i % 4)) % 16]];
    if (r < nr)
      for (int c = 0; c < 4; c++) {
        uint8_t *a = t + 4 * c, x = a[0] ^ a[1] ^ a[2] ^ a[3], a0 = a[0];
        for (int k = 0; k < 4; k++) {
          uint8_t y = (uint8_t)(a[k] ^ (k == 3 ? a0 : a[k + 1]));
          y = (uint8_t)(y << 1 ^ (y & 0x80 ? 0x1B : 0));
          a[k] ^= y ^ x;
        }
      }
    for (int i = 0; i < 16; i++)
      s[i] = t[i] ^ w[16 * r + i];
  }
  memcpy(out, s, 16);
}

static uint8_t gmul(uint8_t a, uint8_t b) {
  uint8_t r = 0;
  while (b) {
    if (b & 1)
      r ^= a;
    a = (uint8_t)(a << 1 ^ (a & 0x80 ? 0x1B : 0));
    b >>= 1;
  }
  return r;
}
static void aes_dec(const uint8_t *key, int klen, const uint8_t *in,
                    uint8_t *out) {
  static uint8_t inv[256];
  static int ok;
  const uint8_t *sb = sbox();
  if (!ok) {
    for (int i = 0; i < 256; i++)
      inv[sb[i]] = (uint8_t)i;
    ok = 1;
  }
  int nk = klen / 4, nr = nk + 6;
  uint8_t w[240];
  memcpy(w, key, (size_t)klen);
  uint8_t rc = 1;
  for (int i = nk; i < 4 * (nr + 1); i++) {
    uint8_t t[4];
    memcpy(t, w + 4 * (i - 1), 4);
    if (i % nk == 0) {
      uint8_t x = t[0];
      t[0] = sb[t[1]] ^ rc;
      t[1] = sb[t[2]];
      t[2] = sb[t[3]];
      t[3] = sb[x];
      rc = (uint8_t)(rc << 1 ^ (rc & 0x80 ? 0x1B : 0));
    } else if (nk > 6 && i % nk == 4)
      for (int k = 0; k < 4; k++)
        t[k] = sb[t[k]];
    for (int k = 0; k < 4; k++)
      w[4 * i + k] = w[4 * (i - nk) + k] ^ t[k];
  }
  uint8_t s[16];
  for (int i = 0; i < 16; i++)
    s[i] = in[i] ^ w[16 * nr + i];
  for (int r = nr - 1; r >= 0; r--) {
    uint8_t t[16];
    for (int i = 0; i < 16; i++)
      t[(i + 4 * (i % 4)) % 16] = inv[s[i]];
    for (int i = 0; i < 16; i++)
      t[i] ^= w[16 * r + i];
    if (r)
      for (int c = 0; c < 4; c++) {
        uint8_t a[4];
        memcpy(a, t + 4 * c, 4);
        for (int k = 0; k < 4; k++)
          t[4 * c + k] = gmul(a[k], 14) ^ gmul(a[(k + 1) & 3], 11) ^
                         gmul(a[(k + 2) & 3], 13) ^ gmul(a[(k + 3) & 3], 9);
      }
    memcpy(s, t, 16);
  }
  memcpy(out, s, 16);
}
// §21.4.13: перестановка за DATATYPE діє лише на DINR і DOUTR; ключ (§21.4.14)
// та IV (§21.4.15) вона не зачіпає.
static uint32_t aes_swap(uint32_t v) {
  switch ((S.aes[0] >> 1) & 3) {
  case 1:
    return v << 16 | v >> 16;
  case 2:
    return __builtin_bswap32(v);
  case 3: {
    uint32_t r = 0;
    for (int i = 0; i < 32; i++)
      r |= ((v >> i) & 1) << (31 - i);
    return r;
  }
  default:
    return v;
  }
}
static void be_put(uint8_t *d, uint32_t v) {
  d[0] = (uint8_t)(v >> 24);
  d[1] = (uint8_t)(v >> 16);
  d[2] = (uint8_t)(v >> 8);
  d[3] = (uint8_t)v;
}
static int
aes_key(uint8_t *k) { // KEYR7:0 = K[255:224] … K[31:0]; для 128 біт — KEYR3:0
  static const uint8_t o256[8] = {0x3C, 0x38, 0x34, 0x30,
                                  0x1C, 0x18, 0x14, 0x10};
  int l = (S.aes[0] & AES_CR_KEYSIZE) ? 32 : 16;
  for (int i = 0; i < l / 4; i++)
    be_put(k + 4 * i, S.aes[o256[i + (l == 16 ? 4 : 0)] / 4]);
  return l;
}
static void aes_iv(uint8_t *b) {
  for (int i = 0; i < 4; i++)
    be_put(b + 4 * i, S.aes[0x2C / 4 - i]);
} // IVR3 = IVI[127:96]
static void aes_iv_set(const uint8_t *b) {
  for (int i = 0; i < 4; i++)
    S.aes[0x2C / 4 - i] = (uint32_t)b[4 * i] << 24 |
                          (uint32_t)b[4 * i + 1] << 16 |
                          (uint32_t)b[4 * i + 2] << 8 | b[4 * i + 3];
}
static void aes_ctr_inc(uint8_t *b, int n) {
  for (int i = 15; i >= 16 - n; i--)
    if (++b[i])
      break;
}
#define AES_CHM(cr) (((cr) >> 5 & 3) | ((cr) >> 14 & 4))
static void aes_start(void) { // EN 0 → 1
  uint32_t cr = S.aes[0];
  int chm = (int)AES_CHM(cr), mode = (int)(cr >> 3 & 3),
      ph = (int)(cr >> 13 & 3);
  uint8_t k[32];
  int l = aes_key(k);
  S.aes_in = S.aes_out = 0;
  if (chm == 3 || chm > 4) {
    cpu_halt(&S.cpu, "AES: CHMOD %d модель не має", chm);
    return;
  }
  if (chm < 2 && mode == 1) {
    S.aes_ev = S.t + US(2);
    S.aes[0] &= ~1u;
    S.aes_dk = 1;
    return;
  }                          // Mode 2: ключ розшифрування; EN гасить залізо
  if (chm == 4 && ph == 0) { // CCM Init: B0 із IVR; X = E(B0); EN гасить залізо
    uint8_t b0[16];
    aes_iv(b0);
    aes_enc(k, l, b0, S.aes_x);
    memcpy(S.aes_ctr, b0, 16);
    int L = (b0[0] & 7) + 1;
    S.aes_L = L;
    S.aes_ctr[0] = b0[0] & 7;
    memset(S.aes_ctr + 16 - L, 0, (size_t)L);
    S.aes[0] &= ~1u;
    S.aes_ev = S.t + US(2);
  }
}
static void aes_block(void) { // чотири слова в DINR → один блок
  uint32_t cr = S.aes[0];
  int chm = (int)AES_CHM(cr), mode = (int)(cr >> 3 & 3),
      ph = (int)(cr >> 13 & 3);
  uint8_t k[32], iv[16], ks[16];
  int l = aes_key(k);
  const uint8_t *in = S.aes_ib;
  uint8_t *o = S.aes_ob;
  if (!(cr & 1)) {
    violation("AES: блок у DINR за EN = 0");
    return;
  }
  switch (chm) {
  case 0:
    if (mode == 0)
      aes_enc(k, l, in, o);
    else {
      if (mode == 2 && !S.aes_dk)
        violation("AES: Mode 3 без підготовки ключа");
      aes_dec(k, l, in, o);
    }
    break;
  case 1:
    aes_iv(iv);
    if (mode == 0) {
      for (int i = 0; i < 16; i++)
        iv[i] ^= in[i];
      aes_enc(k, l, iv, o);
      aes_iv_set(o);
    } else {
      if (mode == 2 && !S.aes_dk)
        violation("AES: Mode 3 без підготовки ключа");
      aes_dec(k, l, in, o);
      for (int i = 0; i < 16; i++)
        o[i] ^= iv[i];
      aes_iv_set(in);
    }
    break;
  case 2:
    aes_iv(iv);
    aes_enc(k, l, iv, ks);
    for (int i = 0; i < 16; i++)
      o[i] = in[i] ^ ks[i];
    aes_ctr_inc(iv, 4);
    aes_iv_set(iv);
    break;
  case 4: {
    uint8_t t[16];
    if (ph == 1) {
      for (int i = 0; i < 16; i++)
        t[i] = S.aes_x[i] ^ in[i];
      aes_enc(k, l, t, S.aes_x);
      memset(o, 0, 16);
    } else if (ph == 2) {
      aes_ctr_inc(S.aes_ctr, S.aes_L);
      aes_enc(k, l, S.aes_ctr, ks);
      for (int i = 0; i < 16; i++)
        o[i] = in[i] ^ ks[i];
      memcpy(t, mode == 0 ? in : o, 16);
      int pad = (int)(cr >> 20 & 15);
      if (mode != 0)
        memset(t + 16 - pad, 0,
               (size_t)pad); // §21.4.4: NPBLB — для розшифрування CCM
      for (int i = 0; i < 16; i++)
        t[i] ^= S.aes_x[i];
      aes_enc(k, l, t, S.aes_x);
    } else
      violation("AES CCM: DINR у фазі %d", ph);
    break;
  }
  }
  S.aes_ev = S.t + US(1.1);
}
static void aes_wr(uint32_t o, uint32_t v) {
  if (o == 0) {
    uint32_t was = S.aes[0], lock = AES_CR_KEYSIZE | AES_CR_CHMOD |
                                    AES_CR_MODE | AES_CR_DATATYPE;
    if (v & AES_CR_CCFC)
      S.aes[1] &= ~AES_SR_CCF;
    if (v & AES_CR_ERRC)
      S.aes[1] &= ~(AES_SR_RDERR | AES_SR_WRERR);
    v &= ~(AES_CR_CCFC | AES_CR_ERRC);
    if ((was & 1) && (v & 1))
      v = (v & ~lock) |
          (was & lock); // за EN = 1 запис цих полів залізо ігнорує
    S.aes[0] = v;
    if (!(v & 1)) {
      S.aes_in = S.aes_out = 0;
      if (!(was & 1) && ((was ^ v) & AES_CR_KEYSIZE))
        S.aes_dk = 0;
      return;
    }
    if (!(was & 1))
      aes_start();
    else if (AES_CHM(v) == 4 && (v >> 13 & 3) == 3 &&
             (was >> 13 & 3) != 3) { // CCM Final: T = X ⊕ E(A0)
      uint8_t k[32], a0[16], ks[16];
      int l = aes_key(k);
      memcpy(a0, S.aes_ctr, 16);
      memset(a0 + 16 - S.aes_L, 0, (size_t)S.aes_L);
      aes_enc(k, l, a0, ks);
      for (int i = 0; i < 16; i++)
        S.aes_ob[i] = S.aes_x[i] ^ ks[i];
      S.aes_out = 0;
      S.aes_ev = S.t + US(1.1);
    }
    return;
  }
  if (o == 8) {
    be_put(S.aes_ib + 4 * S.aes_in, aes_swap(v));
    if (++S.aes_in == 4) {
      S.aes_in = 0;
      S.aes_out = 0;
      aes_block();
    }
    return;
  }
  if (o >= 0x10 && o <= 0x3C) {
    int iv = o >= 0x20 && o <= 0x2C;
    if (S.aes[0] & 1) {
      violation("AES: %s пишуть за EN = 1", iv ? "IVR" : "KEYR");
      return;
    }
    if (!iv)
      S.aes_dk = 0;
  }
  S.aes[o / 4 & 31] = v;
}
static uint32_t aes_rd(uint32_t o) {
  if (o != 0xC)
    return (o >= 0x10 && o <= 0x1C) || (o >= 0x30 && o <= 0x3C)
               ? 0
               : S.aes[o / 4 & 31];
  const uint8_t *b = S.aes_ob + 4 * S.aes_out;
  uint32_t v =
      (uint32_t)b[0] << 24 | (uint32_t)b[1] << 16 | (uint32_t)b[2] << 8 | b[3];
  S.aes_out = (S.aes_out + 1) & 3;
  return aes_swap(v);
}

// ── гейтування тактів ──────────────────────────────────────────────────────
static int clocked(uint32_t a) {
  uint32_t b = a & ~0x3FFu;
  switch (b) {
  case 0x40002800:
  case 0x4000B000:
    return (RCCR(0x58) & RCC_APB1ENR1_RTCAPBEN) != 0;
  case 0x40004400:
    return (RCCR(0x58) & RCC_APB1ENR1_USART2EN) != 0;
  case 0x40005800:
    return (RCCR(0x58) & RCC_APB1ENR1_I2C2EN) != 0;
  case 0x40012400:
    return (RCCR(0x60) & RCC_APB2ENR_ADCEN) != 0;
  case 0x48000000:
    return (RCCR(0x4C) & RCC_AHB2ENR_GPIOAEN) != 0;
  case 0x48000400:
    return (RCCR(0x4C) & RCC_AHB2ENR_GPIOBEN) != 0;
  case 0x48000800:
    return (RCCR(0x4C) & RCC_AHB2ENR_GPIOCEN) != 0;
  case 0x48001C00:
    return (RCCR(0x4C) & RCC_AHB2ENR_GPIOHEN) != 0;
  case 0x58001000:
    return (RCCR(0x50) & RCC_AHB3ENR_RNGEN) != 0;
  case 0x58001800:
    return (RCCR(0x50) & RCC_AHB3ENR_AESEN) != 0;
  case 0x58010000:
    return (RCCR(0x64) & 1u) != 0;
  }
  return 1;
}

// Чи є від входу датчика (PB3 — повзунок, PB4 — верх доріжки) шлях до GND:
// крізь доріжку або крізь ключ PA0, що стоїть у нулі. Проти нього внутрішня
// підтяжка (DS13105: 25–55 кОм) програє.
static int pot_grounded(int pin) {
  int cut = S.env.pot_cut, low = (S.gpio[0][0] & 3) == 1 && !pin_out(0, 0);
  if (pin == 4)
    return low || !(cut & 6);
  return !(cut & 1) && (!(cut & 4) || (!(cut & 2) && low));
}
static uint32_t gpio_idr(int p) {
  uint32_t v = 0;
  for (int i = 0; i < 16; i++) {
    uint32_t m = (S.gpio[p][0] >> 2 * i) & 3, pu = (S.gpio[p][3] >> 2 * i) & 3;
    int b;
    if (p == 0 && i == 15 && S.sda_stuck && m != 3)
      b = 0;
    else if (m == 1)
      b = (S.gpio[p][5] >> i) & 1;
    else if (m == 3)
      b = 0;
    else
      b = pu == 1 && !(p == 1 && (i == 3 || i == 4) && pot_grounded(i));
    v |= (uint32_t)b << i;
  }
  return v;
}
FILE *soc_truth;
static void scl_watch(void) { // програмні такти SCL (PB15) відпускають SDA
  int now =
      ((S.gpio[1][0] >> 30) & 3) == 1 ? (int)((S.gpio[1][5] >> 15) & 1) : 1;
  if (now && !S.scl_was && S.sda_stuck && ++S.scl_edges >= 9) {
    S.sda_stuck = 0;
    soc_log("I2C2: 9 тактів SCL — SDA відпущено");
  }
  S.scl_was = now;
}
static void gpio_side(void) {
  scl_watch();
  pa2_watch();
  static int was;
  int now = pin_out(0, 0);
  if (now && !was) {
    if (soc_truth)
      fprintf(soc_truth, "%.6f %lld %.5f %.3f\n", soc_seconds(),
              (long long)soc_calendar_unix(), S.env.pot_frac, S.env.temp_c);
  }
  was = now;
  if (S.env.bme_powered_by_pin)
    bme_power(pin_out(1, 10));
}
void soc_set_lsi(
    double hz) { // зміна частоти LSI на ходу: календар, WUT і пес не стрибають
  double sub;
  int64_t s0 = cal_now_s(S.t, &sub);
  int run = rtc_ck() && !S.rtc_init && rtc_src() == 2;
  double k = S.env.lsi_hz / hz;
  uint64_t wl = S.wut_next == NEVER ? NEVER : S.wut_next - S.t,
           dl = S.wd_deadline == NEVER ? NEVER : S.wd_deadline - S.t;
  S.env.lsi_hz = hz;
  if (run) {
    S.cal_base_s = s0;
    S.cal_base_t = S.t - (uint64_t)(sub * rtc_sec_u());
    if (wl != NEVER)
      S.wut_next = S.t + (uint64_t)((double)wl * k);
  }
  if (dl != NEVER)
    S.wd_deadline = S.t + (uint64_t)((double)dl * k);
  sched();
}
// Кварц став (0) чи знову йде. Чи гасне LSERDY, коли коливання зникли, RM0461
// не каже (§6.4.30 знає лише LSEON = 0), тож сценарій пробує обидва випадки.
void soc_set_lse(double hz, int flag_stays) {
  int was = rtc_ck();
  int64_t s = cal_now_s(S.t, NULL);
  if (hz <= 0 && S.env.lse_hz > 0 && (S.bdcr & RCC_BDCR_LSERDY))
    lse_lost();
  S.env.lse_hz = hz;
  if (hz <= 0) {
    S.lse_t = NEVER;
    if (!flag_stays)
      S.bdcr &= ~RCC_BDCR_LSERDY;
  } else if ((S.bdcr & (RCC_BDCR_LSEON | RCC_BDCR_LSERDY)) == RCC_BDCR_LSEON)
    lse_start();
  rtc_reclock(was, s);
  sched();
  soc_log("LSE: %.1f Гц", hz);
}
// Рука сценарію, не чипа: рік ≠ 00 ставить INITS (§30.6.4), і HAL далі не
// входить в INIT, тобто не чекає такту RTC.
void soc_set_calendar(int64_t unix_s) {
  cal_rebase(unix_s - 946684800);
  wut_plan();
  sched();
}

static uint64_t mut;
static uint64_t soc_mut_bump(void) {
  return mut += 1000003;
} // лічить кожну СПРАВЖНЮ зміну стану (RAM, регістри, читання з побічною дією)
static uint32_t mmio_rd(uint32_t a) {
  if (!clocked(a)) {
    S.n_unclocked++;
    violation("читання %08x без такту", a);
    return 0;
  }
  uint32_t b = a & ~0x3FFu, o = a & 0x3FC;
  switch (b) {
  case 0x40002800:
    if (o != 0xC && o != 0x18 && o != 0x10 && o != 0x50 && o != 0x54)
      mut++;
    return rtc_rd(o);
  case 0x4000B000:
    if (o >= 0x100 && o < 0x150)
      return S.bkp[(o - 0x100) / 4];
    if (o == 0)
      return S.tamp_cr1;
    return S.reg[(a >> 2) & 0x1FFFF];
  case 0x40003000:
    return wd_rd(o);
  case 0x40004400:
    if (o == 0x24)
      mut++;
    return uart_rd(o);
  case 0x40005800: {
    uint32_t v = i2c_rd(o);
    if (o == 0x24) {
      mut++;
      sched();
    }
    return v;
  }
  case 0x40012400:
    if (o == 0x40)
      mut++;
    return adc_rd(o);
  case 0x58000000:
    return rcc_rd(o);
  case 0x58000400:
    return pwr_rd(o);
  case 0x58000800:
    return S.exti[o / 4 & 0x3F];
  case 0x58001000: {
    uint32_t v = rng_rd(o);
    if (o == 8) {
      mut++;
      sched();
    }
    return v;
  }
  case 0x58001800:
    return aes_rd(o);
  case 0x58004000:
    return fl_rd(o);
  case 0x40010000:
    return S.reg[(a >> 2) & 0x1FFFF];
  }
  if (a >= 0x48000000u && a < 0x48002000u) {
    int p = (int)((a - 0x48000000u) >> 10);
    if (o == 0x10)
      return gpio_idr(p);
    return o < 0x2C ? S.gpio[p][o / 4] : 0;
  }
  soc_log("MMIO read %08x — без моделі", a);
  return S.reg[(a >> 2) & 0x1FFFF];
}
static void mmio_wr(uint32_t a, uint32_t v) {
  mut++;
  if (!clocked(a)) {
    S.n_unclocked++;
    violation("запис %08x = %08x без такту — пропав", a, v);
    return;
  }
  uint32_t b = a & ~0x3FFu, o = a & 0x3FC;
  switch (b) {
  case 0x40002800:
    rtc_wr(o, v);
    goto out;
  case 0x4000B000:
    if (o >= 0x100 && o < 0x150) {
      if (!(S.pwr[0] & PWR_CR1_DBP))
        violation("BKP%uR пишуть за DBP = 0", (o - 0x100) / 4);
      else
        S.bkp[(o - 0x100) / 4] = v;
    } else if (o == 0) {
      if (!(S.pwr[0] & PWR_CR1_DBP)) // §31.3.3: під замком і самі TAMP_*
        violation("TAMP_CR1 пишуть за DBP = 0");
      else
        S.tamp_cr1 = v;
    } else
      S.reg[(a >> 2) & 0x1FFFF] = v;
    goto out;
  case 0x40003000:
    wd_wr(o, v);
    goto out;
  case 0x40004400:
    uart_wr(o, v);
    goto out;
  case 0x40005800:
    i2c_wr(o, v);
    goto out;
  case 0x40012400:
    adc_wr(o, v);
    goto out;
  case 0x58000000:
    rcc_wr(o, v);
    goto out;
  case 0x58000400:
    pwr_wr(o, v);
    goto out;
  case 0x58000800:
    if (o == 0x0C)
      S.exti[o / 4] &= ~v;
    else
      S.exti[o / 4 & 0x3F] = v;
    goto out;
  case 0x58001000:
    rng_wr(o, v);
    goto out;
  case 0x58001800:
    aes_wr(o, v);
    goto out;
  case 0x58004000:
    fl_wr(o, v);
    goto out;
  case 0x40010000:
    S.reg[(a >> 2) & 0x1FFFF] = v;
    goto out;
  }
  if (a >= 0x48000000u && a < 0x48002000u) {
    int p = (int)((a - 0x48000000u) >> 10);
    if (o == 0x18)
      S.gpio[p][5] =
          (S.gpio[p][5] | (v & 0xFFFF)) & ~((v >> 16) & ~(v & 0xFFFF));
    else if (o == 0x28)
      S.gpio[p][5] &= ~(v & 0xFFFF);
    else if (o < 0x2C)
      S.gpio[p][o / 4] = v;
    gpio_side();
    goto out;
  }
  soc_log("MMIO write %08x = %08x — без моделі", a, v);
  S.reg[(a >> 2) & 0x1FFFF] = v;
out:
  irq_lines();
  sched();
}

// ── шина ядра ──────────────────────────────────────────────────────────────
static uint32_t sysmem(uint32_t a) {
  uint32_t w = a & ~3u, v = 0xFFFFFFFFu;
  switch (w) {
  case 0x1FFF7590:
    v = 0x0039002A;
    break;
  case 0x1FFF7594:
    v = 0x30385117;
    break;
  case 0x1FFF7598:
    v = 0x38343534;
    break;
  case 0x1FFF7580:
    v = 0x0A1B2C3D;
    break;
  case 0x1FFF7584:
    v = 0x0080E115;
    break;
  case 0x1FFF75A8:
    v = 1504u << 16 | 943u;
    break; // VREFINT_CAL (1.212 В за 3.3 В) | TS_CAL1
  case 0x1FFF75C8:
    v = 0xFFFF0000u | 1253u;
    break;
  case 0x1FFF75E0:
    v = 0xFFFF0100u;
    break;
  }
  return v >> 8 * (a & 3);
}
static void ecc_nmi(void) {
  S.nmi_t = NEVER;
  mut++;
  if (S.feccr & (FLASH_ECCR_ECCD | FLASH_ECCR_ECCC))
    return; // регістр зайнятий (RM0461 §3.3.3)
  S.feccr = S.nmi_eccr;
  cpu_set_pend(&S.cpu, 2);
}
uint32_t soc_read(Cpu *c, uint32_t a, int sz, int fetch) {
  uint32_t v = 0;
  if (a < 0x40000u)
    a += 0x08000000u;
  if (a >= 0x08000000u && a < 0x08040000u && a + (uint32_t)sz <= 0x08040000u) {
    uint32_t o = a - 0x08000000u;
    if (fetch) {
      if (S.cov)
        S.cov[o / 2] = 1;
    }
    if (S.ecc_bad[o / 8] |
        S.ecc_one[o / 8]) { // RM0461 §3.3.3: доки ECCC чи ECCD стоїть, нова
                            // помилка регістра не оновлює — і NMI немає
      int two = S.ecc_bad[o / 8];
      if (two && fetch) {
        cpu_halt(c, "вибірка інструкції з dw з ECC-помилкою %08x", a);
        return 0;
      }
      if (!(S.feccr & (FLASH_ECCR_ECCD | FLASH_ECCR_ECCC))) {
        uint32_t w = (S.feccr & 0x01000000u) |
                     (two ? (S.env.eccr_blind ? 0u : FLASH_ECCR_ECCD)
                          : FLASH_ECCR_ECCC) |
                     (o & ~7u & 0x1FFFFu);
        if (!two)
          S.feccr = w;
        else if (S.nmi_t == NEVER) {
          S.nmi_eccr = w;
          S.nmi_t = S.t + (uint64_t)S.env.nmi_late * S.upc;
          if (S.env.nmi_late)
            sched();
          else
            ecc_nmi();
        }
      } else if (two) {
        if (!S.n_ecc_hidden++)
          soc_log(
              "подвійна помилка %08x: ECCR = %08x зайнятий — ні ECCD, ні NMI",
              a, S.feccr);
      }
    }
    memcpy(&v, S.flash + o, (size_t)sz);
    return v;
  }
  if (a >= 0x20000000u && a < 0x20010000u && a + (uint32_t)sz <= 0x20010000u) {
    if (fetch) {
      cpu_halt(c, "виконання з RAM %08x", a);
      return 0;
    }
    memcpy(&v, S.sram + (a - 0x20000000u), (size_t)sz);
    return v;
  }
  if (a >= 0xE0000000u) {
    if (a >= 0xE000E000u && a < 0xE000F000u)
      return cpu_scs_read(c, a, sz);
    if ((a & ~3u) == 0xE0001000u)
      return c->dwt_ctrl;
    if ((a & ~3u) == 0xE0001004u)
      return (uint32_t)c->cyc;
    if ((a & ~3u) == 0xE0042000u)
      return 0x10016497u;
    soc_log("PPB read %08x", a);
    return 0;
  }
  if (a >= 0x1FFF0000u && a < 0x1FFF8000u)
    return sysmem(a);
  if ((a >= 0x40000000u && a < 0x60000000u)) {
    if (a & (uint32_t)(sz - 1)) {
      cpu_fault(c, 6, 1u << 24, "невирівняно в периферії");
      return 0;
    }
    v = mmio_rd(a & ~3u);
    return v >> 8 * (a & 3);
  }
  c->bfar = a;
  cpu_fault(c, 5, (1u << 9) | (1u << 15),
            fetch ? "вибірка з порожньої адреси" : "читання порожньої адреси");
  if (fetch)
    cpu_halt(c, "вибірка з %08x", a);
  return 0;
}
void soc_write(Cpu *c, uint32_t a, uint32_t v, int sz) {
  if (a >= 0x20000000u && a < 0x20010000u && a + (uint32_t)sz <= 0x20010000u) {
    if (memcmp(S.sram + (a - 0x20000000u), &v, (size_t)sz)) {
      mut++;
      memcpy(S.sram + (a - 0x20000000u), &v, (size_t)sz);
    }
    return;
  }
  if (a >= 0x08000000u && a < 0x08040000u) {
    mut++;
    uint32_t o = a - 0x08000000u;
    if (!(S.fcr & FLASH_CR_PG)) {
      S.fsr |= FLASH_SR_PGSERR;
      violation("запис у Flash %08x без PG", a);
      return;
    }
    if (S.fsr & 0xC3FA) {
      S.fsr |= FLASH_SR_PGSERR;
      violation("програмування зі старими помилками SR=%08x", S.fsr);
      return;
    }
    if (sz != 4) {
      S.fsr |= FLASH_SR_SIZERR;
      violation("програмування Flash розміром %d", sz);
      return;
    }
    if (!S.fpg_have) {
      if (a & 7) {
        S.fsr |= FLASH_SR_PGAERR;
        violation("PGAERR %08x", a);
        return;
      }
      S.fpg_lo = v;
      S.fpg_addr = a;
      S.fpg_have = 1;
      return;
    }
    S.fpg_have = 0;
    if (a != S.fpg_addr + 4) {
      S.fsr |= FLASH_SR_PGAERR;
      violation("PGAERR друга половина %08x", a);
      return;
    }
    flash_program(o - 4, S.fpg_lo, v);
    sched();
    return;
  }
  if (a >= 0xE0000000u) {
    if (a >= 0xE000E000u && a < 0xE000F000u) {
      mut++;
      cpu_scs_write(c, a, v, sz);
      return;
    }
    if ((a & ~3u) == 0xE0001000u) {
      c->dwt_ctrl = v;
      return;
    }
    if ((a & ~3u) == 0xE0001004u)
      return;
    if ((a & ~0xFFu) == 0xE0042000u)
      return;
    soc_log("PPB write %08x = %08x", a, v);
    return;
  }
  if (a >= 0x40000000u && a < 0x60000000u) {
    if (sz != 4) {
      uint32_t w = mmio_rd(a & ~3u), m = (sz == 1 ? 0xFFu : 0xFFFFu)
                                         << 8 * (a & 3);
      v = (w & ~m) | ((v << 8 * (a & 3)) & m);
    }
    mmio_wr(a & ~3u, v);
    return;
  }
  c->bfar = a;
  cpu_fault(c, 5, (1u << 10), "запис у порожню адресу");
}

// ── час ────────────────────────────────────────────────────────────────────
#define MIN_EV(x)                                                              \
  do {                                                                         \
    uint64_t _x = (x);                                                         \
    if (_x < n)                                                                \
      n = _x;                                                                  \
  } while (0)
static void sched(void) {
  uint64_t n = NEVER;
  MIN_EV(S.wut_next);
  MIN_EV(S.wd_deadline);
  MIN_EV(S.lse_t);
  MIN_EV(S.u_tx_done);
  if (S.rx_h != S.rx_t)
    MIN_EV(S.rx_next);
  MIN_EV(S.i_ev);
  MIN_EV(S.a_ev);
  MIN_EV(S.r_ev);
  MIN_EV(S.aes_ev);
  MIN_EV(S.nmi_t);
  S.next_ev = n;
}
static void events(int in_stop) {
  if (S.t >= S.nmi_t)
    ecc_nmi();
  if (S.t >= S.lse_t) {
    int was = rtc_ck();
    int64_t s = cal_now_s(S.t, NULL);
    S.lse_t = NEVER;
    S.bdcr |= RCC_BDCR_LSERDY;
    rtc_reclock(was, s);
    mut++;
  }
  if (S.t >= S.wut_next) {
    S.rtc_sr |= RTC_SR_WUTF;
    S.n_wut++;
    uint32_t n = (S.rtc_wutr & 0xFFFF) + 1;
    double k = (S.rtc_cr & 7) >= 6 ? 65536.0 : 0;
    S.wut_next +=
        (uint64_t)((n + k) * ((S.rtc_cr & 7) >= 4
                                  ? rtc_sec_u()
                                  : rtcclk_u() * (16 >> (S.rtc_cr & 7))));
    irq_lines();
  }
  if (S.t >= S.i_ev || S.t >= S.a_ev || S.t >= S.r_ev || S.t >= S.aes_ev ||
      S.t >= S.u_tx_done || (S.rx_h != S.rx_t && S.t >= S.rx_next))
    mut++;
  if (!in_stop) {
    if (S.t >= S.i_ev)
      i2c_ev();
    if (S.t >= S.a_ev)
      adc_ev();
    if (S.t >= S.r_ev) {
      S.r_sr |= RNG_SR_DRDY;
      S.r_ev = NEVER;
    }
    if (S.t >= S.aes_ev) {
      S.aes[1] |= AES_SR_CCF;
      S.aes_ev = NEVER;
    }
    uart_ev();
  } else if (S.rx_h != S.rx_t && S.t >= S.rx_next)
    uart_ev();
  if (S.t >= S.wd_deadline) {
    soc_log("IWDG: пес укусив; останній поштовх %.3f с тому",
            (double)(S.t - S.wd_last_kick) / U_HZ);
    soc_reset(3);
    return;
  }
  sched();
}
static void stop_exit(void) { // RM0461 §5.4.9: решту периферії скинуто
  adc_reset();
  usart_reset();
  i2c_reset();
  rng_reset();
  aes_reset();
  RCCR(0) = (RCCR(0) &
             ~(RCC_CR_PLLON | RCC_CR_HSEON | RCC_CR_PLLRDY | RCC_CR_HSERDY)) |
            RCC_CR_MSION | RCC_CR_MSIRDY;
  RCCR(8) &= ~0xFu;
  if (RCCR(8) & RCC_CFGR_STOPWUCK)
    RCCR(8) |= 5;
  clk_update();
  // тінь календаря: значення з миті ВХОДУ, доки не минуть до 4 RTCCLK
  if (rtc_ck())
    S.shadow_ok_t = S.t + (uint64_t)(4 * rtcclk_u());
}
static void sleep_step(uint64_t lim) {
  Cpu *c = &S.cpu;
  if (c->sleeping == 2 && c->event) {
    c->event = 0;
    c->sleeping = 0;
    return;
  }
  if (cpu_pending_wake(c)) {
    c->sleeping = 0;
    return;
  }
  int deep = (c->scr >> 2) & 1, lp = S.pwr[0] & 7;
  int stby = deep && lp == 3; // Standby: пробудження = скид, SRAM втрачено
  if (deep && lp != 2 && !stby) {
    cpu_halt(c, "глибокий сон LPMS=%d модель не має", lp);
    return;
  }
  if (!deep) { // Sleep: SysTick і периферія живі
    uint64_t dt = NEVER;
    if (c->st_ctrl & 1) {
      uint32_t v = c->st_val ? c->st_val : c->st_load;
      dt = (uint64_t)(v + 1) * S.upc;
    }
    uint64_t tgt = S.next_ev < lim ? S.next_ev : lim;
    if (dt != NEVER && S.t + dt < tgt)
      tgt = S.t + dt;
    if (tgt == NEVER) {
      cpu_halt(c, "Sleep без жодного джерела пробудження");
      return;
    }
    uint64_t cyc = tgt > S.t ? (tgt - S.t) / S.upc + 1 : 1;
    S.t += cyc * S.upc;
    if (c->st_ctrl & 1) {
      if (cyc > c->st_val) {
        c->st_val = c->st_load;
        c->st_ctrl |= 1u << 16;
        if (c->st_ctrl & 2)
          cpu_set_pend(c, 15);
      } else
        c->st_val -= (uint32_t)cyc;
    }
    if (S.t >= S.next_ev)
      events(0);
    return;
  }
  // Stop 2. Вхід лічимо раз: `run` може перервати сон посередині й повернутись
  // у нього
  int fresh = !S.stop_in;
  S.stop_in = 1;
  if (fresh) {
    S.n_stop2++;
    S.pa2_sleep += ((S.gpio[0][0] >> 4) & 3) != 3;
    S.stop_fw = soc_force_wake > 0 ? S.t + SEC(soc_force_wake) : NEVER;
  }
  if (S.a_cr & (ADC_CR_ADEN | ADC_CR_ADVREGEN) ||
      S.a_ccr & (ADC_CCR_TSEN | ADC_CCR_VREFEN))
    violation("Stop 2 з живим АЦП: CR=%08x CCR=%08x", S.a_cr, S.a_ccr);
  if ((c->st_ctrl & 3) == 3)
    violation("глибокий сон із живим SysTick (ES0506 §2.2.9)");
  if (S.u_tx_busy)
    violation("Stop 2 посеред символу USART2");
  if (!stby && (S.i_cr1 & 1))
    violation("Stop 2 з I2C2 PE = 1 (RM0461 §32.4.16)");
  if (!stby && (S.u_cr1 & 1))
    violation("Stop 2 з USART2 UE = 1 (RM0461 §33.6)");
  if (S.r_cr & RNG_CR_RNGEN)
    violation("Stop 2 з увімкненим RNG");
  if (pin_out(0, 0))
    violation("Stop 2 з увімкненим збудженням доріжки (PA0)");
  if (S.env.bme_powered_by_pin && pin_out(1, 10))
    violation("Stop 2 з увімкненим живленням BME280 (PB10)");
  double sub;
  S.shadow_s = cal_now_s(S.t, &sub);
  S.shadow_sub = sub;
  uint64_t t0 = S.t, wd = S.wd_deadline;
  int frozen = !S.env.iwdg_stop_runs;
  uint64_t left = wd == NEVER ? NEVER : wd - S.t, fw = S.stop_fw;
  if (frozen)
    S.wd_deadline = NEVER;
  for (;;) {
    uint64_t n = NEVER;
    MIN_EV(S.wut_next);
    MIN_EV(S.wd_deadline);
    if (S.rx_h != S.rx_t)
      MIN_EV(S.rx_next);
    if (fw != NEVER && fw <= n && fw <= lim) {
      S.t = fw;
      break;
    }
    if (n > lim) {
      S.t = lim;
      S.stop_units += S.t - t0;
      if (frozen)
        S.wd_deadline = left == NEVER ? NEVER : S.t + left;
      if (S.wd_last_kick && frozen)
        S.wd_last_kick += S.t - t0;
      return;
    } // досі спимо — вийти за ліміт часу
    if (n > S.t)
      S.t = n;
    int r0 = (int)S.n_resets;
    events(1);
    if ((int)S.n_resets != r0) {
      S.stop_in = 0;
      S.stop_units += S.t - t0;
      return;
    }
    if (stby ? (S.rtc_sr & RTC_SR_WUTF) != 0 : cpu_pending_wake(c)) {
      if (stby ? !(S.pwr[0x08 / 4] & PWR_CR3_EIWUL)
               : (c->pend[19] && !(S.exti[0x80 / 4] & (1u << 20)))) {
        violation("WUTF є, а лінію пробудження закрито (%s)",
                  stby ? "EIWUL" : "EXTI IMR20");
        if (S.wut_next == NEVER && S.wd_deadline == NEVER) {
          S.t = lim;
          return;
        }
        continue;
      }
      break;
    }
  }
  S.stop_in = 0;
  S.stop_units += S.t - t0;
  if (frozen) {
    S.wd_deadline = left == NEVER ? NEVER : S.t + left;
    if (S.wd_last_kick)
      S.wd_last_kick += S.t - t0;
  }
  if (stby) {
    S.t += US(50);
    if (!(S.pwr[0x08 / 4] & PWR_CR3_RRS))
      for (size_t i = 0; i < sizeof S.sram; i += 4) {
        uint32_t v = xr();
        memcpy(S.sram + i, &v, 4);
      }
    soc_reset(5);
    return;
  }
  S.t += US(7); // пробудження зі Stop 2
  stop_exit();
  c->sleeping = 0;
  sched();
}

typedef struct {
  uint32_t pc, r[15], fl;
  uint64_t mut, t;
} Snap;
static Snap snaps[256];
static void idle_check(uint64_t lim) { // стрибок назад у ту саму точку з тим
                                       // самим станом = чисте очікування
  Cpu *c = &S.cpu;
  Snap *q = &snaps[(c->r[15] >> 1) & 255];
  uint32_t fl = (uint32_t)(c->n << 3 | c->z << 2 | c->c << 1 | c->v) |
                (uint32_t)c->it << 8 | (uint32_t)c->primask << 16 |
                (uint32_t)c->ipsr << 20;
  if (q->pc == c->r[15] && q->mut == mut && q->fl == fl &&
      !memcmp(q->r, c->r, sizeof q->r) && !cpu_pending_wake(c)) {
    uint64_t n = lim > S.t ? (lim - S.t) / S.upc : 0,
             ev = S.next_ev > S.t ? (S.next_ev - S.t) / S.upc : 0;
    if (ev < n)
      n = ev;
    if (S.wd_sr_until > S.t) {
      uint64_t w = (S.wd_sr_until - S.t) / S.upc;
      if (w < n)
        n = w;
    }
    const uint64_t tt[5] = {S.rsf_t, S.shadow_ok_t, S.wutwf_t, S.rtc_initf_t,
                            S.wd_sr_until};
    for (int i = 0; i < 5; i++)
      if (tt[i] != NEVER && tt[i] > q->t && tt[i] <= S.t) {
        q->t = S.t;
        return;
      } // подія вже сталась — код її ще не прочитав
    for (int i = 0; i < 4; i++)
      if (tt[i] != NEVER && tt[i] > S.t) {
        uint64_t w = (tt[i] - S.t) / S.upc;
        if (w < n)
          n = w;
      }
    if (c->st_ctrl & 1) {
      uint64_t k = c->st_val > 40 ? c->st_val - 40 : 0;
      if (k < n)
        n = k;
    }
    if (n > 40) {
      if (c->st_ctrl & 1)
        c->st_val -= (uint32_t)n;
      S.t += n * S.upc;
      c->cyc += n;
    }
    q->t = S.t;
    return;
  }
  q->pc = c->r[15];
  q->mut = mut;
  q->t = S.t;
  q->fl = fl;
  memcpy(q->r, c->r, sizeof q->r);
}
double soc_force_wake;
void soc_run_until(uint64_t lim) {
  Cpu *c = &S.cpu;
  while (!c->halted && S.t < lim) {
    if (S.power_lost)
      return;
    if (c->sleeping && !(c->any_pend && cpu_pending_wake(c))) {
      sleep_step(lim);
      if (c->reset_req)
        goto rst;
      continue;
    }
    uint32_t pc0 = c->r[15];
    int cyc = cpu_step(c);
    if (!cyc)
      continue;
    if (S.rtc_sr & RTC_SR_WUTF)
      irq_lines();
    c->cyc += (uint64_t)cyc;
    S.t += (uint64_t)cyc * S.upc;
    if (c->st_ctrl & 1) {
      if ((uint32_t)cyc > c->st_val) {
        uint32_t over = (uint32_t)cyc - c->st_val;
        c->st_val = c->st_load >= over ? c->st_load - over + 1 : 0;
        c->st_ctrl |= 1u << 16;
        if (c->st_ctrl & 2)
          cpu_set_pend(c, 15);
      } else
        c->st_val -= (uint32_t)cyc;
    }
    if (S.t >= S.next_ev)
      events(0);
    if (c->r[15] <= pc0)
      idle_check(lim);
    if (c->reset_req) {
    rst:
      c->reset_req = 0;
      soc_reset(4);
    }
  }
}
