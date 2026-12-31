#!/usr/bin/env python3
# mutate.py : bug injection into M4_VSEQ and M4_VPERM (one textual change of a copy each; run.sh must FAIL)
# Not in the list, since only what is redundant goes: c0 and the load's last cycle in qz, a vcompress element written above its
# place (written again, or above vl), the first half's h[1].v (the second half follows at once, to the same word),
# the division's et (a remainder is never that large: after i steps it has i bits)
#   ./mutate.py [n ...]   -> results.txt (all)
import os, shutil, subprocess, sys
from concurrent.futures import ThreadPoolExecutor
H = os.path.dirname(os.path.abspath(__file__))
SRC = {b: open(os.path.join(H, '../../../RTL/CPU/M4/%s/%s.sv' % (b, b))).read() for b in ('M4_VSEQ', 'M4_VPERM')}
MUT = [
    # F
    ("none  = (in_xs && !d.pm) || {1'b0, in_vst} >= in_vl;", "none  = (in_xs && !d.pm) || {1'b0, in_vst} > in_vl;", 'vstart = vl writes'),
    ("d.tf[b] = LB'(b) >= est[LB-1:0];", "d.tf[b] = 1'b1;", 'elements before vstart in its beat'),
    ("d.k0  = none ? '0 : shr ? est[LB-1 +: KW] : est[VW-1:LB];", "d.k0  = '0;", 'vstart: the beats before it'),
    ("LB'(b) <= el1[LB-1:0];", "LB'(b) < el1[LB-1:0] || el1[LB-1:0] == '1;", 'vl: the last element'),
    ("d.vs2 = (in_mad && in_op[4]) ? in_vd : in_vs2;", "d.vs2 = in_vs2;", 'vmadd: the factor'),
    ("d.vs3 = (in_mad && in_op[4]) ? in_vs2 : in_vd;", "d.vs3 = in_vd;", 'vmadd: the addend'),
    ("2'd1:    d.x = {4{in_x[15:0]}};", "2'd1:    d.x = {2{in_x[31:0]}};", 'the scalar at SEW 16'),
    ("d.men = !in_vm && !km;", "d.men = !in_vm;", 'vmerge, vadc masked'),
    ("d.m1  = in_vm && in_op == MERGE && !in_xs;", "d.m1  = in_vm && in_op == MERGE;", 'vmv.x.s gives vs1'),
    ("d.u1  = !in_sx && !in_xs;", "d.u1  = 1'b0;", 'no hazard on vs1'),
    ("d.u2  = !d.m1;", "d.u2  = 1'b0;", 'no hazard on vs2'),
    ("d.u3  = in_op[4] && in_op != MUL && in_mad;", "d.u3  = 1'b0;", 'no hazard on vmadd\'s addend'),
    ("if (in_rdy) f[fwp] <= d;", "if (in_rdy) f[1'b0] <= d;", 'an instruction lost in F'),
    # S
    ("2'd0:    gend = kend || (&k[2:0]);", "2'd0:    gend = kend;", 'more than 128 compares: one word'),
    ("gbeg = k == c.k0 || mi(k, c.sew) == 6'd0;", "gbeg = k == c.k0;", 'the second word: the first one\'s enables left'),
    ("return i >> (3 + 3'(s));", "return '0;", 'the second word written to the first'),
    ("h[i].mul ? (i <= 4 || (i <= 5 && mul))", "h[i].mul ? (i <= 3 || (i <= 5 && mul))", 'the ALU takes a product a cycle early'),
    ("h[i].mul ? (i <= 4 || (i <= 5 && mul))", "h[i].mul ? (i <= 4)", 'the multiplier takes a product a cycle early'),
    ("(i <= 1 || (i <= 2 && mul))", "(i <= 1)", 'the multiplier takes a sum a cycle early'),
    ("(i <= 1 || (i <= 2 && mul))", "(mul && i <= 2)", 'the ALU takes a sum a cycle early'),
    ("(i <= 1 || (i <= 2 && mul))", "(i <= 2)", 'chaining a cycle late (cycles only)'),
    ("(h[3].u && h[3].mul && !h[3].n) ||", "", 'two results in W'),
    ("(h[i].n || (h[i].mul && i <= 3)) && h[i].a == ad)", "h[i].n && h[i].a == ad)", 'the ALU overtakes a product to the same register'),
    ("if (c.m0 && ph == P_BEAT && c0 != 4'd0) hz = 1'b1;", "if (c.m0 && ph == P_BEAT && c0 > 4'd1) hz = 1'b1;", 'the mask read a cycle early'),
    ("if (ph == P_OR && (cw != 3'd0 ||", "if (ph == P_OR && (cw > 3'd1 ||", 'the compare\'s bits read a cycle early'),
    ("(c.vd == 5'd0 && c0 != 4'd0)", "1'b0", 'a compare to v0 overtakes a product in the copy'),
    ("(mul || c0 <= 4'd6)", "1'b1", 'a sum to v0 forgets the product before it'),
    ("c0 <= c.nc ? 4'd9 : mul ? 4'd8 : 4'd5;", "c0 <= c.nc ? 4'd9 : 4'd5;", 'v0 from the multiplier'),
    ("u2 = ph != P_BEAT || c.u2;", "u2 = ph == P_BEAT && c.u2;", 'no hazard on vd of a compare'),
    ("wr = ph != P_BEAT || c.wr;", "wr = ph == P_BEAT && c.wr;", 'the mask\'s write not seen by those after it'),
    ("h[1].v <= go && wr &&", "h[1].v <= c_v && wr &&", 'a beat held up counted as given (cycles only)'),
    # E
    ("e_t  <= (kd == (c.rd ? c.k0 >> 1 : c.k0) ? c.tf : '1) &", "e_t  <= c.tf &", 'vstart\'s bytes left out in every beat'),
    ("(!e_men || mb[i])", "1'b1", 'masks ignored'),
    ("m  = e_m1 ? '1 : e_mm ? mb : '0;", "m  = e_m1 ? '1 : mb;", 'a carry in without one'),
    ("o_en[g]  <= (e_and || e_or) ? 8'hFF : 8'(en >> ((8 * g) >> e_es));", "o_en[g]  <= (e_and || e_or) ? 8'hFF : 8'(en);", 'lane 1 enabled as lane 0'),
    ("o_m[g]   <= 8'(m >> ((8 * g) >> e_sew));", "o_m[g]   <= 8'(m >> (8 * g));", 'lane 1\'s mask bits at SEW 16 up'),
    ("if (k == KW'(i)) t |= BB'(v[BB/4*i +: BB/4]);", "if (k == KW'(i)) t |= BB'(v[BB/4*(i%8) +: BB/4]);", 'SEW 32, LMUL 8: the mask of the upper registers'),
    ("x = e_and ? ~ca[64*g +: 64] :", "x = e_and ? '0 :", 'bits of elements not enabled cleared'),
    ("cb[64*g +: 64] & ca[64*g +: 64];", "cb[64*g +: 64];", 'old bits of other compares written'),
    ("(((8 * g) >> p[5].sew) + e) % BB", "((8 * g) + e) % BB", 'lane 1\'s compares at SEW 16 up'),
    ("else if (e_gb) ca[j] <= 1'b0;", "", 'the enables of the compare before'),
    ("if (w_v && !w_t[0] && w_vd == AW'(w)", "if (w_v && w_vd == AW'(w)", 'a mask\'s two steps seen in the copy'),
    ("(vm0[MW*w +: MW] & ~ca) | (cb & ca);", "(cb & ca);", 'the copy: bits of elements not enabled'),
    # vmv.x.s, idle
    ("2'd1:    r_d <= {{48{w_d[0][15]}}, w_d[0][15:0]};", "2'd1:    r_d <= {48'd0, w_d[0][15:0]};", 'vmv.x.s: the sign at SEW 16'),
    ("fl <= {fl[10:0], go || lgo || sgo || pm_busy};", "fl <= {8'd0, fl[2:0], go || lgo || sgo || pm_busy};", 'idle too early'),
    # loads and stores (P2 V2): their places against the arithmetic's and each other's
    ("(u1 && in_g(a1, lc.vd, lk, lc.kl))", "1'b0", 'vs1 read before the older load'),
    ("(u2 && in_g(a2, lc.vd, lk, lc.kl))", "1'b0", 'vs2 read before the older load'),
    ("(u3 && in_g(a3, lc.vd, lk, lc.kl))", "1'b0", 'the addend read before the older load'),
    ("(wr && in_g(ad, lc.vd, lk, lc.kl))", "1'b0", 'the older load over the arithmetic\'s result'),
    ("(c.m0 && ph == P_BEAT && lc.vd == 5'd0)", "1'b0", 'a mask read before the load of v0'),
    ("(wr && lc.m0 && rg(ad) == 5'd0)", "1'b0", 'v0 written before the older masked load'),
    ("in_g(ad, sc.vd, sk, sc.kl)", "1'b0", 'the older store\'s data overwritten'),
    ("|| (sc.m0 && rg(ad) == 5'd0))) mhz", ")) mhz", 'the older store\'s mask overwritten'),
    ("(c.wr && in_g(la, c.vd, kd, c.kld))", "1'b0", 'the load overtakes the arithmetic to the same register'),
    ("(c.cmp && rg(la) == c.vd) ||", "", 'the load overtakes a compare to the same register'),
    ("(c.u1 && in_g(la, c.vs1, k1, c.kl1))", "1'b0", 'the load over a vs1 not read yet'),
    ("(c.u2 && in_g(la, c.vs2, k2, c.kl2))", "1'b0", 'the load over a vs2 not read yet'),
    ("(c.u3 && in_g(la, c.vs3, k, c.kl))", "1'b0", 'the load over an addend not read yet'),
    ("(c.m0 && rg(la) == 5'd0)", "1'b0", 'the load over the arithmetic\'s mask'),
    ("(lc.m0 && (c.wr || c.cmp) && c.vd == 5'd0)", "1'b0", 'the load\'s mask before the older write of v0'),
    ("in_g(la, sc.vd, sk, sc.kl)", "1'b0", 'the load over the older store\'s data'),
    ("|| (sc.m0 && rg(la) == 5'd0))) x", ")) x", 'the load over the older store\'s mask'),
    ("h[i].a == la && (h[i].n || (h[i].mul && i <= 7) || i <= 4)) x = 1'b1;", "1'b0) x = 1'b1;", 'the load before a result still in the lanes'),
    ("(h[7].u && h[7].mul && !h[7].n && h[7].a[0] == la[0])", "1'b0", 'two writes to a bank'),
    ("if (lc.m0 && c0 != 4'd0) x = 1'b1;", "", 'the load\'s mask before v0\'s copy is up to date'),
    ("(c.wr && in_g(sa, c.vd, kd, c.kld))", "1'b0", 'the store before the older arithmetic'),
    ("(c.cmp && rg(sa) == c.vd)", "1'b0", 'the store before the older compare'),
    ("(sc.m0 && (c.wr || c.cmp) && c.vd == 5'd0)", "1'b0", 'the store\'s mask before the older write of v0'),
    ("in_g(sa, lc.vd, lk, lc.kl)", "1'b0", 'the store before the older load'),
    ("(sc.m0 && lc.vd == 5'd0)", "1'b0", 'the store\'s mask before the load of v0'),
    ("h[i].a == sa && (h[i].n || (h[i].mul && i <= 7) || i <= 4)) y = 1'b1;", "1'b0) y = 1'b1;", 'the store before a result still in the lanes'),
    ("if (h[1].ac && h[1].a3 == sa[0]) y = 1'b1;", "", 'the read port the accumulator uses'),
    ("if (sc.m0 && c0 != 4'd0) y = 1'b1;", "", 'the store\'s mask before v0\'s copy is up to date'),
    ("x = !lb_v;", "x = 1'b0;", 'a load\'s beat not there yet'),
    ("y = !sb_rdy;", "y = 1'b0;", 'no room for a store\'s beat'),
    ("(lk == lc.k0 ? lc.tf : '1) & (lk == lc.kl ? lc.tl : '1)", "(lk == lc.kl ? lc.tl : '1)", 'a load writes elements before vstart'),
    ("(sk == sc.k0 ? sc.tf : '1) & (sk == sc.kl ? sc.tl : '1)", "(sk == sc.k0 ? sc.tf : '1)", 'a store writes past vl'),
    ("q[i] = t[i] && (!m || b[i >> sw]);", "q[i] = t[i];", 'masks of loads and stores ignored'),
    ("if (le_v && le_a == AW'(w)) for", "if (1'b0) for", 'a load of v0 not in the copy'),
    ("if (!l_v || l_end) begin lc <= f0;", "if (!l_v) begin lc <= f0;", 'a load right behind another one'),
    ("if (!s_v || s_end) begin sc <= f0;", "if (!s_v) begin sc <= f0;", 'a store right behind another one'),
    # P2 V3: passes, what widens and narrows
    ("|| (h[4].u && h[4].n))) hz", ")) hz", 'a sum and N\'s result in W'),
    ("if (mul && !(c.nc && (c.hv || c.np == 2'd0)) && h[1].u && h[1].n) hz = 1'b1;", "", 'a product and N\'s result in W'),
    ("(h[i].n ? (i <= 5 || mul)", "(h[i].n ? (i <= 4 || mul)", 'the ALU takes N\'s result a cycle early'),
    ("(h[i].n ? (i <= 5 || mul)", "(h[i].n ? (i <= 5)", 'the multiplier takes N\'s result a cycle early'),
    ("(h[i].n || (h[i].mul && i <= 3)) && h[i].a == ad)", "(h[i].mul && !h[i].n && i <= 3) && h[i].a == ad)", 'the ALU overtakes N\'s result to the same register'),
    ("c0 <= c.nc ? 4'd9 :", "c0 <= c.nc ? 4'd8 :", 'v0 from N'),
    ("(h[8].u && h[8].n && h[8].a[0] == la[0])", "1'b0", 'N\'s result and a load to a bank'),
    ("go  = c_v && (!p0 || (!hz && !mhz));", "go  = c_v && !hz && !mhz;", 'a pass that waits'),
    ('h[1].n <= c.nc && (pl || c.hv);', 'h[1].n <= c.nc && pl;', "the first half's write not known"),
    ("d.kl1 = d.kl >> d.r1;", "d.kl1 = d.kl >> 1 >> d.r1;", 'the last beat of a half: over the load'),
    ("k1 = k >> c.r1;", "k1 = k >> (c.r1 != 0);", 'vzext.vf4\'s beat'),
    ("d.nc  = shr || d.hv || in_op == SMUL;", "d.nc  = shr || d.hv;", 'smul at SEW 64: in W a cycle early'),
    ("d.acc = in_op[6:4] == 3'd1 && in_op != MUL || in_op == WMACC;", "d.acc = in_op[6:4] == 3'd1 && in_op != MUL;", 'wmacc: the accumulator\'s read port'),
    # ... M4_VPERM's turn
    ("(qz && !c_v && !l_v && !s_v)", "(!c_v && !l_v && !s_v)", 'M4_VPERM begins before what is on its way is there'),
    ("pop = fn != 2'd0 && !pm_busy &&", "pop = fn != 2'd0 &&", 'the next one while M4_VPERM runs'),
    ("if (h[i].v && (h[i].n || (h[i].mul && i <= 7) || i <= 4)) qz <= 1'b0;", "if (h[i].v && !h[i].mul && i <= 4) qz <= 1'b0;", 'M4_VPERM begins before a product is there'),
    ('(qz && !c_v && !l_v && !s_v)', '(qz && !c_v && !s_v)', 'M4_VPERM beside a load'),
    ("(f0.none && !f0.xs) ||", "f0.none ||", 'vcpop.m, vfirst.m at vl 0'),
    ("in_op[4:0] == 5'd10 || in_op[4:0] == 5'd11 ||", "in_op[4:0] == 5'd10 ||", 'slidedown: a large offset cut'),
]
PMUT = [
    # M4_VPERM: G, P
    ("k_t'(sl && |r_n);", "k_t'(0);", 'a slide that is no whole beats: the last beat'),
    ("sb ? 2'd2 : (ga16 && sew == 2'd0)", "sb ? 2'd2 : (1'b0)", 'vrgatherei16 at SEW 8: half the indices'),
    ("ml_n <= sx ? '0 : NW'(jl);", "ml_n <= sx ? '0 : NW'(jl >> 1);", 'vrgather: half the group'),
    ("wid ? 2 * NL - 1 : NL - 1", "wid ? NL - 1 : NL - 1", 'vwredsum: half of each beat'),
    ('r_n = up ? -t : t; end', "r_n = '0; end", "slides: the last beat's second half"),
    ("sew == 2'd2 ? k[KW-1:0] >> 1 : k[KW-1:0] >> 2);", "sew == 2'd2 ? k[KW-1:0] >> 1 : k[KW-1:0] >> 1);", 'vrgatherei16 at SEW 64: the indices\' beat'),
    ("dwt <= dv && k != ke;", "dwt <= 1'b0;", 'the next beat to divide before its time'),
    ("return ml || (ga && !sx) ||", "return ml || ga ||", 'a scalar index read as a register'),
    ("pr_t <= k[KW-1:0] == kl ? tl : '1;", "pr_t <= '1;", 'elements after vl counted'),
    ("mk && (red || sb || cp || fi || io)", "mk && (red || sb || cp || fi)", 'viota under a mask'),
    ("mk && (red || sb || cp || fi || io)", "mk && (sb || cp || fi || io)", 'a reduction under a mask'),
    # T
    ("ia <= fn == 3'd5 || fn == 3'd6;", "ia <= fn == 3'd6;", 'vmnor'),
    ("o_or <= fn == 3'd2 || fn == 3'd4 || fn == 3'd5;", "o_or <= fn == 3'd2 || fn == 3'd5;", 'vmorn'),
    ("n == (KW+4)'(kl) ? tl : '0;", "n == (KW+4)'(kl) ? '1 : '0;", 'mask logic writes past vl'),
    ("zb[i] <= tq[3].j[KW+1] || tq[3].j[KW] ||", "zb[i] <=", 'slidedown past LMUL 8'),
    ("(tq[3].j[KW-1:0] & ~jl) != '0 ||", "", 'slidedown past VLMAX'),
    ("(4'(LB) > 4'(lv) + 4'd2 && (LB'(i) >> (4'(lv) + 4'd2)) != '0)", "1'b0", 'slidedown past a VLMAX inside the beat'),
    ("if (op == S1UP) xi[i] <= tq[3].j[KW+1];", "", 'vslide1up without the scalar'),
    ("xk <= k_t'(kl) + k_t'(tl[BB-1]);", "xk <= k_t'(kl);", 'vslide1down: the scalar at a beat\'s end'),
    ("2'd1:    xt <= {a[BB-3:0], 2'b11} & ~a;", "2'd1:    xt <= {a[BB-2:0], 1'b1} & ~a;", 'vslide1down at SEW 16'),
    ('h1[e] = nz[2*e + 1];', "h1[e] = 1'b0;", 'vrgather at SEW 16: a large index'),
    ("if (ix[i][j] && 4'(j) >= 4'(lv) + 4'd2) o = 1'b1;", "if (ix[i][j] && 4'(j) > 4'(lv) + 4'd2) o = 1'b1;", 'vrgather: index VLMAX'),
    ("4'(i) + 4'(sew) >= 4'(lv) + 4'd2) xo <= 1'b1;", "4'(i) + 4'(sew) > 4'(lv) + 4'd2) xo <= 1'b1;", 'vrgather.vx: index VLMAX'),
    ('t.e[0] != (i >= BB / 2)', 't.e[0] != (i < BB / 2)', 'vrgatherei16 at SEW 8: the halves'),
    ("ch[BB/2*int'(t.k[0]) +: BB/2]", 'ch[0 +: BB/2]', 'SEW 16: the mask\'s bits of the later beats'),
    ("ck[i] & ek[i];", "ck[i];", 'bits not enabled counted'),
    # B
    ("se[i]  <= sl ? LB'(i) + r :", "se[i]  <= sl ? LB'(i) :", 'a slide by whole beats only'),
    ('!ixo[i] && !o && ix', 'ix', 'an index out of range taken'),
    ("(co) n <= n + (VW+1)'(tk);", "(co) n <= n + (VW+1)'(1);", 'vcompress: every element'),
    ("3'(c4[1]) + 3'(c4[2]) + 3'(c4[3]));", "3'(c4[1]) + 3'(c4[2]));", 'viota: the fourth element'),
    ("v4[3] <= 8'(n + (VW+1)'(2'(c4[0]) + 2'(c4[1]) + 2'(c4[2])));", "v4[3] <= 8'(n + (VW+1)'(2'(c4[0]) + 2'(c4[1])));", 'viota: the third element\'s bit'),
    ("if (!fd) fp <=", "fp <=", 'vfirst.m: a later one'),
    ("fd <= fd || |C;", "fd <= |C;", 'vmsbf.m: the beats after the first bit'),
    ("op == SIF ? lw :", "op == SIF ? lw & ~C :", 'vmsif as vmsbf'),
    ("cx[i] <= co ? tk && LB'(i >> sew) == nl", "cx[i] <= co ? tk && LB'(i >> sew) <= nl", 'vcompress: an element written over those before it'),
    # X, D, W
    ("{1'b0, LB'(i)} + {1'b0, r} >= (LB+1)'(BB);", "{1'b0, LB'(i)} + {1'b0, r} > (LB+1)'(BB);", 'slides: the first byte of the later beat'),
    ("!sl && !cx[i] ? 8'd0 :", "1'b0 ? 8'd0 :", 'vrgather: out of range not 0'),
    ("(s > lo_k ? '1 : s == lo_k ? lo_t : '0)", "'1", 'slideup writes below the offset'),
    ("s == lo_k ? lo_t : '0);", "s == lo_k ? '1 : '0);", 'slideup writes below the offset in its beat'),
    ("(c.last && cwn != '0)", "1'b0", 'vcompress: the last beat'),
    ("cw || LB'(i >> sew) < cwn;", "1'b1;", 'vcompress: past the last element'),
    ("ga, io:  begin w_v = c.v && c.ls_k; w_t = w_k == kl ? tl : '1; end", "ga, io:  begin w_v = c.v && c.ls_k; w_t = '1; end", 'vrgather past vl'),
    ('sv = (sr & sc) | (sv & ~sc);', 'sv = sr;', 'vmsbf.m writes what is masked out'),
    ("for (int i = 0; i < BB; i++) w_t[i] = i < (1 << us); end", "w_t = '1; end", 'a reduction writes the whole word'),
    ("pw_m = mk && (sl || ga || io || dv);", "pw_m = mk && (sl || ga || io);", 'a division under a mask'),
    ("px_d <= cp ? 64'(n) : fd ? 64'(fp) : '1;", "px_d <= cp ? 64'(n) : 64'(fp);", 'vfirst.m: none'),
    ("us <= sew + 2'(wid);", "us <= sew;", 'vwredsum: sums of SEW'),
    # U
    ("p[9*i] = ebot(i, s) ? ci[i] : 1'b1;", "p[9*i] = ci[i];", 'the carry between bytes'),
    ("{!etop(i, sew), 7'h7F}", "8'h7F", 'vredmin: the neutral element at SEW 16 up'),
    ("{{8{s[8*i + 7] & op[0]}}, s[8*i +: 8]}", "{8'd0, s[8*i +: 8]}", 'vwredsum of SEW 8: signs'),
    ("h_v && he[i] ? H[8*i +: 8]", "h_v ? H[8*i +: 8]", 'a reduction of elements not enabled'),
    ('if (u2_l) y = up_r;', 'if (u2_l) y = id;', 'one of the two sums lost'),
    ("(fo == 3'd2 && us == 2'd1) ||", "", 'a fold too many at SEW 16'),
    ("3'd3:    y = {56'd0, ur[15:8]};", "3'd3:    y = id;", 'SEW 8: the last fold'),
    ('default: y = MR[63:0];', 'default: y = id;', 'vs1\'s element left out'),
    ('(r_sg && a1[8*i + 7] == b1[8*i + 7]) ?', "1'b0 ?", 'vredmax unsigned'),
    ("s = ov(g2 ^ {8{r_max}}, us) & {8{r_mm}};", "s = ov(g2, us) & {8{r_mm}};", 'vredmax as vredmin'),
    # the division
    ("dc[i] = EZ[9*i + 8] | et[i];", "dc[i] = EZ[9*i + 8] & !et[i] & !DR[8*i];", 'the quotient\'s bits'),
    ("dc = ov(dc, us);", "", 'the bytes of an element decided one by one'),
    ('nr1 <= rem ? n1[!ds[0]] :', 'nr1 <= rem ? n1[!ds[0]] ^ n2[!ds[0]] :', 'the remainder\'s sign'),
    ('(n1[!ds[0]] ^ n2[!ds[0]]) & ~vzo;', '(n1[!ds[0]] ^ n2[!ds[0]]);', 'by 0: the quotient turned'),
    ("sgd <= op[0] && dv;", "sgd <= dv;", 'vdivu signed'),
    ("de  <= 8'd7 + (8'd16 << us);", "de  <= 8'd7 + (8'd8 << us);", 'half the bits'),
    ("w_t = dk == kl ? tl : '1; end", "w_t = '1; end", 'a division past vl'),
    ("n1[!ds[0]] <= hs;", "n1[ds[0]] <= hs;", 'the signs of the other part'),
    ("assign d_h2 = dr && ds[7:1] == 7'd1;", "assign d_h2 = dr && ds == 8'd2;", 'the second part by its dividend'),
    ("rs[16] = (DQ[23] & uh[0]) | (DQ[31] & uh[1]) |", "rs[16] = (DQ[23] & uh[0]) | (DQ[23] & uh[1]) |", 'SEW 16: the bit that goes in'),
    ("dv && dr && ds == 8'd3 && rl;", "dv;", 'the next beat over the divisors'),
    ("w_t[i] = 3'(i / (BB/8)) <= c.k[2:0];", "w_t[i] = 1'b1;", 'vmsbf.m: the bytes after the last beat'),
    ("(4'(p0) + 4'(p1));", "(4'(p0));", 'vcpop.m: half the bits'),
    ("h2[e] = !ga16 ? |nz[4*e + 1 +: 3]", "h2[e] = !ga16 ? nz[4*e + 1]", 'vrgather at SEW 32: a very large index'),
    ("ixo[i] <= h2[i/4] | (|v2[i/4][7:6]);", "ixo[i] <= h2[i/4];", 'vrgather at SEW 32: index 64 to 255'),
]
def run_(i):
    a, b, w = (MUT + PMUT)[i]
    B = 'M4_VPERM' if i >= len(MUT) else 'M4_VSEQ'; S = SRC[B]
    d = os.path.join(H, 'obj_dir_m%d' % i); shutil.rmtree(d, ignore_errors=True); os.makedirs(d)
    if S.count(a) != 1: shutil.rmtree(d); return i, 'NOT APPLIED %d' % S.count(a), w
    open('%s/%s.sv' % (d, B), 'w').write(S.replace(a, b))
    r = subprocess.run([os.path.join(H, 'run.sh'), '1'], capture_output=True, text=True, timeout=900,
                       env=dict(os.environ, OBJ=d + '/obj', NL='2', QB='1', **{'PERM' if B == 'M4_VPERM' else 'SEQ': '%s/%s.sv' % (d, B)}))
    o = r.stdout + r.stderr
    s = 'detected' if r.returncode and ('ERROR' in o or 'M4_VLANE: ' in o) else 'BUILD' if 'instructions' not in o else 'NOT DETECTED'
    shutil.rmtree(d, ignore_errors=True)
    return i, s, w
def run(i):
    try: r = run_(i)
    except subprocess.TimeoutExpired: r = i, 'NO END', (MUT + PMUT)[i][2]
    print('%2d %-12s %s' % r, flush=True)
    return r
if __name__ != '__main__': sys.argv = sys.argv[:1]
L_ = [int(x) for x in sys.argv[1:]] or list(range(len(MUT + PMUT)))
with ThreadPoolExecutor(int(os.environ.get("J", "6"))) as ex: res = sorted(ex.map(run, L_))
sum_ = '%d of %d detected\n' % (sum(s == 'detected' for _, s, _ in res), len(res))
out = '\n'.join('%2d %-12s %s' % r for r in res) + '\n' + sum_
print(sum_, end='')
if len(sys.argv) == 1: open(os.path.join(H, 'results.txt'), 'w').write(out)
