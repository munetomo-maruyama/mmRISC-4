//---------------------------------------------------------------------------
// bp.cpp : M4_FETCH's TAGE (a base table and tagged ones, an entry a 16-byte
// block, a counter a parcel) on a trace, as the core trains it: the entries as
// read at the prediction, written back whole at commit (P1 S2.4)
//   ./bp trace.bin [key=value ...]
//---------------------------------------------------------------------------
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <deque>
#include <map>
#include <string>
#include <algorithm>
#include <vector>
#include "model.h"
typedef unsigned __int128 u128;
static std::map<std::string, int> P = {{"nt", 2}, {"h1", 10}, {"h2", 40}, {"h3", 80}, {"h4", 20}, {"lag", 0}, {"d", 12}, {"fixh", 0}, {"stale", 1}, {"u", 0}, {"ib", 10}, {"tb", 8}, {"weakalt", 0}, {"list", 0}, {"cnt",0}, {"altinit",0}, {"path",0}, {"us", 16}, {"uw", 2}, {"uh", 0}, {"ux", 0}};
struct Ent { uint32_t tag = 0; int8_t c[8]; uint8_t u = 0; };
static uint32_t fold(u128 h, int len, int w) { uint32_t f = 0; for (int i = 0; i < len; i += w) { uint32_t x = (uint32_t)(h >> i) & ((1u << w) - 1); if (len - i < w) x &= (1u << (len - i)) - 1; f ^= x; } return f; }
int main(int argc, char** argv)
{
    for (int i = 2; i < argc; i++) { char* e = strchr(argv[i], '='); *e = 0; if (!P.count(argv[i])) { printf("? %s\n", argv[i]); return 1; } P[argv[i]] = atoi(e + 1); }
    auto t = load_trace(argv[1]);
    int NT = P["nt"], IB = P["ib"], TB = P["tb"], D = P["d"];
    int H[5] = {0, P["h1"], P["h2"], P["h3"], P["h4"]};
    std::vector<Ent> T[5];
    for (int j = 0; j <= NT; j++) { T[j].resize(1 << IB); for (auto& e : T[j]) for (int q = 0; q < 8; q++) e.c[q] = 0; }
    struct Upd { uint64_t pc; uint32_t ix[5], tg[5]; Ent e[5]; int par; bool tk, misp; };
    std::deque<std::pair<long, Upd>> pend;
    u128 hist = 0; std::deque<u128> hl;
    long nb = 0, nbr = 0, misp = 0;
    std::map<uint64_t, std::pair<long, long>> by;
    auto apply = [&](Upd& x) {
        Ent e[5]; for (int j = 0; j <= NT; j++) { e[j] = P["stale"] ? x.e[j] : T[j][x.ix[j]]; }
        int pv = 0; for (int j = NT; j > 0; j--) if (e[j].tag == x.tg[j]) { pv = j; break; }
        auto up = [&](int8_t& c, int mx) { c = x.tk ? std::min<int>(c + 1, mx) : std::max<int>(c - 1, 0); };
        bool p = pv ? e[pv].c[x.par] >= 4 : e[0].c[x.par] >= 2;
        bool alt; { int a = 0; for (int j = pv - 1; j > 0; j--) if (e[j].tag == x.tg[j]) { a = j; break; } alt = a ? e[a].c[x.par] >= 4 : e[0].c[x.par] >= 2; }
        Ent w = e[pv];
        up(w.c[x.par], pv ? 7 : 3);
        if (P["u"] && pv && p != alt) w.u = p == x.tk ? std::min(w.u + 1, 3) : std::max(w.u - 1, 0);
        T[pv][x.ix[pv]] = w;
        if (p != x.tk && pv < NT) {
            int j = pv + 1;
            if (P["u"]) { while (j <= NT && e[j].u) { Ent y = e[j]; y.u--; T[j][x.ix[j]] = y; j++; } }
            if (j <= NT) {
                Ent n; n.tag = x.tg[j]; n.u = 0;
                for (int q = 0; q < 8; q++) n.c[q] = q == x.par ? (x.tk ? 4 : 3) : pv ? (P["altinit"] ? (e[pv].c[q] >= 4 ? 4 : 3) : e[pv].c[q]) : (e[0].c[q] >= 2 ? 4 : 3);
                T[j][x.ix[j]] = n;
            }
        }
    };
    // the uBTB: us sets of uw ways, {tag, the transfer's parcel, target}; the first at or after the
    // block's start predicts; trained by an override: uh 0: cleared when wrong (S2.3); 1: a wrong one is
    // kept once if it was right since (a strong bit); 2: the same, filled strong. ux: history bits in the index
    struct Ub { bool a = false, s = false; uint64_t blk = 0, tgt = 0; int off = 0; bool ret = false; };
    int US = P["us"], UW = P["uw"];
    std::vector<std::vector<Ub>> ub(US, std::vector<Ub>(UW)); std::vector<int> rr(US, 0);
    long ovr = 0, ovr_nt = 0, ovr_miss = 0;
    size_t i = 0, n = t.size();
    bool jumped = true;
    while (i < n) {
        // an instruction across two blocks belongs to the second; reached by a jump, the first
        // is a block of its own (nothing in it)
        uint64_t s = t[i].pc, blk = (s + t[i].size - 2) >> 4;
        if (jumped && blk != s >> 4) { hl.push_front(hist); hist = hist << 1; nb++; }
        nb++;
        while (!pend.empty() && pend.front().first <= nb) { apply(pend.front().second); pend.pop_front(); }
        hl.push_front(hist); if (hl.size() > 8) hl.pop_back();
        u128 h = hl[std::min<size_t>(P["lag"], hl.size() - 1)];
        Upd b; b.pc = s;
        for (int j = 0; j <= NT; j++) {
            b.ix[j] = (blk ^ (j ? fold(h, H[j], IB) : 0)) & ((1u << IB) - 1);
            b.tg[j] = j ? ((blk >> IB) ^ fold(h, H[j], TB)) & ((1u << TB) - 1) : 0;
            b.e[j] = T[j][b.ix[j]];
        }
        int pv = 0; for (int j = NT; j > 0; j--) if (b.e[j].tag == b.tg[j]) { pv = j; break; }
        bool ended = false, tkn = false, mp = false, same = false;
        bool pt = false, pret = false; int poff = 0; uint64_t ptgt = 0;      // what F4 predicts
        while (i < n && !ended) {
            const Rec& r = t[i];
            uint64_t last = r.pc + r.size - 2;
            if (last >> 4 != blk) break;                  // belongs to the next block
            i++;
            if (!is_cti(r)) continue;
            bool tk = r.flags & F_TAKEN;
            if (r.cls == C_BR) {
                nbr++;
                int q = last >> 1 & 7;
                int pu = pv;
                if (P["weakalt"] && pv && (b.e[pv].c[q] == 3 || b.e[pv].c[q] == 4) ) { pu = 0; for (int j = pv - 1; j > 0; j--) if (b.e[j].tag == b.tg[j]) { pu = j; break; } }
                bool p = pu ? b.e[pu].c[q] >= 4 : b.e[0].c[q] >= 2;
                Upd x = b; x.par = q; x.tk = tk; x.misp = p != tk;
                pend.push_back({nb + D, x});
                by[r.pc].first++;
                if (p && !pt) { pt = true; poff = q; ptgt = tk ? (i < n ? t[i].pc : 0) : ~0ull; }
                if (p != tk) { misp++; mp = true; by[r.pc].second++; same = !tk && (r.pc + r.size) >> 4 == blk; }
            }
            else if (!pt) { pt = true; poff = last >> 1 & 7; ptgt = i < n ? t[i].pc : 0; pret = r.flags & F_RET; }
            if (tk) { tkn = true; ended = true; }
            else if (mp) ended = true;
        }
        {
            auto& S = ub[((blk) ^ (uint64_t)(h & ((1u << P["ux"]) - 1))) % US]; int w = -1;
            int so = jumped ? (s >> 1 & 7) : 0;
            for (int k = 0; k < UW; k++) if (S[k].a && S[k].blk == blk && S[k].off >= so && (w < 0 || S[k].off < S[w].off)) w = k;
            bool good = pt ? w >= 0 && S[w].off == poff && (pret || S[w].tgt == ptgt || ptgt == ~0ull) : w < 0;
            if (good) { if (w >= 0) S[w].s = true; }
            else {
                ovr++; if (!pt) ovr_nt++; else if (w < 0) ovr_miss++;
                int g = -1;
                if (pt) {
                    for (int k = 0; k < UW; k++) if (S[k].a && S[k].blk == blk && S[k].off == poff) g = k;
                    if (g < 0) { for (int k = 0; k < UW && P["uh"]; k++) if (!S[k].a) g = k; if (g < 0) { g = rr[&S - &ub[0]]; rr[&S - &ub[0]] = (g + 1) % UW; } }
                    S[g] = Ub{true, P["uh"] == 2, blk, ptgt, poff, pret};
                }
                if (w >= 0 && w != g) { if (P["uh"] && S[w].s) S[w].s = false; else S[w].a = false; }
            }
        }
        jumped = ended;
        if (mp) for (auto& x : pend) x.first = std::min(x.first, nb + 2);   // the machine drains
        if (!(mp && same && P["fixh"])) hist = hist << 1 | tkn;
    }
    printf("blocks %ld branches %ld mispredicted %ld overrides %ld (none taken %ld, not there %ld)\n", nb, nbr, misp, ovr, ovr_nt, ovr_miss);
    if (P["list"]) {
        std::vector<std::pair<long, uint64_t>> v; for (auto& x : by) v.push_back({x.second.second, x.first});
        std::sort(v.rbegin(), v.rend());
        for (int k = 0; k < P["list"] && k < (int)v.size(); k++) printf("%llx %ld / %ld\n", (unsigned long long)v[k].second, v[k].first, by[v[k].second].first);
    }
}
