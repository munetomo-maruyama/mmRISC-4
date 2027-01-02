// tb_M4_MAT.cpp : random sums of 1 to 60 steps, signed and unsigned, every accumulator read and compared (Plan/P2.md 8.9)
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <random>
#include "VM4_MAT.h"
#include "verilated.h"
int main(int c, char **v) {
    std::mt19937_64 r(atoi(v[1])); int tiles = atoi(v[2]), errs = 0; long steps = 0; const int N = 16;
    Verilated::randReset(2); srand(atoi(v[1]));
    VM4_MAT *t = new VM4_MAT; t->clk = 0; t->rst_n = 0; t->in_v = t->rd_v = 0; t->eval();
    auto tick = [&]() { t->clk = 1; t->eval(); t->clk = 0; t->eval(); };
    tick(); tick(); t->rst_n = 1;
    for (int k = 0; k < tiles; k++) {
        uint32_t m[16][16] = {}; int n = 1 + r() % 60; bool ext = r() % 4 == 0;
        for (int s = 0; s < n;) {
            uint8_t a[16], b[16]; bool ua = r() & 1, ub = r() & 1, go = r() % 5 != 0;
            for (int i = 0; i < 16; i++) { a[i] = ext ? (r() & 1 ? 0x80 : 0xff) : r(); b[i] = ext ? (r() & 1 ? 0x80 : 0xff) : r(); }
            memcpy(&t->in_a, a, 16); memcpy(&t->in_b, b, 16); t->in_ua = ua; t->in_ub = ub; t->in_v = go; t->in_first = go ? s == 0 : r() & 1;
            if (go) { s++; steps++; for (int i = 0; i < N; i++) for (int j = 0; j < N; j++) m[i][j] += (ua ? a[i] : int8_t(a[i])) * (ub ? b[j] : int8_t(b[j])); }
            tick();
        }
        t->in_v = 0; for (int i = 0; i < N + 3; i++) tick();
        int to = r() % 2 ? 0 : r() % N;              // (not all rows read: the next sum must drop the old one)
        for (int i = N - 1; i >= to; i--) {
            for (int q = 0; q < 4; q++) { t->rd_q = q; t->rd_v = 0; tick(); uint32_t o[4]; memcpy(o, &t->out_d, 16);
                for (int j = 0; j < 4; j++) if (o[j] != m[i][4*q + j] && ++errs < 9) printf("ERROR tile %d (%d, %d) %08x expected %08x\n", k, i, 4*q + j, o[j], m[i][4*q + j]); }
            t->rd_v = 1; tick(); t->rd_v = 0; tick(); tick();
        }
    }
    printf("seed %s: %d tiles, %ld steps, %d errors\n", v[1], tiles, steps, errs); return errs != 0;
}
