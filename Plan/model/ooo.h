//---------------------------------------------------------------------------
// ooo.h : the 2-wide out-of-order core of mmRISC-3 (hypothesis of
// STRATEGY.md 4 and ISSUES.md 3), trace-driven on the correct path
//
// Stages (cycles are parameters, defaults in OooCfg):
//
//   F0  next fetch address: uBTB (next-line predictor, no bubble)
//   F1  I$ read, TAGE / BTB read           } fe_depth: F0 -> decode
//   F2  I$ data; TAGE / BTB / RAS answer: if it differs from the uBTB,
//       the fetch is corrected (F0 again at F0 + override_at)
//   F3  predecode, alignment into the fetch buffer (fb instructions)
//   D   decode, fusion (dec_w instructions a cycle)    } dec_depth:
//   R   rename                                          } decode -> dispatch
//   DS  dispatch into the ROB, the issue queue, LQ / SQ (w µops a cycle)
//   IS  select (oldest first) when the operands will be ready; a
//       dependent issues lat cycles after its producer (ALU 1: back to back)
//   RR / EX   iss_to_ex: issue -> end of EX, where a branch is resolved;
//       a misprediction puts the target in F0 redirect cycles later
//   commit: in order, w µops a cycle, the cycle after completion
//
// A fetch block is fetch_bytes, aligned; it ends at a taken transfer, and an
// instruction across two blocks is decoded with the second. Fused pairs
// (fusion level, as ../trace/analyze.py) take one slot of dispatch, issue,
// the ROB and commit, and one port; each half completes with the latency of
// its own class from the issue of the pair (ALU + ALU: `chain`).
// Loads: conservative memory dependence (no load before the addresses of
// all older stores are known) or perfect; store-to-load forwarding from the
// store queue, or waiting for the store to be written.
// Caches always hit (as calibrated in inorder.h); no wrong path is run.
//---------------------------------------------------------------------------
#pragma once
#include <algorithm>
#include <array>
#include <map>
#include <cstdlib>
#include <cstdio>
#include <deque>
#include <queue>
#include <unordered_map>
#include <list>
#include "model.h"
#include "tage.h"

struct OooCfg {
    int w = 2, dec_w = 4, fetch_bytes = 16, fb = 16;
    int fe_depth = 3, dec_depth = 2, iss_to_ex = 2, redirect = 1, override_at = 2;
    int taken_gap = 1;     // F0 to the next F0 on a taken branch the uBTB gets right (1: no bubble)
    int rob = 64, iq = 24, lq = 16, sq = 16, ckpt = 0;
    int alu = 2, lsu = 1, mul = 1;
    int br_p = 0;               // ALU ports that take branches and jalrs (0: all of them; -1: ALU 0 only, with p0_ops; -2: and jal, auipc)
    int issue_w = 3;            // µops issued a cycle over all ports (0: no limit)
    bool mul_shared = true;     // MUL / DIV issue through an ALU port
    int lat_alu = 1, lat_load = 2, lat_mul = 2, lat_div = 20, lat_fp = 4;
    int mdu_busy = 0;       // >0: one MDU, not pipelined (mmRISC-2's CORE_MDU): a multiply holds it this many cycles, a divide lat_div; a divide no longer holds ALU0
    int ubtb = 64;
    int ub_sets = 1;       // uBTB: sets, indexed by the fetch block's address
    bool ub_rr = false;    // uBTB: replaced round robin (false: LRU)
    std::string pred = "S";     // perfect, gshare, S, M, L (TAGE)
    int upd = 0;                // TAGE update: 0 at the prediction (trace-driven), 1 at the branch's commit
    int upd_lag = 1;            // upd=1: cycles after the commit (the FTQ pop's write, read by the next F0)
    bool stale = true;          // upd=1: the update from the entries as read at the prediction (OOO_TAGE)
    int fusion = 0;             // 0 none, 1 conservative, 2 + ALU + branch, 3 + ALU + ALU
    int chain = 1;
    bool fuse_1w = false;       // fuse only pairs that write at most one register
    bool fuse_2src = false;     // fuse only pairs that read at most two registers
    int fuse_kinds = 0x7f;      // the kinds allowed (fusion_level's kind bits; B5 brings them up one by one)
    bool ck1 = false;           // at most one checkpoint taken a cycle (Plan/OOC.md 10)
    bool ck_jal = true;         // a jal takes a checkpoint too (it cannot mispredict in the back end)
    bool mem_cons = true, fwd = true;
    bool st_data_issue = false;
    int ld_rp = 0;              // a load that fails in M2 replays at its commit: 1 its store's data is late, 2 an offset alias, 3 both
    int sd_lag = 0;             // the cycles a store's data takes into the SQ after a dependent could have issued
    int dec_block = 0;          // decode takes this many blocks a cycle: 1: a block's first instruction starts a new group
    int hole_bank = 0;          // OOO_SDISP as a stage before: a group's queues and banks stay with it through a stall
    int cmp_lag = 0;            // cycles from a result to its done bit in the ROB (a register in between)
    int ck_max = 0;             // at most this many checkpoints taken a cycle
    int st_bytes = 0;           // a load meets a store only if their bytes overlap (Rec.msz; OOO_LSU3's masks), not by the 8-byte word
    int sa_lag = 0;             // mem_cons: a load issues this many cycles after the older stores' issue at the earliest (OOO_LSU3: 1)
    int ck_stop = 0;            // ck_max stops the cycle: no µop after its last checkpoint goes in it (OOO_CTRL's r_go)
    int ck_rr = 0;              // checkpoints taken in turn (OOO_RENAME2's ck_next): one waits for its own to be free, not any
    int grp = 0;                // OOO_FRONT's group register: a group (up to dec_w µops of up to dec_block blocks, those in the
                                // fetch buffer when it is formed) renames alone; what is left of it goes alone, the next group after
    int p0_ops = 0;             // unified queue: MUL, DIV and system µops only on one ALU port, one a cycle; DIV keeps only the MDU (OOO_IQ2); 2: and jalr (OOO_EXU2)
    int p0_opx = 0;             // ... and the ALU µops of these classes (Rec.opx), in their usual latency
    int st_lsu0 = 0;            // unified queue: one store a cycle, on the first LSU port
    int regs = 0;               // physical registers (0: no limit): a µop that writes waits for one; freed when the next writer of its register commits
    int iq_bank = 0;            // unified queue: iq entries in this many banks of LUT RAM: a cycle's µops go to different banks
    // mmRISC-4's RTL (P1 S2.4), to find what costs it against the proposal:
    int fw_x = 0;               // a forwarded load's result so many cycles later
    int drdy = 0;               // a µop is selected so many cycles later than the one after its dispatch
    int slotq = 0;              // an ALU µop goes to the queue of its slot (its place in the dispatch cycle's group)
    int need2 = 0;              // a group is dispatched only when every queue has 2 free entries
    int hold_a = 0, hold_l = 0; // an entry stays so many cycles after its issue: an ALU µop's or a store's, a load's
    int x0_slot = 0;            // a multiply's result takes ALU 0's write: queue 0 issues nothing in one later cycle
    int ck_end = 0;             // a checkpoint ends its group: the next µop is renamed a cycle later
    int sd_q = -1;              // sd_alu 2: all in this queue (the SQ's data has one write)
    int sd_ord = 0;             // a store's data is read in order, one a cycle, oldest first
    int rp_stall = 3;           // from a store's commit to its leaving the SQ
    int ld_wt = 0;              // a wait table of this many bits, by the load's pc: a load that replayed waits for the data of all older stores
    long ld_wt_clr = 0;         // ... cleared every so many cycles
    int wt_lag = -2;            // ... such a load issues at the earliest st_data_known + sd_lag + wt_lag (a register bit as sw: 0)
    int sd_alu = 0;             // a store's data takes an issue slot of an ALU queue when it is ready; 2: and a dispatch slot and an entry of that queue
    int lsu_cmt = 0;
    int ld_cmt = 0, br_cmt = 0;  // loads only / branches and jalrs: completion so many cycles later
    int mul_wb = 0;             // a multiply on ALU0 takes a write slot a cycle after its issue: 1 ALU0's (OOO_IQ blk0), 2 ALU1's            // cycles more before a load's or a store's commit (OOO_LSU: its completion through a register) // a store issues with its data too (one µop, as OOO_LSU): its address is known then
    int keep_spec = 0;          // a µop issued on an open load keeps its issue-queue entry until the load
                                // is decided, keep_spec cycles after its issue (OOO_IQ: 4, Plan/OOC.md 15)
    int iqd = 0;                // >0: distributed schedulers: iqd ALU queues of iq entries each, a µop bound at
                                // dispatch to the emptiest one and issued only on its port; loads and stores in
                                // their own queue of iql entries (queue 0 alone takes MUL / DIV and system µops)
    int iql = 12;
    int qw = 0, qwl = 0;        // iqd: µops written a cycle into an ALU queue, into the memory queue (0: no limit)
    bool hold = false;          // iqd: a µop of latency > 1 keeps its entry until its dependents wake (dependency matrix)
    int steer = 0;              // iqd: 0 the emptiest ALU queue, 1 round robin (the next with room), 2 by last cycle's order, 3 OOO_SDISP
    int free_lag = 0, rk_lag = 1;   // iqd, steer 3: cycles until a freed entry can be chosen; age of the queues' order
    int cplx2 = 0;              // ALU µops of these classes take 2 cycles (mask of 1 << sub: 2 shift, 4 Zba, 8 Zbb,
                                // 16 Zbs, 32 Zicond; mktrace.py)
    int slow2 = 0;              // ALU µops of these classes (Rec.opx) take 2 cycles
    int slow_lat = 0;           // ... or this many, if not 0
    bool q0_slow = false;       // iqd: ... and only in queue 0
    bool q0_jalr = false;       // iqd: jalr only in queue 0
    int xclu = 0;               // iqd: a result of an ALU queue reaches a µop of another ALU queue so many cycles
                                // later than its own (clustered bypass: EX takes only its own port's r_ex)
    int xclu_mem = 0;           // iqd: an ALU result reaches a µop of the memory queue so many cycles later
                                // (its EX mux takes no ALU r_ex)
    int alu_split = 0;          // the 2 ALU ports (with alu = 2, mul_shared; Doc/UARCH.md 6.11):
                                //   0 pooled (either takes any ALU µop, MUL / DIV too)
                                //   1 ALU0 / ALU1 apart, MUL / DIV and system on ALU0 only (the RTL)
                                //   2 as 1, and the complex ALU operations on ALU0 only (L7: shifts,
                                //     Zba, Zbb, Zbs, Zicond); a simple µop takes ALU1 first
                                //   3 as 2, a simple µop takes ALU0 first
};

struct OooResult {
    long insns = 0, uops = 0, cycles = 0;
    long m_br = 0, m_jal = 0, m_jalr = 0, overrides = 0, ubtb_taken_hits = 0, taken = 0;
    long rp_data = 0, rp_alias = 0;
    long st_fe_misp = 0, st_fe_ovr = 0, st_fe_other = 0, st_rob = 0, st_iq = 0, st_lsq = 0, st_ckpt = 0, st_grp = 0;
    long fused = 0;
};

// fusion of two adjacent instructions (the rules of fusion_kind in analyze.py);
// returns 0 or the level that allows the pair; kind (if given) one bit:
// 1 lui + addi, 2 auipc + x, 4 slli + srli, 8 ALU + load, 16 load + load,
// 32 store + store, 64 ALU + branch, 128 ALU + ALU
inline int fusion_level(const Rec& a, const Rec& b, int* kind = nullptr)
{
    int k = 0, lv = 0;
    uint8_t d = a.dst;
    bool a_alu = a.cls == C_ALU, b_alu = b.cls == C_ALU;
    if (b.pc != a.pc + a.size) ;
    else if (a.op == OP_LUI && b.op == OP_ADDI && reads(b, d)) { k = 1; lv = 1; }
    else if (a.op == OP_AUIPC && d != NOREG && reads(b, d)) { k = 2; lv = 1; }
    else if (a.op == OP_SLLI && b.op == OP_SRLI && d != NOREG && reads(b, d)) { k = 4; lv = 1; }
    else if (b.cls == C_LOAD && d != NOREG && b.base == d && a_alu) { k = 8; lv = 1; }
    else if (a.cls == C_LOAD && b.cls == C_LOAD && a.base != NOREG && a.base == b.base && a.dst != a.base &&
             a.mem && b.mem && (a.mem > b.mem ? a.mem - b.mem : b.mem - a.mem) <= 8) { k = 16; lv = 1; }
    else if (a.cls == C_STORE && b.cls == C_STORE && a.base != NOREG && a.base == b.base &&
             a.mem && b.mem && (a.mem > b.mem ? a.mem - b.mem : b.mem - a.mem) <= 8) { k = 32; lv = 1; }
    else if (a_alu && b.cls == C_BR && d != NOREG && reads(b, d)) { k = 64; lv = 2; }
    else if (a_alu && b_alu && d != NOREG && reads(b, d)) { k = 128; lv = 3; }
    if (kind) *kind = k;
    return lv;
}

// next-line predictor: fully associative, LRU, per control transfer
struct Ubtb {
    struct E { uint64_t pc = 0; bool v = false; uint64_t target = 0; uint8_t cnt = 0; long used = 0; };
    int cap, sets, ways, block;
    bool rr;
    long now = 0;
    std::vector<std::vector<E>> s;
    std::vector<int> ptr;
    // cap entries in sets of cap / sets, indexed by the block's address: all the
    // transfers of a block share a set. rr: replaced round robin, as OOO_UBTB
    Ubtb(int n, int nsets, bool round_robin, int fetch_block)
        : cap(n), sets(nsets), ways(n ? n / nsets : 0), block(fetch_block), rr(round_robin)
    {
        if (cap) { s.assign(sets, std::vector<E>(ways)); ptr.assign(sets, 0); }
    }
    E* find(uint64_t pc, std::vector<E>** set, int* si)
    {
        *si = (int)((pc / block) % sets);
        *set = &s[*si];
        for (E& e : **set) if (e.v && e.pc == pc) return &e;
        return nullptr;
    }
    // predicted taken and target (returns use the RAS top, given)
    bool predict(const Rec& r, uint64_t ras_top, uint64_t& tgt)
    {
        if (cap == 0) return false;
        std::vector<E>* set; int si;
        E* e = find(r.pc, &set, &si);
        if (!e) return false;
        if (r.cls == C_BR && e->cnt < 2) return false;
        tgt = (r.flags & F_RET) ? ras_top : e->target;
        return true;
    }
    void update(const Rec& r, bool taken, uint64_t next)
    {
        if (cap == 0) return;
        now++;
        std::vector<E>* set; int si;
        E* e = find(r.pc, &set, &si);
        if (!e) {
            if (!taken) return;
            int w = 0;
            if (rr) { w = ptr[si]; ptr[si] = (ptr[si] + 1) % ways; }
            else for (int i = 0; i < ways; i++) {
                if (!(*set)[i].v) { w = i; break; }
                if ((*set)[i].used < (*set)[w].used) w = i;
            }
            (*set)[w] = E{r.pc, true, next, 2, now};
            return;
        }
        if (taken) { e->target = next; if (e->cnt < 3) e->cnt++; } else if (e->cnt > 0) e->cnt--;
        e->used = now;
    }
};

inline OooResult run_ooo(const std::vector<Rec>& t, const OooCfg& c)
{
    OooResult res;
    size_t n = t.size();
    // fused pairs: second[i] = instruction i is the second half of a pair
    std::vector<char> second(n, 0);
    if (c.fusion) {
        for (size_t i = 0; i + 1 < n;) {
            int kd = 0;
            int lv = fusion_level(t[i], t[i + 1], &kd);
            if (!(kd & c.fuse_kinds) && kd != 128) lv = 0;
            if (lv && c.fuse_1w && t[i].dst != NOREG && t[i + 1].dst != NOREG && t[i].dst != t[i + 1].dst) lv = 0;
            if (lv && c.fuse_2src) {     // the registers the pair reads from outside
                uint8_t seen[6]; int ns = 0;
                for (int k = 0; k < 2; k++)
                    for (int s2 = 0; s2 < 3; s2++) {
                        uint8_t r = t[i + k].src[s2];
                        if (r == NOREG || (k == 1 && r == t[i].dst)) continue;
                        bool dup = false;
                        for (int q = 0; q < ns; q++) dup |= seen[q] == r;
                        if (!dup) seen[ns++] = r;
                    }
                if (ns > 2) lv = 0;
            }
            if (lv && lv <= c.fusion) { second[i + 1] = 1; i += 2; res.fused++; } else i++;
        }
    }
    // predictors
    Tage tage = Tage::make(c.pred == "perfect" || c.pred == "gshare" ? "S" : c.pred.c_str());
    struct TUpd { long when; Tage::Pred p; bool tk; };
    std::deque<TUpd> tq;                        // upd=1: the updates not made yet (commit order)
    std::vector<uint8_t> pht(8192, 2);
    unsigned ghist = 0;
    Ubtb ub(c.ubtb, c.ub_sets, c.ub_rr, c.fetch_bytes);
    std::unordered_map<uint64_t, uint64_t> btb;  // pc -> last target (large; cold misses only)
    std::vector<uint64_t> ras(16);
    int ras_n = 0;
    bool perfect = c.pred == "perfect";

    std::vector<long> disp_i(n, 0);             // dispatch cycle per instruction (fetch back-pressure)
    std::vector<long> dec(n, 0);
    std::vector<long> ds, cm;                   // per µop: dispatch, commit
    ds.reserve(n); cm.reserve(n);
    std::vector<long> ld_cm, st_cm;             // commit cycles of loads / stores, in order
    std::vector<long> wr_cm;                    // ... of the µops that take a register
    long dg_c = -1; int dg_n = 0;               // dec_block: the decode cycle, its blocks so far
    std::vector<uint8_t> bstart(n, 0);          // grp: the instruction starts a block
    std::vector<long> ckr(c.ckpt > 0 ? c.ckpt : 1, -1); long ck_cnt = 0;   // ck_rr: each id's free cycle, the count taken
    long g_t = -1, g_p = -1; int g_n = 0, g_b = 0;  // grp: the group's forming cycle (in dispatch's time), the last dispatch of the
                                                // group before, the group's µops, its blocks
    std::priority_queue<long, std::vector<long>, std::greater<long>> iqh, ckh;
    std::unordered_map<int, long> ready;        // register -> cycle a dependent may issue
    std::unordered_map<int, int> prodq;         // xclu: register -> the ALU queue of its producer (-1: none)
    std::unordered_map<int, long> spec;         // register -> cycle its open loads are decided (keep_spec)
    std::unordered_map<long, int> use_alu, use_lsu, use_mul, use_all, use_a0, use_a1, use_mdu, use_p0, use_st, use_br;
    std::priority_queue<long, std::vector<long>, std::greater<long>> qb[8];   // iq_bank: the banks
    long sl_d = -1; int sl_n = 0;
    long bk_d = -1; int bk_m = 0;                   // ... those taken in that dispatch cycle
    std::priority_queue<long, std::vector<long>, std::greater<long>> qh[9];   // iqd: the queues
    long q_wr_c[9] = {-1,-1,-1,-1,-1,-1,-1,-1,-1}; int q_wr_n[9] = {}; int rr_q = 0;
    long rk_c = -1; int rk[9] = {}, rk_n = 0;
    bool bank_c[9] = {};
    std::vector<std::pair<long, long>> q_life[9];   // steer=2: (dispatch, free) of the recent µops of a queue
    std::unordered_map<long, int> useq[8];
    struct StInfo { long data_ready, commit; };
    std::unordered_map<uint64_t, StInfo> st_word;   // latest store per 8-byte word
    std::unordered_map<uint64_t, std::array<StInfo, 8>> st_byte;   // st_bytes: latest store per byte (commit -1: none)
    auto bmask = [](const Rec& r) -> unsigned { int n = r.msz ? r.msz : 8; return ((1u << n) - 1) << (r.mem & 7) & 0xff; };
    // the latest older store whose bytes meet the load's: by word, or by byte
    auto st_find = [&](const Rec& r, StInfo& out) -> bool {
        if (!c.st_bytes) { auto it = st_word.find(r.mem >> 3); if (it == st_word.end()) return false; out = it->second; return true; }
        auto it = st_byte.find(r.mem >> 3); if (it == st_byte.end()) return false;
        unsigned m = bmask(r); bool f = false;
        for (int b = 0; b < 8; b++) if (m >> b & 1 && it->second[b].commit >= 0 && (!f || it->second[b].commit > out.commit)) { out = it->second[b]; f = true; }
        return f;
    };
    long st_addr_known = 0;
    struct StOff { uint64_t mem; long commit; };
    std::unordered_map<int, StOff> st_off;          // latest store per offset in a page, by 8-byte word
    long rp_at = -1;                                // this µop's load replays
    long ready_sd = 0, sd_last = 0;
    std::vector<long> ds2;                          // sd_alu 2: dispatch slots
    long st_data_known = 0;                         // all stores so far have their data
    std::vector<uint8_t> wt(c.ld_wt > 0 ? c.ld_wt : 1, 0);
    long wt_next = c.ld_wt_clr;

    long blk_f0 = 0; uint64_t blk_region = ~0ull;
    bool new_blk = true; long next_f0 = 0;
    int blk_cause = 0, next_cause = 0;          // 0 other, 1 misprediction, 2 override
    long first_ds = -1;
    bool steer_stall = false; int rk_keep[9] = {};
    int ck_n = 0;               // how many in that cycle
    long last_ck = -1;          // the dispatch cycle of the last µop that took a checkpoint

    auto bp = [&](size_t i) -> long {           // fetch back-pressure from the fetch buffer
        return i >= (size_t)c.fb ? disp_i[i - c.fb] - (c.fe_depth + c.dec_depth) : 0;
    };

    for (size_t i = 0; i < n;) {
        bool pair = i + 1 < n && second[i + 1];
        size_t last = pair ? i + 1 : i;
        // ---- fetch and decode of the instructions of this µop
        for (size_t k = i; k <= last; k++) {
            const Rec& r = t[k];
            uint64_t r0 = r.pc / c.fetch_bytes, r1 = (r.pc + r.size - 1) / c.fetch_bytes;
            bool nb = false;                    // dec_block: this instruction is the first of a block
            if (new_blk) {
                blk_region = r0; blk_f0 = std::max(next_f0, bp(k)); blk_cause = next_cause; new_blk = false; nb = true;
            } else if (r0 != blk_region) {
                blk_region = r0; blk_f0 = std::max(blk_f0 + 1, bp(k)); blk_cause = 0; nb = true;
            }
            bool cross = r1 != blk_region;
            if (cross) { blk_region = r1; blk_f0 = std::max(blk_f0 + 1, bp(k)); blk_cause = 0; }
            long avail = blk_f0 + c.fe_depth;
            long d = avail;
            if (k > 0) {
                d = std::max(d, dec[k - 1]);
                if (c.dec_block == 1 && (nb || cross)) d = std::max(d, dec[k - 1] + 1);  // (one that crosses is the next block's first)
                if (k >= (size_t)c.dec_w) d = std::max(d, dec[k - c.dec_w] + 1);
            }
            if (c.dec_block >= 2) {             // OOO_FBUF3: a third block waits for the next cycle
                if (d != dg_c) { dg_c = d; dg_n = 1; }
                else if (nb || cross) {
                    if (dg_n >= c.dec_block) { d++; dg_c = d; dg_n = 1; }
                    else dg_n++;
                }
            }
            dec[k] = d;
            bstart[k] = nb || cross;
        }
        // ---- dispatch
        size_t u = ds.size();
        long base = u ? ds[u - 1] : 0;
        if (u >= (size_t)c.w) base = std::max(base, ds[u - c.w] + 1);
        if (c.sd_alu >= 2 && ds2.size() >= (size_t)c.w) base = std::max(base, ds2[ds2.size() - c.w] + 1);
        long d = base;
        long fe = dec[last] + c.dec_depth;
        if (fe > d) {
            long s = fe - d;
            if (blk_cause == 1) res.st_fe_misp += s; else if (blk_cause == 2) res.st_fe_ovr += s; else res.st_fe_other += s;
            d = fe;
        }
        if (c.grp) {
            int nbk = 0;
            for (size_t k = i; k <= last; k++) nbk += bstart[k];
            if (g_n > 0 && g_n < c.dec_w && fe <= g_t && g_b + nbk <= std::max(c.dec_block, 1)) { g_n++; g_b += nbk; }
            else {
                // (formed into R as the group two before leaves G, 2 stages before renaming; renames after the one before)
                long p1 = u ? ds[u - 1] : -1;
                g_t = std::max(fe, g_p + 2); g_p = p1; g_n = 1; g_b = 1;
                if (p1 + 1 > d) { res.st_grp += p1 + 1 - d; d = p1 + 1; }
            }
        }
        if (u >= (size_t)c.rob && cm[u - c.rob] + 1 > d) { res.st_rob += cm[u - c.rob] + 1 - d; d = cm[u - c.rob] + 1; }
        int bq = 0;                 // iqd: the queue this µop is bound to (iqd: the memory queue)
        if (c.iq_bank) {
        } else if (!c.iqd) {
        while (!iqh.empty() && iqh.top() < d) iqh.pop();
        if ((int)iqh.size() >= c.iq) {
            long need = iqh.top() + 1;
            res.st_iq += need - d; d = need;
            while (!iqh.empty() && iqh.top() < d) iqh.pop();
        }
        } else {
            const Rec& br = t[pair && t[last].cls != C_ALU ? last : i];
            bool memu = br.cls == C_LOAD || br.cls == C_STORE;
            bool q0   = br.cls == C_MUL || br.cls == C_DIV || br.cls == C_SYS || (c.q0_jalr && br.cls == C_JALR) ||
                        (c.q0_slow && br.cls == C_ALU && (c.slow2 & br.opx));
            auto expire = [&](int q) { while (!qh[q].empty() && qh[q].top() < d) qh[q].pop(); };
            auto cap = [&](int q) { return q == c.iqd ? c.iql : c.iq; };
            if (d != sl_d) { sl_d = d; sl_n = 0; }
            if (c.need2 && sl_n == 0)
                for (int q = 0; q <= c.iqd; q++) {
                    expire(q);
                    while ((int)qh[q].size() > cap(q) - 2) { long need = qh[q].top() + 1; res.st_iq += need - d; d = need; expire(q); }
                    if (d != sl_d) { sl_d = d; sl_n = 0; q = -1; }
                }
            for (;;) {
                if (d != sl_d) { sl_d = d; sl_n = 0; }
                if (c.slotq && !memu) {
                    int q = q0 ? 0 : sl_n;
                    expire(q);
                    if ((int)qh[q].size() < cap(q)) { bq = q; break; }
                    res.st_iq++; d++; continue;
                }
                int lo = memu ? c.iqd : 0, hi = memu ? c.iqd : q0 ? 0 : c.iqd - 1;
                int b = -1, bn = 1 << 30;
                int nq = hi - lo + 1;
                if (c.steer == 3) {
                    // OOO_SDISP: a queue is 2 banks of half its entries, one write a bank a cycle;
                    // the first µop into a queue takes bank A if it has room, else B; a second
                    // takes B after A. The queues' order is rk_lag cycles old, the group's
                    // any-ALU µops in turn. A µop that finds no room waits, and its younger ones.
                    if (rk_c != d) {
                        int cn[9];
                        for (int q = 0; q < c.iqd; q++) {
                            cn[q] = 0;
                            for (int h = 0; h < 2; h++)
                                for (auto& e : q_life[2 * q + h]) if (e.first <= d - c.rk_lag - 1 && e.second >= d - c.rk_lag) cn[q]++;
                            rk[q] = q;
                        }
                        std::stable_sort(rk, rk + c.iqd, [&](int x, int y) { return cn[x] < cn[y]; });
                        // (hole_bank: what is left of a group after a stall keeps the banks its older ones took, and its queues)
                        if (!(c.hole_bank && steer_stall)) {
                            rk_c = d; rk_n = 0;
                            for (int h = 0; h < 2 * (c.iqd + 1); h++) bank_c[h] = false;
                        } else {
                            rk_c = d;
                            for (int q = 0; q < c.iqd; q++) rk[q] = rk_keep[q];
                        }
                        steer_stall = false;
                    }
                    int q = memu ? c.iqd : q0 ? 0 : rk[rk_n % c.iqd];
                    int ha = 2 * q, hb = 2 * q + 1;
                    int bcap = (q == c.iqd ? c.iql : c.iq) / 2;
                    expire(ha); expire(hb);
                    int h = -1;
                    if (!bank_c[ha] && !bank_c[hb]) h = (int)qh[ha].size() < bcap ? ha : (int)qh[hb].size() < bcap ? hb : -1;
                    else if (bank_c[ha] && !bank_c[hb]) h = (int)qh[hb].size() < bcap ? hb : -1;
                    // (hole_bank: a queue's second by its rank alone: B, with A free too, wherever the first went)
                    if (c.hole_bank && h < 0 && bank_c[hb] != bank_c[ha] && (int)qh[ha].size() < bcap && (int)qh[hb].size() < bcap) h = hb;
                    if (h >= 0) {
                        bq = h; bank_c[h] = true;
                        if (!memu && !q0) rk_n++;
                        break;
                    }
                    // (a third into a queue starts a group of its own: OOO_RENAME2 does not take it with the others)
                    res.st_iq++; d++; steer_stall = !(bank_c[ha] && bank_c[hb]);
                    for (int q = 0; q < c.iqd; q++) rk_keep[q] = rk[q];
                    continue;
                }
                if (c.steer == 2 && !memu && !q0) {
                    // OOO_SCHED: the queues as full as they were in the last cycle, emptiest
                    // first; the group's µops in turn; a µop that finds no room waits
                    if (rk_c != d) {
                        int cn[9];
                        for (int q = 0; q < c.iqd; q++) {
                            cn[q] = 0;
                            for (auto& e : q_life[q]) if (e.first <= d - 2 && e.second >= d - 1) cn[q]++;
                            rk[q] = q;
                        }
                        std::stable_sort(rk, rk + c.iqd, [&](int x, int y) { return cn[x] < cn[y]; });
                        rk_c = d; rk_n = 0;
                    }
                    int q = rk[rk_n % c.iqd];
                    expire(q);
                    if ((int)qh[q].size() < cap(q) && !(c.qw && q_wr_c[q] == d && q_wr_n[q] >= c.qw)) {
                        bq = q; rk_n++;
                        if (q_wr_c[q] != d) { q_wr_c[q] = d; q_wr_n[q] = 0; }
                        q_wr_n[q]++;
                        break;
                    }
                    res.st_iq++; d++;
                    continue;
                }
                if (c.steer == 4 && !memu && !q0) {
                    // by dependence (xclu): the queue of the source produced last on an ALU
                    // queue, if it has room; else the emptiest
                    int pq = -1; long pr_t = -1;
                    for (size_t k = i; k <= last; k++)
                        for (int s2 = 0; s2 < 3; s2++) {
                            uint8_t r = t[k].src[s2];
                            if (r == NOREG) continue;
                            auto f = prodq.find(r); auto g = ready.find(r);
                            if (f == prodq.end() || f->second < 0 || g == ready.end()) continue;
                            if (g->second > pr_t) { pr_t = g->second; pq = f->second; }
                        }
                    if (pq >= 0 && pr_t + c.xclu > d) {
                        expire(pq);
                        if ((int)qh[pq].size() < cap(pq) && !(c.qw && q_wr_c[pq] == d && q_wr_n[pq] >= c.qw)) {
                            bq = pq;
                            if (q_wr_c[pq] != d) { q_wr_c[pq] = d; q_wr_n[pq] = 0; }
                            q_wr_n[pq]++;
                            break;
                        }
                    }
                }
                for (int k = 0; k < nq; k++) {
                    int q = lo + (c.steer == 1 ? (rr_q + k) % nq : k);
                    expire(q);
                    int nn = (int)qh[q].size();
                    int wlim = q == c.iqd ? c.qwl : c.qw;
                    if (wlim && q_wr_c[q] == d && q_wr_n[q] >= wlim) continue;
                    if (nn < cap(q) && nn < bn) { b = q; bn = nn; if (c.steer == 1) break; }
                }
                if (b >= 0) {
                    bq = b;
                    if (q_wr_c[b] != d) { q_wr_c[b] = d; q_wr_n[b] = 0; }
                    q_wr_n[b]++;
                    if (c.steer == 1 && !memu && !q0) rr_q = (b - lo + 1) % nq;
                    break;
                }
                long need = d + 1;
                bool full = true;
                for (int q = lo; q <= hi; q++) if ((int)qh[q].size() < cap(q)) full = false;
                if (full) { need = 1L << 60; for (int q = lo; q <= hi; q++) need = std::min(need, qh[q].top() + 1); }
                res.st_iq += need - d; d = need;
            }
        }
        sl_n++;
        int nld = 0, nst = 0;
        int nwr = 0;                // registers taken
        bool has_cti = false;     // the µop takes a checkpoint
        for (size_t k = i; k <= last; k++) {
            nld += t[k].cls == C_LOAD; nst += t[k].cls == C_STORE;
            nwr += t[k].dst != NOREG && t[k].dst != 0;
            has_cti |= is_cti(t[k]) && (c.ck_jal || t[k].cls != C_JAL);
        }
        for (int q = 0; q < nld; q++) {
            size_t j = ld_cm.size() + q;
            if (j >= (size_t)c.lq && ld_cm[j - c.lq] + 1 > d) { res.st_lsq += ld_cm[j - c.lq] + 1 - d; d = ld_cm[j - c.lq] + 1; }
        }
        for (int q = 0; q < nst; q++) {
            size_t j = st_cm.size() + q;
            if (j >= (size_t)c.sq && st_cm[j - c.sq] + 2 > d) { res.st_lsq += st_cm[j - c.sq] + 2 - d; d = st_cm[j - c.sq] + 2; }
        }
        if (c.regs) for (int q = 0; q < nwr; q++) {
            size_t j = wr_cm.size() + q, n = c.regs - 32;
            if (j >= n && wr_cm[j - n] + 1 > d) { res.st_rob += wr_cm[j - n] + 1 - d; d = wr_cm[j - n] + 1; }
        }
        if (has_cti && c.ck1 && last_ck >= d) { res.st_ckpt += last_ck + 1 - d; d = last_ck + 1; }
        if (c.ck_end && last_ck >= d) { res.st_ckpt += last_ck + 1 - d; d = last_ck + 1; }
        if ((has_cti || c.ck_stop) && c.ck_max && last_ck >= d && ck_n >= c.ck_max) { res.st_ckpt += last_ck + 1 - d; d = last_ck + 1; }
        if (has_cti && c.ckpt) {
            while (!ckh.empty() && ckh.top() < d) ckh.pop();
            if ((int)ckh.size() >= c.ckpt) {
                long need = ckh.top() + 1;
                res.st_ckpt += need - d; d = need;
                while (!ckh.empty() && ckh.top() < d) ckh.pop();
            }
            long& fr = ckr[ck_cnt % c.ckpt];
            if (c.ck_rr && fr >= d) { res.st_ckpt += fr + 1 - d; d = fr + 1; }
        }
        if (has_cti) { ck_n = last_ck == d ? ck_n + 1 : 1; last_ck = d; }
        int bk = 0;                 // iq_bank: the bank this µop goes to
        if (c.iq_bank) {
            for (;;) {
                if (bk_d != d) { bk_d = d; bk_m = 0; }
                for (bk = 0; bk < c.iq_bank; bk++) {
                    while (!qb[bk].empty() && qb[bk].top() < d) qb[bk].pop();
                    if (!(bk_m >> bk & 1) && (int)qb[bk].size() < c.iq / c.iq_bank) break;
                }
                if (bk < c.iq_bank) break;
                res.st_iq++; d++;
            }
            bk_m |= 1 << bk;
        }
        if (first_ds < 0) first_ds = d;
        ds.push_back(d);
        if (c.sd_alu >= 2) { ds2.push_back(d); if (nst && !c.st_data_issue) ds2.push_back(d); }
        for (size_t k = i; k <= last; k++) disp_i[k] = d;

        // ---- issue
        long is = d + 1 + c.drdy;
        for (size_t k = i; k <= last; k++)
            for (int s = 0; s < 3; s++) {
                uint8_t r = t[k].src[s];
                if (r == NOREG || (k == last && pair && r == t[i].dst)) continue;
                if (t[k].cls == C_STORE && r != t[k].base && !c.st_data_issue) continue;   // the data joins later
                auto it = ready.find(r);
                if (it != ready.end()) {
                    long rr = it->second;
                    if (c.xclu || c.xclu_mem) {
                        bool mem = t[k].cls == C_LOAD || t[k].cls == C_STORE;
                        auto pq = prodq.find(r);
                        if (pq != prodq.end() && pq->second >= 0) rr += mem ? c.xclu_mem : (pq->second != bq ? c.xclu : 0);
                    }
                    if (rr > is) is = rr;
                }
            }
        bool any_load = nld > 0;
        if (any_load && c.mem_cons && st_addr_known + c.sa_lag > is) is = st_addr_known + c.sa_lag;
        if (any_load && c.ld_wt) {
            if (c.ld_wt_clr && is >= wt_next) { std::fill(wt.begin(), wt.end(), 0); wt_next = is + c.ld_wt_clr; }
            for (size_t k = i; k <= last; k++)
                if (t[k].cls == C_LOAD && wt[(t[k].pc >> 1) % c.ld_wt] && st_data_known + c.sd_lag + c.wt_lag > is) is = st_data_known + c.sd_lag + c.wt_lag;
        }
        if (any_load && !c.fwd)
            for (size_t k = i; k <= last; k++)
                if (t[k].cls == C_LOAD) {
                    StInfo si;
                    if (st_find(t[k], si) && si.commit + 1 > is) is = si.commit + 1;
                }
        const Rec& pr = t[pair && t[last].cls != C_ALU ? last : i];
        int port = (pr.cls == C_LOAD || pr.cls == C_STORE) ? 1 : (pr.cls == C_MUL || pr.cls == C_DIV) ? (c.mul_shared ? 0 : 2) : 0;
        if (c.iqd && port != 1) {
            auto& uq = useq[c.steer == 3 ? bq / 2 : bq];   // one select a queue, banks or not
            while (uq[is] >= 1 || (c.issue_w && use_all[is] >= c.issue_w) ||
                   ((pr.cls == C_MUL || pr.cls == C_DIV) && c.mdu_busy && use_mdu[is])) is++;
            uq[is]++;
            if (c.x0_slot && pr.cls == C_MUL) uq[is + 2]++;
            use_all[is]++;
            if (c.mdu_busy && (pr.cls == C_MUL || pr.cls == C_DIV))
                for (int q = 0; q < (pr.cls == C_DIV ? c.lat_div : c.mdu_busy); q++) use_mdu[is + q] = 1;
            else if (pr.cls == C_DIV) for (int q = 1; q < c.lat_div; q++) uq[is + q] = 1;
        } else if (port == 0 && c.alu_split) {
            // two ALU ports apart: ALU0 takes everything, ALU1 only what it has
            bool p0only = pr.cls == C_MUL || pr.cls == C_DIV || pr.cls == C_SYS;
            if (c.alu_split >= 2)
                for (size_t k = i; k <= last; k++)
                    if (t[k].cls == C_ALU && t[k].sub != 0) p0only = true;   // shift, Zba, Zbb, Zbs, Zicond
            bool first1 = c.alu_split != 3;
            int which = -1;
            bool mdu = c.mdu_busy && (pr.cls == C_MUL || pr.cls == C_DIV);
            while (which < 0) {
                bool ok = !(c.issue_w && use_all[is] >= c.issue_w) && !(mdu && use_mdu[is]);
                bool f0 = ok && use_a0[is] < 1, f1 = ok && !p0only && use_a1[is] < 1;
                if (f1 && (first1 || !f0)) which = 1;
                else if (f0) which = 0;
                else is++;
            }
            (which ? use_a1 : use_a0)[is]++;
            if (c.mul_wb && pr.cls == C_MUL && !which) (c.mul_wb == 1 ? use_a0 : use_a1)[is + 1]++;   // its write slot
            use_all[is]++;
            if (mdu) for (int q = 0; q < (pr.cls == C_DIV ? c.lat_div : c.mdu_busy); q++) use_mdu[is + q] = 1;
            else if (pr.cls == C_DIV) for (int q = 1; q < c.lat_div; q++) use_a0[is + q] = 1;   // not pipelined
        } else {
            auto& use = port == 1 ? use_lsu : port == 2 ? use_mul : use_alu;
            int cap = port == 1 ? c.lsu : port == 2 ? c.mul : c.alu;
            bool p0 = c.p0_ops && (pr.cls == C_MUL || pr.cls == C_DIV || pr.cls == C_SYS || (c.p0_ops >= 2 && pr.cls == C_JALR) || (pr.cls == C_ALU && (c.p0_opx & pr.opx)) ||
                                   (c.br_p < 0 && pr.cls == C_BR) ||   // br_p -1: branches only on ALU 0 too; -2: and jal, auipc (the pc)
                                   (c.br_p < -1 && (pr.cls == C_JAL || pr.op == OP_AUIPC)));
            bool st0 = c.st_lsu0 && pr.cls == C_STORE;
            bool md = c.p0_ops && pr.cls == C_DIV;
            bool brl = c.br_p > 0 && (pr.cls == C_BR || pr.cls == C_JALR);   // br_p: branches and jalrs on so many ALU ports
            while (use[is] >= cap || (c.issue_w && use_all[is] >= c.issue_w) || (p0 && use_p0[is] >= 1) ||
                   (st0 && use_st[is] >= 1) || (md && use_mdu[is]) || (brl && use_br[is] >= c.br_p)) is++;
            use[is]++;
            if (brl) use_br[is]++;
            use_all[is]++;
            if (p0) use_p0[is]++;
            if (st0) use_st[is]++;
            if (c.p0_ops && c.mul_wb && pr.cls == C_MUL) use_alu[is + 1]++;   // its write slot: another port's
            if (md) for (int q = 0; q < c.lat_div; q++) use_mdu[is + q] = 1;
            else if (pr.cls == C_DIV) for (int q = 1; q < c.lat_div; q++) use[is + q] = cap;   // not pipelined
        }
        // the open loads it issues on: its entry stays until they are decided
        long sp = 0;
        if (c.keep_spec) {
            for (size_t k = i; k <= last; k++)
                for (int s = 0; s < 3; s++) {
                    uint8_t r = t[k].src[s];
                    if (r == NOREG || (k == last && pair && r == t[i].dst)) continue;
                    if (t[k].cls == C_STORE && r != t[k].base) continue;
                    auto it = spec.find(r);
                    if (it != spec.end() && it->second > is) sp = std::max(sp, it->second);
                }
            if (any_load) sp = std::max(sp, is + c.keep_spec);
        }
        if (c.iqd) {
            long fr = std::max(is, sp);
            if (c.hold) fr += pr.cls == C_LOAD ? c.lat_load - 1 : pr.cls == C_MUL ? c.lat_mul - 1 : 0;
            fr += c.free_lag;
            fr += pr.cls == C_LOAD ? c.hold_l : c.hold_a;
            qh[bq].push(fr);
            if (c.steer == 3 || (c.steer == 2 && bq < c.iqd)) {
                auto& l = q_life[bq];
                while (l.size() > 32) l.erase(l.begin());
                l.push_back({d, fr});
            }
        } else if (c.iq_bank) qb[bk].push(std::max(is, sp));
        else iqh.push(std::max(is, sp));

        // ---- results
        long done = is;
        for (size_t k = i; k <= last; k++) {
            const Rec& r = t[k];
            int lat = r.cls == C_LOAD ? c.lat_load : r.cls == C_MUL ? c.lat_mul : r.cls == C_DIV ? c.lat_div
                    : r.cls == C_FP ? c.lat_fp : (r.cls == C_ALU && (c.slow2 & r.opx) && c.slow_lat) ? c.slow_lat : (r.cls == C_ALU && ((c.cplx2 >> r.sub & 1) || (c.slow2 & r.opx))) ? c.lat_alu + 1 : c.lat_alu;
            if (pair && k == last && t[i].cls == C_ALU && r.cls == C_ALU) lat = c.chain;
            long rd = is + lat;
            if (r.cls == C_LOAD) {
                StInfo si; bool sf = st_find(r, si);
                if (c.fwd && sf && si.commit >= is) {
                    rd = std::max(rd, si.data_ready + 1);
                    rd = std::max(rd, is + lat + c.fw_x); res.rp_data += c.ld_rp ? 0 : 1;
                }
                if (c.ld_rp) {
                    if ((c.ld_rp & 1) && c.fwd && sf && si.commit >= is
                        && si.data_ready + 1 + c.sd_lag > is + lat) {
                        rd = std::max(rd, si.data_ready + 1 + c.sd_lag);
                        res.rp_data++; rp_at = 1;
                        if (c.ld_wt) wt[(r.pc >> 1) % c.ld_wt] = 1;
                    }
                    auto ia = st_off.find((int)((r.mem >> 3) & 0x1ff));
                    if ((c.ld_rp & 2) && ia != st_off.end() && (ia->second.mem >> 3) != (r.mem >> 3)
                        && ia->second.commit + c.rp_stall >= is + lat) {
                        rd = std::max(rd, ia->second.commit + c.rp_stall + lat);
                        res.rp_alias++; rp_at = 1;
                    }
                }
            }
            if (r.cls == C_STORE) {
                long dr = is;
                if (r.src[0] != NOREG && r.src[0] != r.base) { auto it = ready.find(r.src[0]); if (it != ready.end()) dr = std::max(dr, it->second); }
                if (c.sd_alu && !c.st_data_issue) {
                    dr = std::max(dr, d + 1);
                    if (!c.iqd) {
                        // unified queue: an ALU port's issue slot from when the data is ready (no queues to search)
                        for (;; dr++) {
                            if ((c.issue_w && use_all[dr] >= c.issue_w) || use_alu[dr] >= c.alu) continue;
                            use_alu[dr]++; use_all[dr]++; break;
                        }
                    } else if (c.sd_alu >= 2) {
                        // its own entry, in the queue next in turn with room, from a cycle after the store's if none has
                        int qs = -1, hs = -1;
                        for (long sd_d = d; qs < 0; sd_d++) {
                            for (int w = 0; w < c.iqd && qs < 0; w++) {
                                int q = c.sd_q >= 0 ? c.sd_q : rk[(rk_n + w) % c.iqd];
                                for (int h = 2 * q; h <= 2 * q + 1 && qs < 0; h++) {
                                    while (!qh[h].empty() && qh[h].top() < sd_d) qh[h].pop();
                                    if ((int)qh[h].size() < c.iq / 2 && (sd_d > d || !bank_c[h])) { qs = q; hs = h; }
                                }
                            }
                            if (qs >= 0) { dr = std::max(dr, sd_d + 1); if (sd_d == d) bank_c[hs] = true; }
                            else res.st_iq++;
                        }
                        if (c.sd_q < 0) rk_n++;
                        for (;; dr++) {
                            if (c.issue_w && use_all[dr] >= c.issue_w) continue;
                            if (useq[qs][dr] < 1) { useq[qs][dr]++; use_all[dr]++; break; }
                        }
                        qh[hs].push(dr + c.free_lag);
                    } else
                    for (;; dr++) {
                        if (c.issue_w && use_all[dr] >= c.issue_w) continue;
                        int qq = -1;
                        for (int q = 0; q < c.iqd; q++) if (useq[q][dr] < 1) { qq = q; break; }
                        if (qq >= 0) { useq[qq][dr]++; use_all[dr]++; break; }
                    }
                    ready_sd = dr;
                }
                if (c.sd_ord && !c.st_data_issue) { dr = std::max({dr, d + 1, sd_last + 1}); sd_last = dr; ready_sd = dr; }
                rd = std::max(rd, dr);
                st_addr_known = std::max(st_addr_known, is);
                st_data_known = std::max(st_data_known, dr);
            }
            if (r.dst != NOREG) { ready[r.dst] = rd; if (c.keep_spec) spec[r.dst] = sp;
                                  if (c.xclu || c.xclu_mem) prodq[r.dst] = (c.iqd && port != 1 && r.cls != C_LOAD) ? bq : -1; }
            done = std::max(done, rd + c.iss_to_ex - 1);
        }
        long cmt = done + 1 + c.cmp_lag;
        if (c.lsu_cmt) for (size_t k = i; k <= last; k++) if (t[k].cls == C_LOAD || t[k].cls == C_STORE) { cmt = done + 1 + c.lsu_cmt; break; }
        // ld_cmt / br_cmt: a load's, a branch's or jalr's done bit so many cycles later (the core's registers, Plan/OOC.md 29.25)
        for (size_t k = i; k <= last; k++) {
            if (c.ld_cmt && t[k].cls == C_LOAD) cmt = std::max(cmt, done + 1 + c.ld_cmt);
            if (c.br_cmt && (t[k].cls == C_BR || t[k].cls == C_JALR)) cmt = std::max(cmt, done + 1 + c.br_cmt);
        }
        if (u >= 1) cmt = std::max(cmt, cm[u - 1]);
        if (u >= (size_t)c.w) cmt = std::max(cmt, cm[u - c.w] + 1);
        cm.push_back(cmt);
        if (const char* tlf = getenv("OOO_TL")) {   // per µop: pc, dispatch, issue, done, commit (Plan/OOC.md 29.45)
            static FILE* f = fopen(tlf, "w");
            fprintf(f, "%llx %ld %ld %ld %ld\n", (unsigned long long)t[i].pc, d, is, done, cmt);
        }
        if (getenv("OOO_BYPC")) {               // cycles between commits, by the pc of the µop that ends them
            static std::map<uint64_t, long>* by = new std::map<uint64_t, long>;
            static long lastc = -1;
            if (lastc >= 0 && cmt > lastc) (*by)[t[i].pc] += cmt - lastc;
            if (cmt > lastc) lastc = cmt;
            if (i + 1 >= n || (pair && last + 1 >= n)) {
                FILE* f = fopen(getenv("OOO_BYPC"), "w");
                for (auto& x : *by) fprintf(f, "%llx %ld\n", (unsigned long long)x.first, x.second);
                fclose(f);
            }
        }
        for (size_t k = i; k <= last; k++) {
            if (t[k].cls == C_LOAD) ld_cm.push_back(cmt);
            if (t[k].dst != NOREG && t[k].dst != 0) wr_cm.push_back(cmt);
            if (t[k].cls == C_STORE) {
                st_cm.push_back(cmt);
                long dr = cmt;
                auto it = t[k].src[0] != NOREG ? ready.find(t[k].src[0]) : ready.end();
                dr = it != ready.end() ? it->second : is;
                if ((c.sd_alu || c.sd_ord) && !c.st_data_issue) dr = ready_sd;
                st_word[t[k].mem >> 3] = StInfo{dr, cmt};
                if (c.st_bytes) {
                    auto ins = st_byte.try_emplace(t[k].mem >> 3);
                    auto& w = ins.first->second;
                    if (ins.second) for (auto& e : w) e = StInfo{0, -1};
                    unsigned m = bmask(t[k]);
                    for (int b = 0; b < 8; b++) if (m >> b & 1) w[b] = StInfo{dr, cmt};
                }
                st_off[(int)((t[k].mem >> 3) & 0x1ff)] = StOff{t[k].mem, cmt};
            }
        }

        // ---- control transfers: prediction, override, misprediction
        for (size_t k = i; k <= last; k++) {
            const Rec& r = t[k];
            if (!is_cti(r)) continue;
            bool tk = r.flags & F_TAKEN;
            if (c.ckpt && (c.ck_jal || r.cls != C_JAL))
            { ckh.push(is + c.iss_to_ex);           // a checkpoint until it is resolved
                ckr[ck_cnt++ % c.ckpt] = is + c.iss_to_ex; }
            uint64_t next = k + 1 < n ? t[k + 1].pc : r.pc + r.size;
            uint64_t ras_top = ras_n ? ras[(ras_n - 1) % ras.size()] : 0;
            // the main prediction (F2)
            bool mp_t; uint64_t mp_tgt = 0;
            if (perfect) { mp_t = tk; mp_tgt = next; }
            else {
                auto bt = btb.find(r.pc);
                bool known = bt != btb.end();
                if (r.cls == C_BR) {
                    bool dir;
                    if (c.pred == "gshare") {
                        int pi = (int)(((r.pc >> 1) ^ (ghist << 1)) & 8191);
                        dir = pht[pi] >= 2;
                        pht[pi] = tk ? (pht[pi] < 3 ? pht[pi] + 1 : 3) : (pht[pi] > 0 ? pht[pi] - 1 : 0);
                        ghist = ((ghist << 1) | tk) & 0xfff;
                    } else if (c.upd) {
                        // the updates of the branches committed before this block's F0 are in the tables
                        while (!tq.empty() && tq.front().when <= blk_f0) { tage.update(tq.front().p, tq.front().tk, c.stale); tq.pop_front(); }
                        Tage::Pred p = tage.predict(r.pc, tk);
                        dir = p.pred;
                        tq.push_back(TUpd{cmt + c.upd_lag, p, tk});
                    } else dir = tage.step(r.pc, tk);
                    mp_t = dir && known; mp_tgt = known ? bt->second : 0;
                } else {
                    mp_t = known;
                    mp_tgt = (r.flags & F_RET) ? ras_top : (known ? bt->second : 0);
                }
            }
            if (tk) btb[r.pc] = next;
            // the uBTB (F0)
            uint64_t ub_tgt = 0;
            bool ub_t = perfect ? tk : ub.predict(r, ras_top, ub_tgt);
            if (perfect) ub_tgt = next;
            ub.update(r, tk, next);
            if (r.flags & F_RET && ras_n) ras_n--;
            if (r.flags & F_CALL) { ras[ras_n % ras.size()] = r.pc + r.size; ras_n++; }
            if (tk) { res.taken++; if (ub_t && ub_tgt == next) res.ubtb_taken_hits++; }

            bool miss = mp_t != tk || (tk && mp_tgt != next);
            if (miss) {
                if (r.cls == C_BR) res.m_br++; else if (r.cls == C_JAL) res.m_jal++; else res.m_jalr++;
                long resolve = is + c.iss_to_ex;
                next_f0 = std::max(resolve + c.redirect, blk_f0 + 1);
                new_blk = true; next_cause = 1;
            } else {
                bool agree = ub_t == mp_t && (!mp_t || ub_tgt == mp_tgt);
                if (!agree) {
                    res.overrides++;
                    next_f0 = blk_f0 + c.override_at; new_blk = true; next_cause = 2;
                } else if (tk) {
                    next_f0 = blk_f0 + c.taken_gap; new_blk = true; next_cause = 0;
                }
            }
        }
        if (rp_at >= 0) {                       // what follows the load is fetched again
            next_f0 = std::max(std::max(next_f0, cmt + c.redirect), blk_f0 + 1);
            new_blk = true; next_cause = 1; rp_at = -1;
        }
        // the cycles of the port use behind every issue are no longer needed
        if ((u & 0xffff) == 0) {
            long lim = is - 4096;
            for (auto* mp : {&use_alu, &use_lsu, &use_mul, &use_all, &use_a0, &use_a1, &use_mdu, &use_p0, &use_st, &use_br})
                for (auto it = mp->begin(); it != mp->end();) it = it->first < lim ? mp->erase(it) : std::next(it);
        }
        i = last + 1;
    }
    res.insns = (long)n;
    res.uops = (long)ds.size();
    res.cycles = cm.back() - first_ds + 1;
    return res;
}
