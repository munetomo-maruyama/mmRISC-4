//---------------------------------------------------------------------------
// tb_M4_SYS : random system µops, traps and interrupts against a model written from the
//             privileged specification (not from CORE_CSR)
//
// A step: the interrupt lines may change; some instructions commit; then a system µop (CSR
//   accesses of the list below and of random numbers, mret, sret, wfi, sfence.vma) or a trap.
//   Checked: rd's value, illegal or not, fetched again or not and from where, the vector, the
//   level, satp and mstatus' bits for the data side, cbo.zero's right, the interrupt offered.
//   PMP (S3.3): after a step, questions about pages near the entries' bounds: denied or not
// Not here: the counting of events (../../M4_CORE/plat/dir/pmu.S), triggers and debug (S3.4: ../../M4_CORE/dbg)
//---------------------------------------------------------------------------
#include "VM4_SYS.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <random>
#include <vector>
typedef uint64_t u64;
static std::mt19937_64 rng;
static u64 rnd(u64 n) { return rng() % n; }
static VM4_SYS *d;
static u64 cyc = 0, mtime_v = 0;
static int errs = 0;
static void fail(const char *w, u64 got, u64 exp, const char *info) {
    if (errs++ < 10) printf("FAIL cycle %lu %s: %lx, expected %lx (%s)\n", cyc, w, got, exp, info);
}
// (P2 V1.3) M4_VFE's side: the vector CSRs' value a cycle after their number, written by v_we; vsetvl's result
struct Vfe {
    u64 vst = 0, vxs = 0, vxr = 0, vl = 0, vt = 1ull << 63;
    u64 get(unsigned a) { switch (a) { case 8: return vst; case 9: return vxs; case 10: return vxr; case 15: return vxr << 1 | vxs; case 0xc20: return vl; case 0xc21: return vt; default: return 32; } }
    void set(unsigned a, u64 v) { switch (a) { case 8: vst = v & 255; break; case 9: vxs = v & 1; break; case 10: vxr = v & 3; break; case 15: vxs = v & 1; vxr = v >> 1 & 3; break; } }
    static bool is(unsigned a) { return a == 8 || a == 9 || a == 10 || a == 15 || a == 0xc20 || a == 0xc21 || a == 0xc22; }
} vf;
static u64 n_vset = 0;
static void tick() {
    d->clk = 0; d->eval();
    u64 q = d->v_vs ? 0x55 + (d->v_inst & 31) : vf.get(d->v_inst >> 13);
    if (d->v_we) { if (d->v_vs) { n_vset++; vf.vst = 0; } else vf.set(d->v_inst >> 13, d->v_d); }
    d->clk = 1; d->eval(); d->v_q = q; d->eval(); cyc++;
    // (the time stands still within a step, so that the model can say what is read)
}
static const u64 M39 = (1ull << 39) - 1;
static u64 sx(u64 pc38) { u64 v = (pc38 << 1) & M39; return (v >> 38 & 1) ? v | ~M39 : v; }

// ---- the model
struct Model {
    Vfe v_;
    int prv = 3;
    u64 st = 0;                     // mstatus' writable bits
    u64 mtvec = 0, stvec = 0, mepc = 0, sepc = 0, mcause = 0, scause = 0, mtval = 0, stval = 0, mscr = 0, sscr = 0;
    u64 medeleg = 0, mideleg = 0, mie = 0, mipw = 0, satp = 0, mcen = 0, scen = 0, menv = 0, senv = 0, inh = 0;
    u64 stimecmp = ~0ull, minstret = 0, iscfg = 0, fcsr = 0, pa[8] = {}, hc[2] = {}, he[2] = {};
    unsigned char pc[8] = {};        // pmpcfg of the 8 entries there are
    int lines = 0;                  // bit 0 msoft 1 mtimer 2 mext 3 sext
    static const u64 SIE = 2, MIE = 8, SPIE = 32, MPIE = 128, SPP = 256, MPP = 3 << 11, FS = 3 << 13, MPRV = 1 << 17, SUM = 1 << 18,
                     VS = 3 << 9, MXR = 1 << 19, TVM = 1 << 20, TW = 1 << 21, TSR = 1 << 22;
    static const u64 IALL = 0x2aaa, IDEL = 0x2222;
    u64 xl() { return 0xaull << 32; }
    u64 sd() { return (st & FS) == FS || (st & VS) == VS ? 1ull << 63 : 0; }
    u64 mstatus() { return st | xl() | sd(); }
    u64 sstatus() { return (st & (SIE | SPIE | SPP | FS | VS | SUM | MXR)) | (2ull << 32) | sd(); }
    u64 mip() {
        u64 v = mipw & 0x2222;
        if (menv >> 63) v = (v & ~0x20ull) | (mtime_v >= stimecmp ? 0x20 : 0);
        if (lines & 1) v |= 1 << 3; if (lines & 2) v |= 1 << 7; if (lines & 4) v |= 1 << 11; if (lines & 8) v |= 1 << 9;
        return v;
    }
    // PMP (the specification's rules): {fetch, store, load} denied for the 4 KB page p
    int deny(u64 p, bool mm) {
        u64 a = p << 10, lo = 0;
        for (int i = 0; i < 8; lo = pa[i] & ~0x3ffull, i++) {
            int t = pc[i] >> 3 & 3; bool h = false;
            if (t == 1) h = a >= lo && a < (pa[i] & ~0x3ffull);
            if (t == 3) { u64 v = pa[i] | 0x1ff, k = v ^ (v + 1); h = ((a ^ v) & ~k & ((1ull << 54) - 1)) == 0; }
            if (h) return mm && !(pc[i] & 0x80) ? 0 : ~pc[i] & 7 ? ((pc[i] & 1) ? 0 : 1) | ((pc[i] & 2) ? 0 : 2) | ((pc[i] & 4) ? 0 : 4) : 0;
        }
        return mm ? 0 : 7;
    }
    bool locked() { for (int i = 0; i < 8; i++) if (pc[i] & 0x80) return true; return false; }
    static u64 tv(u64 v) { return (v & 2) ? v & ~3ull : v; }
    // 0: not there; 1: there; the value in v
    bool rd(unsigned a, u64 &v, bool rmw) {
        v = 0;
        if (a >= 0x3a0 && a < 0x3b0) {      // 16 entries to see, 8 there
            if ((a & 1) || a > 0x3a2) return false;
            if (a == 0x3a0) for (int i = 0; i < 8; i++) v |= (u64)pc[i] << 8 * i;
            return true;
        }
        if (a >= 0x3b0 && a < 0x3f0) { if (a >= 0x3c0) return false; if (a < 0x3b8) { int i = a - 0x3b0; v = (pc[i] & 0x10) ? pa[i] | 0x1ff : pa[i] & ~0x3ffull; } return true; }
        if (a >> 5 == 0x58 && (a & 31) >= 3) { if ((a & 31) < 5) v = hc[(a & 31) - 3]; return true; }
        if (a >> 5 == 0x19 && (a & 31) >= 3) { if ((a & 31) < 5) v = he[(a & 31) - 3]; return true; }
        if (a == 0xda0) { v = (he[0] >> 63) << 3 | (he[1] >> 63) << 4; if (prv != 3) v &= mcen; return true; }
        if (Vfe::is(a)) { v = v_.get(a); return (st & VS) != 0; }
        switch (a) {
        case 0x001: v = fcsr & 31; return (st & FS) != 0;
        case 0x002: v = fcsr >> 5; return (st & FS) != 0;
        case 0x003: v = fcsr; return (st & FS) != 0;
        case 0x100: v = sstatus(); return true;
        case 0x104: v = mie & mideleg; return true;
        case 0x105: v = stvec; return true;   case 0x106: v = scen; return true;
        case 0x10a: v = senv; return true;    case 0x140: v = sscr; return true;
        case 0x141: v = sepc; return true;    case 0x142: v = scause; return true;
        case 0x143: v = stval; return true;   case 0x144: v = mip() & mideleg; return true;
        case 0x14d: if (prv != 3 && !((menv >> 63) && (mcen & 2))) return false; v = stimecmp; return true;
        case 0x180: if (prv == 1 && (st & TVM)) return false; v = satp; return true;
        case 0x300: v = mstatus(); return true; case 0x301: v = (2ull << 62) | 0x34112d; return true;
        case 0x302: v = medeleg; return true; case 0x303: v = mideleg; return true;
        case 0x304: v = mie; return true;     case 0x305: v = mtvec; return true;
        case 0x306: v = mcen; return true;    case 0x30a: v = menv; return true;
        case 0x320: v = inh; return true;     case 0x340: v = mscr; return true;
        case 0x341: v = mepc; return true;    case 0x342: v = mcause; return true;
        case 0x343: v = mtval; return true;
        case 0x344: v = mip(); if (rmw) v = (v & ~0x200ull) | (mipw & 0x200); return true;
        case 0x322: v = iscfg; return true;
        case 0xb02: v = minstret; return true;
        case 0xc01: case 0xc02: {
            u64 b = 1ull << (a & 31);
            if (prv != 3 && !(mcen & b)) return false;
            if (prv == 0 && !(scen & b)) return false;
            v = a == 0xc01 ? mtime_v : minstret; return true; }
        case 0xf11: case 0xf12: case 0xf13: case 0xf14: case 0xf15: return true;
        }
        return false;
    }
    void wr(unsigned a, u64 v) {
        const u64 W = SIE | MIE | SPIE | MPIE | SPP | MPP | FS | VS | MPRV | SUM | MXR | TVM | TW | TSR, SW = SIE | SPIE | SPP | FS | VS | SUM | MXR;
        if (a == 0x3a0) for (int i = 0; i < 8; i++) if (!(pc[i] & 0x80)) {
            unsigned b = v >> 8 * i & 0x9f; if ((b & 3) == 2) b &= ~2u; if ((b & 0x18) == 0x10) b |= 8; pc[i] = b;   // (NA4: a page, as NAPOT)
        }
        if (a >= 0x3b0 && a < 0x3b8) {
            int i = a - 0x3b0;
            if (!(pc[i] & 0x80) && !(i < 7 && (pc[i + 1] & 0x98) == 0x88)) pa[i] = v & ((1ull << 54) - 1) & ~0x1ffull;
        }
        if (a == 0xb03 || a == 0xb04) hc[a - 0xb03] = v;
        if (a == 0x323 || a == 0x324) he[a - 0x323] = (v & (15ull << 60)) | ((v << 8 >> 8) < 31 ? v & 31 : 0);
        if (Vfe::is(a)) { v_.set(a, v); st |= VS; }
        switch (a) {
        case 0x001: fcsr = (fcsr & 0xe0) | (v & 31); st |= FS; break;
        case 0x002: fcsr = (fcsr & 31) | (v & 7) << 5; st |= FS; break;
        case 0x003: fcsr = v & 0xff; st |= FS; break;
        case 0x100: st = (st & ~SW) | (v & SW); break;
        case 0x300: if ((v & MPP) == (2u << 11)) v &= ~MPP; st = v & W; break;
        case 0x104: mie = (mie & ~mideleg) | (v & mideleg); break;
        case 0x304: mie = v & IALL; break;
        case 0x105: stvec = tv(v); break;     case 0x305: mtvec = tv(v); break;
        case 0x106: scen = (uint32_t)v; break; case 0x306: mcen = (uint32_t)v; break;
        case 0x10a: senv = v & 0x80; break;   case 0x30a: menv = v & (1ull << 63 | 0x80); break;
        case 0x140: sscr = v; break;          case 0x340: mscr = v; break;
        case 0x141: sepc = v & ~1ull; break;  case 0x341: mepc = v & ~1ull; break;
        case 0x142: scause = v & (1ull << 63 | 31); break; case 0x342: mcause = v & (1ull << 63 | 31); break;
        case 0x143: stval = v; break;         case 0x343: mtval = v; break;
        case 0x144: { u64 m = mideleg & 0x2002; mipw = (mipw & ~m) | (v & m); break; }
        case 0x344: { u64 m = (menv >> 63) ? 0x2202 : 0x2222; mipw = (mipw & ~m) | (v & m); break; }
        case 0x14d: stimecmp = v; break;
        case 0x180: if ((v >> 60) == 0 || (v >> 60) == 8) satp = v; break;
        case 0x302: medeleg = v & 0xb3ff; break; case 0x303: mideleg = v & IDEL; break;
        case 0x320: inh = v & 0x1d; break;    // cy, ir, hpm 3 and 4
        case 0x322: iscfg = v & (7ull << 60); break;
        case 0xb02: minstret = v; break;
        }
    }
    bool counts() { return !(inh & 4) && !(iscfg >> (prv == 3 ? 62 : prv == 1 ? 61 : 60) & 1); }
    void trap(bool in, int c, u64 pc, u64 tval, u64 &vec) {
        bool s = prv != 3 && ((in ? mideleg : medeleg) >> c & 1);
        u64 ca = (in ? 1ull << 63 : 0) | c, t = s ? stvec : mtvec;
        vec = (t & ~3ull) + ((t & 3) == 1 && in ? 4 * c : 0);
        if (s) { sepc = pc; scause = ca; stval = tval;
            st = (st & ~(SPIE | SPP | SIE)) | ((st & SIE) ? SPIE : 0) | (prv == 1 ? SPP : 0); prv = 1; }
        else   { mepc = pc; mcause = ca; mtval = tval;
            st = (st & ~(MPIE | MPP | MIE)) | ((st & MIE) ? MPIE : 0) | ((u64)prv << 11); prv = 3; }
    }
    bool irq(int &c) {
        u64 p = mip() & mie, e = 0;
        bool me = prv != 3 || (st & MIE), se = prv == 0 || (prv == 1 && (st & SIE));
        if (me) e |= p & ~mideleg;
        if (se) e |= p & mideleg;
        static const int o[] = {11, 3, 7, 9, 1, 5, 13};
        for (int i : o) if (e >> i & 1) { c = i; return true; }
        return false;
    }
} m;

static void state(const char *w) {
    if (d->priv != m.prv) fail("priv", d->priv, m.prv, w);
    if (d->satp != m.satp) fail("satp", d->satp, m.satp, w);
    u64 s = d->sum | d->mxr << 1 | d->mprv << 2 | d->mpp << 3;
    u64 e = (m.st >> 18 & 1) | (m.st >> 19 & 1) << 1 | (m.st >> 17 & 1) << 2 | (m.st >> 11 & 3) << 3;
    if (s != e) fail("mstatus bits", s, e, w);
    if (d->frm != m.fcsr >> 5) fail("frm", d->frm, m.fcsr >> 5, w);
    if (d->fs_off != !(m.st & Model::FS)) fail("fs_off", d->fs_off, !(m.st & Model::FS), w);
    if (d->vs_off != !(m.st & Model::VS)) fail("vs_off", d->vs_off, !(m.st & Model::VS), w);
    if (vf.get(8) != m.v_.get(8) || vf.get(15) != m.v_.get(15)) fail("a vector CSR written", vf.get(8) << 8 | vf.get(15), m.v_.get(8) << 8 | m.v_.get(15), w);
    bool cb = m.prv == 3 || ((m.menv & 0x80) && (m.prv == 1 || (m.senv & 0x80)));
    if (d->cbze != cb) fail("cbze", d->cbze, cb, w);
}
static u64 stat[8], npm[2];
static void pmp(const char *w) {
    if (d->lock != m.locked()) fail("a lock", d->lock, m.locked(), w);
    for (int n = 0; n < 6; n++) {
        u64 p = rnd(8) ? (m.pa[rnd(8)] >> 10) + rnd(5) - 2 : rng();
        if (!rnd(4)) p ^= 1ull << rnd(28);
        p &= (1ull << 28) - 1;
        bool mm = rnd(2);
        d->pm_pg = p; d->pm_m = mm; d->eval();
        int e = m.deny(p, mm); npm[e != 0]++;
        if (d->pm_deny != e) fail("PMP", d->pm_deny, e, w);
    }
}
// (P1 S4.2: with a commit, now and then, FP flags and an FP register written; FS cannot be Off then)
static void commit(int v) {
    if ((m.st & Model::FS) && v && !rnd(3)) {
        d->ff_we = rnd(2); d->ff_dirty = d->ff_we | rnd(2); d->ff_set = rnd(32);
        if (d->ff_we) m.fcsr |= d->ff_set;
        if (d->ff_dirty) m.st |= Model::FS;
    } else d->ff_set = rnd(32);
    if ((m.st & Model::VS) && v && !rnd(3)) { d->v_dirty = 1; m.st |= Model::VS; }
    d->cmt_v = v; tick(); d->cmt_v = 0; d->v_dirty = 0; d->ff_we = d->ff_dirty = 0; if (m.counts()) m.minstret += __builtin_popcount(v); }

static const unsigned AD[] = {0x100,0x100,0x104,0x105,0x106,0x10a,0x140,0x141,0x142,0x143,0x144,0x14d,0x180,0x300,0x300,0x300,0x301,0x302,0x303,0x303,
    0x304,0x304,0x305,0x306,0x30a,0x320,0x322,0x340,0x341,0x342,0x343,0x344,0x344,0xb02,0xc01,0xc02,0xf11,0xf12,0xf13,0xf14,0xf15,0x001,0x002,0x003,0x008,0x009,0x00a,0x00f,0xc20,0xc21,0xc22,
    0x3a0,0x3a0,0x3a1,0x3a2,0x3a4,0x3b0,0x3b1,0x3b2,0x3b3,0x3b4,0x3b5,0x3b6,0x3b7,0x3b8,0x3c0,0xb03,0xb04,0xb05,0x323,0x324,0x325,0xda0};
static bool known(unsigned a) {           // numbers whose behaviour the model does not give
    for (unsigned x : AD) if (x == a) return true;
    if (a == 0x321 || a == 0xb00 || a == 0xc00) return false;
    if ((a & 0x1f) >= 3 && a >> 5 == 0x60) return false;
    if (a >= 0x7a0 && a < 0x7a6) return false;
    return true;                          // not there: illegal
}

static void sysop() {
    char info[128];
    int op = rnd(10); op = op < 7 ? 0 : op == 7 ? 1 : op == 8 ? 2 : 3 + rnd(3);
    unsigned a = AD[rnd(sizeof AD / sizeof *AD)];
    if (!rnd(12)) do a = rnd(4096); while (!known(a));
    // (a wfi that no line can wake ends in a reset: seldom)
    if (op == 3 && !(m.mie & 0xa88) && rnd(200)) op = 4;
    static const int F[] = {1, 2, 3, 5, 6, 7};
    if (op == 5 && !(m.st & Model::VS)) op = 4;                   // (vsetvl with VS off is illegal at decode)
    int f = F[rnd(6)], rs1 = rnd(3) ? 1 + rnd(31) : 0, rdn = rnd(32);
    uint32_t inst = a << 20 | rs1 << 15 | f << 12 | rdn << 7 | 0x73;
    u64 src = rng();
    switch (rnd(5)) { case 0: src = 1ull << rnd(64); break; case 1: src = rnd(0x4000); break; case 2: src &= ~(7ull << 60); break; }
    // (bounds near each other and in the 40 bits, mostly; the ones of a NAPOT entry below the size's bit)
    if (a >= 0x3b0 && a < 0x3b8 && rnd(8)) { src = (0x20000000ull + (rnd(64) << 10)) | (rng() & 0x3ff); if (rnd(2)) src |= (1ull << rnd(20)) - 1; }
    if (a == 0x3a0 && rnd(20)) src &= 0x7f7f7f7f7f7f7f7full;      // (a lock holds until a reset)
    if (a == 0x14d && rnd(2)) src = mtime_v + rnd(3) - 1;
    u64 nx = rng() & (M39 >> 1);
    // the model
    bool ill = false, rf = false, chkq = false, wrote = false; u64 q = 0, pc = sx(nx); bool own = true;
    u64 oldinh = m.inh, oldcfg = m.iscfg;
    sprintf(info, "op %d csr %03x f3 %d rs1 %d src %lx prv %d", op, a, f, rs1, src, m.prv);
    if (op == 0) {
        bool w = (f & 3) == 1 || rs1; u64 rm = 0, s = (f & 4) ? rs1 : src;
        ill = (int)(a >> 8 & 3) > m.prv || !m.rd(a, q, false) || (w && (a >> 10) == 3);
        if (!ill) {
            m.rd(a, rm, true); chkq = true; stat[0]++;
            if (w) { m.wr(a, (f & 3) == 1 ? s : (f & 3) == 2 ? rm | s : rm & ~s); rf = true; wrote = true; }
        }
    } else if (op == 1) {
        ill = m.prv != 3;
        if (!ill) { int p = m.st >> 11 & 3; pc = m.mepc; rf = true;
            m.st = (m.st & ~(Model::MIE | Model::MPP)) | ((m.st & Model::MPIE) ? Model::MIE : 0) | Model::MPIE;
            if (p != 3) m.st &= ~Model::MPRV; m.prv = p; stat[1]++; }
    } else if (op == 2) {
        ill = m.prv == 0 || (m.prv == 1 && (m.st & Model::TSR));
        if (!ill) { int p = m.st >> 8 & 1; pc = m.sepc; rf = true;
            m.st = (m.st & ~(Model::SIE | Model::SPP | Model::MPRV)) | ((m.st & Model::SPIE) ? Model::SIE : 0) | Model::SPIE;
            m.prv = p; stat[2]++; }
    } else if (op == 3) ill = m.prv == 0 || (m.prv == 1 && (m.st & Model::TW));
    else if (op == 5) { q = 0x55 + rdn; chkq = true; m.v_.vst = 0; m.st |= Model::VS; }
    else { ill = m.prv == 0 || (m.prv == 1 && (m.st & Model::TVM)); rf = !ill; }
    bool tlb = !ill && (op == 4 || (op == 0 && wrote && (a == 0x180 || (a >= 0x3a0 && a < 0x3f0))));
    if (ill) stat[3]++;
    // the design
    d->x_v = 1; d->x_op = op; d->x_inst = op == 5 ? 0x80007057 | rdn << 7 | (uint32_t)rnd(1024) << 15 : op ? (uint32_t)rng() : inst; d->x_src = src; d->x_next = nx;
    bool sleep = op == 3 && !ill && !(m.mip() & m.mie);
    int n = 0;
    while (true) {
        tick();
        if (d->x_done) break;
        if (d->irq && n > 1) fail("irq offered during a system uop", 1, 0, info);
        if (++n == 40) {
            if (!sleep) { fail("no x_done", 0, 1, info); break; }
            // wake it with a line whose interrupt is enabled, or leave through mie: any
            stat[4]++;
            int l = (m.mie >> 3 & 1) ? 1 : (m.mie >> 7 & 1) ? 2 : (m.mie >> 11 & 1) ? 4 : (m.mie >> 9 & 1) ? 8 : 0;
            if (!l) { // nothing can wake it: reset the enables by a new run of the design is not possible; time out
                d->x_v = 0; d->rst_n = 0; tick(); d->rst_n = 1; m = Model(); vf = Vfe(); d->irq_m_soft = d->irq_m_timer = d->irq_m_ext = d->irq_s_ext = 0;
                tick(); return;
            }
            m.lines |= l; d->irq_m_soft = m.lines & 1; d->irq_m_timer = m.lines >> 1 & 1; d->irq_m_ext = m.lines >> 2 & 1; d->irq_s_ext = m.lines >> 3 & 1;
            sleep = false; n = 0;
        }
    }
    if (sleep && n < 40) fail("wfi did not wait", n, 40, info);
    if (d->x_exc != ill) fail("illegal", d->x_exc, ill, info);
    if (d->x_rf != rf) fail("fetched again", d->x_rf, rf, info);
    if (d->x_tlb != tlb) fail("TLBs emptied", d->x_tlb, tlb, info);
    if (chkq && d->x_q != q) fail("rd", d->x_q, q, info);
    if (rf && sx(d->x_pc) != (op == 1 || op == 2 ? sx((pc & M39) >> 1) : pc)) fail("the pc after", sx(d->x_pc), pc, info);
    d->x_v = 0;
    if (!ill) {                           // its own commit (alone), a few cycles on
        for (int i = rnd(3); i >= 0; i--) tick();
        d->cmt_v = 1; tick(); d->cmt_v = 0;
        // Spike: counted under what held before it wrote; not at all when it wrote minstret
        bool c;
        if (op == 0 && wrote && a == 0xb02) c = false;
        else if (op == 0 && wrote && (a == 0x320 || a == 0x322)) {
            u64 i2 = m.inh, c2 = m.iscfg; m.inh = oldinh; m.iscfg = oldcfg; c = m.counts(); m.inh = i2; m.iscfg = c2;
        } else c = m.counts();
        if (c) m.minstret++;
    }
    for (int i = 0; i < 4; i++) tick();
    state(info);
}

int main(int argc, char **argv) {
    u64 seed = argc > 1 ? atoll(argv[1]) : 1, steps = argc > 2 ? atoll(argv[2]) : 400000;
    rng.seed(seed); Verilated::randReset(2); Verilated::randSeed(seed);
    d = new VM4_SYS;
    std::memset(&d->hpm_ev, 0, sizeof d->hpm_ev); d->pm_pg = 0; d->pm_m = 0;
    d->t_hlt = d->d_halt = d->d_rhalt = d->d_run = d->d_res = 0;
    d->ff_we = d->ff_dirty = 0; d->ff_set = 0; d->v_dirty = 0; d->v_q = 0;
    d->rst_n = 0; d->x_v = 0; d->t_v = 0; d->cmt_v = 0; d->irq_m_soft = d->irq_m_timer = d->irq_m_ext = d->irq_s_ext = 0; d->mtime = 0;
    for (int i = 0; i < 3; i++) tick();
    d->rst_n = 1; tick();
    for (u64 s = 0; s < steps && errs < 10; s++) {
        if (!rnd(4)) {
            m.lines = rnd(3) ? 0 : rnd(16);
            d->irq_m_soft = m.lines & 1; d->irq_m_timer = m.lines >> 1 & 1; d->irq_m_ext = m.lines >> 2 & 1; d->irq_s_ext = m.lines >> 3 & 1;
            mtime_v += rnd(3); d->mtime = mtime_v;
            for (int i = 0; i < 5; i++) tick();
        }
        for (int i = rnd(4); i > 0; i--) { static const int P[] = {0, 1, 3, 7}; commit(P[rnd(4)]); }
        for (int i = 0; i < 3; i++) tick();
        int c = 0; bool iq = m.irq(c);
        if (d->irq != iq) fail("irq", d->irq, iq, "idle");
        if (iq && d->irq_code != c) fail("irq's cause", d->irq_code, c, "idle");
        if (iq ? rnd(3) : !rnd(4)) {
            // a trap: the interrupt if there is one, or an exception
            bool in = iq && rnd(4);
            static const int X[] = {0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 11, 12, 13, 15};
            int cs = in ? c : X[rnd(14)];
            u64 pc = rng() & (M39 >> 1), ad = rng(), vec; uint32_t ins = rng();
            u64 tv = in ? 0 : cs == 2 ? ins : cs == 3 ? sx(pc) : (cs == 8 || cs == 9 || cs == 11) ? 0 : ad;
            char info[64]; sprintf(info, "trap int %d cause %d from %d", in, cs, m.prv);
            d->t_v = 1; d->t_int = in; d->t_cause = in ? rnd(32) : cs; d->t_icode = in ? c : rnd(32);
            d->t_pc = pc; d->t_inst = ins; d->t_addr = ad;
            m.trap(in, cs, sx(pc), tv, vec); stat[in ? 5 : 6]++;
            tick(); d->t_v = 0; d->t_pc = rng(); d->t_addr = rng(); d->t_inst = rng();
            if (d->v_v) fail("the vector a cycle early", 1, 0, info);
            tick();
            if (!d->v_v) fail("no vector", 0, 1, info);
            if (d->v_pc != ((vec & M39) >> 1)) fail("the vector", sx(d->v_pc), vec, info);
            if (d->irq) fail("irq right after a trap", 1, 0, info);
            for (int i = 0; i < 4; i++) tick();
            state(info);
        } else sysop();
        pmp("after a step");
    }
    printf("M4_SYS: %lu CSR accesses, %lu mret, %lu sret, %lu illegal, %lu wfi asleep, %lu interrupts, %lu exceptions; PMP: %lu pages denied, %lu not; %lu cycles\n",
           stat[0], stat[1], stat[2], stat[3], stat[4], stat[5], stat[6], npm[1], npm[0], cyc);
    printf("vsetvl: %lu\n", n_vset);
    printf("%s\n", errs ? "FAIL" : "PASS");
    return errs != 0;
}
