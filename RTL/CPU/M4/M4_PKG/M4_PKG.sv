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

    localparam logic [2:0] C_ALU = 3'd0, C_BR = 3'd1, C_X0 = 3'd2, C_LD = 3'd3,
                           C_ST  = 3'd4, C_AMO = 3'd5, C_FP = 3'd6, C_NONE = 3'd7;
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
    } dsp_t;

endpackage : M4_PKG
