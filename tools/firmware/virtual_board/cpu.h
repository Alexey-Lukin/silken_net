// SPDX-License-Identifier: AGPL-3.0-or-later
// cpu.h — цілочисельне ядро ARMv7E-M (Thumb-2) для віртуальної плати. Без FPU,
// як у STM32WLE5.
#ifndef VBOARD_CPU_H
#define VBOARD_CPU_H
#include <stdint.h>
#include <stdio.h>

typedef struct Cpu Cpu;
struct Cpu {
  uint32_t r[16];    // r[13] — активний SP, r[15] — адреса поточної інструкції
  uint32_t sp_other; // неактивний SP (MSP/PSP)
  uint8_t n, z, c, v, q, ge; // APSR
  uint8_t it;                // ITSTATE
  uint16_t ipsr;
  uint8_t primask, faultmask, basepri, control;
  uint8_t event;    // регістр події WFE
  uint8_t sleeping; // 1 — WFI, 2 — WFE
  uint8_t in_sleep_on_exit;
  // винятки: 0..15 системні, 16+ — IRQ
  uint8_t pend[128], active[128], enabled[128], prio[128];
  int any_pend;
  uint32_t vtor;
  uint32_t shcsr, cfsr, hfsr, ccr, scr, bfar, mmfar;
  uint32_t excl_addr;
  uint8_t excl;
  // лічильники
  uint64_t insn;
  uint32_t min_sp;
  uint32_t last_exc_pc;
  // SysTick
  uint32_t st_ctrl, st_load, st_val;
  int halted; // 1 — зупинка емулятора (причина в halt_why)
  char halt_why[256];
  int reset_req; // AIRCR.SYSRESETREQ
  uint32_t dwt_ctrl, demcr;
  uint64_t cyc; // такти ядра (не чіпає сон)
};

// памʼять і час — справа SoC (soc.c)
uint32_t soc_read(Cpu *c, uint32_t a, int sz, int fetch);
void soc_write(Cpu *c, uint32_t a, uint32_t v, int sz);
void soc_log(const char *fmt, ...);

void cpu_reset(Cpu *c);
int cpu_step(Cpu *c); // 1 інструкція (або вхід у виняток); повертає такти
void cpu_set_pend(Cpu *c, int exc);
void cpu_clr_pend(Cpu *c, int exc);
int cpu_pending_wake(Cpu *c); // чи є очікуваний виняток, що будить WFI
void cpu_halt(Cpu *c, const char *fmt, ...);
void cpu_fault(Cpu *c, int exc, uint32_t cfsr_bits, const char *why);
uint32_t cpu_scs_read(Cpu *c, uint32_t a, int sz);
void cpu_scs_write(Cpu *c, uint32_t a, uint32_t v, int sz);
#endif
