`timescale 1ns/1ps
//---------------------------------------------------------------------------
// M4_PKG : types shared by mmRISC-4's core (P1)
//
//   uop_t   a decoded µop, as M4_DECODE gives it to renaming (R1) and as the
//           payload follows it to dispatch. The fields after `inst` are
//           mmRISC-2's CORE_DEC record (mmRISC-3's OOO_DEC took the same), so
//           M4_EXU's ALU encoding (alu_op, word, a_uw, a_shift) is CORE_DEC's
//
//   cls     where the µop goes (Doc/TARGET_SPEC_J.md 4.2: integer issue 5)
//     C_ALU   any of the 3 ALU queues
//     C_BR    a branch, jal or jalr: ALU ports 0 or 1 (they compare)
//     C_X0    behind ALU 0: the slow ALU, multiply, divide, mulh / clmul, CSR,
//             system (fence, fence.i, sfence.vma, mret, sret, wfi: at the ROB
//             head)
//
//   x0k     which unit of the x0 port (P1 S1.3; 0 for a system µop or not x0)
//     X_ALUR  the slow ALU (M4_ALU's others: register shifts, slli.uw,
//             rotations, min / max, clz / ctz / cpop, orc.b, rev8, bset /
//             bclr / binv, bext), pipelined
//     X_MUL   mul, mulw: the pipelined multiplier
//     X_MDU   mulh*, div*, rem*, clmul*: M4_MDU, one at a time
//     C_LD    an integer or FP load (memory queue)
//     C_ST    an integer or FP store (memory queue)
//     C_AMO   AMO / LR / SC, cbo.zero: the memory queue, at the ROB head
//     C_FP    the FPU (not a load or store)
//     C_NONE  never issued: an exception at decode (illegal, ecall, ebreak)
//
//   dsp_t   what of a µop goes on past renaming (M4_RENAME's payload, then
//           the issue queues' and the ROB's): where it is, what it does
//---------------------------------------------------------------------------
package M4_PKG;

    localparam int VA = 39;
    // the I$: 4 ways of 64 << IXB sets; its index has IXB bits of the virtual address above the
    // page (1: 32 KB, 2: 64 KB, 3: 128 KB. P1 8.30: Linux's boot asks for more than 32 KB, and
    // 128 KB makes M4_FETCH slower in ASAP7)
    localparam int IXB = 2;
    // debug mode (P1 S3.4): where M4_DBG's instructions are fetched
    localparam logic [VA-1:1] DBG_PC = 38'h400;      // 0x800

    // the cacheable memory: 0x8000_0000 up to 0x1_0000_0000 (mmRISC-3's CBASE / CTOP);
    // everything else is a device: in program order at the ROB head, once (P1 S2.3)
    function automatic logic uncached(input logic [39:31] pa);
        return pa != 9'd1;
    endfunction

    // no memory and no device (P1 S3.3): from 4 GB on. Any access there is an access fault
    function automatic logic nomem(input logic [39:32] pa);
        return pa != 8'd0;
    endfunction

    // Sv39 (P1 S3.2): an entry's perm (M4_MMU: {NX, NW, NR, X, W, R, U}; N*: PMP or the memory map
    // forbids it, S3.3) against an access: a fetch (f), a store or an atomic (s), else a load; in U
    // mode (um) or S mode; {access fault, page fault}
    function automatic logic [1:0] tlb_chk(input logic [6:0] p, input logic f, input logic s, input logic um, input logic sum, input logic mxr);
        logic w, ok;
        w  = p[2] && !p[1];                              // the walk's own access fault
        ok = (um ? p[0] : (!p[0] || (sum && !f))) && (f ? p[3] : s ? p[2] : (p[1] || (mxr && p[3])));
        return {w || (ok && (f ? p[6] : s ? p[5] : p[4])), !w && !ok};
    endfunction

    // the memory operations of the serial unit (M4_SER, M4_DMISS's at_op): CORE_DEC's
    // command for LR, SC and the AMOs, and cbo.zero
    localparam logic [3:0] AT_LR = 4'd2, AT_SC = 4'd3, AT_SWAP = 4'd4, AT_ADD = 4'd5, AT_XOR = 4'd6, AT_AND = 4'd7,
                           AT_OR = 4'd8, AT_MIN = 4'd9, AT_MAX = 4'd10, AT_MINU = 4'd11, AT_ZERO = 4'd13,
                           AT_PT = 4'd14,      // (M4_DMISS alone) M4_MMU's read of a page table's entry, the debugger's read
                           AT_DW = 4'd15;      // (M4_DMISS alone) the debugger's write (P1 S3.4)
    // an AMO's new value: a the old one, b rs2, both with a word sign-extended (that keeps
    // the unsigned order too)
    function automatic logic [63:0] amo_calc(input logic [3:0] op, input logic [63:0] a, input logic [63:0] b);
        logic lt;
        lt = (a[63] != b[63]) ? ((op == AT_MIN || op == AT_MAX) ? a[63] : b[63]) : a[62:0] < b[62:0];
        case (op)
            AT_SWAP: return b;
            AT_ADD:  return a + b;
            AT_XOR:  return a ^ b;
            AT_AND:  return a & b;
            AT_OR:   return a | b;
            AT_MIN, AT_MINU: return lt ? a : b;
            default: return lt ? b : a;
        endcase
    endfunction

    localparam logic [2:0] C_ALU = 3'd0, C_BR = 3'd1, C_X0 = 3'd2, C_LD = 3'd3,
                           C_ST  = 3'd4, C_AMO = 3'd5, C_FP = 3'd6, C_NONE = 3'd7;
    // the system µops (M4_SYS; P1 S3.1)
    localparam logic [2:0] Y_CSR = 3'd0, Y_MRET = 3'd1, Y_SRET = 3'd2, Y_WFI = 3'd3, Y_SFENCE = 3'd4,
                           Y_VSET = 3'd5, Y_VELS = 3'd6;         // vsetvl (P2 V1.3); a vector load or store by elements (M4_VELS: P2 V4)
    localparam logic [1:0] X_NONE = 2'd0, X_ALUR = 2'd1, X_MUL = 2'd2, X_MDU = 2'd3;

    // ---- floating point (P1 S4.1): the formats (the ISA's fmt), the operations of M4_FMA, M4_FDS
    //      and M4_FMSC. 0 to 23 are CORE_DEC's fp_op; 20 is every FP to FP conversion
    localparam logic [1:0] FF_S = 2'd0, FF_D = 2'd1, FF_H = 2'd2;
    localparam logic [4:0] FO_ADD = 5'd0, FO_SUB = 5'd1, FO_MUL = 5'd2, FO_DIV = 5'd3, FO_SQRT = 5'd4,
                           FO_MADD = 5'd5, FO_MSUB = 5'd6, FO_NMSUB = 5'd7, FO_NMADD = 5'd8,
                           FO_SGNJ = 5'd9, FO_SGNJN = 5'd10, FO_SGNJX = 5'd11, FO_MIN = 5'd12, FO_MAX = 5'd13,
                           FO_EQ = 5'd14, FO_LT = 5'd15, FO_LE = 5'd16, FO_CLASS = 5'd17, FO_MVXF = 5'd18,
                           FO_MVFX = 5'd19, FO_CVTFF = 5'd20, FO_CVTFI = 5'd22, FO_CVTIF = 5'd23,
                           FO_LI = 5'd24, FO_MINM = 5'd25, FO_MAXM = 5'd26, FO_LEQ = 5'd27, FO_LTQ = 5'd28,
                           FO_ROUND = 5'd29, FO_ROUNDNX = 5'd30, FO_CVTMOD = 5'd31;     // Zfa

    // the unit of an FP operation (P1 S4.2): M4_FMA, M4_FDS (rounded in M4_FMA), else M4_FMSC
    function automatic logic fo_fma(input logic [4:0] o);
        return o <= FO_MUL || (o >= FO_MADD && o <= FO_NMADD) || o == FO_CVTFF || o == FO_CVTFI;
    endfunction
    function automatic logic fo_fds(input logic [4:0] o);
        return o == FO_DIV || o == FO_SQRT;
    endfunction
    // a µop with operands or a result in the other register file (dsp_t.fk; P1 S4.2): two halves,
    // one in ALU queue 0, one in the FP queue
    // (P2 V1.3: or in M4_VFE: a half in ALU queue 0 that gives it a scalar operand, or writes rd)
    localparam logic [2:0] FK_NONE = 3'd0, FK_IF = 3'd1, FK_FI = 3'd2,     // integer to FP, FP to integer
                           FK_VX = 3'd4, FK_XV = 3'd5;                     // integer to vector, vector to integer

    // ---- vectors (P2 V1.3). A vtype's low 8 bits {vma, vta, vsew 3, vlmul 3} and any bit above them: {illegal,
    //      log2 of VLMAX} (VLEN 256: 2 .. 8)
    localparam int VLG = 8;
    function automatic logic [4:0] vt_lg(input logic [7:0] t, input logic [2:0] r);
        logic       ill;
        logic [3:0] g;
        ill = (|r) || t[5] || (t[2] && t[4:3] >= t[1:0]);     // (SEW > LMUL * 64)
        g   = 4'(VLG - 3) + {t[2], t[2:0]} - 4'(t[4:3]);
        return {ill, g};
    endfunction

    // a value as the units see it. sig: the hidden bit and the fraction, left aligned (a subnormal is
    // not normalized: its hidden bit is 0); ex: the biased exponent, a subnormal's 1. A narrow value
    // that is not NaN boxed is the canonical NaN
    typedef struct packed {
        logic        s, zero, inf, nan, snan;
        logic [10:0] ex;
        logic [52:0] sig;
    } fpv_t;
    function automatic fpv_t fp_unpack(input logic [63:0] v, input logic [1:0] f);
        fpv_t        r;
        logic [10:0] e;
        logic [51:0] fr;
        logic        box, ones, ez, fz;
        case (f)
            FF_D:    begin box = 1'b1;       r.s = v[63]; e = v[62:52];        fr = v[51:0];          ones = &v[62:52]; end
            FF_S:    begin box = &v[63:32];  r.s = v[31]; e = {3'd0, v[30:23]}; fr = {v[22:0], 29'd0}; ones = &v[30:23]; end
            default: begin box = &v[63:16];  r.s = v[15]; e = {6'd0, v[14:10]}; fr = {v[9:0], 42'd0};  ones = &v[14:10]; end
        endcase
        ez     = e == 11'd0;
        fz     = fr == 52'd0;
        r.s    = r.s && box;
        r.zero = box && ez && fz;
        r.inf  = box && ones && fz;
        r.nan  = !box || (ones && !fz);
        r.snan = box && ones && !fz && !fr[51];
        r.ex   = {e[10:1], e[0] || ez};
        r.sig  = {!ez, fr};
        return r;
    endfunction
    function automatic logic [10:0] fp_bias(input logic [1:0] f);
        return f == FF_D ? 11'd1023 : f == FF_S ? 11'd127 : 11'd15;
    endfunction
    // a result in D's layout ({sign, exponent, fraction}, both fields at D's places) in its own, NaN boxed
    function automatic logic [63:0] fp_pack(input logic [1:0] f, input logic s, input logic [10:0] e, input logic [51:0] fr);
        case (f)
            FF_D:    return {s, e, fr};
            FF_S:    return {32'hffff_ffff, s, e[7:0], fr[51:29]};
            default: return {48'hffff_ffff_ffff, s, e[4:0], fr[51:42]};
        endcase
    endfunction
    // whether to round up: the last bit kept, the next one, the rest
    function automatic logic fp_inc(input logic [2:0] rm, input logic s, input logic l, input logic g, input logic r);
        case (rm)
            3'b000:  return g && (r || l);
            3'b010:  return s && (g || r);
            3'b011:  return !s && (g || r);
            3'b100:  return g;
            default: return 1'b0;
        endcase
    endfunction

    typedef struct packed {
        // where it is
        logic [VA-1:1] pc;
        logic [4:0]    ftq;        // its fetch block (the FTQ entry)
        logic          blast;      // the last instruction of its block
        logic          pt;         // predicted taken (the block's taken transfer)
        logic          rvc;
        logic [31:0]   inst;       // as fetched (an RVC one in the low 16 bits): mtval
        // what it is
        logic          ill;
        logic          ff;         // its fetch faulted (P1 S3.2; ill too): inst is {.., of its second half, an access fault}
        logic [2:0]    cls;
        logic [1:0]    x0k;        // C_X0: the unit (X_NONE: a system µop, or a vector one's half or nothing: vk)
        logic          ck;         // takes a checkpoint (a branch or jalr)
        logic          nonspec;    // only at the ROB head
        logic [4:0]    rd;         // 0: no integer register written
        logic [4:0]    rs1;
        logic [4:0]    rs2;
        logic          use_rs1;
        logic          use_rs2;
        logic [31:0]   imm;
        logic [5:0]    alu_op;
        logic          a_uw;
        logic [1:0]    a_shift;
        logic [1:0]    a_sel;
        logic          b_sel;
        logic          word_op;
        logic          is_branch;
        logic          is_jal;
        logic          is_jalr;
        logic [2:0]    br_op;
        logic [3:0]    mdu_op;
        logic [4:0]    mem_cmd;
        logic [1:0]    mem_size;
        logic          mem_signed;
        logic [7:0]    sys;        // fence, fence.i, cbo.zero, ecall, ebreak, mret, sret, wfi
        logic          is_sfence;
        logic          is_csr;
        logic [11:0]   csr_addr;
        logic [1:0]    csr_op;
        logic          csr_imm_sel;
        logic          csr_wr;
        logic          csr_rd;
        logic          is_fp;
        logic [4:0]    fp_op;
        logic [1:0]    fp_fmt;
        logic [1:0]    fp_dfmt;
        logic [2:0]    fp_rm;      // the dynamic one resolved
        logic [2:0]    use_fs;     // fs1, fs2, fs3 (bit 0: fs1)
        logic [4:0]    rs3;
        logic [4:0]    frd;
        logic          fp_we_rd;
        logic          fp_int_signed;
        logic          fp_int_w;
        logic          vc;         // goes to M4_VFE (P2 V1.3)
        logic [2:0]    vk;         // ... with a half in ALU queue 0: FK_VX, FK_XV
        logic          vsl;        // vsetvl, a system µop
        logic          vel;        // a vector load or store by elements, likewise (P2 V4)
    } uop_t;

    localparam logic [1:0] A_RS1 = 2'd0, A_PC = 2'd1, A_ZERO = 2'd2;    // CORE_DEC's a_sel

    typedef struct packed {
        logic [VA-1:1] pc;
        logic [4:0]    ftq;
        logic          blast;
        logic          pt;
        logic          rvc;
        logic [31:0]   inst;
        logic          ill;
        logic          ff;
        logic [2:0]    cls;
        logic [1:0]    x0k;
        logic [3:0]    mdu_op;
        logic          nonspec;
        logic [4:0]    rd;
        logic          s1v;        // rs1 read from a register (not x0, not pc / 0)
        logic          s2v;        // rs2 read from a register (not x0, not the immediate)
        logic [1:0]    a_sel;
        logic [31:0]   imm;
        logic [5:0]    alu_op;
        logic          a_uw;
        logic [1:0]    a_shift;
        logic          word_op;
        logic          is_branch;
        logic          is_jal;
        logic          is_jalr;
        logic [2:0]    br_op;
        logic          call;       // a jalr linking (rd x1 / x5): the RAS pushes
        logic          ret;        // a jalr returning (rs1 x1 / x5, not linking): the RAS pops
        logic [1:0]    mem_size;   // a load / store (P1 S2.1): 0 byte .. 3 double
        logic          mem_signed; // a load: sign-extended
        logic [3:0]    at_op;      // C_AMO: the operation (P1 S2.3)
        logic          fence;      // fence; fence.i
        logic          fencei;
        logic          sy;         // a system µop for M4_SYS (P1 S3.1), which one (Y_*)
        logic [2:0]    yop;
        logic          ecall;      // C_NONE: else an illegal instruction
        logic          ebreak;
        // floating point (P1 S4.2)
        logic          fq;         // goes into the FP queue (a store: for its data)
        logic          fst;        // an FP store
        logic          fld;        // an FP load
        logic          fwr;        // writes an FP register (rd)
        logic          iwr;        // ... an integer register
        logic [2:0]    fk;         // FK_*
        logic [4:0]    fop;        // FO_*
        logic [1:0]    ffmt;
        logic [1:0]    fdfmt;
        logic [2:0]    frm;
        logic [2:0]    fuse;       // fs1, fs2, fs3
        logic          fisg;
        logic          fiw;
        logic          vc;         // goes to M4_VFE (P2 V1.3)
    } dsp_t;

// TAGE (M4_FETCH's tables, M4_TRAIN's copies; P1 S2.4): a base table and 3 tagged ones of
// 1024 entries, an entry a 16-byte block: histories of 10, 30 and 80 blocks. The index and
// the tag: the block's address with the history folded (the same folds in both modules)
localparam int THL = 80;                         // the global history: a bit a block
localparam int TNT = 3;                          // the tagged tables
localparam int TEW = 34;                         // a tagged entry: {u 2, tag 8, 8 x 3 bits}
function automatic logic [9:0] tg_idx(input int j, input logic [9:0] b, input logic [THL-1:0] h);
    logic [9:0] f;
    int n;
    f = b;
    n = j == 0 ? 0 : j == 1 ? 10 : j == 2 ? 30 : THL;
    for (int i = 0; i < THL; i++) if (i < n) f[i % 10] ^= h[i];
    return f;
endfunction
function automatic logic [7:0] tg_tag(input int j, input logic [7:0] b, input logic [THL-1:0] h);
    logic [7:0] f;
    int n;
    f = b;
    n = j == 1 ? 10 : j == 2 ? 30 : THL;
    for (int i = 0; i < THL; i++) if (i < n) f[i % 8] ^= h[i];
    return f;
endfunction
endpackage : M4_PKG
