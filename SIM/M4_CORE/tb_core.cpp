//---------------------------------------------------------------------------
// tb_core.cpp : mmRISC-4's core (M4_CORE) under Verilator on the bench
// (bench.h), its commit trace in lock-step with Spike at every instruction
// (Plan/P1.md S1)
//
//   tb_core [-seed <n>] [-exit <symbol>] [-max <cycles>] [-hang <cycles>] [-rwait <n>] [-dwait <n>] [-mwait <n>] [-preload] [-v] <elf> ...
//
// The I$ and the ITLB are refilled by a model of a miss handler here, on
// the bench's Memory (as M4_FETCH's unit bench): a miss is served 0 to n
// cycles later (-rwait n, 8 by default); an ITLB miss writes an identity mapping (no translation
// yet) into a random entry; an I$ miss invalidates a random way of the set,
// writes its 4 parts of 16 bytes, then its tag, then miss_done.
// S1.1 (ALU µops only): the programs of s1/gen_s1.py end at the symbol
// `pass` (-exit pass), with no HTIF: the run passes when that instruction
// commits with every instruction before it as Spike ran it. s1's chain
// programs (one µop a cycle) fill the queues and the ROB when the front end
// runs ahead: -preload writes, at an I$ miss, every line after it in its page
// up to the program's end (the symbol `pass`), so that the straight-line
// programs of S1.1 (no loops before S1.2) are fetched from a warm I$.
// S2.1 (loads and stores): the D$ is refilled here too (Dcache): a miss (dm_v)
// is served 0 to n cycles later (-rwait); a line already there (refilled for
// an earlier miss) only gets dm_done; else a random way: its tag invalid, 2
// cycles, its 8 words, its tag valid, dm_done. The committed stores drain
// (dr_v) when no refill is under way, acked at random (-dwait n: up to n
// cycles, 2 by default): the bench's memory written, and the D$'s word in the
// same cycle if the line is there (the model's tags).
// S2.2 (built with -DM4_CPU, the top M4_CPU: ./build_core.sh cpu): the core
// with its own miss handlers and the L2; the bench is the memory on AXI4
// (Axi): ready at random, the first word 0 to n cycles after the address
// (-mwait n, 40 by default; 0: always ready at once), gaps between the words,
// the write's answer 0 to n / 2 cycles late and the memory written only then.
// It checks the bursts (the line's base, 8 words, wlast) and that no line is
// read while its write out is under way. (-rwait, -dwait, -preload: not used)
// S2.3: the uncached accesses' port (Uc): tohost's line (sim_uc_line: not
// cached, so that a loop polling it sees HTIF's answer) in the bench's memory,
// and a device at 0x1100_0000 (the reference takes the DUT's values there): each
// read gives a new random word. What reaches the device, in order, has to be
// what commits, in order: a load done twice, too early or on a wrong path, or a
// store out of order, is seen. Answers 0 to n / 2 cycles late.
// -v: the cycles with 0 .. 3 commits, the refills, the cycles and IPC from
// the first commit (without the start's misses: -preload's page takes ~250).
//---------------------------------------------------------------------------
#ifdef M4_CPU
#include "VM4_CPU.h"
typedef VM4_CPU Top;
#else
#include "VM4_CORE.h"
typedef VM4_CORE Top;
#endif
#include "verilated.h"

#include "bench.h"
#include "dbgmodel.h"

#include <cstdio>
#include <cstdlib>
#include <deque>
#include <map>
#include <memory>
#include <random>
#include <string>
#include <vector>


// a 64-bit field k of a VlWide of 64-bit elements
template <class Wd> static uint64_t w64(const Wd& w, int k) { return (uint64_t)w[2 * k] | ((uint64_t)w[2 * k + 1] << 32); }

#ifndef M4_CPU
// the miss handler's model
static const int IXB = 2;              // M4_PKG's: the I$'s index above the page
struct Refill {
    std::mt19937_64 rng;
    int st = 0, wait = 0, way = 0;
    uint64_t a = 0, line = 0, end = 0;     // the line being written; -preload: the lines up to end, at the first miss
    bool tlb = false;
    uint64_t n_tlb = 0, n_ic = 0;
    int maxw = 8;
    explicit Refill(uint64_t seed, int w) : rng(seed), maxw(w) {}
    // before the edge: drive the refill inputs from the outputs as they are
    void drive(Top* t, Memory& m)
    {
        t->icf_v = 0; t->rt_v = 0; t->tl_v = 0; t->miss_done = 0;
        uint64_t mpc = (uint64_t)t->miss_pc << 1;
        switch (st) {
        case 0:
            if (t->miss_v) { a = mpc; line = a & ~63ull; tlb = t->miss_tlb; wait = rng() % (maxw + 1); st = 1; }
            break;
        case 1:
            if (wait > 0) { wait--; break; }
            if (tlb) {
                uint64_t vpn = (a >> 12) & ((1ull << 27) - 1);
                t->tl_v = 1; t->tl_idx = rng() % 32;
                t->tl_d = (1ull << 55) | (vpn << 28) | ((a >> 12) & ((1ull << 28) - 1));
                n_tlb++;
                st = 7;
            } else {
                way = rng() % 4;
                t->rt_v = 1; t->rt_way = way; t->rt_idx = (line >> 6) & ((64 << IXB) - 1); t->rt_d = (line >> 12) & ((1u << 28) - 1);
                n_ic++;
                st = 2;
            }
            break;
        case 2: case 3: case 4: case 5: {
            uint64_t la = line + 16 * (st - 2);
            uint32_t d[4];
            m.read(la, d, 16);
            t->icf_v = 1; t->icf_way = way; t->icf_addr = (la >> 4) & ((256 << IXB) - 1);
            for (int i = 0; i < 4; i++) t->icf_d[i] = d[i];
            st++;
            break;
        }
        case 6:
            t->rt_v = 1; t->rt_way = way; t->rt_idx = (line >> 6) & ((64 << IXB) - 1);
            t->rt_d = (1u << 28) | ((line >> 12) & ((1u << 28) - 1));
            st = 7;
            // -preload: the next line of the same page (the ITLB maps a page: a line of the next
            // page waits for its own miss), until end
            if (line + 64 < end && ((line + 64) >> 12) == (line >> 12)) { line += 64; way = rng() % 4; st = 8; }
            else end = 0;
            break;
        case 7:
            if (t->miss_v && mpc == a) t->miss_done = 1;
            st = 0;
            break;
        case 8:                                 // the next line's tag invalid first
            t->rt_v = 1; t->rt_way = way; t->rt_idx = (line >> 6) & ((64 << IXB) - 1); t->rt_d = (line >> 12) & ((1u << 28) - 1);
            st = 2;
            break;
        }
    }
};

// the D$'s model: its tags (the core's M4_LDP has the same), refill and drain
struct Dcache {
    std::mt19937_64 rng;
    int st = 0, wait = 0, way = 0, k = 0, maxw = 8, maxd = 2, dw = 0;
    bool acked = false;                 // a store taken last cycle (S2.1's core showed none then: one every 2 cycles)
    uint64_t line = 0;
    bool tv[64][8] = {};
    uint64_t tp[64][8] = {};
    uint64_t n_ref = 0, n_hit = 0, n_dr = 0, n_drh = 0;
    explicit Dcache(uint64_t seed, int w, int d) : rng(seed * 7 + 3), maxw(w), maxd(d) {}
    int find(uint64_t a) const          // the way of a's line (-1: not there)
    {
        int s = (a >> 6) & 63;
        for (int w = 0; w < 8; w++) if (tv[s][w] && tp[s][w] == (a >> 12)) return w;
        return -1;
    }
    void drive(Top* t, Memory& m)
    {
        t->dm_take = 0; t->dm_done = 0; t->dcw_v = 0; t->dtw_v = 0; t->dr_take = 0; t->dr_done = 0;
        bool rest = acked;
        acked = false;
        int set = (line >> 6) & 63;
        switch (st) {
        case 0:
            if (t->dm_v) { t->dm_take = 1; line = (uint64_t)t->dm_pa << 6; wait = rng() % (maxw + 1); st = 1; }
            break;
        case 1:
            if (wait > 0) { wait--; break; }
            if (find(line) >= 0) { t->dm_done = 1; n_hit++; st = 0; break; }
            way = rng() % 8;
            tv[set][way] = false;
            t->dtw_v = 1; t->dtw_valid = 0; t->dtw_way = way; t->dtw_set = set; t->dtw_ppn = line >> 12;
            n_ref++;
            st = 2; k = 0;
            break;
        case 2: case 3:
            st++;
            break;
        case 4:
            t->dcw_v = 1; t->dcw_way = way; t->dcw_addr = ((line >> 3) & 511) + k; t->dcw_be = 0xff;
            t->dcw_data = m.read64(line + 8 * k);
            if (++k == 8) st = 5;
            break;
        case 5:
            tv[set][way] = true; tp[set][way] = line >> 12;
            t->dtw_v = 1; t->dtw_valid = 1; t->dtw_way = way; t->dtw_set = set; t->dtw_ppn = line >> 12;
            st = 6;
            break;
        case 6:
            t->dm_done = 1;
            st = 0;
            break;
        }
        // a drain: not while a refill is under way
        if (t->dr_v && !rest && st <= 1) {
            if (dw > 0) dw--;
            else {
                uint64_t a = (uint64_t)t->dr_pa << 3;
                uint8_t be = t->dr_be;
                m.write64(a, t->dr_data, be);
                int w = find(a);
                if (w >= 0) {
                    t->dcw_v = 1; t->dcw_way = w; t->dcw_addr = (a >> 3) & 511; t->dcw_be = be; t->dcw_data = t->dr_data;
                    n_drh++;
                }
                t->dr_take = 1; t->dr_done = 1; acked = true;
                n_dr++;
                dw = rng() % (maxd + 1);
            }
        }
    }
};

#else
// the memory on AXI4
struct Axi {
    std::mt19937_64 rng;
    int maxw;
    bool rd = false, ar = false, aw = false, wr = false, b = false;
    uint64_t ra = 0, wa = 0, wd[8] = {};
    int rk = 0, rwait = 0, wk = 0, bwait = 0;
    uint64_t n_rd = 0, n_wr = 0;
    std::string err;
    explicit Axi(uint64_t seed, int w) : rng(seed * 11 + 5), maxw(w) {}
    bool luck() { return maxw == 0 || rng() % 4 != 0; }
    // before the edge: what the edge takes is decided with the outputs as they are
    void drive(Top* t, Memory& m)
    {
        // the read
        t->m_arready = !rd && luck();
        t->m_rvalid = 0;
        if (rd) {
            if (rwait > 0) rwait--;
            else if (hold || luck()) { t->m_rvalid = 1; t->m_rdata = m.read64(ra + 8 * rk); }
        }
        // the write
        t->m_awready = !aw && luck();
        t->m_wready = aw && !wr && luck();
        t->m_bvalid = 0;
        if (wr) { if (bwait > 0) bwait--; else t->m_bvalid = 1; }
        t->eval();                          // (m_wdata, m_rready: what the edge sees)
        hold = false;
        if (t->m_arvalid && t->m_arready) {
            rd = true; ra = t->m_araddr; rk = 0; rwait = maxw ? rng() % (maxw + 1) : 0; n_rd++;
            if (ra & 63) err = "a read not of a line";
            if (aw && ra == wa) err = "a line read while it is written out";
        } else if (t->m_rvalid) {
            if (t->m_rready) { if (++rk == 8) rd = false; } else hold = true;
        }
        if (t->m_bvalid && t->m_bready) {
            for (int i = 0; i < 8; i++) m.write64(wa + 8 * i, wd[i], 0xff);
            aw = wr = false; n_wr++;
        } else if (t->m_awvalid && t->m_awready) {
            aw = true; wa = t->m_awaddr; wk = 0;
            if (wa & 63) err = "a write not of a line";
        } else if (t->m_wvalid && t->m_wready) {
            wd[wk] = t->m_wdata;
            if (t->m_wlast != (wk == 7)) err = "wlast not at the 8th word";
            if (++wk == 8) { wr = true; bwait = maxw ? rng() % (maxw / 2 + 1) : 0; }
        }
    }
    bool hold = false;
};

// the uncached accesses: tohost, the device
struct Uc {
    struct Acc { bool we; uint64_t a; int size; uint64_t d; bool uns = false; uint64_t full = 0; };
    std::mt19937_64 rng;
    int maxw, wait = -1;
    std::deque<Acc> bus, cmt;           // what reached the device, what committed
    uint64_t n_rd = 0, n_wr = 0;
    std::string err;
    explicit Uc(uint64_t seed, int w) : rng(seed * 13 + 1), maxw(w) {}
    static bool dev(uint64_t a) { return a >= 0x11000000ull && a < 0x11001000ull; }
    static uint64_t msk(int size) { return size == 8 ? ~0ull : (1ull << (8 * size)) - 1; }
    static uint64_t ext(uint64_t d, int size, bool uns) { return uns || size == 8 || !(d >> (8 * size - 1) & 1) ? d : d | ~msk(size); }
    void drive(Top* t, Memory& m)
    {
        t->u_done = 0;
        if (!t->u_v) { wait = -1; return; }
        if (wait < 0) wait = maxw ? rng() % (maxw / 2 + 1) : 0;
        if (wait-- > 0) return;
        uint64_t a = t->u_addr; int size = 1 << t->u_size;
        uint64_t mask = (uint64_t)t->u_be;
        t->u_done = 1; wait = -1;
        if (a & (size - 1)) err = "an uncached access misaligned";
        if (t->u_we && mask != ((size == 8 ? 0xffull : (1ull << size) - 1) << (a & 7))) err = "an uncached store's bytes";
        if (dev(a)) {
            if (t->u_we) { if ((a & ~7ull) == 0x11000000ull && (t->u_be & 15) == 15) t->ext_irq = (uint32_t)t->u_wdata >> 1;   // (its first word: the PLIC's sources)
                           bus.push_back({true, a, size, (t->u_wdata >> (8 * (a & 7))) & msk(size)}); n_wr++; }
            else { uint64_t d = rng(); t->u_rdata = d; bus.push_back({false, a, size, (d >> (8 * (a & 7))) & msk(size)}); n_rd++; }
        } else if (m.contains(a)) {
            if (t->u_we) m.write64(a, t->u_wdata, t->u_be);
            else t->u_rdata = m.read64(a);
        } else { err = "an uncached access to nothing"; fprintf(stderr, "    (%s %llx)\n", t->u_we ? "write" : "read", (unsigned long long)a); }
        match();
    }
    void commit(const Commit& x, bool dl, uint64_t pa)      // (pa: a store's physical address)
    {
        if (x.st && dev(pa)) cmt.push_back({true, pa, x.st_size, x.st_data & msk(x.st_size)});
        else if (dl) {
            int size = (x.insn & 3) == 3 ? 1 << ((x.insn >> 12) & 3) : (x.insn >> 13 & 1) ? 8 : 4;   // (c.ld, c.lw)
                // (its address is not in the trace; into x0 no value)
            // (the reference takes the DUT's register: its extension is checked here)
            // (an FP register, P1 S4.2: boxed; given on as if extended, or as something else)
            if (x.rd_fp) cmt.push_back({false, 0ull, size, x.rd_val & msk(size), false, size == 8 || (x.rd_val | msk(size)) == ~0ull ? ext(x.rd_val & msk(size), size, false) : ~x.rd_val});
            else
            cmt.push_back({false, x.rd < 0 ? 1ull : 0ull, size, x.rd_val & msk(size), (x.insn & 3) == 3 && (x.insn >> 14 & 1), x.rd_val});
        }
        match();
    }
    void match()
    {
        while (bus.size() && cmt.size()) {
            Acc &b = bus.front(), &c = cmt.front();
            if (b.we != c.we || b.size != c.size || (b.we ? b.a != c.a || b.d != c.d : c.a == 0 && ext(b.d, c.size, c.uns) != c.full))
{
                char m[200];
                snprintf(m, sizeof m, "the device: an access not in program order, or not the one committed: it got %s %llx size %d data %llx, committed %s %llx size %d data %llx",
                         b.we ? "st" : "ld", (unsigned long long)b.a, b.size, (unsigned long long)b.d, c.we ? "st" : "ld", (unsigned long long)c.a, c.size, (unsigned long long)c.d);
                err = m;
            }
            bus.pop_front(); cmt.pop_front();
        }
    }
};
#endif

// -from / -to (P1 S2.4: CoreMark): the cycles between the commits at two symbols;
// -bypc: the cycles charged to the instruction whose commit ends them (as the model's OOO_BYPC)
static std::string g_from, g_to, g_bypc;
static long g_dbg = 0;                           // -dbg n, -dbgf m (P1 S3.4): a debugger (dbgmodel.h) halts the hart every n cycles or so
static int g_dbgf = 0;
static int g_iter = 0, g_irq = 0, g_argc;       // -irq n (P1 S3.1): an interrupt line raised every n cycles or so
static char** g_argv;
static bool g_console = false, g_nols = false;  // -console (P1 S3.5): HTIF's characters printed as they come; -nols: without the reference
static uint64_t g_progress = 0;                 // -progress n: a line every n cycles

static int run(const std::string& elf, const std::string& exit_sym, uint64_t seed, uint64_t max, uint64_t hang, int rwait, int dwait, int mwait, bool preload, bool v)
{
    BenchCfg bc;
    bc.elf = elf;
    bc.ref.isa  = "rv64imafdc_zfa_zfh_zcb_zcmop_zimop_zicboz_zicntr_zicond_zicsr_zifencei_zihintntl_zihintpause_zihpm_zba_zbb_zbc_zbs_smcntrpmf_sscofpmf_sstc";
    bc.ref.misa = 0x800000000014112Dull;
#if M4_NVL
    bc.ref.isa = "rv64imafdcv_zvl256b" + bc.ref.isa.substr(10);
    bc.ref.misa |= 1ull << 21;
#endif
    bc.exit_sym = exit_sym;
    bc.max_cycles = max;
    bc.hang_cycles = hang;
    bc.console = g_console;
    bc.lockstep = !g_nols;
    Bench b(bc);
    if (b.entry() != 0x80000000ull) { printf("%s: entry %llx, not the core's reset pc\n", elf.c_str(), (unsigned long long)b.entry()); return 1; }
    VerilatedContext ctx;
    ctx.randReset(2);
    ctx.commandArgs(g_argc, g_argv);
    ctx.randSeed((int)seed);
    Top* t = new Top(&ctx);
    // the vector registers (P2 V1.3): the core's when its vector unit was empty after vsn vector instructions, against
    // the reference's after as many
    uint64_t vcn = 0, vsn = ~0ull, vcmps = 0;
    std::vector<uint32_t> vsv(256);
    auto vcheck = [&]() {
        if (vsn != vcn || !b.refp() || b.done()) return;
        vsn = ~0ull; vcmps++;
        for (int r = 0; r < 32; r++) {
            const uint64_t* q = b.refp()->vreg(r);
            if (!memcmp(q, &vsv[8 * r], 32)) continue;
            char m[256]; uint64_t d[4]; memcpy(d, &vsv[8 * r], 32);
            snprintf(m, sizeof m, "v%d after %llu vector instructions: %016llx_%016llx_%016llx_%016llx, the reference's %016llx_%016llx_%016llx_%016llx", r, (unsigned long long)vcn,
                     (unsigned long long)d[3], (unsigned long long)d[2], (unsigned long long)d[1], (unsigned long long)d[0],
                     (unsigned long long)q[3], (unsigned long long)q[2], (unsigned long long)q[1], (unsigned long long)q[0]);
            b.dbg_fail(m); return;
        }
    };
    auto vcount = [&](const Commit& x) {
        if (!b.refp()) return;
        unsigned o = x.insn & 0x7f, w = x.insn >> 12 & 7;
        if (x.trap || !(o == 0x57 || ((o == 0x07 || o == 0x27) && (w == 0 || w > 4))) || ((x.insn >> 12 & 7) == 7 && x.insn >> 30 == 2)) return;    // (vsetvl is a system instruction)
        if (vsn == vcn) b.dbg_fail("the vector registers were not compared in time");
        vcn++; vcheck();
    };
    b.on_commit = [&](const Commit& x, bool) { vcount(x); };
#ifdef M4_CPU
    Axi ax(seed, mwait);
    Uc uc(seed, mwait);
    // (the CLINT's and the PLIC's are answered in M4_CPU: nothing of them comes to the bench)
    b.on_commit = [&](const Commit& x, bool dl) { vcount(x); uc.commit(x, dl && (!b.refp() || Uc::dev(b.refp()->last_dev_pa())), b.refp() ? b.refp()->last_st_pa() : x.st_addr); };
    t->ext_irq = 0; t->sim_irq = 0;
    t->u_done = 0; t->u_rdata = 0;
    uint64_t l2r = 0, l2m = 0, l2e = 0, tlm = 0, pts = 0;
#else
    Refill rf(seed, rwait);
    Dcache dc(seed, rwait, dwait);
    uint64_t pend = preload ? b.symbol("pass") + 64 : 0;
    t->at_done = 0; t->cl_done = 0; t->iv_done = 0; t->ul_done = 0; t->rt_all = 0;     // (S2.3's: M4_CPU only)
    t->miss_done = 0; t->icf_v = 0; t->rt_v = 0; t->tl_v = 0; t->da_done = 0;           // (S3.2: no Sv39 without M4_CPU)
    t->dm_take = 0; t->dm_soon = 0; t->dm_done = 0; t->dcw_v = 0; t->dtw_v = 0; t->dr_take = 0; t->dr_done = 0;
    t->pb_rdy = 0; t->pb_done = 0; t->rd_v = 0; t->v_rdy = 0; t->v_wpop = 0; t->rv_v = 0;    // (P2 V2: no vector loads and stores without M4_CPU)
#endif
#ifndef M4_CPU
    t->irq_m_soft = 0; t->irq_m_timer = 0; t->irq_m_ext = 0; t->irq_s_ext = 0; t->mtime = 0;
#endif
    t->sim_uc_line = b.symbol("tohost") >> 6;
    t->hart_haltreq = 0; t->hart_resethaltreq = 0; t->hart_resumereq = 0;
    t->reg_req = 0; t->reg_wr = 0; t->reg_regno = 0; t->reg_size64 = 0; t->reg_wdata = 0;
#ifdef M4_CPU
    t->bm_req = 0; t->bm_wr = 0; t->bm_addr = 0; t->bm_size = 0; t->bm_wdata = 0;
    std::unique_ptr<DbgModel<Top>> dbg;
    if (g_dbg > 0) dbg.reset(new DbgModel<Top>(b, seed * 23 + 11 + std::hash<std::string>()(elf.substr(elf.find_last_of('/') + 1)), g_dbg, true, g_dbgf));
#else
    t->dbg_mem_wr = 0;
#endif
    t->clk = 0; t->rst_n = 1;
    t->eval();
    t->rst_n = 0; t->eval();            // the asynchronous resets' edge before any clock edge
    for (int i = 0; i < 4; i++) { t->clk = 1; t->eval(); t->clk = 0; t->eval(); }
#ifdef M4_CPU
    if (dbg) dbg->drive(t);
#endif
    t->rst_n = 1; t->eval();
    uint64_t by_n[4] = {0, 0, 0, 0}, cyc = 0, first = 0, insns = 0, restores = 0, trains = 0, tdrops = 0, xcap = 0, xmdu = 0, xkill = 0, xwait = 0, kvs = 0, dmiss = 0;
    uint64_t a_from = g_from.size() ? b.symbol(g_from) : 0, a_to = g_to.size() ? b.symbol(g_to) : 0;
    uint64_t t_from = 0, t_to = 0, i_from = 0, i_to = 0, lastc = 0;
    std::map<uint64_t, uint64_t> bypc;
    std::mt19937_64 irng(seed * 31 + 7);
    unsigned ilines = 0, ipulse[3] = {};
    uint64_t traps = 0, irqs = 0, bycause[64] = {};
    while (!b.done()) {
#ifdef M4_CPU
        uc.drive(t, b.mem());
        ax.drive(t, b.mem());
        if (uc.err.size()) { b.dbg_fail(uc.err); printf("%s: cycle %llu: %s\n", elf.c_str(), (unsigned long long)cyc, b.error().c_str()); delete t; return 1; }
        l2r += t->ev_l2_req; l2m += t->ev_l2_miss; l2e += t->ev_l2_evict; tlm += t->ev_tlb_miss; pts += t->ev_pt;
        if (ax.err.size()) { printf("%s: cycle %llu: the memory: %s\n", elf.c_str(), (unsigned long long)cyc, ax.err.c_str()); delete t; return 1; }
#else
        if (rf.st == 0 && t->miss_v && pend) rf.end = pend;     // (every miss: a page at a time)
        rf.drive(t, b.mem());
        dc.drive(t, b.mem());
#endif
#ifndef M4_CPU
        t->mtime = cyc;
#endif
        if (g_irq) {
            // a line goes up at random, down when its interrupt is taken (below), or just so
            // (in every other 4096 cycles only: more often than a handler takes, the program would not go on)
            // (one in four for 1 to 3 cycles: gone about when the ROB takes it)
            ilines &= ~ipulse[0]; ipulse[0] = ipulse[1]; ipulse[1] = ipulse[2]; ipulse[2] = 0;
            if (irng() % g_irq == 0 && (cyc >> 12 & 1)) {
                uint64_t x = irng();
                ilines |= 1u << (x & 3);
                if ((x >> 2 & 3) == 0) ipulse[(x >> 4) % 3] |= 1u << (x & 3);
            }
            if (irng() % (2 * g_irq) == 0) ilines &= ~(1u << (irng() % 4));
#ifdef M4_CPU
            t->sim_irq = ilines;
#else
            t->irq_m_soft = ilines & 1; t->irq_m_timer = ilines >> 1 & 1; t->irq_m_ext = ilines >> 2 & 1; t->irq_s_ext = ilines >> 3 & 1;
#endif
        }
#ifdef M4_CPU
        if (dbg) dbg->drive(t);
#endif
        t->clk = 1; t->eval();
#ifdef M4_CPU
        if (dbg) dbg->sample(t);
#endif
        // the trace after the edge
        TraceSlot s[TRACE_W];
        int n = 0;
        for (int k = 0; k < TRACE_W; k++) {
            if (!((t->tr_v >> k) & 1)) break;
            TraceSlot& x = s[n++];
            x.pc = w64(t->tr_pc, k);
            x.insn = t->tr_insn[k];
            x.trap = (t->tr_trap >> k) & 1;
            x.cause = w64(t->tr_cause, k);
            if (x.trap) {
                traps++;
                if (x.cause >> 63) { unsigned c = x.cause & 63; irqs++; ilines &= ~(c == 3 ? 1u : c == 7 ? 2u : c == 11 ? 4u : c == 9 ? 8u : 0u); }
                else bycause[x.cause & 63]++;
            }
            x.rd = ((t->tr_wr >> k) & 1) ? (int)((t->tr_rd >> (5 * k)) & 31) : -1;
            x.rd_fp = (t->tr_fp >> k) & 1;
            x.rd_val = w64(t->tr_val, k);
            if ((t->tr_st >> k) & 1) {
                x.st.v = true;
                x.st.addr = w64(t->tr_st_addr, k);
                x.st.data = w64(t->tr_st_data, k);
                x.st.size = 1 << ((t->tr_st_size >> (2 * k)) & 3);
            }
        }
        by_n[n]++;
        restores += t->tr_restore;
        trains   += t->tr_train;
        tdrops   += t->tr_tdrop;
        xcap     += t->tr_xcap;
        xmdu     += t->tr_xmdu;
        xkill    += t->tr_xkill;
        xwait    += t->tr_xwait;
        kvs      += t->tr_kv;
        dmiss    += t->tr_dmiss;
        cyc++;
        if (n && !insns) first = cyc;
        insns += n;
        for (int k = 0; k < n; k++) {
            if (s[k].pc == a_from && !t_from) { t_from = cyc; i_from = insns; bypc.clear(); }
            if (s[k].pc == a_to && t_from && !t_to) { t_to = cyc; i_to = insns; }
        }
        if (n && g_bypc.size() && !t_to) { bypc[s[0].pc] += cyc - lastc; lastc = cyc; }
#ifdef M4_CPU
        if (dbg) dbg->trace(s, n);
#endif
        b.commit(s, n);
        if (t->tr_vv) { vsn = t->tr_vn; memcpy(vsv.data(), t->tr_vrf.data(), 1024); if (vsn < vcn) b.dbg_fail("a vector state older than the trace"); vcheck(); }
        b.tick();
        if (g_progress && cyc % g_progress == 0) {
            printf("\n@@ %llu cycles, %llu instructions, IPC %.3f; traps %llu, of them interrupts %llu; pc %llx\n", (unsigned long long)cyc,
                   (unsigned long long)insns, (double)insns / (double)cyc, (unsigned long long)traps, (unsigned long long)irqs, (unsigned long long)(n ? s[n - 1].pc : 0));
            fflush(stdout);
        }
        t->clk = 0; t->eval();
    }
#ifdef M4_CPU
    if (b.passed() && (uc.bus.size() || uc.err.size())) { printf("%s: the device: %zu accesses more than committed %s\n", elf.c_str(), uc.bus.size(), uc.err.c_str()); delete t; return 1; }
#endif
    printf("%s\n", b.summary(elf.substr(elf.find_last_of('/') + 1)).c_str());
    if (v)
    {
#define U (unsigned long long)
        if (traps) printf("    traps %llu, of them interrupts %llu; by cause", U traps, U irqs);
        if (traps) { for (int c = 0; c < 64; c++) if (bycause[c]) printf(" %d:%llu", c, U bycause[c]); printf("\n"); }
        printf("    cycles with 0 / 1 / 2 / 3 commits: %llu / %llu / %llu / %llu;", U by_n[0], U by_n[1], U by_n[2], U by_n[3]);
#ifndef M4_CPU
        printf(" ITLB refills %llu, I$ refills %llu;", U rf.n_tlb, U rf.n_ic);
#endif
        if (vcn) printf(" vector instructions %llu, their registers compared %llu times;", U vcn, U vcmps);
        printf(" from the first commit: %llu cycles, IPC %.3f; restores %llu, trainings %llu, not trained %llu;"
               " x0 %llu (M4_MDU %llu), x0 killed %llu, M4_MDU's write held %llu; take-backs %llu, misses %llu,",
               U(cyc - first + 1), (double)insns / (double)(cyc - first + 1), U restores, U trains, U tdrops,
               U xcap, U xmdu, U xkill, U xwait, U kvs, U dmiss);
#ifdef M4_CPU
        if (tlm) printf(" L2 TLB misses %llu, entries of the tables read %llu;", U tlm, U pts);
        printf(" L2 requests %llu, misses %llu, dirty victims %llu; memory reads %llu, writes %llu; device reads %llu, writes %llu\n", U l2r, U l2m, U l2e, U ax.n_rd, U ax.n_wr, U uc.n_rd, U uc.n_wr);
#else
        printf(" D$ refills %llu (%llu there already), stores drained %llu (%llu into the D$)\n", U dc.n_ref, U dc.n_hit, U dc.n_dr, U dc.n_drh);
#endif
#undef U
    }
#ifdef M4_CPU
    if (dbg && v) printf("    debugger: %ld halts, %ld steps, %ld register accesses, %ld memory accesses, %ld EBREAKs, %ld triggers, %ld reset halts\n",
                         dbg->sessions, dbg->steps, dbg->regs, dbg->mems, dbg->ebreaks, dbg->trigs, dbg->resets);
#endif
    if (t_to) {
        printf("    from %s to %s: %llu cycles, %llu instructions, IPC %.3f", g_from.c_str(), g_to.c_str(),
               (unsigned long long)(t_to - t_from), (unsigned long long)(i_to - i_from), (double)(i_to - i_from) / (double)(t_to - t_from));
        if (g_iter) printf("; CoreMark/MHz %.3f (%d iterations)", g_iter * 1e6 / (double)(t_to - t_from), g_iter);
        printf("\n");
    }
    if (g_bypc.size()) {
        FILE* f = fopen(g_bypc.c_str(), "w");
        for (auto& x : bypc) fprintf(f, "%llx %llu\n", (unsigned long long)x.first, (unsigned long long)x.second);
        fclose(f);
    }
    t->final();
    delete t;
    return b.passed() ? 0 : 1;
}

int main(int argc, char** argv)
{
    g_argc = argc; g_argv = argv;
    uint64_t seed = 1, max = 4000000, hang = 4000;
    std::string exit_sym;
    int rwait = 8, dwait = 2, mwait = 40;
    bool preload = false;
    bool v = false;
    std::vector<std::string> elfs;
    for (int i = 1; i < argc; i++) {
        std::string a = argv[i];
        if (a == "-seed" && i + 1 < argc) seed = strtoull(argv[++i], nullptr, 0);
        else if (a == "-exit" && i + 1 < argc) exit_sym = argv[++i];
        else if (a == "-max" && i + 1 < argc) max = strtoull(argv[++i], nullptr, 0);
        else if (a == "-hang" && i + 1 < argc) hang = strtoull(argv[++i], nullptr, 0);
        else if (a == "-rwait" && i + 1 < argc) rwait = atoi(argv[++i]);
        else if (a == "-dwait" && i + 1 < argc) dwait = atoi(argv[++i]);
        else if (a == "-mwait" && i + 1 < argc) mwait = atoi(argv[++i]);
        else if (a == "-from" && i + 1 < argc) g_from = argv[++i];
        else if (a == "-to" && i + 1 < argc) g_to = argv[++i];
        else if (a == "-bypc" && i + 1 < argc) g_bypc = argv[++i];
        else if (a == "-iter" && i + 1 < argc) g_iter = atoi(argv[++i]);
        else if (a == "-irq" && i + 1 < argc) g_irq = atoi(argv[++i]);
        else if (a == "-dbg" && i + 1 < argc) g_dbg = atol(argv[++i]);
        else if (a == "-dbgf" && i + 1 < argc) g_dbgf = atoi(argv[++i]);
        else if (a == "-preload") preload = true;
        else if (a == "-console") g_console = true;
        else if (a == "-nols") g_nols = true;
        else if (a == "-progress" && i + 1 < argc) g_progress = strtoull(argv[++i], nullptr, 0);
        else if (a == "-v") v = true;
        else if (a.size() && a[0] == '+') continue;       // (Verilator's)
        else elfs.push_back(a);
    }
    int fails = 0;
    for (auto& e : elfs) {
        try { fails += run(e, exit_sym, seed, max, hang, rwait, dwait, mwait, preload, v); }
        catch (std::exception& ex) { printf("%s: ERROR %s\n", e.c_str(), ex.what()); fails++; }
    }
    printf("tb_core: %zu programs, %d failures: %s\n", elfs.size(), fails, fails ? "FAIL" : "PASS");
    return fails;
}
