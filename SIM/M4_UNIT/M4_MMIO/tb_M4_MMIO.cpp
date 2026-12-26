//---------------------------------------------------------------------------
// tb_M4_MMIO.cpp : M4_MMIO (P1 S3.3) with the CLINT and the PLIC against a model
//
// Random accesses, one at a time as M4_UC makes them (c_v held until c_done), to every
// register, to the addresses beside them and outside; random lines of the sources. The model
// is written from the specifications: the CLINT's msip, mtimecmp, mtime; the PLIC's
// priorities, enables, thresholds, claims and completions, the gateways. Compared: every read,
// what goes outside (and that nothing of the inside does), and in every cycle the interrupt
// lines. The timer's line, the PLIC's and what a claim gets are registers: of the model a
// cycle before (tq), the PLIC's two cycles before (bm, bq). What a claim gets has to be
// pending, enabled and above the threshold in the model of now, too.
//---------------------------------------------------------------------------
#include "VM4_MMIO.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <random>

struct Model {
    uint64_t cmp = ~0ull, mtime = 0; bool msip = false; unsigned tick = 0;
    unsigned pr[32] = {}, th[2] = {}; uint32_t en[2] = {}, pend = 0, rdy = ~0u;
    unsigned best(int c) const
    {
        unsigned b = 0, p = th[c];
        for (unsigned i = 1; i < 32; i++) if ((pend & en[c]) >> i & 1 && pr[i] > p) { b = i; p = pr[i]; }
        return b;
    }
};

int main(int argc, char** argv)
{
    uint64_t seed = argc > 1 ? strtoull(argv[1], 0, 0) : 1, n = argc > 2 ? strtoull(argv[2], 0, 0) : 300000;
    Verilated::randReset(2); Verilated::randSeed((int)seed);
    VM4_MMIO* t = new VM4_MMIO;
    std::mt19937_64 r(seed);
    Model m;
    auto fail = [&](const char* s, uint64_t a, uint64_t g, uint64_t w) { printf("FAIL %s: address %llx: %llx, the model %llx\n", s, (unsigned long long)a, (unsigned long long)g, (unsigned long long)w); exit(1); };
    t->clk = 0; t->rst_n = 1; t->c_v = 0; t->u_done = 0; t->ext_irq = 0; t->c_we = 0; t->c_addr = 0; t->c_be = 0; t->c_wdata = 0; t->u_rdata = 0; t->eval();
    t->rst_n = 0; t->eval(); t->clk = 1; t->eval(); t->clk = 0; t->eval(); t->rst_n = 1; t->eval();
    uint64_t acc = 0, claims = 0, outs = 0, irqs[4] = {}; unsigned bm[2] = {}, bq[2] = {}; bool tq = false;
    bool act = false, we = false; uint64_t a = 0, d = 0; unsigned be = 0; int cnt = 0, uw = 0; bool pl = false, cl = false;
    uint64_t want = 0;
    while (acc < n) {
        // the lines, then the access, then what the edge does to the model
        if (r() % 6 == 0) t->ext_irq = r() % 3 ? t->ext_irq ^ (1u << r() % 31) : t->ext_irq & (uint32_t)r();
        if (!act && r() % 3) {
            act = true; cnt = 0; we = r() & 1; d = r() % 4 ? r() : r() % 32; if (r() % 8 == 0) d |= d << 32;
            int sz = r() % 4; uint64_t k = r() % 100, x;
            if      (k < 5)  x = 0x02000000 + r() % 8;
            else if (k < 15) x = 0x02004000 + r() % 8;
            else if (k < 20) x = 0x0200bff8 + r() % 8;
            else if (k < 25) x = 0x02000000 + r() % 0x10000;
            else if (k < 40) x = 0x0c000000 + r() % 0x90;
            else if (k < 45) x = 0x0c001000 + r() % 16;
            else if (k < 58) x = 0x0c002000 + 0x80 * (r() % 3) + r() % 9;
            else if (k < 64) x = 0x0c200000 + 0x1000 * (r() % 3) + r() % 4;
            else if (k < 88) x = 0x0c200004 + 0x1000 * (r() % 2);
            else if (k < 92) x = 0x0c000000 + r() % 0x400000;
            else             x = r() % 2 ? r() % 0x80000000ull : (r() % 2 ? 0x02010000 : r() % 2 ? 0x01fffff8 : r() % 2 ? 0x0c400000 : 0x0bfffff8);
            if (k >= 64 && k < 88) { sz = 2; if (we) { d = r() % 3 ? r() % 32 : (m.pend ? __builtin_ctz(~m.rdy | 1u << 31) : 1); if (r() % 8 == 0) d |= 32u << r() % 27; d &= 0xffffffffull; d |= d << 32; } }
            else if (k >= 25 && k < 64) { if (r() % 4) sz = 2; }
            if (k >= 45 && k < 58 && we && r() % 2) d = ~0ull;
            if (k >= 58 && k < 64 && we && r() % 2) d = 0;
            if (k >= 5 && k < 15 && we && r() % 2) d = m.mtime + r() % 64;
            if (r() % 50 == 0) x |= 1ull << (32 + r() % 8);
            a = x & ~((1ull << sz) - 1);
            be = (sz == 3 ? 0xff : (1u << (1 << sz)) - 1) << (a & 7);
            cl = a >= 0x02000000 && a < 0x02010000; pl = a >= 0x0c000000 && a < 0x0c400000;
            t->c_v = 1; t->c_we = we; t->c_addr = a; t->c_be = we ? be : r(); t->c_wdata = d;
            uw = r() % 4;
        }
        t->u_done = 0; t->eval();
        if (t->u_v) {
            if (!act || cl || pl) fail("an inside access outside", a, 1, 0);
            if (uw-- == 0) { t->u_done = 1; want = t->u_rdata = r(); outs++; }
        }
        // the inside access is made in its second cycle
        uint64_t os = a & 0x3fffff; bool half = a >> 2 & 1; uint32_t w32 = half ? d >> 32 : d; bool wr32 = we && be >> (half ? 4 : 0) & 1;
        bool now = act && (cl || pl) && cnt == 1;
        unsigned claim = 0; int cc = 0; Model o = m;
        if (now) {
            want = 0;
            if (cl) { uint64_t w = os & 0xfff8; want = w == 0 ? m.msip : w == 0x4000 ? m.cmp : w == 0xbff8 ? m.mtime : 0; }
            else {
                uint32_t q = 0; uint64_t w = os & ~3ull;
                if (w < 0x80) q = m.pr[w / 4];
                else if (w == 0x1000) q = m.pend;
                else if (w == 0x2000 || w == 0x2080) q = m.en[w >> 7 & 1];
                else if (w == 0x200000 || w == 0x201000) q = m.th[w >> 12 & 1];
                else if (w == 0x200004 || w == 0x201004) { cc = w >> 12 & 1; q = bq[cc]; if (!we && (a & 3) == 0) { claim = q; if (q && !((m.pend & m.en[cc]) >> q & 1 && m.pr[q] > m.th[cc])) fail("a claim of what is not there now", a, q, 0); } }
                want = half ? (uint64_t)q << 32 : q;
            }
        }
        t->eval();
        bool dn = t->c_done; uint64_t got = t->c_rdata;
        if (dn && !act) fail("done without an access", 0, 0, 0);
        bq[0] = bm[0]; bq[1] = bm[1]; bm[0] = m.best(0); bm[1] = m.best(1); tq = m.mtime >= m.cmp;
        // the edge
        uint32_t src = (uint32_t)t->ext_irq << 1;
        t->clk = 1; t->eval(); t->clk = 0; t->eval();
        if (++m.tick == TICK) { m.tick = 0; m.mtime++; }
        uint32_t set = src & o.rdy & ~1u;
        m.pend |= set; m.rdy &= ~set;
        if (now) {
            if (claim) { m.pend &= ~(1u << claim); claims++; }
            if (we && cl) {
                uint64_t w = os & 0xfff8, mk = 0; for (int b = 0; b < 8; b++) if (be >> b & 1) mk |= 0xffull << (8 * b);
                if (w == 0 && (be & 1)) m.msip = d & 1;
                if (w == 0x4000) m.cmp = (m.cmp & ~mk) | (d & mk);
                if (w == 0xbff8) m.mtime = (m.mtime & ~mk) | (d & mk);
            }
            if (wr32 && pl) {
                uint64_t w = os & ~3ull;
                if (w >= 4 && w < 0x80) m.pr[w / 4] = w32 & 7;
                if (w == 0x2000 || w == 0x2080) m.en[w >> 7 & 1] = w32 & ~1u;
                if (w == 0x200000 || w == 0x201000) m.th[w >> 12 & 1] = w32 & 7;
                if ((w == 0x200004 || w == 0x201004) && w32 >= 1 && w32 < 32 && (o.en[w >> 12 & 1] >> w32 & 1)) m.rdy |= 1u << w32;
            }
        }
        if (dn) {
            if (!we && got != want) fail("a read", a, got, want);
            if ((cl || pl) && cnt != 2) fail("an inside access's cycles", a, cnt, 2);
            act = false; t->c_v = 0; acc++;
        } else if (act && ++cnt > 20) fail("no answer", a, 0, 0);
        unsigned il = (bq[0] ? 1 : 0) | (bq[1] ? 2 : 0); bool ti = tq;
        if (t->irq_m_soft != m.msip) fail("msip", 0, t->irq_m_soft, m.msip);
        if ((t->irq_m_ext | t->irq_s_ext << 1) != il) fail("the PLIC's lines", 0, t->irq_m_ext | t->irq_s_ext << 1, il);
        if (t->irq_m_timer != ti) fail("the timer", 0, t->irq_m_timer, ti);
        if (t->mtime != m.mtime) fail("mtime", 0, t->mtime, m.mtime);
        irqs[0] += il & 1; irqs[1] += il >> 1; irqs[2] += ti; irqs[3] += m.msip;
    }
    printf("M4_MMIO: %llu accesses, %llu claims, %llu outside; cycles with M ext. %llu, S ext. %llu, timer %llu, software %llu: PASS\n", (unsigned long long)acc,
           (unsigned long long)claims, (unsigned long long)outs, (unsigned long long)irqs[0], (unsigned long long)irqs[1], (unsigned long long)irqs[2], (unsigned long long)irqs[3]);
    return 0;
}
