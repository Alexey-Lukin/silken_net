// SPDX-License-Identifier: AGPL-3.0-or-later
// vboard.c — віртуальна плата mini: ELF у Flash, сценарій рядками, UART у
// stdout, журнал подій у stderr.
//   vboard <elf> [-s сценарій] [-f flash.bin] [-n] [-q] [-i] [--seed n] [--lsi
//   Гц] [--lse Гц|none] [--lse-start с] [--msi частка]
//          [--freeze-iwdg] [--bme-always] [--wake с] [--berr n] [--optverr]
//          [--eccr-blind] [-t правда]
// Сценарій (час — секунди від старту; «+» — від поточної миті):
//   run <с> · send <текст> · raw <hex> · nrst · por <с> · bor <с> (резервний
//   домен живий) temp <°C> · pot <0..1> · potcut <які дроти обірвано: 1 чорний +
//   2 коричневий + 4 синій; 7 — датчика немає> · potflick <дроти> <N> — ті
//   самі дроти, але лише на кожну N-ту вибірку датчика, 0 — ні · vdda <В> · bme 0|1 · lsi
//   <Гц> · lse <Гц> [1] — 0: кварц став, 1 — а LSERDY лишився стояти ·
//   cal <unix> — календар рукою · flash <elf> — перешити без зняття живлення ·
//   cut <n> <частка> — обірвати n-ту від цієї миті операцію Flash ·
//   dead <адреса> [1|2] — dw, що запису не бере ніколи; 1 — каже, що взяв, а
//   читається нечитабельним, 2 — а читається іншим словом ·
//   nmilate <тактів> — ECCD і NMI видно аж тоді, а не одразу після читання ·
//   ecc1|ecc2 <адреса> — помилка в dw ram <адреса> <байтів> · poke <адреса>
//   <слово> · w32 <адреса> <слово> · r32 <адреса> — як `-w32` і `-r32` зонда,
//   і в регістри ·
//   pa2 — спалахів, найдовший (мс), притискань у нуль, входів у Stop 2 не в
//   аналозі, вікон TX консолі (там ніжка теж світить) і секунд у них, крім ще
//   відкритого · dumpflash <файл> · stat
#include "soc.h"
#include <stdlib.h>
#include <string.h>

// Датчик на дроті — такий, на який зібрано образ: run.py передає сюди дефайни
// теки збірки.
#ifndef BME280_I2C_ADDR_7BIT
#define BME280_I2C_ADDR_7BIT 0x76u
#endif
#ifndef BME280_ALWAYS_ON
#define BME280_ALWAYS_ON 0
#endif

typedef struct {
  uint8_t id[16];
  uint16_t type, mach;
  uint32_t ver, entry, phoff, shoff, flags;
  uint16_t ehsize, phentsize, phnum, shentsize, shnum, shstrndx;
} Eh;
typedef struct {
  uint32_t type, off, vaddr, paddr, filesz, memsz, flags, align;
} Ph;

static int load_elf(const char *fn) {
  FILE *f = fopen(fn, "rb");
  if (!f) {
    perror(fn);
    return -1;
  }
  static uint8_t b[8 << 20];
  size_t n = fread(b, 1, sizeof b, f);
  fclose(f);
  const Eh *e = (const Eh *)b;
  if (n < sizeof *e || memcmp(e->id, "\177ELF", 4)) {
    fprintf(stderr, "не ELF\n");
    return -1;
  }
  for (int i = 0; i < e->phnum; i++) {
    const Ph *p = (const Ph *)(b + e->phoff + (uint32_t)i * e->phentsize);
    if (p->type != 1 || !p->filesz)
      continue;
    if (p->paddr < 0x08000000u || p->paddr + p->filesz > 0x08040000u) {
      fprintf(stderr, "сегмент %08x поза Flash\n", p->paddr);
      return -1;
    }
    memcpy(S.flash + (p->paddr - 0x08000000u), b + p->off, p->filesz);
  }
  return 0;
}
static int nl = 1;
static int stamp = 1;
static FILE *raw;
static int inter;
static void tx(uint8_t b) {
  if (raw) {
    fputc(b, raw);
    fflush(raw);
  }
  if (nl && stamp) {
    printf("[%.3f] ", soc_seconds());
  }
  nl = b == '\n';
  if (b != '\r')
    putchar(b);
}
static void stat_line(const char *w) {
  fprintf(stderr, "     pc=%08x primask=%u systick=%x/%u next_ev=%.6f сон=%d\n",
          S.cpu.r[15], S.cpu.primask, S.cpu.st_ctrl, S.cpu.st_val,
          S.next_ev == NEVER ? -1.0 : (double)S.next_ev / U_HZ, S.cpu.sleeping);
  fprintf(stderr,
          "STAT %-8s t=%.1f с · інстр=%llu · Stop2=%llu (%.4f%% часу) · "
          "WUT=%llu · скидів=%llu (останній %s) · dw=%llu · стирань=%llu · "
          "порушень=%llu · без такту=%llu · мін.SP=%08x (стек %u Б) · макс. "
          "між поштовхами пса=%.3f с (lr=%08x)%s%s\n",
          w, soc_seconds(), (unsigned long long)S.cpu.insn,
          (unsigned long long)S.n_stop2,
          S.t ? 100.0 * (double)S.stop_units / (double)S.t : 0,
          (unsigned long long)S.n_wut, (unsigned long long)S.n_resets,
          soc_cause_name(S.last_reset), (unsigned long long)S.n_dw,
          (unsigned long long)S.n_erase, (unsigned long long)S.n_violation,
          (unsigned long long)S.n_unclocked, S.cpu.min_sp,
          0x20010000u - S.cpu.min_sp, (double)S.max_kick_gap / U_HZ,
          S.max_kick_pc, S.cpu.halted ? " · ЗУПИНКА: " : "",
          S.cpu.halted ? S.cpu.halt_why : "");
}
int main(int argc, char **argv) {
  const char *elf = NULL, *script = NULL, *cov = NULL, *flash_in = NULL;
  S.env = (Env){.lsi_hz = 32000,
                .lse_hz = 32768,
                .lse_start_s = 2.0,
                .iwdg_stop_runs = 1,
                .vdda = 3.3,
                .temp_c = 21.4,
                .pot_frac = 0.42,
                .pot_r_track = 1000,
                .pot_r_series = 330,
                .bme_present = 1,
                .bme_addr = BME280_I2C_ADDR_7BIT,
                .bme_powered_by_pin = !BME280_ALWAYS_ON,
                .sram_random_on_por = 1,
                .seed = 1,
                .noise_lsb = 1.0,
                .adc_offset = 30,
                .msi = 1.0};
  S.cut_at_op = -1;
  for (int i = 1; i < argc; i++) {
    if (!strcmp(argv[i], "-s"))
      script = argv[++i];
    else if (!strcmp(argv[i], "-q"))
      S.quiet = 1;
    else if (!strcmp(argv[i], "-n"))
      stamp = 0;
    else if (!strcmp(argv[i], "--wake"))
      soc_force_wake = atof(argv[++i]);
    else if (!strcmp(argv[i], "-i")) {
      inter = 1;
      stamp = 0;
    } else if (!strcmp(argv[i], "-t"))
      soc_truth = fopen(argv[++i], "w");
    else if (!strcmp(argv[i], "-c"))
      cov = argv[++i];
    else if (!strcmp(argv[i], "-r"))
      raw = fopen(argv[++i], "wb");
    else if (!strcmp(argv[i], "-f"))
      flash_in = argv[++i];
    else if (!strcmp(argv[i], "--seed"))
      S.env.seed = (unsigned)atoi(argv[++i]);
    else if (!strcmp(argv[i], "--lsi"))
      S.env.lsi_hz = atof(argv[++i]);
    else if (!strcmp(argv[i], "--lse")) // none — кварцу немає (atof → 0)
      S.env.lse_hz = atof(argv[++i]);
    else if (!strcmp(argv[i], "--lse-start"))
      S.env.lse_start_s = atof(argv[++i]);
    else if (!strcmp(argv[i], "--freeze-iwdg"))
      S.env.iwdg_stop_runs = 0;
    else if (!strcmp(argv[i], "--bme-always"))
      S.env.bme_powered_by_pin = 0;
    else if (!strcmp(argv[i], "--msi"))
      S.env.msi = atof(argv[++i]);
    else if (!strcmp(argv[i], "--berr"))
      S.env.berr_every = atoi(argv[++i]);
    else if (!strcmp(argv[i], "--optverr"))
      S.env.optverr = 1;
    else if (!strcmp(argv[i], "--eccr-blind"))
      S.env.eccr_blind = 1;
    else
      elf = argv[i];
  }
  if (!elf) {
    fprintf(stderr,
            "vboard <elf> [-s сценарій] … — перелік у шапці vboard.c\n");
    return 2;
  }
  S.rnd = 0x9E3779B9u ^ (S.env.seed * 2654435761u) ^ 1u;
  S.tx = tx;
  memset(S.flash, 0xFF, sizeof S.flash);
  if (flash_in) {
    FILE *f = fopen(flash_in, "rb");
    if (!f || fread(S.flash, 1, sizeof S.flash, f) != sizeof S.flash) {
      perror(flash_in);
      return 2;
    }
    fclose(f);
  }
  if (load_elf(elf))
    return 2;
  if (cov)
    S.cov = calloc(1, sizeof S.flash / 2);
  soc_power_on();
  FILE *f = script ? fopen(script, "r") : stdin;
  if (!f) {
    perror(script);
    return 2;
  }
  char ln[512];
  double at = 0;
  while (fgets(ln, sizeof ln, f)) {
    ln[strcspn(ln, "\r\n")] = 0;
    if (!ln[0] || ln[0] == '#')
      continue;
    char w[32];
    double a = 0, b = 0;
    int skip = 0;
    if (sscanf(ln, "%31s %n", w, &skip) < 1)
      continue;
    const char *arg = ln + skip;
    sscanf(arg, "%lf %lf", &a, &b);
    if (!strcmp(w, "run")) {
      at = *arg == '+' ? soc_seconds() + a : a;
      soc_run_until(SEC(at));
      if (S.power_lost)
        fprintf(stderr, "[%.3f] ЖИВЛЕННЯ ЗНИКЛО посеред операції Flash №%lld\n",
                soc_seconds(), (long long)S.flash_ops - 1);
    } else if (!strcmp(w, "send")) {
      char t[256];
      snprintf(t, sizeof t, "%s\n", arg);
      soc_feed(t, (int)strlen(t));
    } else if (!strcmp(w, "nrst"))
      soc_reset(2);
    else if (!strcmp(w, "por")) {
      S.t += SEC(a);
      S.cut_at_op = -1;
      soc_power_on();
    } else if (!strcmp(w, "temp"))
      S.env.temp_c = a;
    else if (!strcmp(w, "pot"))
      S.env.pot_frac = a;
    else if (!strcmp(w, "vdda"))
      S.env.vdda = a;
    else if (!strcmp(w, "bme"))
      S.env.bme_present = (int)a;
    else if (!strcmp(w, "lsi"))
      soc_set_lsi(a);
    else if (!strcmp(w, "lse"))
      soc_set_lse(a, (int)b);
    else if (!strcmp(w, "cal"))
      soc_set_calendar((int64_t)a);
    else if (!strcmp(w, "flash")) {
      if (load_elf(arg))
        return 2;
      soc_reset(2);
    } else if (!strcmp(w, "potcut"))
      S.env.pot_cut = (int)a;
    else if (!strcmp(w, "potflick")) {
      S.env.pot_flick = (int)a;
      S.env.pot_flick_every = (int)b;
    }
    else if (!strcmp(w, "raw")) {
      char t[256];
      int n = 0;
      for (const char *q = arg; q[0] && q[1] && n < 255; q += 2) {
        unsigned x;
        sscanf(q, "%2x", &x);
        t[n++] = (char)x;
      }
      soc_feed(t, n);
    } else if (!strcmp(w, "cut")) {
      S.cut_at_op = S.flash_ops + (int64_t)a;
      S.cut_frac = b;
    } else if (!strcmp(w, "bor")) { // просідання VDD: SRAM втрачено, резервний
                                    // домен і календар стоять на час провалу
      uint64_t gap = SEC(a);
      S.t += gap;
      S.cal_base_t += gap;
      if (S.wut_next != NEVER)
        S.wut_next += gap;
      if (S.wd_deadline != NEVER)
        S.wd_deadline = NEVER;
      for (size_t i = 0; i < sizeof S.sram; i += 4) {
        uint32_t x = (uint32_t)(i * 2654435761u) ^ 0xA5C3F00Du;
        memcpy(S.sram + i, &x, 4);
      }
      S.b_on = 0;
      soc_reset(1);
    } else if (!strcmp(w, "poke")) { // у Flash — теж повз саму операцію: так псують живий образ чи журнал
      unsigned ad, x;
      sscanf(arg, "%x %x", &ad, &x);
      memcpy(ad < 0x20000000u ? S.flash + (ad - 0x08000000u) : S.sram + (ad - 0x20000000u), &x, 4);
    } else if (!strcmp(w, "w32")) {
      unsigned ad, x;
      sscanf(arg, "%x %x", &ad, &x);
      soc_write(&S.cpu, ad, x, 4);
    } else if (!strcmp(w, "r32")) {
      unsigned ad;
      sscanf(arg, "%x", &ad);
      printf("R32 %08x\n", soc_read(&S.cpu, ad, 4, 0));
    } else if (!strcmp(w, "pa2")) {
      printf("PA2 %llu %.3f %llu %llu %llu %.3f\n",
             (unsigned long long)S.pa2_n, (double)S.pa2_max / MS(1),
             (unsigned long long)S.pa2_low, (unsigned long long)S.pa2_sleep,
             (unsigned long long)S.pa2_tx_n, (double)S.pa2_tx_sum / MS(1000));
    } else if (!strcmp(w, "dead")) {
      unsigned x, lies = 0;
      sscanf(arg, "%x %u", &x, &lies);
      S.dead_dw[(x - 0x08000000u) / 8] = (uint8_t)(1 + lies);
    } else if (!strcmp(w, "nmilate")) {
      S.env.nmi_late = (int)a;
    } else if (!strcmp(w, "ecc1")) {
      unsigned x;
      sscanf(arg, "%x", &x);
      S.ecc_one[(x - 0x08000000u) / 8] = 1;
    } else if (!strcmp(w, "ecc2")) {
      unsigned x;
      sscanf(arg, "%x", &x);
      S.ecc_bad[(x - 0x08000000u) / 8] = 1;
    } else if (!strcmp(w, "stat"))
      stat_line(arg);
    else if (!strcmp(w, "ram")) {
      unsigned ad, ln2;
      sscanf(arg, "%x %u", &ad, &ln2);
      printf("RAM ");
      for (unsigned k = 0; k < ln2; k++)
        printf("%02x", S.sram[ad - 0x20000000u + k]);
      putchar('\n');
    } else if (!strcmp(w, "dumpflash")) {
      FILE *o = fopen(arg, "wb");
      fwrite(S.flash, 1, sizeof S.flash, o);
      fclose(o);
    } else {
      fprintf(stderr, "сценарій: не знаю «%s»\n", ln);
      return 2;
    }
    if (inter) {
      fflush(stdout);
      printf("\x01%.6f %d %d %llu %llu %llu\n", soc_seconds(), S.power_lost,
             S.cpu.halted, (unsigned long long)S.n_resets,
             (unsigned long long)S.n_violation,
             (unsigned long long)S.flash_ops);
      fflush(stdout);
    }
    if (S.cpu.halted)
      break;
  }
  fflush(stdout);
  stat_line("кінець");
  if (cov) {
    FILE *o = fopen(cov, "wb");
    fwrite(S.cov, 1, sizeof S.flash / 2, o);
    fclose(o);
  }
  return S.cpu.halted ? 1 : 0;
}
