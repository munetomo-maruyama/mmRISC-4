//---------------------------------------------------------------------------
// tb_M4_L2.cpp : M4_L2 against a reference memory (P1 S2.2)
//
//   VM4_L2 [seed [cycles]]
//
// The three ports ask at random, all at once or with pauses: the I$'s and the
// D$'s reads, the D$'s dirty lines (random data). The lines: 3 * WAYS a set in 4
// sets (evictions, dirty or not, all the time) and some anywhere; a third of the
// requests go to one of the last lines used (a line back right after it was
// evicted). The L2 takes one request at a time, so a read answers the
// reference as it is when it is taken; a dirty line changes the reference when
// its last word is read. The memory on AXI4: ready at random, answers 0 to 30
// cycles late (phases without any wait too), a write lands with its answer.
// Checked: each word's value, its order and its port; nothing answered that was
// not asked; no line read from memory while its write out is under way; the
// bursts; a line among the last 2 different ones used in its set is a hit (the
// PLRU tree never points at them); at the end every line used, read back. Half
// The vector unit's port (P2 V2): some beats of a line, read or written with random byte enables (or whole
// lines), often the line after the last one, in bursts; at the end the cycles of 64 whole lines in a row. Half
// way the L2 is reset with its arrays full (what it held is forgotten: the
// reference goes back to the memory), so old tags must not hit; the first reads after
// it have the tag that the walk leaves in every way (0: nothing was asked), in the 4 sets. The latency of a hit is shown.
//---------------------------------------------------------------------------
#include "VM4_L2.h"
#include "verilated.h"
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <map>
#include <array>
#include <random>
#include <vector>

typedef std::array<uint64_t, 8> Line;
static std::mt19937_64 rng;
static uint64_t pat(uint64_t l, int w) { return (l * 0x9e3779b97f4a7c15ull) ^ (w * 0x0101010101010101ull); }
struct Mem {
    std::map<uint64_t, Line> m;
    Line& at(uint64_t l)
    {
        auto i = m.find(l);
        if (i == m.end()) { Line x; for (int w = 0; w < 8; w++) x[w] = pat(l, w); i = m.emplace(l, x).first; }
        return i->second;
    }
};

int main(int argc, char** argv)
{
    uint64_t seed = argc > 1 ? strtoull(argv[1], 0, 0) : 1, N = argc > 2 ? strtoull(argv[2], 0, 0) : 400000;
    rng.seed(seed);
    VerilatedContext ctx; ctx.randReset(2); ctx.randSeed((int)seed);
    VM4_L2 t(&ctx);
    const int SETS = SIZE / (WAYS * 64);
    Mem ref, mem;
    std::vector<uint64_t> lines;
    for (int s = 0; s < 4; s++) { uint64_t x = rng() % SETS; for (int k = 0; k < 3 * WAYS; k++) lines.push_back((rng() % (1ull << 20)) * SETS + x); }
    for (int k = 0; k < 64; k++) lines.push_back(rng() & ((1ull << 34) - 1));
    std::deque<uint64_t> recent;
    auto pick = [&]() {
        uint64_t l = recent.size() && rng() % 3 == 0 ? recent[rng() % recent.size()] : lines[rng() % lines.size()];
        recent.push_back(l); if (recent.size() > 12) recent.pop_front();
        return l;
    };
    int err = 0;
    uint64_t cyc = 0, nr[2] = {}, nw = 0, nhit = 0, nmiss = 0, nev = 0, lat = 0, latn = 0;
    auto bad = [&](const char* s) { if (err++ < 10) printf("cycle %llu: %s\n", (unsigned long long)cyc, s); };
    struct Rd { int port; Line x; uint64_t at; bool miss; };
    std::deque<Rd> q;
    int k = 0;
    bool pend[2] = {}; uint64_t pl[2] = {};             // a port's read: asked; its answer awaited (q)
    bool wait_[2] = {};
    bool wv = false; uint64_t wl = 0; Line wx{};
    // the memory's side
    bool rd = false, aw = false, wr = false, hold = false; uint64_t ra = 0, wa = 0; int rk = 0, rw = 0, wk = 0, bw = 0; Line wd{};
    std::deque<uint64_t> fin; bool ending = false;
    // the vector unit's: the request, the beats to be written, the reads awaited
    struct Vb { uint64_t d[2]; };
    bool vv = false, vwe = false, vfull = false; uint64_t vl = 0; int vb0 = 0, vb1 = 0; Vb vd[4]; uint16_t vbe[4];
    std::deque<Vb> vq; struct Wb { Vb d; uint16_t be; }; std::deque<Wb> vwq; uint64_t nvr = 0, nvw = 0; int vburst = 0;
    int strm = -1; uint64_t sl = 0, st0 = 0; double sres[3] = {}; int sk = 0; uint64_t sgot = 0;
    t.clk = 0; t.rst_n = 1; t.i_v = t.d_v = t.w_v = t.v_v = 0; t.m_arready = t.m_rvalid = t.m_awready = t.m_wready = t.m_bvalid = 0; t.eval();
    t.rst_n = 0; t.eval();
    for (int i = 0; i < 3; i++) { t.clk = 1; t.eval(); t.clk = 0; t.eval(); }
    t.rst_n = 1; t.eval();
    uint64_t idle = 0;
    std::map<uint64_t, std::array<uint64_t, 2>> mru;     // a set's last 2 lines
    int old = 0;                                        // after that reset: reads still to have the tag 0
    bool did = false, quiet = false; uint64_t taken = 0; bool must = false;
    for (; cyc < N * 2; cyc++) {
        int phase = (cyc >> 12) & 3;                    // busy / paced / no memory wait / both
        bool fast = phase >= 2;
        int pace = phase & 1 ? 30 : 2;
        if (cyc >= N && !ending) { ending = true; for (auto& i : ref.m) fin.push_back(i.first); }
        // the reset half way: first no more requests, then the write out done
        quiet = cyc >= N / 2 && !did;
        if (quiet && !pend[0] && !pend[1] && !wait_[0] && !wait_[1] && !wv && !vv && vq.empty() && vwq.empty() && !aw && !t.m_awvalid && !t.m_wvalid && q.empty()) {
            t.rst_n = 0; t.eval(); t.clk = 1; t.eval(); t.clk = 0; t.eval(); t.rst_n = 1; t.eval();
            for (auto& i : ref.m) i.second = mem.at(i.first);
            mru.clear(); did = true; quiet = false; old = 40;
        }
        for (int p = 0; p < 2; p++)
            if (!quiet && !pend[p] && !wait_[p]) {
                if (!ending) { if (rng() % pace == 0) { pend[p] = true; if (old) { old--; pl[p] = lines[rng() % 4 * 3 * WAYS] % SETS; } else pl[p] = pick(); } }
                else if (fin.size()) { pend[p] = true; pl[p] = fin.front(); fin.pop_front(); }
            }
        if (!wv && !ending && !quiet && rng() % (2 * pace) == 0) { wv = true; wl = pick(); for (auto& x : wx) x = rng(); }
        if (!vv && !ending && !quiet && (vburst ? rng() % 4 != 0 : rng() % (2 * pace) == 0)) {
            if (vburst) { vburst--; if (rng() % 8) vl++; }
            else { vl = pick(); if (rng() % 2) vburst = rng() % 12; vwe = rng() % 2; }
            if (rng() % 4 == 0) vwe = !vwe;
            vv = true; vb0 = rng() % 4; vb1 = vb0 + rng() % (4 - vb0); if (rng() % 2) { vb0 = 0; vb1 = 3; }
            bool all = rng() % 2; vfull = vwe && all && vb0 == 0 && vb1 == 3;
            for (int b = 0; b < 4; b++) { vd[b] = {{rng(), rng()}}; vbe[b] = all ? 0xffff : rng(); }
        }
        if (ending && !fin.size() && !pend[0] && !pend[1] && !wait_[0] && !wait_[1] && !wv && !vv && vq.empty() && vwq.empty()) {
            // the last lines: 64 in a row, read twice (the first time perhaps not there), then written
            if (strm < 0) { strm = 0; sl = lines[0] & ~63ull; sk = 0; st0 = cyc; sgot = 0; }
            if (sk == 3) break;
        }
        t.i_v = pend[0]; t.i_line = pl[0]; t.d_v = pend[1]; t.d_line = pl[1]; t.w_v = wv; t.w_line = wl;
        if (strm >= 0 && !vv && strm < 64) { vv = true; vwe = sk == 2; vl = sl + strm; vb0 = 0; vb1 = 3; vfull = vwe; for (int b = 0; b < 4; b++) { vd[b] = {{rng(), rng()}}; vbe[b] = 0xffff; } }
        t.v_v = vv; t.v_we = vwe; t.v_line = vl; t.v_b0 = vb0; t.v_b1 = vb1; t.v_full = vfull;
        if (vwq.size()) { for (int j = 0; j < 4; j++) t.v_wd[j] = vwq[0].d.d[j / 2] >> (32 * (j % 2)); t.v_wbe = vwq[0].be; }
        auto luck = [&]() { return fast || rng() % 3; };
        t.m_arready = !rd && luck();
        t.m_rvalid = 0;
        if (rd) { if (rw > 0) rw--; else if (hold || luck()) { t.m_rvalid = 1; t.m_rdata = mem.at(ra)[rk]; } }
        t.m_awready = !aw && luck(); t.m_wready = aw && !wr && luck();
        t.m_bvalid = 0;
        if (wr) { if (bw > 0) bw--; else t.m_bvalid = 1; }
        t.eval();
        t.w_data = wx[t.w_word]; t.eval();
        // what the edge takes
        for (int p = 0; p < 2; p++)
            if (pend[p] && (p ? t.d_rdy : t.i_rdy)) {
                q.push_back({p, ref.at(pl[p]), cyc, false}); pend[p] = false; wait_[p] = true; nr[p]++;
            }
        if (t.i_rdy + t.d_rdy + (t.v_rdy && t.v_v) > 1) bad("two requests taken");
        if (t.v_wpop) { if (vwq.empty()) bad("a beat to write that is not there"); else vwq.pop_front(); idle = 0; }
        if (t.rv_v) {
            idle = 0; sgot++;
            if (vq.empty()) bad("a beat not asked for");
            else {
                for (int j = 0; j < 4; j++) if (t.rv_d[j] != (uint32_t)(vq[0].d[j / 2] >> (32 * (j % 2)))) { bad("a wrong beat"); break; }
                vq.pop_front();
            }
        }
        bool vtk = t.v_v && t.v_rdy;
        if (vtk) {
            vv = false; idle = 0;
            Line& x = ref.at(vl);
            for (int b = vb0; b <= vb1; b++)
                if (!vwe) { vq.push_back({{x[2 * b], x[2 * b + 1]}}); nvr++; }
                else {
                    vwq.push_back({vd[b], vbe[b]}); nvw++;
                    for (int j = 0; j < 16; j++) if ((vbe[b] >> j) & 1) { uint64_t m = 0xffull << (8 * (j % 8)); uint64_t& y = x[2 * b + j / 8]; y = (y & ~m) | (vd[b].d[j / 8] & m); }
                }
            if (strm >= 0) strm++;
        }
        if (strm == 64 && !vv && vq.empty() && vwq.empty()) { sres[sk] = (cyc - st0) / 256.0; sk++; strm = sk < 3 ? 0 : 65; st0 = cyc; }
        if (t.w_done) { if (!wv) bad("w_done without a line"); ref.at(wl) = wx; wv = false; nw++; }
        if (t.ev_miss && must) bad("a line just used in its set was evicted");
        if (t.ev_req) {
            taken = t.i_rdy ? pl[0] : t.d_rdy ? pl[1] : vtk ? vl : wl;
            auto i = mru.find(taken % SETS);
            if (i == mru.end()) { mru[taken % SETS] = {taken, ~0ull}; must = false; }
            else {
                auto& u = i->second;
                must = taken == u[0] || taken == u[1];
                if (taken != u[0]) { u[1] = u[0]; u[0] = taken; }
            }
        }
        if (t.ev_miss) { nmiss++; if (q.size()) q.back().miss = true; }
        nhit += t.ev_req; nev += t.ev_evict;
        if (t.r_v) {
            if (q.empty()) bad("a word not asked for");
            else {
                Rd& r = q.front();
                if (k == 0 && !r.miss) { lat += cyc - r.at; latn++; }
                if (t.r_d != r.port) bad("a word for the other port");
                if (t.r_word != k) bad("a word out of order");
                if (t.r_data != r.x[k]) bad("a wrong word");
                if (++k == 8) { k = 0; wait_[r.port] = false; q.pop_front(); }
            }
            idle = 0;
        }
        if (++idle > 5000 + SETS) { bad("no answer"); break; }
        if (t.w_done) idle = 0;
        hold = false;
        if (t.m_arvalid && t.m_arready) {
            rd = true; ra = t.m_araddr >> 6; rk = 0; rw = fast ? 0 : rng() % 31;
            if (t.m_araddr & 63) bad("a read not of a line");
            if (aw && ra == wa) bad("a line read from memory while it is written out");
        } else if (t.m_rvalid) { if (t.m_rready) { if (++rk == 8) rd = false; } else hold = true; }
        if (t.m_bvalid && t.m_bready) { mem.at(wa) = wd; aw = wr = false; }
        else if (t.m_awvalid && t.m_awready) { aw = true; wa = t.m_awaddr >> 6; wk = 0; if (t.m_awaddr & 63) bad("a write not of a line"); }
        else if (t.m_wvalid && t.m_wready) {
            wd[wk] = t.m_wdata; if (t.m_wlast != (wk == 7)) bad("wlast");
            if (++wk == 8) { wr = true; bw = fast ? 0 : rng() % 31; }
        }
        t.clk = 1; t.eval(); t.clk = 0; t.eval();
        if (err > 20) break;
    }
    if (cyc >= N * 2) bad("the end not reached");
    printf("tb_M4_L2 %d KB, %d ways: %llu cycles, reads %llu I$ / %llu D$, lines written %llu, misses %llu, dirty victims %llu, a hit's first word after %.2f cycles; the vector unit's beats %llu read, %llu written, 256 in a row: %.2f, again %.2f, written %.2f cycles each: %s\n",
           SIZE / 1024, WAYS, (unsigned long long)cyc, (unsigned long long)nr[0], (unsigned long long)nr[1], (unsigned long long)nw,
           (unsigned long long)nmiss, (unsigned long long)nev, latn ? (double)lat / latn : 0.0, (unsigned long long)nvr, (unsigned long long)nvw, sres[0], sres[1], sres[2], err ? "FAIL" : "PASS");
    t.final();
    return err ? 1 : 0;
}
