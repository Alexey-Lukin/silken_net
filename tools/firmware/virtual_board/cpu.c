// SPDX-License-Identifier: AGPL-3.0-or-later
// cpu.c — інтерпретатор Thumb-2 (ARMv7E-M без FPU). Невідоме кодування —
// зупинка вголос, не здогад.
#include "cpu.h"
#include <stdarg.h>
#include <string.h>

#define EXC_RET_MASK 0xFFFFFFE0u

void cpu_halt(Cpu *c, const char *fmt, ...) {
  if (c->halted)
    return;
  c->halted = 1;
  va_list ap;
  va_start(ap, fmt);
  vsnprintf(c->halt_why, sizeof c->halt_why, fmt, ap);
  va_end(ap);
}

static inline uint32_t rd32(Cpu *c, uint32_t a) { return soc_read(c, a, 4, 0); }
static inline uint32_t rd16(Cpu *c, uint32_t a) {
  return soc_read(c, a, 2, 0) & 0xFFFF;
}
static inline uint32_t rd8(Cpu *c, uint32_t a) {
  return soc_read(c, a, 1, 0) & 0xFF;
}
static inline void wr32(Cpu *c, uint32_t a, uint32_t v) {
  soc_write(c, a, v, 4);
}
static inline void wr16(Cpu *c, uint32_t a, uint32_t v) {
  soc_write(c, a, v & 0xFFFF, 2);
}
static inline void wr8(Cpu *c, uint32_t a, uint32_t v) {
  soc_write(c, a, v & 0xFF, 1);
}

static inline void set_sp(Cpu *c, uint32_t v) {
  c->r[13] = v & ~3u;
  if (c->r[13] < c->min_sp)
    c->min_sp = c->r[13];
}

// ── винятки ────────────────────────────────────────────────────────────────
void cpu_set_pend(Cpu *c, int e) {
  if (!c->pend[e]) {
    c->pend[e] = 1;
    c->any_pend++;
    if (c->scr & 0x10u)
      c->event = 1;
  }
}
void cpu_clr_pend(Cpu *c, int e) {
  if (c->pend[e]) {
    c->pend[e] = 0;
    c->any_pend--;
  }
}

static int exc_prio(Cpu *c, int e) {
  if (e == 1)
    return -3;
  if (e == 2)
    return -2;
  if (e == 3)
    return -1;
  return c->prio[e] >>
         4; // WL: 4 біти пріоритету (NVIC_PRIO_BITS = 4), PRIGROUP не враховано
}
static int exc_enabled(Cpu *c, int e) {
  if (e < 4)
    return 1;
  if (e == 4)
    return (c->shcsr >> 16) & 1;
  if (e == 5)
    return (c->shcsr >> 17) & 1;
  if (e == 6)
    return (c->shcsr >> 18) & 1;
  if (e < 16)
    return 1;
  return c->enabled[e];
}
static int cur_prio(Cpu *c) {
  int p = 256;
  for (int e = 1; e < 128; e++)
    if (c->active[e]) {
      int q = exc_prio(c, e);
      if (q < p)
        p = q;
    }
  return p;
}
static int best_pending(Cpu *c, int ignore_primask) {
  if (!c->any_pend)
    return 0;
  int best = 0, bp = 256, cur = cur_prio(c);
  int mask = 256;
  if (c->basepri)
    mask = c->basepri >> 4;
  if (c->primask && !ignore_primask)
    mask = 0;
  if (c->faultmask)
    mask = -1;
  for (int e = 1; e < 128; e++) {
    if (!c->pend[e] || !exc_enabled(c, e))
      continue;
    int p = exc_prio(c, e);
    if (p < bp) {
      bp = p;
      best = e;
    }
  }
  if (!best)
    return 0;
  if (bp >= cur)
    return 0;
  if (bp >= mask)
    return 0;
  return best;
}
int cpu_pending_wake(Cpu *c) { return best_pending(c, 1); }

static uint32_t xpsr(Cpu *c) {
  return ((uint32_t)c->n << 31) | ((uint32_t)c->z << 30) |
         ((uint32_t)c->c << 29) | ((uint32_t)c->v << 28) |
         ((uint32_t)c->q << 27) | ((uint32_t)(c->it & 3) << 25) | (1u << 24) |
         ((uint32_t)c->ge << 16) | ((uint32_t)(c->it >> 2) << 10) | c->ipsr;
}
static void set_xpsr(Cpu *c, uint32_t v) {
  c->n = v >> 31;
  c->z = (v >> 30) & 1;
  c->c = (v >> 29) & 1;
  c->v = (v >> 28) & 1;
  c->q = (v >> 27) & 1;
  c->ge = (v >> 16) & 15;
  c->it = (uint8_t)(((v >> 25) & 3) | (((v >> 10) & 0x3F) << 2));
}

static void take_exception(Cpu *c, int e) {
  uint32_t sp = c->r[13];
  uint32_t align = (sp >> 2) & 1; // STKALIGN = 1
  if (align)
    sp -= 4;
  sp -= 32;
  uint32_t f[8] = {c->r[0],  c->r[1],  c->r[2],  c->r[3],
                   c->r[12], c->r[14], c->r[15], xpsr(c) | (align << 9)};
  for (int i = 0; i < 8; i++)
    wr32(c, sp + 4u * (uint32_t)i, f[i]);
  set_sp(c, sp);
  uint32_t lr;
  if (c->ipsr)
    lr = 0xFFFFFFF1u;
  else if (c->control & 2)
    lr = 0xFFFFFFFDu;
  else
    lr = 0xFFFFFFF9u;
  if (c->control & 2 && !c->ipsr) {
    uint32_t t = c->r[13];
    c->r[13] = c->sp_other;
    c->sp_other = t;
  }
  c->last_exc_pc = c->r[15];
  c->r[14] = lr;
  c->control &= (uint8_t)~2u;
  c->ipsr = (uint16_t)e;
  c->active[e] = 1;
  cpu_clr_pend(c, e);
  c->it = 0;
  c->event = 1;
  uint32_t v = rd32(c, c->vtor + 4u * (uint32_t)e);
  if (!(v & 1)) {
    cpu_halt(c, "вектор винятку %d парний: 0x%08x", e, v);
    return;
  }
  c->r[15] = v & ~1u;
  c->excl = 0;
}

static void exception_return(Cpu *c, uint32_t er) {
  int e = c->ipsr;
  if (!e) {
    cpu_halt(c, "EXC_RETURN 0x%08x поза винятком", er);
    return;
  }
  c->active[e] = 0;
  if (e != 2)
    c->faultmask = 0;
  if (er == 0xFFFFFFFDu) {
    uint32_t t = c->r[13];
    c->r[13] = c->sp_other;
    c->sp_other = t;
    c->control |= 2;
  }
  uint32_t sp = c->r[13], f[8];
  for (int i = 0; i < 8; i++)
    f[i] = rd32(c, sp + 4u * (uint32_t)i);
  c->r[0] = f[0];
  c->r[1] = f[1];
  c->r[2] = f[2];
  c->r[3] = f[3];
  c->r[12] = f[4];
  c->r[14] = f[5];
  c->r[15] = f[6] & ~1u;
  set_xpsr(c, f[7]);
  c->r[13] = sp + 32 + ((f[7] >> 9) & 1) * 4;
  c->ipsr = (uint16_t)(f[7] & 0x1FF);
  if (er == 0xFFFFFFF1u && !c->ipsr) {
    cpu_halt(c, "EXC_RETURN F1 у потік");
    return;
  }
  if (er != 0xFFFFFFF1u && c->ipsr) {
    cpu_halt(c, "EXC_RETURN %08x у обробник %d", er, c->ipsr);
    return;
  }
  c->event = 1;
  c->excl = 0;
  if ((c->scr & 2u) && !c->ipsr) {
    c->sleeping = 1;
    c->in_sleep_on_exit = 1;
  } // SLEEPONEXIT
}

void cpu_fault(Cpu *c, int e, uint32_t bits, const char *why) {
  c->cfsr |= bits;
  soc_log("FAULT exc=%d cfsr=%08x pc=%08x lr=%08x: %s", e, bits, c->r[15],
          c->r[14], why);
  int cur = cur_prio(c);
  if (!exc_enabled(c, e) || exc_prio(c, e) >= cur ||
      (c->primask && exc_prio(c, e) >= 0) || c->faultmask) {
    c->hfsr |= 1u << 30;
    e = 3;
  }
  if (e == 3 && (cur <= -1)) {
    cpu_halt(c, "LOCKUP: %s, pc=%08x", why, c->r[15]);
    return;
  }
  cpu_set_pend(c, e);
}

// ── арифметика ─────────────────────────────────────────────────────────────
static inline void nz(Cpu *c, uint32_t v) {
  c->n = v >> 31;
  c->z = v == 0;
}
static inline uint32_t addc(Cpu *c, uint32_t a, uint32_t b, uint32_t ci,
                            int s) {
  uint64_t u = (uint64_t)a + b + ci;
  uint32_t r = (uint32_t)u;
  if (s) {
    nz(c, r);
    c->c = (uint8_t)(u >> 32);
    c->v = (uint8_t)((~(a ^ b) & (a ^ r)) >> 31);
  }
  return r;
}
static inline uint32_t shift_c(uint32_t v, int type, uint32_t n, uint8_t *co) {
  // type: 0 LSL 1 LSR 2 ASR 3 ROR; n = 0 — без змін
  if (n == 0)
    return v;
  switch (type) {
  case 0:
    if (n < 32) {
      *co = (v >> (32 - n)) & 1;
      return v << n;
    }
    *co = n == 32 ? v & 1 : 0;
    return 0;
  case 1:
    if (n < 32) {
      *co = (v >> (n - 1)) & 1;
      return v >> n;
    }
    *co = n == 32 ? v >> 31 : 0;
    return 0;
  case 2:
    if (n < 32) {
      *co = (v >> (n - 1)) & 1;
      return (uint32_t)((int32_t)v >> n);
    }
    *co = v >> 31;
    return (uint32_t)((int32_t)v >> 31);
  default: {
    uint32_t k = n & 31;
    uint32_t r = k ? (v >> k) | (v << (32 - k)) : v;
    *co = r >> 31;
    return r;
  }
  }
}
static inline uint32_t imm_shift(Cpu *c, uint32_t v, int type, uint32_t n,
                                 uint8_t *co) {
  *co = c->c;
  if (type == 0)
    return n ? shift_c(v, 0, n, co) : v;
  if (type == 1)
    return shift_c(v, 1, n ? n : 32, co);
  if (type == 2)
    return shift_c(v, 2, n ? n : 32, co);
  if (n == 0) {
    uint32_t r = ((uint32_t)c->c << 31) | (v >> 1);
    *co = v & 1;
    return r;
  } // RRX
  return shift_c(v, 3, n, co);
}
static uint32_t expand_imm(Cpu *c, uint32_t i12, uint8_t *co) {
  *co = c->c;
  uint32_t b = i12 & 0xFF;
  if ((i12 >> 10) == 0)
    switch ((i12 >> 8) & 3) {
    case 0:
      return b;
    case 1:
      return b << 16 | b;
    case 2:
      return b << 24 | b << 8;
    default:
      return b * 0x01010101u;
    }
  uint32_t u = 0x80 | (i12 & 0x7F), n = i12 >> 7;
  uint32_t r = (u >> n) | (u << (32 - n));
  *co = r >> 31;
  return r;
}
static int cond_ok(Cpu *c, int cc) {
  int r;
  switch (cc >> 1) {
  case 0:
    r = c->z;
    break;
  case 1:
    r = c->c;
    break;
  case 2:
    r = c->n;
    break;
  case 3:
    r = c->v;
    break;
  case 4:
    r = c->c && !c->z;
    break;
  case 5:
    r = c->n == c->v;
    break;
  case 6:
    r = c->n == c->v && !c->z;
    break;
  default:
    return 1;
  }
  return (cc & 1) ? !r : r;
}

#define UNK(why)                                                               \
  do {                                                                         \
    cpu_halt(c, "невідома інструкція %04x %04x на %08x (%s)", h, h2, pc, why); \
    return 1;                                                                  \
  } while (0)

static inline void branch_to(Cpu *c, uint32_t a, uint32_t *next) {
  (void)c;
  *next = a & ~1u;
}

static int bx_to(Cpu *c, uint32_t a, uint32_t *next) {
  if (c->ipsr && (a & EXC_RET_MASK) == EXC_RET_MASK) {
    exception_return(c, a);
    *next = c->r[15];
    return 1;
  }
  if (!(a & 1)) {
    cpu_fault(c, 6, 1u << 17, "BX на парну адресу (INVSTATE)");
    return 0;
  }
  *next = a & ~1u;
  return 1;
}

static int unaligned(Cpu *c, uint32_t a, const char *w) {
  if (a & 3) {
    cpu_fault(c, 6, 1u << 24, w);
    return 1;
  }
  return 0;
}

// Одна інструкція. Повертає приблизні такти.
int cpu_step(Cpu *c) {
  if (c->any_pend) {
    int e = best_pending(c, 0);
    if (e) {
      c->sleeping = 0;
      c->in_sleep_on_exit = 0;
      take_exception(c, e);
      return 12;
    }
  }
  if (c->sleeping)
    return 0; // час рухає SoC

  const uint32_t pc = c->r[15];
  uint32_t h = soc_read(c, pc, 2, 1) & 0xFFFF, h2 = 0;
  if (c->halted)
    return 1;
  uint32_t next = pc + 2;
  uint32_t *r = c->r;
  c->insn++;

  const int in_it = c->it != 0;
  int cc = 14;
  if (in_it) {
    cc = c->it >> 4;
    c->it = (c->it & 7) ? (uint8_t)((c->it & 0xE0) | ((c->it << 1) & 0x1F)) : 0;
  }
  const int wide = (h >> 11) >= 0x1D;
  if (wide) {
    h2 = soc_read(c, pc + 2, 2, 1) & 0xFFFF;
    next = pc + 4;
  }
  if (in_it && !cond_ok(c, cc)) {
    r[15] = next;
    return 1;
  }
  const int S16 = !in_it;      // 16-бітні ставлять прапорці лише поза IT
  const uint32_t pcr = pc + 4; // PC, як його бачить інструкція
#define R(n) ((n) == 15 ? pcr : r[n])
  int cyc = 1;

  if (!wide) {
    switch (h >> 12) {
    case 0:
    case 1: {
      uint32_t rm = (h >> 3) & 7, rd = h & 7, im = (h >> 6) & 31;
      int op = (h >> 11) & 3;
      if (op < 3) {
        uint8_t co;
        uint32_t v = (op == 0 && im == 0) ? (co = c->c, r[rm])
                                          : imm_shift(c, r[rm], op, im, &co);
        r[rd] = v;
        if (S16) {
          nz(c, v);
          c->c = co;
        }
      } else {
        uint32_t b = (h & 0x400) ? (h >> 6) & 7 : r[(h >> 6) & 7];
        r[rd] = (h & 0x200) ? addc(c, r[rm], ~b, 1, S16)
                            : addc(c, r[rm], b, 0, S16);
      }
      break;
    }
    case 2:
    case 3: {
      uint32_t rd = (h >> 8) & 7, im = h & 0xFF;
      switch ((h >> 11) & 3) {
      case 0:
        r[rd] = im;
        if (S16)
          nz(c, im);
        break;
      case 1:
        addc(c, r[rd], ~im, 1, 1);
        break;
      case 2:
        r[rd] = addc(c, r[rd], im, 0, S16);
        break;
      default:
        r[rd] = addc(c, r[rd], ~im, 1, S16);
        break;
      }
      break;
    }
    case 4:
      if ((h & 0xFC00) == 0x4000) {
        uint32_t rm = r[(h >> 3) & 7], rd = h & 7, a = r[rd], v;
        uint8_t co = c->c;
        switch ((h >> 6) & 15) {
        case 0:
          v = a & rm;
          r[rd] = v;
          if (S16)
            nz(c, v);
          break;
        case 1:
          v = a ^ rm;
          r[rd] = v;
          if (S16)
            nz(c, v);
          break;
        case 2:
          v = shift_c(a, 0, rm & 0xFF, &co);
          r[rd] = v;
          if (S16) {
            nz(c, v);
            c->c = co;
          }
          break;
        case 3:
          v = shift_c(a, 1, rm & 0xFF, &co);
          r[rd] = v;
          if (S16) {
            nz(c, v);
            c->c = co;
          }
          break;
        case 4:
          v = shift_c(a, 2, rm & 0xFF, &co);
          r[rd] = v;
          if (S16) {
            nz(c, v);
            c->c = co;
          }
          break;
        case 5:
          r[rd] = addc(c, a, rm, c->c, S16);
          break;
        case 6:
          r[rd] = addc(c, a, ~rm, c->c, S16);
          break;
        case 7:
          v = shift_c(a, 3, rm & 0xFF, &co);
          r[rd] = v;
          if (S16) {
            nz(c, v);
            c->c = co;
          }
          break;
        case 8:
          nz(c, a & rm);
          break;
        case 9:
          r[rd] = addc(c, ~rm, 0, 1, S16);
          break;
        case 10:
          addc(c, a, ~rm, 1, 1);
          break;
        case 11:
          addc(c, a, rm, 0, 1);
          break;
        case 12:
          v = a | rm;
          r[rd] = v;
          if (S16)
            nz(c, v);
          break;
        case 13:
          v = a * rm;
          r[rd] = v;
          if (S16)
            nz(c, v);
          break;
        case 14:
          v = a & ~rm;
          r[rd] = v;
          if (S16)
            nz(c, v);
          break;
        default:
          v = ~rm;
          r[rd] = v;
          if (S16)
            nz(c, v);
          break;
        }
      } else if ((h & 0xFC00) == 0x4400) {
        uint32_t rm = (h >> 3) & 15, rd = (h & 7) | ((h >> 4) & 8);
        switch ((h >> 8) & 3) {
        case 0: {
          uint32_t v = R(rd) + R(rm);
          if (rd == 15) {
            branch_to(c, v, &next);
            cyc = 3;
          } else if (rd == 13)
            set_sp(c, v);
          else
            r[rd] = v;
          break;
        }
        case 1:
          addc(c, R(rd), ~R(rm), 1, 1);
          break;
        case 2: {
          uint32_t v = R(rm);
          if (rd == 15) {
            branch_to(c, v, &next);
            cyc = 3;
          } else if (rd == 13)
            set_sp(c, v);
          else
            r[rd] = v;
          break;
        }
        default: {
          uint32_t t = R(rm);
          if (h & 0x80)
            r[14] = (pc + 2) | 1;
          if (!bx_to(c, t, &next))
            return 1;
          cyc = 3;
          break;
        }
        }
      } else {
        r[(h >> 8) & 7] = rd32(c, (pcr & ~3u) + (h & 0xFF) * 4);
        cyc = 2;
      }
      break;
    case 5: {
      uint32_t a = r[(h >> 3) & 7] + r[(h >> 6) & 7], rt = h & 7;
      cyc = 2;
      switch ((h >> 9) & 7) {
      case 0:
        wr32(c, a, r[rt]);
        break;
      case 1:
        wr16(c, a, r[rt]);
        break;
      case 2:
        wr8(c, a, r[rt]);
        break;
      case 3:
        r[rt] = (uint32_t)(int32_t)(int8_t)rd8(c, a);
        break;
      case 4:
        r[rt] = rd32(c, a);
        break;
      case 5:
        r[rt] = rd16(c, a);
        break;
      case 6:
        r[rt] = rd8(c, a);
        break;
      default:
        r[rt] = (uint32_t)(int32_t)(int16_t)rd16(c, a);
        break;
      }
      break;
    }
    case 6: {
      uint32_t a = r[(h >> 3) & 7] + ((h >> 6) & 31) * 4;
      if (h & 0x800)
        r[h & 7] = rd32(c, a);
      else
        wr32(c, a, r[h & 7]);
      cyc = 2;
      break;
    }
    case 7: {
      uint32_t a = r[(h >> 3) & 7] + ((h >> 6) & 31);
      if (h & 0x800)
        r[h & 7] = rd8(c, a);
      else
        wr8(c, a, r[h & 7]);
      cyc = 2;
      break;
    }
    case 8: {
      uint32_t a = r[(h >> 3) & 7] + ((h >> 6) & 31) * 2;
      if (h & 0x800)
        r[h & 7] = rd16(c, a);
      else
        wr16(c, a, r[h & 7]);
      cyc = 2;
      break;
    }
    case 9: {
      uint32_t a = r[13] + (h & 0xFF) * 4;
      if (h & 0x800)
        r[(h >> 8) & 7] = rd32(c, a);
      else
        wr32(c, a, r[(h >> 8) & 7]);
      cyc = 2;
      break;
    }
    case 10:
      r[(h >> 8) & 7] = ((h & 0x800) ? r[13] : (pcr & ~3u)) + (h & 0xFF) * 4;
      break;
    case 11:
      if ((h & 0xFF00) == 0xB000) {
        set_sp(c, (h & 0x80) ? r[13] - (h & 0x7F) * 4 : r[13] + (h & 0x7F) * 4);
        break;
      }
      if ((h & 0xF500) == 0xB100) { // CBZ/CBNZ
        uint32_t off = ((h >> 3) & 31) << 1 | ((h >> 9) & 1) << 6;
        int z = r[h & 7] == 0;
        if (z != ((h >> 11) & 1)) {
          next = pcr + off;
          cyc = 2;
        }
        break;
      }
      if ((h & 0xFF00) == 0xB200) {
        uint32_t v = r[(h >> 3) & 7];
        switch ((h >> 6) & 3) {
        case 0:
          r[h & 7] = (uint32_t)(int32_t)(int16_t)v;
          break;
        case 1:
          r[h & 7] = (uint32_t)(int32_t)(int8_t)v;
          break;
        case 2:
          r[h & 7] = v & 0xFFFF;
          break;
        default:
          r[h & 7] = v & 0xFF;
          break;
        }
        break;
      }
      if ((h & 0xFE00) == 0xB400) { // PUSH
        uint32_t list = (h & 0xFF) | ((h & 0x100) << 6);
        uint32_t a = r[13] - 4u * (uint32_t)__builtin_popcount(list);
        uint32_t nsp = a;
        for (int i = 0; i < 15; i++)
          if (list & (1u << i)) {
            wr32(c, a, r[i]);
            a += 4;
            cyc++;
          }
        set_sp(c, nsp);
        break;
      }
      if ((h & 0xFE00) == 0xBC00) { // POP
        uint32_t a = r[13];
        for (int i = 0; i < 8; i++)
          if (h & (1u << i)) {
            r[i] = rd32(c, a);
            a += 4;
            cyc++;
          }
        if (h & 0x100) {
          uint32_t t = rd32(c, a);
          a += 4;
          r[13] = a;
          if (!bx_to(c, t, &next))
            return 1;
          cyc += 3;
        } else
          r[13] = a;
        break;
      }
      if ((h & 0xFFE8) == 0xB660) { // CPS
        int dis = (h >> 4) & 1;
        if (h & 2)
          c->primask = (uint8_t)dis;
        if (h & 1)
          c->faultmask = (uint8_t)dis;
        break;
      }
      if ((h & 0xFF00) == 0xBA00) {
        uint32_t v = r[(h >> 3) & 7];
        switch ((h >> 6) & 3) {
        case 0:
          r[h & 7] = __builtin_bswap32(v);
          break;
        case 1:
          r[h & 7] = ((v & 0xFF00FF00u) >> 8) | ((v & 0x00FF00FFu) << 8);
          break;
        case 3:
          r[h & 7] = (uint32_t)(int32_t)(int16_t)__builtin_bswap16((uint16_t)v);
          break;
        default:
          UNK("BA80");
        }
        break;
      }
      if ((h & 0xFF00) == 0xBE00) {
        cpu_halt(c, "BKPT %u на %08x", h & 0xFF, pc);
        return 1;
      }
      if ((h & 0xFF00) == 0xBF00) {
        if (h & 0xF) {
          c->it = (uint8_t)(h & 0xFF);
          break;
        }
        switch ((h >> 4) & 15) {
        case 0:
        case 1:
          break;
        case 2:
          if (c->event)
            c->event = 0;
          else
            c->sleeping = 2;
          break; // WFE
        case 3:
          c->sleeping = 1;
          break; // WFI
        case 4:
          c->event = 1;
          break; // SEV
        default:
          UNK("hint");
        }
        break;
      }
      UNK("misc16");
    case 12: { // STM/LDM
      uint32_t rn = (h >> 8) & 7, a = r[rn], base = a;
      if (unaligned(c, a, "LDM/STM невирівняно"))
        return 1;
      if (h & 0x800) {
        for (int i = 0; i < 8; i++)
          if (h & (1u << i)) {
            r[i] = rd32(c, a);
            a += 4;
            cyc++;
          }
        if (!(h & (1u << rn)))
          r[rn] = a;
      } else {
        for (int i = 0; i < 8; i++)
          if (h & (1u << i)) {
            wr32(c, a, (uint32_t)i == rn ? base : r[i]);
            a += 4;
            cyc++;
          }
        r[rn] = a;
      }
      break;
    }
    case 13: {
      int k = (h >> 8) & 15;
      if (k == 15) {
        cpu_set_pend(c, 11);
        break;
      } // SVC
      if (k == 14) {
        cpu_fault(c, 6, 1u << 16, "UDF");
        return 1;
      }
      if (cond_ok(c, k)) {
        next = pcr + (uint32_t)((int32_t)(int8_t)(h & 0xFF) * 2);
        cyc = 2;
      }
      break;
    }
    case 14:
      next = pcr + (uint32_t)(((int32_t)((h & 0x7FF) << 21)) >> 20);
      cyc = 2;
      break;
    default:
      UNK("16");
    }
    if (!c->halted)
      r[15] = next;
    return cyc;
  }

  // ── 32-бітні ─────────────────────────────────────────────────────────────
  const uint32_t rn = h & 15, rt = h2 >> 12, rd = (h2 >> 8) & 15, rm = h2 & 15;
  if ((h & 0xFE40) == 0xE800) { // LDM/STM/PUSH.W/POP.W
    int L = (h >> 4) & 1, W = (h >> 5) & 1, db = (h >> 8) & 1;
    if (((h >> 7) & 3) == 0 || ((h >> 7) & 3) == 3)
      UNK("RFE/SRS");
    uint32_t list = h2, cnt = (uint32_t)__builtin_popcount(list);
    uint32_t a = r[rn], start = db ? a - 4 * cnt : a,
             endv = db ? a - 4 * cnt : a + 4 * cnt;
    if (unaligned(c, a, "LDM/STM.W невирівняно"))
      return 1;
    uint32_t p = start, tgt = 0;
    int has_pc = 0;
    if (!L) {
      for (int i = 0; i < 15; i++)
        if (list & (1u << i)) {
          wr32(c, p, r[i]);
          p += 4;
          cyc++;
        }
      if (W) {
        if (rn == 13)
          set_sp(c, endv);
        else
          r[rn] = endv;
      }
    } else {
      uint32_t tmp[16];
      for (int i = 0; i < 16; i++)
        if (list & (1u << i)) {
          tmp[i] = rd32(c, p);
          p += 4;
          cyc++;
        }
      if (W) {
        if (rn == 13)
          r[13] = endv;
        else
          r[rn] = endv;
      }
      for (int i = 0; i < 15; i++)
        if (list & (1u << i))
          r[i] = tmp[i];
      if (list & 0x8000) {
        tgt = tmp[15];
        has_pc = 1;
      }
    }
    if (has_pc) {
      if (!bx_to(c, tgt, &next))
        return 1;
      cyc += 3;
    }
    r[15] = next;
    return cyc;
  }
  if ((h & 0xFE40) == 0xE840) { // LDRD/STRD/exclusive/TBB
    int P = (h >> 8) & 1, U = (h >> 7) & 1, W = (h >> 5) & 1, L = (h >> 4) & 1;
    if (P || W) {
      uint32_t base = rn == 15 ? (pcr & ~3u) : r[rn], off = (h2 & 0xFF) * 4;
      uint32_t oa = U ? base + off : base - off, a = P ? oa : base;
      uint32_t rt2 = rd;
      if (unaligned(c, a, "LDRD/STRD невирівняно"))
        return 1;
      if (L) {
        uint32_t x = rd32(c, a), y = rd32(c, a + 4);
        if (W) {
          if (rn == 13)
            set_sp(c, oa);
          else
            r[rn] = oa;
        }
        r[rt] = x;
        r[rt2] = y;
      } else {
        wr32(c, a, r[rt]);
        wr32(c, a + 4, r[rt2]);
        if (W) {
          if (rn == 13)
            set_sp(c, oa);
          else
            r[rn] = oa;
        }
      }
      r[15] = next;
      return 3;
    }
    int op = (h2 >> 4) & 15;
    if (!U) { // LDREX/STREX (word)
      uint32_t a = r[rn] + (h2 & 0xFF) * 4;
      if (L) {
        r[rt] = rd32(c, a);
        c->excl = 1;
        c->excl_addr = a;
      } else {
        int ok = c->excl && c->excl_addr == a;
        if (ok)
          wr32(c, a, r[rt]);
        r[rd] = !ok;
        c->excl = 0;
      }
      r[15] = next;
      return 2;
    }
    if (L && op <= 1) { // TBB/TBH
      uint32_t b = R(rn), i = r[rm];
      uint32_t off = op ? rd16(c, b + i * 2) : rd8(c, b + i);
      r[15] = pcr + off * 2;
      return 3;
    }
    if (op == 4 || op == 5) { // LDREXB/H STREXB/H
      uint32_t a = r[rn];
      if (L) {
        r[rt] = op == 4 ? rd8(c, a) : rd16(c, a);
        c->excl = 1;
        c->excl_addr = a;
      } else {
        int ok = c->excl && c->excl_addr == a;
        if (ok) {
          if (op == 4)
            wr8(c, a, r[rt]);
          else
            wr16(c, a, r[rt]);
        }
        r[rm] = !ok;
        c->excl = 0;
      }
      r[15] = next;
      return 2;
    }
    UNK("E84x");
  }

  const int isreg = (h & 0xFE00) == 0xEA00,
            ismod = (h & 0xFA00) == 0xF000 && !(h2 & 0x8000);
  if (isreg || ismod) { // обробка даних: регістр зі зсувом / змінений літерал
    uint32_t b;
    uint8_t co;
    int S = (h >> 4) & 1, op = (h >> 5) & 15;
    if (isreg) {
      uint32_t n = ((h2 >> 12) & 7) << 2 | ((h2 >> 6) & 3);
      if (op == 6) { // PKH
        uint32_t t = (h2 >> 4) & 3;
        uint32_t s = imm_shift(c, r[rm], (int)t, n, &co);
        r[rd] = (t & 2) ? (r[rn] & 0xFFFF0000u) | (s & 0xFFFF)
                        : (r[rn] & 0xFFFF) | (s & 0xFFFF0000u);
        r[15] = next;
        return 1;
      }
      b = imm_shift(c, r[rm], (h2 >> 4) & 3, n, &co);
    } else
      b = expand_imm(
          c, ((h >> 10) & 1) << 11 | ((h2 >> 12) & 7) << 8 | (h2 & 0xFF), &co);
    uint32_t a = rn == 15 ? 0 : r[rn], v;
    int wr = rd != 15, logic = 0;
    if (!wr && !S)
      UNK("rd=15 без S");
    switch (op) {
    case 0:
      v = a & b;
      logic = 1;
      break;
    case 1:
      v = a & ~b;
      logic = 1;
      break;
    case 2:
      v = rn == 15 ? b : a | b;
      logic = 1;
      break;
    case 3:
      v = rn == 15 ? ~b : a | ~b;
      logic = 1;
      break;
    case 4:
      v = a ^ b;
      logic = 1;
      break;
    case 8:
      v = addc(c, r[rn], b, 0, S);
      break;
    case 10:
      v = addc(c, r[rn], b, c->c, S);
      break;
    case 11:
      v = addc(c, r[rn], ~b, c->c, S);
      break;
    case 13:
      v = addc(c, r[rn], ~b, 1, S);
      break;
    case 14:
      v = addc(c, ~r[rn], b, 1, S);
      break;
    default:
      UNK("dp op");
    }
    if (logic && S) {
      nz(c, v);
      c->c = co;
    }
    if (wr) {
      if (rd == 13)
        set_sp(c, v);
      else
        r[rd] = v;
    }
    r[15] = next;
    return 1;
  }
  if ((h & 0xFA00) == 0xF200 && !(h2 & 0x8000)) { // звичайний літерал
    uint32_t i = (h >> 10) & 1, im3 = (h2 >> 12) & 7, im8 = h2 & 0xFF,
             im12 = i << 11 | im3 << 8 | im8;
    uint32_t im16 = (h & 15) << 12 | im12, lsb = im3 << 2 | ((h2 >> 6) & 3),
             w = h2 & 31;
    switch ((h >> 4) & 31) {
    case 0: {
      uint32_t v = (rn == 15 ? (pcr & ~3u) : r[rn]) + im12;
      if (rd == 13)
        set_sp(c, v);
      else
        r[rd] = v;
      break;
    }
    case 10: {
      uint32_t v = (rn == 15 ? (pcr & ~3u) : r[rn]) - im12;
      if (rd == 13)
        set_sp(c, v);
      else
        r[rd] = v;
      break;
    }
    case 4:
      r[rd] = im16;
      break;
    case 12:
      r[rd] = (r[rd] & 0xFFFF) | im16 << 16;
      break;
    case 20: {
      uint32_t wd = w + 1;
      r[rd] = (uint32_t)((int32_t)(r[rn] << (32 - lsb - wd)) >> (32 - wd));
      break;
    }
    case 28: {
      uint32_t wd = w + 1;
      r[rd] = (r[rn] >> lsb) & (wd == 32 ? 0xFFFFFFFFu : (1u << wd) - 1);
      break;
    }
    case 22: {
      if (w < lsb)
        UNK("BFI");
      uint32_t wd = w - lsb + 1, m = (wd == 32 ? 0xFFFFFFFFu : (1u << wd) - 1)
                                     << lsb;
      r[rd] = (r[rd] & ~m) | ((rn == 15 ? 0 : r[rn] << lsb) & m);
      break;
    }
    case 16:
    case 18:
    case 24:
    case 26: { // SSAT/USAT (+16 — не вживаємо)
      int sh = (h >> 5) & 1;
      if (sh && lsb == 0)
        UNK("SSAT16/USAT16");
      int64_t v = sh ? (int32_t)r[rn] >> lsb : (int32_t)(r[rn] << lsb);
      int usat = ((h >> 7) & 1);
      int64_t lo, hi;
      if (usat) {
        lo = 0;
        hi = ((int64_t)1 << w) - 1;
      } else {
        hi = ((int64_t)1 << w) - 1;
        lo = -hi - 1;
      }
      if (v < lo) {
        v = lo;
        c->q = 1;
      } else if (v > hi) {
        v = hi;
        c->q = 1;
      }
      r[rd] = (uint32_t)v;
      break;
    }
    default:
      UNK("plain imm");
    }
    r[15] = next;
    return 1;
  }
  if ((h & 0xF800) == 0xF000) { // переходи й різне
    if ((h2 & 0xD000) == 0xD000 || (h2 & 0xD000) == 0x9000) { // BL / B.W
      uint32_t s = (h >> 10) & 1, j1 = (h2 >> 13) & 1, j2 = (h2 >> 11) & 1;
      uint32_t i1 = !(j1 ^ s), i2 = !(j2 ^ s);
      uint32_t off =
          s << 24 | i1 << 23 | i2 << 22 | (h & 0x3FF) << 12 | (h2 & 0x7FF) << 1;
      off = (uint32_t)((int32_t)(off << 7) >> 7);
      if (h2 & 0x4000)
        r[14] = (pc + 4) | 1;
      r[15] = pcr + off;
      return 3;
    }
    if ((h2 & 0xD000) == 0x8000) {
      if (((h >> 7) & 7) != 7) { // B<c>.W
        uint32_t s = (h >> 10) & 1, j1 = (h2 >> 13) & 1, j2 = (h2 >> 11) & 1;
        uint32_t off = s << 20 | j2 << 19 | j1 << 18 | (h & 0x3F) << 12 |
                       (h2 & 0x7FF) << 1;
        off = (uint32_t)((int32_t)(off << 11) >> 11);
        if (cond_ok(c, (h >> 6) & 15)) {
          r[15] = pcr + off;
          return 3;
        }
        r[15] = next;
        return 1;
      }
      int op = (h >> 4) & 0x7F;
      if (op == 0x38 || op == 0x39) { // MSR
        uint32_t v = r[rn], sy = h2 & 0xFF;
        switch (sy) {
        case 0:
        case 1:
        case 2:
        case 3:
          if (h2 & 0x800) {
            c->n = v >> 31;
            c->z = (v >> 30) & 1;
            c->c = (v >> 29) & 1;
            c->v = (v >> 28) & 1;
            c->q = (v >> 27) & 1;
          }
          if (h2 & 0x400)
            c->ge = (v >> 16) & 15;
          break;
        case 8:
          if (c->control & 2)
            c->sp_other = v;
          else
            set_sp(c, v);
          break;
        case 9:
          if (c->control & 2)
            set_sp(c, v);
          else
            c->sp_other = v;
          break;
        case 16:
          c->primask = v & 1;
          break;
        case 17:
          c->basepri = v & 0xF0;
          break;
        case 18:
          if ((v & 0xF0) && (!c->basepri || (v & 0xF0) < c->basepri))
            c->basepri = v & 0xF0;
          break;
        case 19:
          c->faultmask = v & 1;
          break;
        case 20:
          if ((v & 2) != (c->control & 2u) && !c->ipsr) {
            uint32_t t = r[13];
            r[13] = c->sp_other;
            c->sp_other = t;
          }
          c->control = v & 3;
          break;
        default:
          UNK("MSR");
        }
        r[15] = next;
        return 2;
      }
      if (op == 0x3E || op == 0x3F) { // MRS
        uint32_t v, sy = h2 & 0xFF;
        switch (sy) {
        case 0:
        case 1:
        case 2:
        case 3:
          v = xpsr(c) & 0xF80F0000u;
          if (sy & 1)
            v |= c->ipsr;
          break;
        case 5:
          v = c->ipsr;
          break;
        case 6:
        case 7:
          v = (sy & 1) ? c->ipsr : 0;
          break;
        case 8:
          v = (c->control & 2) ? c->sp_other : r[13];
          break;
        case 9:
          v = (c->control & 2) ? r[13] : c->sp_other;
          break;
        case 16:
          v = c->primask;
          break;
        case 17:
        case 18:
          v = c->basepri;
          break;
        case 19:
          v = c->faultmask;
          break;
        case 20:
          v = c->control;
          break;
        default:
          UNK("MRS");
        }
        r[rd] = v;
        r[15] = next;
        return 2;
      }
      if (op == 0x3A) {
        r[15] = next;
        switch (h2 & 0xFF) {
        case 0:
        case 1:
          break;
        case 2:
          if (c->event)
            c->event = 0;
          else
            c->sleeping = 2;
          break;
        case 3:
          c->sleeping = 1;
          break;
        case 4:
          c->event = 1;
          break;
        default:
          break;
        }
        return 1;
      }
      if (op == 0x3B) {
        int k = (h2 >> 4) & 15;
        if (k == 2)
          c->excl = 0;
        else if (k < 4 || k > 6)
          UNK("barrier");
        r[15] = next;
        return k == 6 ? 3 : 1;
      }
      if (op == 0x7F && (h2 & 0xF000) == 0xA000) {
        cpu_fault(c, 6, 1u << 16, "UDF.W");
        return 1;
      }
      UNK("misc32");
    }
    UNK("branch32");
  }
  if ((h & 0xFE00) == 0xF800) { // одиночні LDR/STR
    int sgn = (h >> 8) & 1, L = (h >> 4) & 1, sz = (h >> 5) & 3;
    uint32_t a, wb = 0;
    int dowb = 0;
    if (sz == 3) {
      cpu_fault(c, 6, 1u << 16, "UNDEF F87");
      return 1;
    }
    if (rn == 15) {
      if (!L)
        UNK("STR lit");
      a = (h & 0x80) ? (pcr & ~3u) + (h2 & 0xFFF) : (pcr & ~3u) - (h2 & 0xFFF);
    } else if (h & 0x80)
      a = r[rn] + (h2 & 0xFFF);
    else if (h2 & 0x800) {
      int P = (h2 >> 10) & 1, U = (h2 >> 9) & 1, W = (h2 >> 8) & 1;
      uint32_t im = h2 & 0xFF;
      uint32_t oa = U ? r[rn] + im : r[rn] - im;
      a = P ? oa : r[rn];
      if (W) {
        dowb = 1;
        wb = oa;
      }
      if (!P && !W) {
        cpu_fault(c, 6, 1u << 16, "UNDEF ldst");
        return 1;
      }
      if (P && U && !W) { /* LDRT — як звичайне читання: код привілейований */
      }
    } else if ((h2 & 0xFC0) == 0)
      a = r[rn] + (r[rm] << ((h2 >> 4) & 3));
    else
      UNK("ldst reg");
    if (L) {
      uint32_t v = sz == 0 ? rd8(c, a) : sz == 1 ? rd16(c, a) : rd32(c, a);
      if (sgn)
        v = sz == 0   ? (uint32_t)(int32_t)(int8_t)v
            : sz == 1 ? (uint32_t)(int32_t)(int16_t)v
                      : v;
      if (rt == 15) {
        if (sz == 2) {
          if (dowb) {
            if (rn == 13)
              set_sp(c, wb);
            else
              r[rn] = wb;
          }
          if (!bx_to(c, v, &next))
            return 1;
          r[15] = next;
          return 4;
        }
        r[15] = next;
        return 1; // PLD — ніщо
      }
      if (dowb) {
        if (rn == 13)
          set_sp(c, wb);
        else
          r[rn] = wb;
      }
      if (rt == 13)
        set_sp(c, v);
      else
        r[rt] = v;
    } else {
      if (sz == 0)
        wr8(c, a, r[rt]);
      else if (sz == 1)
        wr16(c, a, r[rt]);
      else
        wr32(c, a, r[rt]);
      if (dowb) {
        if (rn == 13)
          set_sp(c, wb);
        else
          r[rn] = wb;
      }
    }
    r[15] = next;
    return 2;
  }
  if ((h & 0xFF00) == 0xFA00) { // регістрові
    int o1 = (h >> 4) & 15, o2 = (h2 >> 4) & 15;
    if ((h2 & 0xF000) != 0xF000)
      UNK("FAxx");
    if (o1 < 8 && o2 == 0) {
      uint8_t co = c->c;
      uint32_t v = shift_c(r[rn], o1 >> 1, r[rm] & 0xFF, &co);
      r[rd] = v;
      if (o1 & 1) {
        nz(c, v);
        c->c = co;
      }
    } else if (o1 < 8 && o2 >= 8 && o2 < 12) {
      uint32_t k = (uint32_t)(o2 & 3) * 8, x = r[rm];
      x = k ? (x >> k) | (x << (32 - k)) : x;
      uint32_t v, a = rn == 15 ? 0 : r[rn];
      switch (o1) {
      case 0:
        v = (uint32_t)(int32_t)(int16_t)x + a;
        break;
      case 1:
        v = (x & 0xFFFF) + a;
        break;
      case 4:
        v = (uint32_t)(int32_t)(int8_t)x + a;
        break;
      case 5:
        v = (x & 0xFF) + a;
        break;
      case 2:
        v = (((uint32_t)(int32_t)(int8_t)x + a) & 0xFFFF) |
            (((uint32_t)(int32_t)(int8_t)(x >> 16) + (a >> 16)) << 16);
        break;
      case 3:
        v = (((x & 0xFF) + a) & 0xFFFF) |
            ((((x >> 16) & 0xFF) + (a >> 16)) << 16);
        break;
      default:
        UNK("extend");
      }
      r[rd] = v;
    } else if (o1 >= 8 && o2 == 4) { // U{ADD,SUB}{8,16}, UASX/USAX
      uint32_t a = r[rn], b = r[rm], v = 0;
      uint8_t ge = 0;
      if (o1 == 8 || o1 == 12) {
        for (int i = 0; i < 4; i++) {
          uint32_t x = (a >> 8 * i) & 0xFF, y = (b >> 8 * i) & 0xFF,
                   s = o1 == 8 ? x + y : x - y;
          v |= (s & 0xFF) << 8 * i;
          if (o1 == 8 ? s > 0xFF : x >= y)
            ge |= (uint8_t)(1 << i);
        }
      } else if (o1 == 9 || o1 == 13) {
        for (int i = 0; i < 2; i++) {
          uint32_t x = (a >> 16 * i) & 0xFFFF, y = (b >> 16 * i) & 0xFFFF,
                   s = o1 == 9 ? x + y : x - y;
          v |= (s & 0xFFFF) << 16 * i;
          if (o1 == 9 ? s > 0xFFFF : x >= y)
            ge |= (uint8_t)(3 << 2 * i);
        }
      } else
        UNK("UASX");
      r[rd] = v;
      c->ge = ge;
    } else if (o1 >= 8 && (o2 & 12) == 8) {
      uint32_t v = r[rm];
      if (o1 == 9 && o2 == 8)
        r[rd] = __builtin_bswap32(v);
      else if (o1 == 9 && o2 == 9)
        r[rd] = ((v & 0xFF00FF00u) >> 8) | ((v & 0x00FF00FFu) << 8);
      else if (o1 == 9 && o2 == 10) {
        uint32_t q = 0;
        for (int i = 0; i < 32; i++)
          if (v & (1u << i))
            q |= 1u << (31 - i);
        r[rd] = q;
      } else if (o1 == 9 && o2 == 11)
        r[rd] = (uint32_t)(int32_t)(int16_t)__builtin_bswap16((uint16_t)v);
      else if (o1 == 10 && o2 == 8) {
        uint32_t q = 0;
        for (int i = 0; i < 4; i++)
          q |= (((c->ge >> i) & 1) ? r[rn] : v) & (0xFFu << 8 * i);
        r[rd] = q;
      } else if (o1 == 11 && o2 == 8)
        r[rd] = v ? (uint32_t)__builtin_clz(v) : 32;
      else
        UNK("FA misc");
    } else
      UNK("FA");
    r[15] = next;
    return 1;
  }
  if ((h & 0xFF80) == 0xFB00) { // множення
    int o1 = (h >> 4) & 7, o2 = (h2 >> 4) & 3;
    uint32_t ra = rt;
    if (o1 == 0 && o2 == 0)
      r[rd] = r[rn] * r[rm] + (ra == 15 ? 0 : r[ra]);
    else if (o1 == 0 && o2 == 1)
      r[rd] = r[ra] - r[rn] * r[rm];
    else if (o1 == 1) {
      int32_t x = (h2 & 0x20) ? (int32_t)r[rn] >> 16 : (int16_t)r[rn],
              y = (h2 & 0x10) ? (int32_t)r[rm] >> 16 : (int16_t)r[rm];
      int64_t p = (int64_t)x * y;
      if (ra != 15) {
        p += (int32_t)r[ra];
        if (p != (int32_t)p)
          c->q = 1;
      }
      r[rd] = (uint32_t)p;
    } else
      UNK("mul32");
    r[15] = next;
    return 1;
  }
  if ((h & 0xFF80) == 0xFB80) {
    int o1 = (h >> 4) & 7, o2 = (h2 >> 4) & 15;
    uint32_t lo = rt, hi = rd;
    if (o1 == 0 && o2 == 0) {
      int64_t p = (int64_t)(int32_t)r[rn] * (int32_t)r[rm];
      r[lo] = (uint32_t)p;
      r[hi] = (uint32_t)((uint64_t)p >> 32);
    } else if (o1 == 2 && o2 == 0) {
      uint64_t p = (uint64_t)r[rn] * r[rm];
      r[lo] = (uint32_t)p;
      r[hi] = (uint32_t)(p >> 32);
    } else if (o1 == 4 && o2 == 0) {
      int64_t p = (int64_t)(int32_t)r[rn] * (int32_t)r[rm] +
                  (int64_t)((uint64_t)r[hi] << 32 | r[lo]);
      r[lo] = (uint32_t)p;
      r[hi] = (uint32_t)((uint64_t)p >> 32);
    } else if (o1 == 6 && o2 == 0) {
      uint64_t p = (uint64_t)r[rn] * r[rm] + ((uint64_t)r[hi] << 32 | r[lo]);
      r[lo] = (uint32_t)p;
      r[hi] = (uint32_t)(p >> 32);
    } else if (o1 == 6 && o2 == 6) {
      uint64_t p = (uint64_t)r[rn] * r[rm] + r[hi] + r[lo];
      r[lo] = (uint32_t)p;
      r[hi] = (uint32_t)(p >> 32);
    } else if (o1 == 1 && o2 == 15) {
      int32_t a = (int32_t)r[rn], b = (int32_t)r[rm];
      if (!b && (c->ccr & 16)) {
        cpu_fault(c, 6, 1u << 25, "DIVBYZERO");
        return 1;
      }
      r[rd] = b == 0                        ? 0
              : (a == INT32_MIN && b == -1) ? 0x80000000u
                                            : (uint32_t)(a / b);
      cyc = 6;
    } else if (o1 == 3 && o2 == 15) {
      uint32_t b = r[rm];
      if (!b && (c->ccr & 16)) {
        cpu_fault(c, 6, 1u << 25, "DIVBYZERO");
        return 1;
      }
      r[rd] = b ? r[rn] / b : 0;
      cyc = 6;
    } else
      UNK("long mul");
    r[15] = next;
    return cyc;
  }
  if ((h & 0xEC00) == 0xEC00) {
    cpu_fault(c, 6, 1u << 19, "співпроцесор/FPU (NOCP): на WLE5 FPU немає");
    return 1;
  }
  UNK("32");
}

// ── системний простір (SCS) ────────────────────────────────────────────────
uint32_t cpu_scs_read(Cpu *c, uint32_t a, int sz) {
  uint32_t w = a & ~3u, v = 0;
  if (w >= 0xE000E100u && w < 0xE000E110u) {
    int b = (int)(w - 0xE000E100u) * 8;
    for (int i = 0; i < 32; i++)
      if (b + i + 16 < 128 && c->enabled[b + i + 16])
        v |= 1u << i;
  } else if (w >= 0xE000E180u && w < 0xE000E190u)
    return cpu_scs_read(c, w - 0x80, 4);
  else if (w >= 0xE000E200u && w < 0xE000E210u) {
    int b = (int)(w - 0xE000E200u) * 8;
    for (int i = 0; i < 32; i++)
      if (b + i + 16 < 128 && c->pend[b + i + 16])
        v |= 1u << i;
  } else if (w >= 0xE000E280u && w < 0xE000E290u)
    return cpu_scs_read(c, w - 0x80, 4);
  else if (w >= 0xE000E300u && w < 0xE000E310u) {
    int b = (int)(w - 0xE000E300u) * 8;
    for (int i = 0; i < 32; i++)
      if (b + i + 16 < 128 && c->active[b + i + 16])
        v |= 1u << i;
  } else if (w >= 0xE000E400u && w < 0xE000E4F0u) {
    for (int i = 0; i < 4; i++) {
      uint32_t e = (w - 0xE000E400u) + (uint32_t)i + 16;
      if (e < 128)
        v |= (uint32_t)c->prio[e] << 8 * i;
    }
  } else
    switch (w) {
    case 0xE000E004u:
      v = 1;
      break; // ICTR
    case 0xE000E008u:
      v = 0;
      break; // ACTLR
    case 0xE000E010u:
      v = c->st_ctrl;
      c->st_ctrl &= ~(1u << 16);
      break;
    case 0xE000E014u:
      v = c->st_load;
      break;
    case 0xE000E018u:
      v = c->st_val;
      break;
    case 0xE000E01Cu:
      v = 0;
      break;
    case 0xE000ED00u:
      v = 0x410FC241u;
      break; // CPUID M4 r0p1
    case 0xE000ED04u:
      v = c->ipsr | (c->pend[2] ? 1u << 31 : 0) | (c->pend[14] ? 1u << 28 : 0) |
          (c->pend[15] ? 1u << 26 : 0);
      break;
    case 0xE000ED08u:
      v = c->vtor;
      break;
    case 0xE000ED0Cu:
      v = 0xFA050000u;
      break;
    case 0xE000ED10u:
      v = c->scr;
      break;
    case 0xE000ED14u:
      v = c->ccr;
      break;
    case 0xE000ED18u:
    case 0xE000ED1Cu:
    case 0xE000ED20u:
      for (int i = 0; i < 4; i++)
        v |= (uint32_t)c->prio[(w - 0xE000ED18u) + 4 + (uint32_t)i] << 8 * i;
      break;
    case 0xE000ED24u:
      v = c->shcsr;
      break;
    case 0xE000ED28u:
      v = c->cfsr;
      break;
    case 0xE000ED2Cu:
      v = c->hfsr;
      break;
    case 0xE000ED34u:
      v = c->mmfar;
      break;
    case 0xE000ED38u:
      v = c->bfar;
      break;
    case 0xE000ED88u:
      v = 0;
      break; // CPACR: FPU немає
    case 0xE000ED90u:
      v = 0x800;
      break; // MPU_TYPE: 8 регіонів
    case 0xE000EDF0u:
      v = 0;
      break; // DHCSR: налагоджувача немає
    case 0xE000EDFCu:
      v = c->demcr;
      break;
    default:
      if (w >= 0xE000ED94u && w < 0xE000EDC0u) {
        v = 0;
        break;
      }
      soc_log("SCS read %08x", w);
      v = 0;
    }
  v >>= 8 * (a & 3);
  return sz == 1 ? v & 0xFF : sz == 2 ? v & 0xFFFF : v;
}
void cpu_scs_write(Cpu *c, uint32_t a, uint32_t v, int sz) {
  if (a >= 0xE000E400u && a < 0xE000E4F0u) {
    for (int i = 0; i < sz; i++) {
      uint32_t e = a - 0xE000E400u + (uint32_t)i + 16;
      if (e < 128)
        c->prio[e] = (uint8_t)((v >> 8 * i) & 0xF0);
    }
    return;
  }
  if (a >= 0xE000ED18u && a < 0xE000ED24u) {
    for (int i = 0; i < sz; i++)
      c->prio[a - 0xE000ED18u + 4 + (uint32_t)i] =
          (uint8_t)((v >> 8 * i) & 0xF0);
    return;
  }
  if (sz != 4) {
    soc_log("SCS write %08x розміром %d", a, sz);
    return;
  }
  if (a >= 0xE000E100u && a < 0xE000E110u) {
    int b = (int)(a - 0xE000E100u) * 8;
    for (int i = 0; i < 32; i++)
      if ((v >> i & 1) && b + i + 16 < 128)
        c->enabled[b + i + 16] = 1;
    return;
  }
  if (a >= 0xE000E180u && a < 0xE000E190u) {
    int b = (int)(a - 0xE000E180u) * 8;
    for (int i = 0; i < 32; i++)
      if ((v >> i & 1) && b + i + 16 < 128)
        c->enabled[b + i + 16] = 0;
    return;
  }
  if (a >= 0xE000E200u && a < 0xE000E210u) {
    int b = (int)(a - 0xE000E200u) * 8;
    for (int i = 0; i < 32; i++)
      if ((v >> i & 1) && b + i + 16 < 128)
        cpu_set_pend(c, b + i + 16);
    return;
  }
  if (a >= 0xE000E280u && a < 0xE000E290u) {
    int b = (int)(a - 0xE000E280u) * 8;
    for (int i = 0; i < 32; i++)
      if ((v >> i & 1) && b + i + 16 < 128)
        cpu_clr_pend(c, b + i + 16);
    return;
  }
  switch (a) {
  case 0xE000E010u:
    c->st_ctrl = (c->st_ctrl & (1u << 16)) | (v & 7);
    break;
  case 0xE000E014u:
    c->st_load = v & 0xFFFFFF;
    break;
  case 0xE000E018u:
    c->st_val = 0;
    c->st_ctrl &= ~(1u << 16);
    break;
  case 0xE000ED04u:
    if (v >> 31)
      cpu_set_pend(c, 2);
    if (v >> 28 & 1)
      cpu_set_pend(c, 14);
    if (v >> 27 & 1)
      cpu_clr_pend(c, 14);
    if (v >> 26 & 1)
      cpu_set_pend(c, 15);
    if (v >> 25 & 1)
      cpu_clr_pend(c, 15);
    break;
  case 0xE000ED08u:
    c->vtor = v & ~0x7Fu;
    break;
  case 0xE000ED0Cu:
    if ((v >> 16) == 0x05FA && (v & 4))
      c->reset_req = 1;
    break;
  case 0xE000ED10u:
    c->scr = v & 0x16;
    break;
  case 0xE000ED14u:
    c->ccr = v;
    break;
  case 0xE000ED24u:
    c->shcsr = v;
    break;
  case 0xE000ED28u:
    c->cfsr &= ~v;
    break;
  case 0xE000ED2Cu:
    c->hfsr &= ~v;
    break;
  case 0xE000EDFCu:
    c->demcr = v;
    break;
  default:
    soc_log("SCS write %08x = %08x", a, v);
  }
}

void cpu_reset(Cpu *c) {
  uint64_t insn = c->insn, cyc = c->cyc;
  uint32_t msp = c->min_sp;
  memset(c, 0, sizeof *c);
  c->insn = insn;
  c->cyc = cyc;
  c->min_sp = msp ? msp : 0xFFFFFFFFu;
  c->ccr = 0x200;
  c->vtor = 0; // завантаження з 0x0 (псевдонім Flash)
  c->r[13] = soc_read(c, 0, 4, 0) & ~3u;
  c->r[14] = 0xFFFFFFFFu;
  uint32_t v = soc_read(c, 4, 4, 0);
  if (!(v & 1))
    cpu_halt(c, "вектор скиду парний: %08x", v);
  c->r[15] = v & ~1u;
}
