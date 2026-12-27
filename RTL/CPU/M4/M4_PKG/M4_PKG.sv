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
    localparam logic [2:0] Y_CSR = 3'd0, Y_MRET = 3'd1, Y_SRET = 3'd2, Y_WFI = 3'd3, Y_SFENCE = 3'd4;
    localparam logic [1:0] X_NONE = 2'd0, X_ALUR = 2'd1, X_MUL = 2'd2, X_MDU = 2'd3;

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
        logic [1:0]    x0k;        // C_X0: the unit (X_NONE: a system µop)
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
        logic          fp_fmt;
        logic [2:0]    fp_rm;
        logic [2:0]    use_fs;     // fs1, fs2, fs3 (bit 0: fs1)
        logic [4:0]    rs3;
        logic [4:0]    frd;
        logic          fp_we_rd;
        logic          fp_int_signed;
        logic          fp_int_w;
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
