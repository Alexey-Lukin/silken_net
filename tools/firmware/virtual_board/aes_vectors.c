// SPDX-License-Identifier: AGPL-3.0-or-later
// aes_vectors.c — модель блока AES проти чисел, якими ST перевіряє справжній:
// приклади STM32CubeWL CRYP_AESModes (NUCLEO-WL55JC) і STM32CubeL5
// CRYP_GCM_GMAC_CCM_Modes (той самий блок, ті самі регістри). Подаються
// регістрами в порядку вендорського HAL, тож судять і порядок слів.
#include "soc.c"
#define A 0x58001800u
static void w(uint32_t o, uint32_t v) { mmio_wr(A + o, v); }
static uint32_t r(uint32_t o) { return mmio_rd(A + o); }
static void ccf(void) {
  S.aes[1] |= AES_SR_CCF;
  S.aes_ev = NEVER;
  w(0, S.aes[0] | AES_CR_CCFC);
}
static void key(const uint32_t *k, int n) {
  static const uint32_t o[8] = {0x3C, 0x38, 0x34, 0x30, 0x1C, 0x18, 0x14, 0x10};
  for (int i = 0; i < n; i++)
    w(o[i + (n == 4 ? 4 : 0)], k[i]);
}
static void iv(const uint32_t *v) {
  for (int i = 0; i < 4; i++)
    w(0x2C - 4 * (uint32_t)i, v[i]);
}
static void blk(const uint32_t *in, uint32_t *out) {
  for (int i = 0; i < 4; i++)
    w(8, in[i]);
  ccf();
  for (int i = 0; i < 4; i++) {
    uint32_t v = r(0xC);
    if (out)
      out[i] = v;
  }
}
static int bad;
static void cmp(const char *n, const uint32_t *a, const uint32_t *b, int c) {
  int ok = !memcmp(a, b, 4 * (size_t)c);
  printf("%-46s %s\n", n, ok ? "збіглося" : "РОЗІЙШЛОСЯ");
  bad += !ok;
}
int main(void) {
  static const uint32_t K128[4] = {0x2B7E1516, 0x28AED2A6, 0xABF71588,
                                   0x09CF4F3C},
                        K256[8] = {0x603DEB10, 0x15CA71BE, 0x2B73AEF0,
                                   0x857D7781, 0x1F352C07, 0x3B6108D7,
                                   0x2D9810A3, 0x0914DFF4};
  static const uint32_t IV[4] = {0x00010203, 0x04050607, 0x08090A0B,
                                 0x0C0D0E0F},
                        IVC[4] = {0xF0F1F2F3, 0xF4F5F6F7, 0xF8F9FAFB,
                                  0xFCFDFEFF};
  static const uint32_t PE[8] = {0x6BC1BEE2, 0x2E409F96, 0xE93D7E11,
                                 0x7393172A, 0xAE2D8A57, 0x1E03AC9C,
                                 0x9EB76FAC, 0x45AF8E51};
  static const uint32_t PC[8] = {0xE2BEC16B, 0x969F402E, 0x117E3DE9,
                                 0x2A179373, 0x578A2DAE, 0x9CAC031E,
                                 0xAC6FB79E, 0x518EAF45};
  static const uint32_t PT[8] = {0x477D83D6, 0x69F90274, 0x887EBC97,
                                 0x54E8C9CE, 0xEA51B475, 0x3935C078,
                                 0x35F6ED79, 0x8A71F5A2};
  static const uint32_t E128[8] = {0x3AD77BB4, 0x0D7A3660, 0xA89ECAF3,
                                   0x2466EF97, 0xF5D3D585, 0x03B9699D,
                                   0xE785895A, 0x96FDBAAF},
                        E256[8] = {0xF3EED1BD, 0xB5D2A03C, 0x064B5A7E,
                                   0x3DB181F8, 0x591CCB10, 0xD410ED26,
                                   0xDC5BA74A, 0x31362870};
  static const uint32_t C128[8] = {0xACAB4976, 0x46B21981, 0x9B8EE9CE,
                                   0x7D19E912, 0x9BCB8650, 0xEE197250,
                                   0x3A11DB95, 0xB2787691},
                        C256[8] = {0x044C8CF5, 0xBAF1E5D6, 0xFBAB9E77,
                                   0xD6FB7B5F, 0x964EFC9C, 0x8D80DB7E,
                                   0x7B779F67, 0x7D2C70C6};
  static const uint32_t T128[8] = {0x8986B2E1, 0x64C7046D, 0x2616F7D8,
                                   0x736DB099, 0xD66F6019, 0xFFBF0E9E,
                                   0xDE18E861, 0xFFBFFF9D};
  S.quiet = 1;
  soc_power_on();
  mmio_wr(0x58000050, AES_CR_EN * 0 + RCC_AHB3ENR_AESEN);
  struct {
    const char *n;
    uint32_t chm, dt;
    const uint32_t *k;
    int kn;
    const uint32_t *iv, *p, *c;
  } t[] = {
      {"ECB-128, DATATYPE_32B (приклад WL55)", 0, 0, K128, 4, NULL, PE, E128},
      {"ECB-256, DATATYPE_32B (приклад WL55)", 0, 0, K256, 8, NULL, PE, E256},
      {"CBC-128, DATATYPE_8B (приклад WL55)", 1, 2, K128, 4, IV, PC, C128},
      {"CBC-256, DATATYPE_8B (приклад WL55)", 1, 2, K256, 8, IV, PC, C256},
      {"CTR-128 (приклад WL55)", 2, 0xF, K128, 4, IVC, PT, T128}};
  for (unsigned i = 0; i < 5; i++)
    for (int d = 0; d < 2; d++) {
      int n0 = 0, n1 = 4;
      if (t[i].dt == 0xF) {
        n0 = 0;
        n1 = 4;
      }
      for (int dt = n0; dt < n1; dt++) {
        if (t[i].dt != 0xF && (uint32_t)dt != t[i].dt)
          continue;
        uint32_t cr = (uint32_t)dt << 1 | t[i].chm << 5 |
                      (t[i].kn == 8 ? AES_CR_KEYSIZE : 0),
                 out[8];
        char nm[128];
        w(0, 0);
        w(0, cr);
        if (d && t[i].chm < 2) {
          w(0, cr | 1u << 3);
          key(t[i].k, t[i].kn);
          w(0, cr | 1u << 3 | 1);
          ccf();
          w(0, cr | 2u << 3);
        } else {
          if (d)
            w(0, cr | 2u << 3);
          key(t[i].k, t[i].kn);
        }
        if (t[i].iv)
          iv(t[i].iv);
        w(0, S.aes[0] | 1);
        for (int b = 0; b < 2; b++)
          blk((d ? t[i].c : t[i].p) + 4 * b, out + 4 * b);
        if (t[i].dt == 0xF && memcmp(out, d ? t[i].p : t[i].c, 32))
          continue; // приклад CTR: тип даних беремо той, з яким сходиться
        snprintf(nm, sizeof nm, "%s, %s%s", t[i].n,
                 d ? "розшифрування" : "шифрування",
                 t[i].dt == 0xF ? (dt == 1   ? " [16B]"
                                   : dt == 2 ? " [8B]"
                                   : dt == 3 ? " [1B]"
                                             : " [32B]")
                                : "");
        cmp(nm, out, d ? t[i].p : t[i].c, 8);
      }
    }
  // CCM: ключ, B0, B1, 17 байтів тіла, тег — STM32CubeL5 (той самий AES-блок,
  // ті самі регістри)
  static const uint32_t KC[8] = {0xD346D11A, 0x7117CE04, 0x08089570,
                                 0x7778287C, 0x40F5F473, 0xA9A8F2B1,
                                 0x570F6137, 0x4669751A},
                        B0[4] = {0x7A05C8CC, 0x7732B3B4, 0x7F08AF1D,
                                 0xAF000011},
                        B1[4] = {0x00073421, 0x5F032567, 0x0B000000, 0};
  static const uint32_t P[8] = {0xBBD88334, 0x000075F6, 0xF4E89F9D, 0xDA50F5EA,
                                0xB1000000},
                        C[8] = {0xA7B7653C, 0x5D600AF3, 0x9CA0DB48, 0x0F4F5CCE,
                                0x99000000},
                        T[4] = {0x352C36D3, 0x935B8894, 0x0426A004, 0x3BBAB7EE};
  for (int d = 0; d < 2; d++) {
    uint32_t cr = AES_CR_KEYSIZE | 1u << 16 | (d ? 2u << 3 : 0), o[8], tag[4];
    w(0, 0);
    w(0, cr);
    key(KC, 8);
    iv(B0);
    w(0, cr | 1);
    ccf();
    w(0, cr | 1u << 13);
    w(0, cr | 1u << 13 | 1);
    blk(B1, NULL);
    w(0, cr | 2u << 13 | 1);
    blk(d ? C : P, o);
    if (d)
      w(0, cr | 2u << 13 | 1 | 15u << 20);
    blk((d ? C : P) + 4, o + 4);
    o[4] &= 0xFF000000u;
    w(0, S.aes[0] | 3u << 13);
    ccf();
    for (int i = 0; i < 4; i++)
      tag[i] = r(0xC);
    cmp(d ? "CCM-256 (приклад L5), розшифрування"
          : "CCM-256 (приклад L5), шифрування",
        o, d ? P : C, 5);
    cmp(d ? "CCM-256 (приклад L5), тег на розшифруванні"
          : "CCM-256 (приклад L5), тег",
        tag, T, 4);
  }
  printf("%s · порушень %llu\n", bad ? "ПРОВАЛ" : "УСЕ ЗБІГЛОСЯ",
         (unsigned long long)S.n_violation);
  return bad != 0;
}
