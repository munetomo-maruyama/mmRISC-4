//---------------------------------------------------------------------------
// M4_ALU.sv
//
// mmRISC-3's OOO_ALUF (RTL/CPU/OOO/OOO_ALUF of mmRISC-3) for mmRISC-4's L2
// prototype (Plan/P0_J.md 2.10), its ports unchanged. Changed for 125 MHz
// after the first Vivado run of M4_EXU (117 MHz, the loop through the adder):
//   - Zba (add.uw, sh1add .. sh3add(.uw)) has an adder of its own, so that
//     the main adder (add, sub, slt, a branch) has nothing in front of its
//     carry (the change of a was one LUT level between EX's mux and it)
//   - slt is one LUT after the carry out, and the sign of addw goes straight
//     into the last LUT of the upper half (each was 2 levels); what does not
//     wait for a carry is kept as nets of its own (e, e0), and the upper
//     half's adder is chosen by 2 bits, so that the last level is one LUT6
// OOO_ALUF's header follows.
//
// The ALU of one cycle at 100 MHz (Doc/STRATEGY.md 4.5 loop 2, Plan/OOC.md
// 28.6). Combinational; OOO_EXU decodes the operation in the stage before, so
// everything that selects comes from a register, and no selection depends on
// the operands but czero's and the comparisons' results.
//
// What is here is what CoreMark executes (Plan/model: slow2):
//   adder    add, sub, addw, subw, add.uw, sh1add .. sh3add(.uw); slt, sltu and
//            the comparison of a branch from its carry
//   logic    xor, or, and, andn, orn, xnor
//   shifter  slli, srli, srai and their word forms, bexti: by an immediate
//   the rest sext.b, sext.h, zext.h, czero.eqz, czero.nez
//
// Everything else is OOO_ALUR's, on queue 0 (OOO_EXU).
//
// The shifter is a rotation right, 3 stages of 4 to 1 with nothing in front, and
// a mask m, decoded from the immediate in the stage before (Plan/OOC.md 28.8): a
// bit of the result is the rotation's where m has a 1, the fill where it has a
// 0. A left shift by n rotates by 64 - n. srai's sign does not go through the
// rotation with its fan-out. The upper half of slliw is bit 31 of the rotation.
//
// The result is an AND-OR of the units: with all g_*, m at 0 it is 0, which is
// what a µop that writes nothing gives. The last level is one LUT a bit, the
// adder and the rotation on its inputs (Plan/OOC.md 28.7): what else makes a
// result, and extra (port 0's other results), comes in by o. So a word's sign
// extension is 2 levels after the sum: the upper half has its own g_addh, and
// takes bit 31 from sgn.
//
// czero (Vivado run 5 of M4_CORE, 108 MHz: the worst path was its zero test
// of b after the bypass, a 64-bit carry chain, then 3 LUTs with a fan-out of
// 51 before the last level): the test's result cz has a MAX_FANOUT of 16
// (synthesis copies its LUT), and is ANDed with a in e's LUT. e is one LUT a
// bit after the rotation: m & rot | o | a & cz, and in the upper half
// slliw's bit (sw, MAX_FANOUT 16 too), 6 inputs. rot and o (what does not
// wait for the rotation or b's test) are kept as nets of their own; cz and
// sw are not (KEEP can stop MAX_FANOUT's copies):
//   - run 6 had e in 2 LUTs, e_n then e: the rotation became the worst
//     path (107.6 MHz)
//   - run 7 (e in one, rot and cz_p only keep): Vivado merged cz_p's copies
//     (fan-out 64), took the rotation's last stage into e and so split e in
//     2 LUTs after czero's test, and sw (from rot[31]) was a LUT after the
//     rotation (106.5 MHz)
//   - run 8 (cz_p, 4 copies, dont_touch): synthesis kept the 4 nets but
//     drove 3 of them by LUT1s from the first, a LUT more (109.9 MHz)
// Run 30 of M4_CPU (99.4 MHz): the test of b moved in front of EX's mux, into M4_EXU: b_z is an input.
// sw is rot[31] of slliw, taken from r1 beside the rotation's last stage
// (r1[31], r1[47], r1[63] or r1[15] by amt[5:4], and g_slw: 7 inputs, 2
// LUTs and a MUXF7).
//---------------------------------------------------------------------------

`timescale 1ns/1ps

module M4_ALU
    (
        input  logic [63:0] a,
        input  logic [63:0] b,

        // the adder
        input  logic        inv,          // a - b: sub, slt, sltu, a branch
        input  logic        a_uw,         // a: the low half, zero extended
        input  logic [1:0]  a_shift,      // a: shifted left by this much
        // which unit gives the result
        input  logic        g_add,        // the lower half; the upper half:
        input  logic        g_addh,       //   the sum's
        input  logic        g_addw,       //   bit 31 of the sum (addw, subw)
        input  logic        g_log,
        input  logic [2:0]  lop,          // 0 xor, 1 or, 2 and, 3 andn, 4 orn, 5 xnor
        input  logic [63:0] m,            // the rotation's bits in the result
        input  logic        fill63,       // the others: bit 63 of a (srai)
        input  logic        fill31,       //   ... or bit 31 (sraiw, srliw by 0)
        input  logic        g_slw,        // slliw: the upper half is bit 31
        input  logic [5:0]  amt,
        input  logic        g_slt,
        input  logic        g_sltu,
        input  logic        g_zh,         // zext.h
        input  logic        g_sb,         // sext.b
        input  logic        g_sxh,        // sext.h
        input  logic        g_cz,         // czero
        input  logic        cz_n,         // czero.nez
        input  logic        b_z,          // b is 0 (M4_EXU: from the sources, beside its mux)
        input  logic [63:0] extra,        // ORed into the result

        output logic [63:0] result,
        output logic [63:0] sum,          // the adder's sum (jalr's target, an address)
        output logic        c_eq,         // a == b
        output logic        c_lt,         // with inv: a < b signed
        output logic        c_ltu         // with inv: a < b unsigned
    );

    // the adders: the main one (one LUT and carry per bit, nothing in front)
    // and Zba's (behind the change of a); zba is decoded from registers
    logic [63:0] az, as, sum2;
    logic [64:0] s65;
    logic        zba;
    always @(*) begin
        zba = a_uw || (a_shift != 2'd0);
        az  = a_uw ? {32'd0, a[31:0]} : a;
        case (a_shift)
            2'd1:    as = {az[62:0], 1'b0};
            2'd2:    as = {az[61:0], 2'd0};
            2'd3:    as = {az[60:0], 3'd0};
            default: as = az;
        endcase
        sum2  = as + b;
        s65   = {1'b0, a} + {1'b0, inv ? ~b : b} + {64'd0, inv};
        sum   = s65[63:0];
        c_ltu = !s65[64];
        c_lt  = c_ltu ^ a[63] ^ b[63];
        c_eq  = a == b;
    end

    // the logic unit: one LUT per bit
    logic [63:0] l;
    always @(*) begin
        case (lop)
            3'd0:    l = a ^ b;
            3'd1:    l = a | b;
            3'd2:    l = a & b;
            3'd3:    l = a & ~b;
            3'd4:    l = a | ~b;
            default: l = ~(a ^ b);
        endcase
    end

    // the rotation
    logic [63:0] r0, r1;
    (* keep = "true" *) logic [63:0] rot;
    always @(*) begin
        case (amt[1:0])
            2'd1:    r0 = {a[0],    a[63:1]};
            2'd2:    r0 = {a[1:0],  a[63:2]};
            2'd3:    r0 = {a[2:0],  a[63:3]};
            default: r0 = a;
        endcase
        case (amt[3:2])
            2'd1:    r1 = {r0[3:0],  r0[63:4]};
            2'd2:    r1 = {r0[7:0],  r0[63:8]};
            2'd3:    r1 = {r0[11:0], r0[63:12]};
            default: r1 = r0;
        endcase
        case (amt[5:4])
            2'd1:    rot = {r1[15:0], r1[63:16]};
            2'd2:    rot = {r1[31:0], r1[63:32]};
            2'd3:    rot = {r1[47:0], r1[63:48]};
            default: rot = r1;
        endcase
    end

    // slliw's upper half: rot[31] from r1
    (* max_fanout = 16 *) logic sw;
    always @(*) begin
        case (amt[5:4])
            2'd1:    sw = g_slw && r1[47];
            2'd2:    sw = g_slw && r1[63];
            2'd3:    sw = g_slw && r1[15];
            default: sw = g_slw && r1[31];
        endcase
    end

    // czero's zero test, the one late selection of many bits: its result,
    // copied by synthesis for each 16 bits of a
    (* max_fanout = 16 *) logic cz;
    always @(*) begin
        cz  = g_cz && (cz_n ? b_z : !b_z);
    end

    // the rest
    logic [63:0] x;
    (* keep = "true" *) logic [63:0] o;
    logic        fill, gs, flip, ga1, ga2;
    logic [1:0]  hs;
    always @(*) begin
        fill     = (fill63 && a[63]) || (fill31 && a[31]);
        x[7:0]   = (g_zh || g_sb || g_sxh) ? a[7:0] : 8'd0;
        x[15:8]  = (g_zh || g_sxh) ? a[15:8] : g_sb ? {8{a[7]}} : 8'd0;
        x[63:16] = g_sb ? {48{a[7]}} : g_sxh ? {48{a[15]}} : 48'd0;
        o   = ({64{g_log}} & l) | x | ({64{fill}} & ~m) | extra;
        ga1  = g_add && !zba;
        ga2  = g_add && zba;
        // the upper half's adder: 0 none, 1 the sum, 2 Zba's, 3 bit 31 of the sum (addw)
        hs   = g_addw ? 2'd3 : !g_addh ? 2'd0 : zba ? 2'd2 : 2'd1;
        // slt = gs & (carry out ^ flip)
        gs   = g_slt || g_sltu;
        flip = !(g_slt && (a[63] ^ b[63]));
    end

    // what does not wait for a carry, kept as nets of their own so that the
    // last level is one LUT after the adders (without them Vivado spread the
    // OR over 3 levels with the sum at the bottom: v3, 112 MHz)
    // e: one LUT a bit (m, rot, o, a, cz, and sw in the upper half)
    (* keep = "true" *) logic [63:0] e;
    (* keep = "true" *) logic        e0;
    always @(*) begin
        for (int i = 0; i < 64; i++)
            e[i] = (m[i] && rot[i]) || o[i] || (a[i] && cz) || (i >= 32 && sw);
        e0       = e[0] | (ga1 && sum[0]) | (ga2 && sum2[0]);
    end

    // the last level: one LUT a bit
    always @(*) begin
        result[31:0] = e[31:0] | ({32{ga1}} & sum[31:0]) | ({32{ga2}} & sum2[31:0]);
        result[0]    = e0 | (gs && (s65[64] ^ flip));
        for (int i = 32; i < 64; i++)
            case (hs)
                2'd1:    result[i] = e[i] | sum[i];
                2'd2:    result[i] = e[i] | sum2[i];
                2'd3:    result[i] = e[i] | sum[31];
                default: result[i] = e[i];
            endcase
    end

endmodule : M4_ALU
