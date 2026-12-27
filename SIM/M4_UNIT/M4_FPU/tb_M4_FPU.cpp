//---------------------------------------------------------------------------
// tb_M4_FPU.cpp : M4_FPU against Berkeley SoftFloat (P1 S4.1)
//
//   VM4_FPU [seed [operations]]
//
// Every operation in every format and rounding mode, one a cycle into M4_FMA or M4_FMSC (with gaps), a
// divide or a square root beside them; the result and the flags in the cycle they are due, and no other valid.
// The operands: special values, values near the ends of the range, few bits set, exponents close to
// each other (cancellation) or to the format's limits, products beside the addend; wrongly boxed ones.
// What SoftFloat does not have (min / max, fclass, fli, fcvtmod, sign injection) is written out here,
// from the ISA's text.
//---------------------------------------------------------------------------
#include <cstdint>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <random>
#include <string>
extern "C" {
#include "softfloat.h"
}
#include "VM4_FPU.h"
#include "verilated.h"
typedef uint64_t u64;
enum { S = 0, D = 1, H = 2 };
enum { ADD, SUB, MUL, DIV, SQRT, MADD, MSUB, NMSUB, NMADD, SGNJ, SGNJN, SGNJX, MIN, MAX, EQ, LT, LE, CLASS, MVXF, MVFX, CVTFF, X21, CVTFI, CVTIF,
       LI, MINM, MAXM, LEQ, LTQ, ROUND, ROUNDNX, CVTMOD };
static std::mt19937_64 rng;
static u64 R() { return rng(); }
static int rn(int n) { return int(R() % n); }

struct F { int w, e, m; };                                  // width, exponent bits, fraction bits
static const F fm[3] = { {32, 8, 23}, {64, 11, 52}, {16, 5, 10} };
static u64 box(u64 v, int f) { return f == D ? v : f == S ? (v | 0xffffffff00000000ull) : (v | 0xffffffffffff0000ull); }
static u64 mk(int f, int s, int e, u64 m) { return u64(s) << (fm[f].w - 1) | u64(e) << fm[f].m | (m & ((1ull << fm[f].m) - 1)); }
static u64 qnan(int f) { return mk(f, 0, (1 << fm[f].e) - 1, 1ull << (fm[f].m - 1)); }
static u64 unbox(u64 v, int f) {
    if (f == D) return v;
    if (f == S) return v >> 32 == 0xffffffffull ? uint32_t(v) : qnan(S);
    return v >> 16 == 0xffffffffffffull ? uint16_t(v) : qnan(H);
}
static u64 frac(int f) {
    int m = fm[f].m;
    switch (rn(8)) {
        case 0: return 0;
        case 1: return ~0ull;
        case 2: return 1ull << rn(m);
        case 3: return ~(1ull << rn(m));
        case 4: return ~0ull << rn(m);
        case 5: return (1ull << rn(m)) - 1;
        case 6: return (1ull << rn(m)) + (1ull << rn(m)) ;
        default: return R();
    }
}
static int g_e = -1;                                        // an exponent the next ones like
static u64 val(int f) {
    int em = (1 << fm[f].e) - 1, e, b = em >> 1;
    switch (rn(12)) {
        case 0: return box(mk(f, rn(2), rn(2) ? 0 : em, rn(2) ? 0 : frac(f)), f);      // zero, subnormal, infinity, NaN
        case 1: e = rn(3); break;
        case 2: e = em - 1 - rn(3); break;
        case 3: e = 0; break;
        case 4: e = b - 2 + rn(5); break;
        case 5: e = b + rn(70) - 2; break;
        case 6: case 7: case 8: e = g_e >= 0 ? g_e + rn(7) - 3 : rn(em); break;
        case 9: e = g_e >= 0 ? g_e + rn(2 * fm[f].m + 8) - fm[f].m - 4 : rn(em); break;
        case 10: if (f != D && rn(8) == 0) return R() ; [[fallthrough]];                 // (not boxed)
        default: e = rn(em + 1);
    }
    if (e < 0) e = 0;
    if (e > em - 1) e = em - 1;
    g_e = e;
    return box(mk(f, rn(2), e, frac(f)), f);
}
static u64 ival() {
    switch (rn(6)) {
        case 0: return rn(5) - 2;
        case 1: return 1ull << rn(64);
        case 2: return (1ull << rn(64)) - 1;
        case 3: return -(1ull << rn(64));
        case 4: return int64_t(R()) >> rn(64);
        default: return R() >> rn(64);
    }
}
static int flags() {
    int e = softfloat_exceptionFlags, f = 0;
    if (e & softfloat_flag_inexact) f |= 1;
    if (e & softfloat_flag_underflow) f |= 2;
    if (e & softfloat_flag_overflow) f |= 4;
    if (e & softfloat_flag_infinite) f |= 8;
    if (e & softfloat_flag_invalid) f |= 16;
    return f;
}
#define OP3(name, x, y, z) (f == D ? f64_##name(float64_t{x}, float64_t{y}, float64_t{z}).v : f == S ? (u64)f32_##name(float32_t{(uint32_t)(x)}, float32_t{(uint32_t)(y)}, float32_t{(uint32_t)(z)}).v : (u64)f16_##name(float16_t{(uint16_t)(x)}, float16_t{(uint16_t)(y)}, float16_t{(uint16_t)(z)}).v)
#define OP2(name, x, y) (f == D ? f64_##name(float64_t{x}, float64_t{y}).v : f == S ? (u64)f32_##name(float32_t{(uint32_t)(x)}, float32_t{(uint32_t)(y)}).v : (u64)f16_##name(float16_t{(uint16_t)(x)}, float16_t{(uint16_t)(y)}).v)
#define CMP(name, x, y) (f == D ? f64_##name(float64_t{x}, float64_t{y}) : f == S ? f32_##name(float32_t{(uint32_t)(x)}, float32_t{(uint32_t)(y)}) : f16_##name(float16_t{(uint16_t)(x)}, float16_t{(uint16_t)(y)}))
#define TOI(name) (f == D ? f64_##name(float64_t{a}, rm, true) : f == S ? f32_##name(float32_t{(uint32_t)a}, rm, true) : f16_##name(float16_t{(uint16_t)a}, rm, true))
// fli's table as the ISA writes it
static const double li[32] = { -1.0, 0, 0x1p-16, 0x1p-15, 0x1p-8, 0x1p-7, 0.0625, 0.125, 0.25, 0.3125, 0.375, 0.4375, 0.5, 0.625, 0.75, 0.875,
                               1.0, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0, 4.0, 8.0, 16.0, 128.0, 256.0, 32768.0, 65536.0, 0, 0 };
static u64 model(int op, int f, int df, int rm, int sg, int w, u64 ra, u64 rb, u64 rc, int &fl) {
    static const int rmt[5] = { softfloat_round_near_even, softfloat_round_minMag, softfloat_round_min, softfloat_round_max, softfloat_round_near_maxMag };
    softfloat_roundingMode = rmt[rm];
    softfloat_exceptionFlags = 0;
    softfloat_detectTininess = softfloat_tininess_afterRounding;
    u64 a = unbox(ra, f), b = unbox(rb, f), c = unbox(rc, f), sb = 1ull << (fm[f].w - 1), r = 0;
    u64 inf = mk(f, 0, (1 << fm[f].e) - 1, 0), qb = 1ull << (fm[f].m - 1);
    bool an = (a & ~sb) > inf, bn = (b & ~sb) > inf, sn = (an && !(a & qb)) || (bn && !(b & qb));
    { int k = rmt[rm]; rm = k; }
    switch (op) {
        case ADD: r = box(OP2(add, a, b), f); break;
        case SUB: r = box(OP2(sub, a, b), f); break;
        case MUL: r = box(OP2(mul, a, b), f); break;
        case DIV: r = box(OP2(div, a, b), f); break;
        case SQRT: r = box(f == D ? f64_sqrt(float64_t{a}).v : f == S ? f32_sqrt(float32_t{(uint32_t)a}).v : f16_sqrt(float16_t{(uint16_t)a}).v, f); break;
        case MADD: r = box(OP3(mulAdd, a, b, c), f); break;
        case MSUB: r = box(OP3(mulAdd, a, b, c ^ sb), f); break;
        case NMSUB: r = box(OP3(mulAdd, a ^ sb, b, c), f); break;
        case NMADD: r = box(OP3(mulAdd, a ^ sb, b, c ^ sb), f); break;
        case SGNJ: return fl = 0, box((a & ~sb) | (b & sb), f);
        case SGNJN: return fl = 0, box((a & ~sb) | (~b & sb), f);
        case SGNJX: return fl = 0, box(a ^ (b & sb), f);
        case MIN: case MAX: case MINM: case MAXM: {
            bool mx = op == MAX || op == MAXM, lt;
            fl = sn ? 16 : 0;
            if ((an && bn) || ((an || bn) && op >= MINM)) return box(qnan(f), f);
            if (an) return box(b, f);
            if (bn) return box(a, f);
            if (!(a & ~sb) && !(b & ~sb)) lt = a & sb;
            else lt = CMP(lt, a, b);
            return box(lt != mx ? a : b, f);
        }
        case EQ: r = CMP(eq, a, b); break;
        case LT: r = CMP(lt, a, b); break;
        case LE: r = CMP(le, a, b); break;
        case LTQ: r = CMP(lt_quiet, a, b); break;
        case LEQ: r = CMP(le_quiet, a, b); break;
        case CLASS: {
            bool s = a & sb; u64 m = a & ~sb;
            fl = 0;
            if (an) return a & qb ? 512 : 256;
            if (m == inf) return s ? 1 : 128;
            if (m == 0) return s ? 8 : 16;
            if (m < (1ull << fm[f].m)) return s ? 4 : 32;
            return s ? 2 : 64;
        }
        case MVXF: fl = 0; return f == D ? ra : f == S ? u64(int64_t(int32_t(ra))) : u64(int64_t(int16_t(ra)));
        case MVFX: fl = 0; return f == D ? ra : f == S ? box(uint32_t(ra), S) : box(uint16_t(ra), H);
        case CVTFF:
            if (f == S) r = df == D ? f32_to_f64(float32_t{(uint32_t)a}).v : box(f32_to_f16(float32_t{(uint32_t)a}).v, H);
            else if (f == D) r = df == S ? box(f64_to_f32(float64_t{a}).v, S) : box(f64_to_f16(float64_t{a}).v, H);
            else r = df == S ? box(f16_to_f32(float16_t{(uint16_t)a}).v, S) : f16_to_f64(float16_t{(uint16_t)a}).v;
            break;
        case CVTFI:
            if (w) r = df == D ? (sg ? i64_to_f64(ra) : ui64_to_f64(ra)).v : df == S ? (sg ? i64_to_f32(ra) : ui64_to_f32(ra)).v : (sg ? i64_to_f16(ra) : ui64_to_f16(ra)).v;
            else r = df == D ? (sg ? i32_to_f64(ra) : ui32_to_f64(ra)).v : df == S ? (sg ? i32_to_f32(ra) : ui32_to_f32(ra)).v : (sg ? i32_to_f16(ra) : ui32_to_f16(ra)).v;
            r = box(r, df);
            break;
        case CVTIF:
            if (w) r = sg ? u64(TOI(to_i64)) : u64(TOI(to_ui64));
            else r = sg ? u64(int64_t(int32_t(TOI(to_i32)))) : u64(int64_t(int32_t(TOI(to_ui32))));
            break;
        case LI: {
            int i = ra & 31;
            softfloat_roundingMode = softfloat_round_near_even;      // (fli has no rounding mode)
            fl = 0;
            if (i == 1) return box(mk(f, 0, 1, 0), f);
            if (i == 30) return box(inf, f);
            if (i == 31) return box(qnan(f), f);
            union { double d; u64 u; } x; x.d = li[i];
            return f == D ? x.u : f == S ? box(f64_to_f32(float64_t{x.u}).v, S) : box(f64_to_f16(float64_t{x.u}).v, H);      // (2^16 in H: infinity)
        }
        case ROUND: case ROUNDNX:
            r = f == D ? f64_roundToInt(float64_t{a}, rm, op == ROUNDNX).v : f == S ? f32_roundToInt(float32_t{(uint32_t)a}, rm, op == ROUNDNX).v
                                                                            : f16_roundToInt(float16_t{(uint16_t)a}, rm, op == ROUNDNX).v;
            r = box(r, f);
            break;
        case CVTMOD: {
            f64_to_i32(float64_t{a}, softfloat_round_minMag, true);        // the flags
            fl = flags();
            int e = int(a >> 52 & 2047) - 1023;
            u64 m = (a & ((1ull << 52) - 1)) | 1ull << 52, v;
            if (e < 0 || e == 1024) return 0;
            v = e <= 52 ? m >> (52 - e) : e - 52 < 64 ? m << (e - 52) : 0;
            if (a >> 63) v = -v;
            return u64(int64_t(int32_t(v)));
        }
    }
    fl = flags();
    return r;
}

struct X { long cyc; u64 r; int fl, op, f, df, rm, sg, w; u64 a, b, c; };
static long cyc = 0, errs = 0, cnt[32][3];
static void err(const char *what, const X &x, u64 r, int fl) {
    if (++errs <= 20)
        printf("ERROR %s: op %d fmt %d -> %d rm %d sg %d w %d a %016lx b %016lx c %016lx : %016lx %02x, expected %016lx %02x (cycle %ld, due %ld)\n",
               what, x.op, x.f, x.df, x.rm, x.sg, x.w, x.a, x.b, x.c, r, fl, x.r, x.fl, cyc, x.cyc);
}
int main(int argc, char **argv) {
    long seed = argc > 1 ? atol(argv[1]) : 1, n = argc > 2 ? atol(argv[2]) : 1000000;
    rng.seed(seed * 7919 + 1);
    srand(seed); Verilated::randReset(2); Verilated::randSeed(int(seed));
    VM4_FPU *t = new VM4_FPU;
    std::deque<X> qa, qm, qa1, qm1;
    X ds{}; bool dsv = false;
    long dst0 = 0, nk = 0, dmax[3] = {0, 0, 0};
    bool prev = false;
    t->clk = 0; t->rst_n = 0; t->fma_v = t->msc_v = t->ds_v = t->ds_kill = t->ds_go = 0; t->eval();
    auto tick = [&]() { t->clk = 1; t->eval(); t->clk = 0; t->eval(); cyc++; };
    for (int i = 0; i < 3; i++) tick();
    t->rst_n = 1;
    static const int fmaops[] = { ADD, SUB, MUL, MADD, MSUB, NMSUB, NMADD, CVTFF, CVTFI }, mscops[] = { SGNJ, SGNJN, SGNJX, MIN, MAX, EQ, LT, LE, CLASS, MVXF, MVFX, CVTIF, CVTIF, LI, MINM, MAXM, LEQ, LTQ, ROUND, ROUNDNX, CVTMOD };
    int gap = 0;
    for (long done = 0; done < n || !qa.empty() || !qm.empty() || !qa1.empty() || !qm1.empty() || dsv; ) {
        if (errs > 1000 || cyc > 20 * n + 10000) { printf("stopped\n"); errs++; break; }
        // the results due in this cycle
        auto look = [&](std::deque<X> &q, bool v, u64 r, int fl, const char *name) {
            bool due = !q.empty() && q.front().cyc == cyc;
            if (!q.empty() && q.front().cyc < cyc) { err("overdue", q.front(), 0, 0); q.pop_front(); }
            if (due) {
                if (!v || r != q.front().r || fl != q.front().fl) err(name, q.front(), r, v ? fl : -1);
                q.pop_front();
            } else if (v) { X x{}; err(name, x, r, fl); }
        };
        // a divide waiting: taken when the cycle before had no M4_FMA operation
        t->ds_go = t->ds_rdy && !prev && rn(3) != 0;
        t->ds_kill = dsv && !t->ds_go && rn(300) == 0;
        t->eval();
        look(qa, t->fma_dv, t->fma_d, t->fma_dfl, "fma d");
        look(qm, t->msc_dv, t->msc_d, t->msc_dfl, "msc d");
        look(qa1, t->fma_qv, t->fma_q, t->fma_qfl, "fma q");
        look(qm1, t->msc_qv, t->msc_q, t->msc_qfl, "msc q");
        if (t->ds_rdy && !dsv) { X x{}; err("ds", x, 0, 0); }
        if (t->ds_go) { X x = ds; x.cyc = cyc + 4; qa.push_back(x); x.cyc++; qa1.push_back(x); if (cyc - dst0 > dmax[x.f]) dmax[x.f] = cyc - dst0; dsv = false; }
        else if (t->ds_kill) { dsv = false; nk++; }
        else if (dsv && cyc - dst0 > 200) { err("ds never ready", ds, 0, 0); break; }
        // a new operation
        t->fma_v = t->msc_v = t->ds_v = 0;
        prev = false;
        t->in_a = R(); t->in_b = R(); t->in_c = R(); t->in_op = rn(32); t->in_fmt = rn(3); t->in_dfmt = rn(3); t->in_rm = rn(5);
        t->bx_a = R(); t->bx_b = R(); t->bx_op = rn(32); t->bx_fmt = rn(3); t->bx_rm = rn(5);
        // (P1 S4.2: M4_FMA has operands of its own, M4_FMSC and M4_FDS share the others: up to two a cycle)
        if (gap > 0) gap--;
        else for (int port = 0; port < 2 && done < n; port++) {
            X x{};
            int k = rn(16);
            if (rn(40) == 0) gap = rn(12);
            if (rn(4) == 0) continue;
            bool isd = port && !dsv && !t->ds_busy && !t->ds_kill && k < 8;
            x.op = isd ? (rn(2) ? DIV : SQRT) : !port ? fmaops[rn(9)] : mscops[rn(21)];
            x.f = x.op == CVTMOD ? D : rn(3);
            x.rm = rn(5); x.sg = rn(2); x.w = rn(2);
            x.df = x.op == CVTFF ? (x.f + 1 + rn(2)) % 3 : x.f;
            g_e = -1;
            x.a = x.op == CVTFI || x.op == MVFX || x.op == LI ? ival() : val(x.f);
            if (x.op >= MADD && x.op <= NMADD) {             // z beside the product
                int em = (1 << fm[x.f].e) - 1, b = em >> 1, e = int(x.a >> fm[x.f].m & em);
                g_e = rn(2) ? b : rn(em);
                x.b = val(x.f);
                g_e = e + int(x.b >> fm[x.f].m & em) - b; if (g_e < 0) g_e = 0; if (g_e >= em) g_e = em - 1;
                x.c = val(x.f);
                if (rn(16) == 0) x.c = box(unbox(x.a, x.f) ^ (u64(rn(2)) << (fm[x.f].w - 1)), x.f);
            } else { x.b = val(x.f); if (rn(16) == 0) x.b = x.a ^ (rn(2) ? 1ull << (fm[x.f].w - 1) : 0) ^ rn(2); x.c = R(); }
            x.r = model(x.op, x.f, x.df, x.rm, x.sg, x.w, x.a, x.b, x.c, x.fl);
            cnt[x.op][x.f]++; done++;
            if (!port) {
                t->in_a = x.a; t->in_b = x.b; t->in_c = x.c; t->in_op = x.op; t->in_fmt = x.f; t->in_dfmt = x.df; t->in_rm = x.rm; t->in_isg = x.sg; t->in_iw = x.w;
                t->fma_v = 1; prev = true; x.cyc = cyc + 5; qa.push_back(x); x.cyc++; qa1.push_back(x);
                continue;
            }
            t->bx_a = x.a; t->bx_b = x.b; t->bx_op = x.op; t->bx_fmt = x.f; t->bx_rm = x.rm; t->bx_isg = x.sg; t->bx_iw = x.w;
            if (isd) { t->ds_v = 1; ds = x; dsv = true; dst0 = cyc; }
            else { t->msc_v = 1; x.cyc = cyc + 2; qm.push_back(x); x.cyc++; qm1.push_back(x); }
        }
        tick();
    }
    long lo = 1l << 60;
    for (int o = 0; o < 32; o++) if (o != X21) for (int f = 0; f < 3; f++) if (!(o == CVTMOD && f != D) && cnt[o][f] < lo) lo = cnt[o][f];
    printf("seed %ld: %ld operations in %ld cycles, at least %ld of each kind and format; %ld divides dropped; the longest S %ld, D %ld, H %ld cycles\n", seed, n, cyc, lo, nk, dmax[S], dmax[D], dmax[H]);
    printf(errs ? "FAIL: %ld errors\n" : "PASS\n", errs);
    delete t;
    return errs != 0;
}
