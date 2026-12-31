//---------------------------------------------------------------------------
// tb_M4_DMISS.cpp : M4_DMISS against a reference (P1 S2.2)
//
//   VM4_DMISS [seed [cycles]]
//
// The bench is the core (the loads' misses, the committed stores), the D$'s
// arrays (as cw_* and tw_* write them) and the L2 (a line's words from 7
// cycles after the request on, with or without gaps; the next line's request taken
// from 3 cycles before the last word on, its words from 4 cycles after that word; a dirty line taken 0 to 30
// cycles late, its words one a cycle at once). 12 lines in each of 3 sets (one the
// last: the walk's end): a
// store often goes to the line that is being evicted.
// The reference is the program's memory: each store applied when it is done.
// Checked: a store is written into a way that holds its line, in order, its
// bytes alone; a line asked for has the program's words in the L2 when it is
// read (nothing left or lost on the way out); a dirty line written out is the
// program's; a line becoming valid too, and it is in no other way; a load's
// line is there when it is answered; at the end (every line asked for again)
// the L2 and the D$ hold the program's memory.
// S2.3: atomics and cbo.zero (the stores done, as M4_SER asks; loads' lines go
// on beside them): the value answered, the line afterwards, an SC against a
// reservation kept here; stores to a device: in order, once, no write of the D$;
// S3.2: M4_MMU's reads (pt_*), at any time: the program's word as of a moment while it was asked.
// P2 V2: the vector unit's lines (pb_*), a few at a time, with no atomic and no store to the same line
// meanwhile (loads' lines, prefetches and M4_MMU go on): when one to be read is answered the L2 has the program's
// words; one to be written is not in the D$ nor asked for, and is written some cycles later, reads of it by
// M4_DMISS held until then (as M4_VLSU does).
// the walk of fence.i: at its end the L2 has every line the D$ had at its start.
//---------------------------------------------------------------------------
#include "VM4_DMISS.h"
#include "verilated.h"
#include <algorithm>
#include <array>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <map>
#include <random>
#include <vector>
typedef std::array<uint64_t, 8> Line;

int main(int argc, char** argv)
{
    uint64_t seed = argc > 1 ? strtoull(argv[1], 0, 0) : 1, N = argc > 2 ? strtoull(argv[2], 0, 0) : 1000000;
    std::mt19937_64 rng(seed);
    VerilatedContext ctx; ctx.randReset(2); ctx.randSeed((int)seed);
    VM4_DMISS t(&ctx);
    std::vector<uint64_t> lines;
    std::map<uint64_t, Line> ref, l2;
    for (int s = 0; s < 3; s++) { uint64_t x = s ? rng() % 63 : 63; for (int k = 0; k < 12; k++) lines.push_back((1ull << 25) | ((rng() & 0x7ffff) << 6) | x); }   // (cacheable)
    for (uint64_t l : lines) { for (auto& x : l2[l]) x = rng(); ref[l] = l2[l]; }
    struct Way { bool v = false; uint64_t l = 0; Line d{}; } dc[64][8];
    struct St { uint64_t pa; uint8_t be; uint64_t d; bool uc; };
    std::deque<St> sq;                                  // taken, not done
    St cur{}; bool have = false;
    std::deque<uint64_t> lq; size_t lt = 0;             // the loads' lines, up to 8: the first lt taken
    struct Rd { uint64_t l; int w; }; std::deque<Rd> rq; int rk = 0; uint64_t lastw = 0;
    int ww = -1, wk = 0; Line wx{};                     // a dirty line being taken
    bool at = false; int aop = 0, usw = -1; bool aw = false; St ax{}; uint64_t nat = 0, nsc = 0, nus = 0, ncl = 0;
    int usd = 0;                                        // the device's answers whose store is not done yet
    bool pt = false; uint64_t pa = 0, npt = 0; std::vector<uint64_t> pvs;   // M4_MMU's: the values its word has had
    bool rs = false; uint64_t rsa = 0; bool cl = false;
    struct Vl { uint64_t l; bool st; int w; }; std::deque<Vl> pq, pw; size_t pn = 0; uint64_t npr = 0, npw = 0, nph = 0;   // the vector unit's lines: asked (pn taken), to be written
    int err = 0; uint64_t cyc = 0, nsoon = 0, npair = 0, nld = 0, nst = 0, nwr = 0, nrd = 0, idle = 0;
    auto bad = [&](const char* s) { if (err++ < 10) printf("cycle %llu: %s\n", (unsigned long long)cyc, s); };
    auto find = [&](uint64_t l) { for (int w = 0; w < 8; w++) if (dc[l & 63][w].v && dc[l & 63][w].l == l) return w; return -1; };
    t.clk = 0; t.rst_n = 1; t.eb_v = t.eb_we = 0; t.at_v = t.pt_v = t.pb_v = t.cl_v = t.us_done = t.ld_v = t.dr_v = t.rd_rdy = t.r_v = t.wr_done = 0; t.wr_word = 0; t.eval();
    t.rst_n = 0; t.eval(); for (int i = 0; i < 3; i++) { t.clk = 1; t.eval(); t.clk = 0; t.eval(); }
    t.rst_n = 1; t.eval();
    std::deque<uint64_t> fin; bool ending = false;
    for (; cyc < 2 * N; cyc++) {
        int ph = (cyc >> 11) & 3;
        if (cyc >= N && !ending && !have) { ending = true; for (int r = 0; r < 2; r++) for (uint64_t l : lines) fin.push_back(l); }
        if (lq.size() < 8) {
            if (!ending) {
                uint64_t l = lines[rng() % lines.size()]; bool in = false;
                for (uint64_t x : lq) in = in || x == l;
                if (rng() % (ph & 1 ? 40 : 6) == 0 && find(l) < 0 && !in) lq.push_back(l);
            }
            else if (fin.size()) { lq.push_back(fin.front()); fin.pop_front(); }
            else if (lq.empty() && sq.empty() && rq.empty() && pq.empty() && pw.empty() && !t.wr_v) break;
        }
        if (!have && !at && !cl && sq.empty() && !ending && pq.size() + pw.size() < 4 && rng() % (pq.size() + pw.size() ? 3 : 20) == 0) {
            uint64_t l = lines[rng() % lines.size()];
            if (rng() & 1) { int s = lines[rng() % lines.size()] & 63, w = rng() % 8; if (dc[s][w].v) l = dc[s][w].l; }
            if (lq.size() && rng() % 4 == 0) l = lq[rng() % lq.size()];
            pq.push_back({l, (bool)(rng() & 1), 0});
        }
        if (!have && !at && !cl && sq.empty() && !ending && pq.empty() && pw.empty() && rng() % 12 == 0) {
            if (rng() % 48 == 0) { cl = true; ncl++; }
            else {
                at = true; aw = rng() & 1; aop = rng() % 12; aop = aop == 0 ? 13 : aop + 1; if (aop == 2 && (rng() & 1)) aop = 3;
                uint64_t l = lines[rng() % lines.size()]; unsigned k = rng() & 7; bool hi = aw && (rng() & 1);
                if (aop == 3 && rsa && rng() % 4) { l = rsa >> 4; k = (rsa >> 1) & 7; hi = rsa & 1; aw = aw || hi; if (aw && rng() % 3 == 0) hi = !hi; }   // (often the LR's, also when an SC has ended it)
                if (aop == 13) aw = true;
                ax = {(l << 3) | k, (uint8_t)(!aw ? 0xff : hi ? 0xf0 : 0x0f), rng(), false};
                if (aw) ax.d = (ax.d & 0xffffffffull) * 0x100000001ull;
            }
        }
        if (!have && !at && !cl && !ending && rng() % (ph & 2 ? 12 : 2) == 0) {
            have = true;
            uint64_t l = lines[rng() % lines.size()];
            // half of them to a line that is there (a hit, or a race with its eviction)
            if (rng() & 1) { int s = lines[rng() % lines.size()] & 63, w = rng() % 8; if (dc[s][w].v) l = dc[s][w].l; }
            cur = {(l << 3) | (rng() & 7), (uint8_t)(rng() & 1 ? 0xff : rng()), rng(), false};
            for (auto& v : pq) if (v.l == l) have = false;
            for (auto& v : pw) if (v.l == l) have = false;
            if (rng() % 8 == 0) { have = true; cur.uc = true; cur.pa = (0x11000000ull >> 3) + (rng() & 0x1ff); }
        }
        if (!pt && !ending && rng() % 40 == 0) { pt = true; pa = (lines[rng() % lines.size()] << 3) | (rng() & 7); pvs.assign(1, ref[pa >> 3][pa & 7]); }
        t.pt_v = pt; t.pt_pa = pa;
        t.ld_v = lq.size() > lt; t.ld_line = lq.size() > lt ? lq[lt] : rng(); t.dr_v = have; t.dr_pa = cur.pa; t.dr_be = cur.be; t.dr_data = cur.d;
        t.at_v = at; t.at_op = aop; t.at_w = aw; t.at_pa = ax.pa; t.at_be = ax.be; t.at_data = ax.d; t.cl_v = cl;
        t.pb_v = pq.size() > pn; if (t.pb_v) { t.pb_line = pq[pn].l; t.pb_st = pq[pn].st; }
        t.us_done = 0;
        if (t.us_v) {
            if (usw < 0) usw = rng() % 8;
            if (usw-- == 0) {
                t.us_done = 1; nus++; idle = 0;
                size_t i = t.st_done;                   // (the one before it may be done in this cycle)
                if (sq.size() <= i || !sq[i].uc) bad("a device's store that is not the oldest");
                else if (t.us_pa != sq[i].pa || t.us_be != sq[i].be || t.us_data != sq[i].d) bad("a device's store's bytes");
                else usd++;
            }
        }
        t.rd_rdy = rq.size() < 2 && (rq.empty() || rk >= 5) && rng() % 4 != 0;
        for (auto& v : pw) if (v.l == t.rd_line) t.rd_rdy = 0;
        t.r_v = 0;
        for (auto& r : rq) if (r.w > 0) { r.w--; }
        if (rq.size() && !rq[0].w && (rk || cyc >= lastw + 4) && (ph != 1 || rng() % 3)) { t.r_v = 1; t.r_data = l2[rq[0].l][rk]; }
        t.eval();
        // a dirty line: its words one a cycle
        t.wr_done = 0;
        bool wread = false;
        if (t.wr_v) {
            if (ww < 0) { ww = rng() & 1 ? 0 : rng() % 31; wk = 0; }
            if (ww > 0) ww--;
            else { t.wr_word = wk; t.eval(); wx[wk] = t.wr_data; wread = true; if (wk == 7) t.wr_done = 1; }
        }
        t.eval();
        bool wdone = t.wr_done;
        uint64_t wl = t.wr_line;
        if (t.dr_take) { if (!have) bad("a store taken that was not there"); sq.push_back(cur); have = false; }
        if (t.ld_done) {
            if (!lt) bad("a load answered that was not taken");
            else { if (find(lq[0]) < 0) bad("a load answered without its line"); lq.pop_front(); lt--; }
            nld++; idle = 0;
        }
        if (t.ld_take) { if (lt >= lq.size()) bad("a load taken that did not ask"); else lt++; }
        // (the writes first: one answered in this cycle is written later)
        for (auto& v : pw) v.w--;
        if (pw.size() && pw[0].w <= 0) {
            for (int k = 0; k < 8; k++) if (rng() & 1) { l2[pw[0].l][k] = ref[pw[0].l][k] = rng(); }
            pw.pop_front(); npw++;
        }
        if (t.pb_done) {
            if (!pn) bad("a vector line answered that nobody asked");
            else {
                Vl v = pq.front(); pq.pop_front(); pn--; idle = 0; npr++;
                if (l2[v.l] != ref[v.l]) bad("a vector line answered, the L2 without the program's words");
                if (v.st) {
                    if (find(v.l) >= 0) bad("a vector line to be written still in the D$");
                    for (auto& q : rq) if (q.l == v.l) bad("a vector line to be written being filled");
                    v.w = 1 + rng() % 20; pw.push_back(v);
                }
            }
        }
        if (t.pb_v && t.pb_rdy) { nph += find(pq[pn].l) >= 0; pn++; }
        nsoon += t.ld_soon; npair += rq.size() == 2;
        if (t.rd_v && t.rd_rdy) {
            uint64_t rl = t.rd_line; rq.push_back({rl, 7 + (rng() & 1 ? 0 : (int)(rng() % 40))}); nrd++;
            // cbo.zero's line is never read for it (P1 8.30)
            if (at && aop == 13 && rl == ax.pa >> 3 && std::find(lq.begin(), lq.end(), rl) == lq.end() && !(pt && pa >> 3 == rl)) bad("cbo.zero: its line read");
            if (!l2.count(rl)) { bad("a line nobody asked for"); l2[rl] = Line{}; ref[rl] = Line{}; }
            if (l2[rl] != ref[rl]) bad("a line read while the L2 does not have the program's words");
        }
        if (t.r_v && ++rk == 8) { rq.pop_front(); rk = 0; lastw = cyc; }
        // the arrays (the edge)
        bool ucd = t.st_done && sq.size() && sq.front().uc;     // a device's store done (a fill's word may be beside it)
        if (ucd) {
            if (!usd) bad("a device's store done before the device's answer");
            else usd--;
            sq.pop_front(); nst++;
        }
        if (t.cw_v) {
            int s = t.cw_addr >> 3, w = t.cw_way, k = t.cw_addr & 7;
            if (t.st_done && !ucd) {
                if (sq.empty()) bad("a store done that was not taken");
                else {
                    St x = sq.front(); sq.pop_front(); nst++; idle = 0;
                    if (!dc[s][w].v || dc[s][w].l != x.pa >> 3 || k != (int)(x.pa & 7)) bad("a store not into its line");
                    if (t.cw_be != x.be || t.cw_data != x.d) bad("a store's bytes");
                    if (ref.count(x.pa >> 3)) for (int b = 0; b < 8; b++) if ((x.be >> b) & 1) {
                        uint64_t m = 0xffull << (8 * b); uint64_t& r = ref[x.pa >> 3][x.pa & 7]; r = (r & ~m) | (x.d & m);
                    }
                }
            } else if (dc[s][w].v && !(at && dc[s][w].l == ax.pa >> 3)) bad("a fill's word into a valid way");
            for (int b = 0; b < 8; b++) if ((t.cw_be >> b) & 1) { uint64_t m = 0xffull << (8 * b); dc[s][w].d[k] = (dc[s][w].d[k] & ~m) | (t.cw_data & m); }
        } else if (t.st_done && !ucd) bad("a store done without its write");
        if (t.pt_done) {
            if (!pt) bad("an entry answered that nobody asked");
            bool in = false; for (uint64_t v : pvs) in = in || v == t.pt_q;
            if (!in) bad("an entry's value");
            pt = false; npt++; idle = 0;
        }
        if (pt) pvs.push_back(ref[pa >> 3][pa & 7]);
        if (pt && at && aop == 13 && pa >> 3 == ax.pa >> 3) pvs.push_back(0);          // (either side of the cbo.zero)
        if (t.at_done) {
            uint64_t al = ax.pa >> 3, key = (ax.pa << 1) | ((ax.be & 1) ? 0 : 1);
            Line& r = ref[al]; uint64_t& m = r[ax.pa & 7];
            int sh = (ax.be & 1) ? 0 : 32;
            uint64_t o = aw ? (uint64_t)(int64_t)(int32_t)(m >> sh) : m, b = aw ? (uint64_t)(int64_t)(int32_t)ax.d : ax.d, n = 0, q = o;
            bool wr = true;
            switch (aop) {
            case 2: wr = false; rs = true; rsa = key; break;
            case 3: wr = rs && rsa == key; rs = false; q = !wr; n = b; nsc += wr; break;
            case 4: n = b; break;
            case 5: n = o + b; break;
            case 6: n = o ^ b; break;
            case 7: n = o & b; break;
            case 8: n = o | b; break;
            case 9: n = (int64_t)o < (int64_t)b ? o : b; break;
            case 10: n = (int64_t)o > (int64_t)b ? o : b; break;
            case 11: n = o < b ? o : b; break;
            case 12: n = o > b ? o : b; break;
            }
            if (!at) bad("an atomic answered that nobody asked");
            if (aop == 13) r = Line{};
            else if (wr) m = aw ? (m & ~(0xffffffffull << sh)) | ((n & 0xffffffffull) << sh) : n;
            if (aop != 13 && t.at_q != q) bad("an atomic's value");
            int w = find(al);
            if (w < 0 ? aop != 3 || wr : dc[al & 63][w].d != r) bad("an atomic's line");
            at = false; nat++; idle = 0;
        }
        if (t.cl_done) {
            if (!cl) bad("a walk nobody asked for");
            for (uint64_t l : lines) if (l2[l] != ref[l]) { bad("after the walk: the L2 without the program's words"); break; }
            cl = false; idle = 0;
        }
        if (t.tw_v) {
            Way& x = dc[t.tw_set][t.tw_way];
            if (t.tw_valid) {
                x.l = ((uint64_t)t.tw_ppn << 6) | t.tw_set;
                if (find(x.l) >= 0) bad("a line in two ways");
                x.v = true;
                // (cbo.zero's own line comes as zeros, valid a little before the answer: P1 8.30)
                bool z = at && aop == 13 && x.l == ax.pa >> 3 && x.d == Line{};
                if (!ref.count(x.l) || (!z && x.d != ref[x.l])) bad("a line valid without the program's words");
            } else x.v = false;
        }
        if (wdone) {
            nwr++;
            if (!ref.count(wl) || wx != ref[wl]) bad("a line written out that is not the program's");
            l2[wl] = wx; ww = -1;
        } else if (wread) wk++;
        if (++idle > 2000 && !ending) { bad("stuck"); break; }
        t.clk = 1; t.eval(); t.clk = 0; t.eval();
        if (err > 20) break;
    }
    if (cyc >= 2 * N) bad("the end not reached");
    for (uint64_t l : lines) { int w = find(l); if ((w >= 0 ? dc[l & 63][w].d : l2[l]) != ref[l]) { bad("at the end: not the program's memory"); break; } }
    printf("tb_M4_DMISS: %llu cycles, loads %llu, stores %llu, atomics %llu (SCs done %llu), entries read %llu, device %llu, walks %llu, vector lines %llu (in the D$ %llu, written %llu), lines read %llu (2 asked: %llu cycles), written out %llu: %s\n", (unsigned long long)cyc,
           (unsigned long long)nld, (unsigned long long)nst,
           (unsigned long long)nat, (unsigned long long)nsc, (unsigned long long)npt, (unsigned long long)nus, (unsigned long long)ncl, (unsigned long long)npr, (unsigned long long)nph, (unsigned long long)npw, (unsigned long long)nrd, (unsigned long long)npair, (unsigned long long)nwr, err ? "FAIL" : "PASS");
    t.final();
    return err ? 1 : 0;
}
