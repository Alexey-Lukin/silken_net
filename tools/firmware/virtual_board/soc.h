// SPDX-License-Identifier: AGPL-3.0-or-later
// soc.h — модель STM32WLE5JC на платі Wio-E5 mini: виконує НАШ зібраний образ
// до кремнію. ⛔ Кремнію не атестує (docs/00_03 §3.5, принцип (1)): периферію
// написано за RM0461, а не знято з чипа. Судить лише наш код — порядок
// ініціалізації, такти, піни, сон, вектори, запис журналу.
#ifndef VBOARD_SOC_H
#define VBOARD_SOC_H
#include "cpu.h"
#include <stdint.h>

#define U_HZ 192000000ull // одиниця часу: 1/192 МГц (ділиться на всі MSI)
#define US(x) ((uint64_t)((x) * 192.0))
#define MS(x) ((uint64_t)((x) * 192000.0))
#define SEC(x) ((uint64_t)((x) * 192000000.0))
#define NEVER UINT64_MAX

typedef struct {
  // ── середовище ──
  double lsi_hz;                    // справжня частота LSI цієї плати
  double lse_hz;                    // кварцу модуля; 0 — його немає чи він став
  double lse_start_s;               // розгойдування кварцу до коливань, с
  int iwdg_stop_runs;               // option IWDG_STOP: 1 — пес іде в Stop
  double vdda;                      // В
  double temp_c;                    // °C біля рами
  double pot_frac;                  // частка повзунка 0..1
  double pot_r_track, pot_r_series; // доріжка й послідовний резистор, Ом
  int pot_cut; // обірвані дроти датчика: 1 чорний · 2 коричневий · 4 синій
  int pot_flick, pot_flick_every; // ті самі дроти, але лише на кожну N-ту
                                  // вибірку датчика; 0 — контакт добрий
  int bme_present, bme_addr;
  int bme_powered_by_pin; // 1 — живлення з PB10, 0 — постійне 3V3
  int sram_random_on_por;
  unsigned seed;
  int vbat_separate; // 1 — backup-домен переживає втрату VDD
  double noise_lsb;  // шум АЦП, LSB (рівномірний ±)
  double adc_offset; // зсув нуля некаліброваного АЦП, LSB (величина модельна)
  double
      msi; // справжня частота MSI проти номіналу (DS13105 Table 63: мороз −8 %)
  int optverr; // 1 — FLASH_SR.OPTVERR стоїть після кожного скиду (RM0461 §3.8)
  int berr_every; // хибний BERR на кожному N-му прийнятому байті I2C (ES0506
                  // §2.7.2); 0 — ні
  int eccr_blind; // 1 — NMI є, а ECCD у FLASH_ECCR = 0 (ES0506 §2.2.5)
  int nmi_late;   // на стільки тактів після читання пізніше видно ECCD і NMI;
                  // коли саме, RM0461 §3.3.3 не каже, 0 — одразу
} Env;

typedef struct {
  Cpu cpu;
  Env env;
  uint64_t t, t_last_por;
  uint8_t flash[256 * 1024];
  uint8_t ecc_bad[256 * 1024 / 8]; // 1 — double error на dw
  uint8_t ecc_one[256 * 1024 / 8]; // 1 — однобітна, виправлена (ECCC)
  uint8_t dead_dw[256 * 1024 / 8]; // сценарій: 1 — запису не бере, 2 — каже
                                   // «ок», а лягає нечитабельне, 3 — каже
                                   // «ок», а лягає інше слово; стирання не
                                   // лікує
  uint64_t n_ecc_hidden; // подвійних помилок, яких ніхто не побачив: ECCR був
                         // зайнятий
  uint32_t page_erases[128];
  uint8_t sram[64 * 1024];
  uint32_t reg[0x20000]; // дрібна периферія без моделі
  // RCC
  uint32_t rcc[0x110 / 4];
  uint32_t csr_flags; // RMVF-прапорці скидів
  // PWR
  uint32_t pwr[0x100 / 4];
  // FLASH
  uint32_t facr, fsr, fcr, feccr, foptr;
  uint64_t nmi_t; // коли стане видно відкладену подвійну помилку; NEVER — немає
  uint32_t nmi_eccr;
  int fkey, fokey;
  uint32_t fpg_lo;
  int fpg_have;
  uint32_t fpg_addr;
  // RTC / TAMP (backup-домен)
  uint32_t bdcr, rtc_prer, rtc_wutr, rtc_cr, rtc_icsr_cfg, rtc_sr, bkp[20];
  uint32_t tamp_cr1;
  uint64_t lse_t; // коли стане LSERDY; NEVER — кварц не стартує
  int rtc_unlock, rtc_wpkey;
  uint64_t cal_base_t;
  int64_t cal_base_s; // календар: секунди від 2000-01-01 у мить cal_base_t
  int rtc_init;
  uint64_t rtc_initf_t;
  int64_t cal_frozen_s;
  uint64_t shadow_ok_t;
  int64_t shadow_s;
  double shadow_sub;
  int dr_locked;
  uint32_t dr_latch;
  uint64_t rsf_t;
  int rsf_cleared;
  uint64_t wutwf_t, wut_next, wut_left;
  // IWDG
  int wd_on;
  uint32_t wd_pr, wd_rlr, wd_win;
  int wd_unlock;
  uint64_t wd_deadline, wd_sr_until, wd_last_kick;
  // USART2
  uint32_t u_cr1, u_cr2, u_cr3, u_brr, u_presc, u_isr_err;
  uint8_t u_rdr;
  int u_rxne;
  int u_tx_busy, u_tx_hold;
  uint8_t u_tx_shift, u_tx_holdb;
  uint64_t u_tx_done;
  uint8_t rxq[65536];
  int rx_h, rx_t;
  uint64_t rx_next;
  // I2C2
  uint32_t i_cr1, i_cr2, i_oar1, i_oar2, i_timing, i_timeout, i_isr;
  uint8_t i_rx, i_tx;
  int i_state, i_left, i_dir, i_dev;
  uint64_t i_ev;
  int i_rx_n, sda_stuck, scl_edges, scl_was;
  // BME280
  uint8_t b_reg[256];
  uint8_t b_ptr;
  int b_first;
  int b_on;
  uint64_t b_on_t, b_meas_t;
  // ADC
  uint32_t a_isr, a_ier, a_cr, a_cfgr1, a_cfgr2, a_smpr, a_chselr, a_dr,
      a_calfact, a_ccr;
  int a_cal_ok;
  uint64_t a_vreg_t, a_ev;
  int a_state, a_rank;
  double a_offset;
  // RNG
  uint32_t r_cr, r_sr, r_htcr;
  uint64_t r_ev;
  uint32_t rnd;
  // GPIO: A B C (D–G) H
  uint32_t gpio[8][11];
  uint32_t exti[0x100 / 4];
  // PA2 як ВИХІД (вогник логера): спалахів, найдовший, скільки разів притиснуто
  // в нуль, входів у Stop 2 не в аналозі. І як TX консолі — вікон і їхній час:
  // спокій TX високий, тож світлодіод на ніжці світить і тоді
  int pa2_hi, pa2_tx;
  uint64_t pa2_from, pa2_max, pa2_n, pa2_low, pa2_sleep;
  uint64_t pa2_tx_from, pa2_tx_sum, pa2_tx_n;
  // AES
  uint32_t aes[32];
  int aes_in, aes_out;
  uint8_t aes_ib[16], aes_ob[16], aes_x[16], aes_ctr[16];
  int aes_L, aes_dk;
  uint64_t aes_ev;
  // подія й статистика
  int stop_in;
  uint64_t stop_fw;
  uint64_t next_ev;
  uint64_t n_stop2, n_wut, n_resets, n_dw, n_erase, n_unclocked, n_violation;
  uint64_t stop_units; // час у Stop 2
  uint64_t max_kick_gap;
  uint32_t max_kick_pc;
  uint32_t upc;   // одиниць часу на такт ядра
  int last_reset; // 1 POR 2 NRST 3 IWDG 4 SOFT
  // ін'єкція втрати живлення: на N-й операції Flash, частка виконаного 0..1
  int64_t cut_at_op;
  double cut_frac;
  int64_t flash_ops;
  int power_lost;
  uint8_t *cov; // покриття Flash (по півсловах)
  int quiet;
  void (*tx)(uint8_t b);
} Soc;

extern Soc S;
void soc_power_on(void); // POR
void soc_reset(int cause);
void soc_run_until(uint64_t t);
void soc_feed(const char *s, int n);
double soc_seconds(void);
const char *soc_cause_name(int c);
int64_t soc_calendar_unix(void);
void soc_set_lsi(double hz);
void soc_set_lse(double hz, int flag_stays);
void soc_set_calendar(int64_t unix_s);
extern double soc_force_wake;
extern FILE *soc_truth;
#endif
