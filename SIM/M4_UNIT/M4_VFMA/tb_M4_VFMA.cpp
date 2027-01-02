// one slot of the vector FMA against Berkeley SoftFloat:  Vslot [seed [operations]]
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <random>
extern "C" {
#include "softfloat.h"
}
#include "Vslot.h"
#include "verilated.h"
typedef uint32_t u32; typedef uint64_t u64;
enum { S = 0, B = 1, H = 2 };
enum { KN = 15 };
static const int W_[3] = {32, 16, 16}, E_[3] = {8, 8, 5}, M_[3] = {23, 7, 10};
static std::mt19937_64 rng;
static u64 R() { return rng(); }
static int rn(int n) { return int(R() % n); }
static u32 mk(int f, int s, int e, u32 m) { return u32(s) << (W_[f] - 1) | u32(e) << M_[f] | (m & ((1u << M_[f]) - 1)); }
static u32 frac(int f) {
    int m = M_[f];
    switch (rn(6)) {
        case 0: return 0;
        case 1: return 1u << rn(m);
        case 2: return ~0u;
        case 3: return ~(1u << rn(m));
        case 4: return ~0u << rn(m);
        default: return R();
    }
}
static int g_e = -1000;                       // an unbiased exponent to stay close to
static u32 val(int f) {
    int em = (1 << E_[f]) - 1, b = em >> 1, e;
    switch (rn(12)) {
        case 0: { int k = rn(6); return k == 0 ? mk(f, rn(2), 0, 0) : k == 1 ? mk(f, rn(2), em, 0) : k == 2 ? mk(f, rn(2), em, 1u << (M_[f] - 1) | R())
                          : k == 3 ? mk(f, rn(2), em, 1) : k == 4 ? mk(f, rn(2), 0, 1) : mk(f, rn(2), em - 1, ~0u); }
        case 1: e = rn(3); break;
        case 2: e = em - 1 - rn(3); break;
        case 3: e = 0; break;
        case 4: case 5: e = b - 2 + rn(5); break;
        case 6: case 7: case 8: e = g_e > -1000 ? g_e + b + rn(7) - 3 : rn(em); break;
        case 9: e = g_e > -1000 ? g_e + b + rn(2 * 23 + 8) - 27 : rn(em); break;
        default: e = rn(em);
    }
    if (e < 0) e = 0;
    if (e > em - 1) e = em - 1;
    return mk(f, rn(2), e, frac(f));
}
static int ex(u32 v, int f) { return int(v >> M_[f] & ((1 << E_[f]) - 1)) - ((1 << E_[f]) >> 1) + 1; }
static u32 f16(u32 v) { return f16_to_f32(float16_t{(uint16_t)v}).v; }
static u32 up(u32 v, int f) { return f == S ? v : f == B ? bf16_to_f32(bfloat16_t{(uint16_t)v}).v : f16(v); }   // (sets invalid for a signaling NaN)
struct Op { int toi = 0, iw = 0; int two, fx, fz, fd, one, noz, in, sg, np, nz, rm; };
static u32 model(const Op &o, u32 a, u32 b, u32 c, int iw, int &fl) {
    static const int rmt[6] = { softfloat_round_near_even, softfloat_round_minMag, softfloat_round_min, softfloat_round_max, softfloat_round_near_maxMag, softfloat_round_odd };
    softfloat_roundingMode = rmt[o.rm]; softfloat_exceptionFlags = 0; softfloat_detectTininess = softfloat_tininess_afterRounding;
    u32 r;
    if (o.toi) {
        int m = rmt[o.rm]; int64_t v, lo, hi; int nb = 8 << o.iw;
        v = o.sg ? (o.fx == S ? int64_t(int32_t(f32_to_i32(float32_t{a}, m, true))) : int64_t(int32_t(f16_to_i32(float16_t{(uint16_t)a}, m, true))))
                 : (o.fx == S ? int64_t(uint32_t(f32_to_ui32(float32_t{a}, m, true))) : int64_t(uint32_t(f16_to_ui32(float16_t{(uint16_t)a}, m, true))));
        lo = o.sg ? -(1ll << (nb - 1)) : 0; hi = o.sg ? (1ll << (nb - 1)) - 1 : (1ll << nb) - 1;
        if (v < lo || v > hi) { softfloat_exceptionFlags = softfloat_flag_invalid; v = v < lo ? lo : hi; }
        r = u32(v) & u32((1ull << nb) - 1);
    } else if (o.in) {
        if (o.fd == S) r = (o.sg ? i32_to_f32(int32_t(a)) : ui32_to_f32(a)).v;
        else           r = (o.sg ? i32_to_f16(int32_t(a)) : ui32_to_f16(a)).v;
    } else if (o.one && o.noz) {
        if (o.fd == S) r = up(a, o.fx);
        else if (o.fd == B) r = f32_to_bf16(float32_t{a}).v;
        else r = f32_to_f16(float32_t{a}).v;
    } else if (o.fd == H) {
        u32 x = a ^ (o.np ? 0x8000 : 0), y = o.one ? 0x3c00 : b, z = c ^ (o.nz ? 0x8000 : 0);
        r = o.noz ? f16_mul(float16_t{(uint16_t)x}, float16_t{(uint16_t)y}).v
          : o.one ? f16_add(float16_t{(uint16_t)x}, float16_t{(uint16_t)z}).v
                  : f16_mulAdd(float16_t{(uint16_t)x}, float16_t{(uint16_t)y}, float16_t{(uint16_t)z}).v;
    } else {
        u32 x = up(a, o.fx) ^ (o.np ? 0x80000000u : 0), y = o.one ? 0x3f800000u : up(b, o.fx), z = o.noz ? 0 : up(c, o.fz) ^ (o.nz ? 0x80000000u : 0);
        r = o.noz ? f32_mul(float32_t{x}, float32_t{y}).v : o.one ? f32_add(float32_t{x}, float32_t{z}).v : f32_mulAdd(float32_t{x}, float32_t{y}, float32_t{z}).v;
    }
    int e = softfloat_exceptionFlags;
    fl = (e & softfloat_flag_inexact ? 1 : 0) | (e & softfloat_flag_underflow ? 2 : 0) | (e & softfloat_flag_overflow ? 4 : 0) | (e & softfloat_flag_invalid ? 16 : 0);
    return r;
}
struct X { long cyc; u32 r, a, b, c; int f0, f1; Op o; };
int main(int argc, char **argv) {
    long seed = argc > 1 ? atol(argv[1]) : 1, n = argc > 2 ? atol(argv[2]) : 1000000, cyc = 0, errs = 0, done = 0, kinds[16] = {0};
    rng.seed(seed * 7919 + 1); srand(seed); Verilated::randReset(2); Verilated::randSeed(int(seed));
    Vslot *t = new Vslot; std::deque<X> q;
    t->clk = 0; t->rst_n = 0; t->in_v = 0; t->eval();
    auto tick = [&]() { t->clk = 1; t->eval(); t->clk = 0; t->eval(); cyc++; };
    for (int i = 0; i < 3; i++) tick();
    t->rst_n = 1;
    while (done < n || !q.empty()) {
        bool due = !q.empty() && q.front().cyc == cyc;
        if (due != bool(t->out_dv)) { printf("ERROR valid at %ld\n", cyc); if (++errs > 20) break; }
        if (due) {
            X x = q.front(); q.pop_front();
            u32 mk_ = x.o.toi && x.o.iw < 2 ? (x.o.iw ? 0xffff : 0xff) * (x.o.two ? 0x10001u : 1u) : ~0u;
            if ((t->out_d & mk_) != x.r || t->out_fl0 != x.f0 || (x.o.two && t->out_fl1 != x.f1)) {
                if (++errs <= 20) printf("ERROR two %d fx %d fz %d fd %d one %d noz %d int %d sg %d np %d nz %d rm %d a %08x b %08x c %08x: %08x %02x %02x, expected %08x %02x %02x\n",
                    x.o.two, x.o.fx, x.o.fz, x.o.fd, x.o.one, x.o.noz, x.o.in, x.o.sg, x.o.np, x.o.nz, x.o.rm + 10 * x.o.toi + 100 * x.o.iw, x.a, x.b, x.c, t->out_d, t->out_fl0, t->out_fl1, x.r, x.f0, x.f1);
                if (errs > 1000) break;
            }
        }
        t->in_v = 0;
        t->in_a = R(); t->in_b = R(); t->in_c = R(); t->in_rm = rn(5); t->in_two = rn(2); t->in_fx = rn(3); t->in_fz = rn(3); t->in_fd = rn(3);
        t->in_one = rn(2); t->in_noz = rn(2); t->in_int = rn(2); t->in_isg = rn(2); t->in_np = rn(2); t->in_nz = rn(2);
        if (done < n && rn(10)) {
            Op o{}; X x{}; int k = rn(KN);
            kinds[k]++;
            o.rm = rn(5); o.np = rn(2); o.nz = rn(2);
            switch (k) {
                case 0: case 1: o.fx = o.fz = o.fd = S; break;                                  // FP32: fma, add, mul
                case 2: case 3: o.two = 1; o.fx = o.fz = o.fd = H; break;                       // FP16 x 2
                case 4: case 5: o.fx = H; o.fz = o.fd = S; break;                               // widening fma (mul)
                case 6: o.fx = B; o.fz = o.fd = S; break;                                       // vfwmaccbf16
                case 7: o.fx = H; o.fz = H; o.fd = S; o.one = 1; break;                         // vfwadd.v
                case 8: o.fx = H; o.fz = S; o.fd = S; o.one = 1; break;                         // vfwadd.w (c the wide one)
                case 9: o.one = o.noz = 1; o.np = 0; o.fx = S; o.fd = rn(2) ? H : B; if (o.fd == H && !rn(3)) o.rm = 5; break;    // narrowing
                case 10: o.one = o.noz = 1; o.np = 0; o.fx = rn(2) ? H : B; o.fd = S; break;     // widening
                case 11: o.one = o.noz = o.in = 1; o.np = 0; o.sg = rn(2); o.fd = rn(2) ? S : H; break;
                case 12: o.one = o.noz = o.in = 1; o.np = 0; o.sg = rn(2); o.fd = o.fx = H; o.two = 1; break;
            }
            if (k >= 13) { o.one = o.noz = o.toi = 1; o.np = 0; o.sg = rn(2); if (k == 13) { o.fx = rn(2) ? S : H; o.iw = 1 + rn(2); o.fz = rn(3); o.fd = rn(3); } else { o.two = 1; o.fx = o.fd = o.fz = H; o.iw = rn(2); } }
            if (k <= 5) { int j = rn(4); if (j == 0 && k < 4) o.one = 1; if (j == 1) o.noz = 1; }
            x.o = o;
            for (int i = 0; i < (o.two ? 2 : 1); i++) {
                g_e = -1000;
                if (o.toi && rn(4)) g_e = rn(36) - 2;
                u32 a = val(o.fx), b, c; int f;
                g_e = rn(2) ? 0 : ((1 << E_[o.fd]) >> 1) - 1 - ex(a, o.fx) - rn(4);
                if (rn(3) == 0) g_e = -((1 << E_[o.fd]) >> 1) - ex(a, o.fx) + rn(30) - 24;
                b = val(o.fx);
                g_e = o.one ? ex(a, o.fx) : ex(a, o.fx) + ex(b, o.fx);
                c = val(o.fz);
                if (o.in) {
                    switch (rn(5)) { case 0: a = rn(5) - 2; break; case 1: a = 1u << rn(32); break; case 2: a = (1u << rn(32)) - 1; break; case 3: a = int32_t(R()) >> rn(32); break; default: a = u32(R()) >> rn(32); }
                    if (o.two) a = o.sg ? u32(int32_t(int16_t(a))) : a & 0xffff;
                }
                u32 r = model(o, a, b, c, 0, f);
                if (o.two) { x.a |= (a & 0xffff) << 16 * i; x.b |= b << 16 * i; x.c |= c << 16 * i; x.r |= r << 16 * i; }
                else { x.a = a; x.b = b; x.c = c; x.r = r; }
                (i ? x.f1 : x.f0) = f;
            }
            x.cyc = cyc + 5; q.push_back(x); done++;
            // (the upper half of a narrow operand may be anything)
            u32 ja = o.two || o.in || o.fx == S ? 0 : u32(R()) << 16, jb = o.two || o.fx == S ? 0 : u32(R()) << 16, jc = o.two || o.fz == S ? 0 : u32(R()) << 16;
            if (o.noz) jc = R();
            if (o.one) jb = R();
            t->in_v = 1; t->in_a = x.a ^ ja; t->in_b = x.b ^ jb; t->in_c = x.c ^ jc; t->in_rm = o.rm; t->in_two = o.two; t->in_fx = o.fx; t->in_fz = o.fz; t->in_fd = o.fd;
            t->in_one = o.one; t->in_noz = o.noz; t->in_int = o.in; t->in_isg = o.sg; t->in_np = o.np; t->in_nz = o.nz;
            t->in_toi = o.toi; t->in_iw = o.iw;
        }
        t->eval(); tick();
    }
    printf("seed %ld: %ld operations, %ld errors\n", seed, done, errs);
    return errs != 0;
}
