`timescale 1ns/1ps
//---------------------------------------------------------------------------
// tb_M4_DECODE : random test of M4_DECODE (P1 step S1)
//
// A 64 KB program of random instructions (16- and 32-bit; ALU, loads,
// stores, branches, jal, jalr, multiply, CSR, fence, AMO, ecall, ebreak,
// illegal; RVC ALU, loads, stores, jumps, branches, c.jr / c.jalr,
// c.ebreak), each with the fields it must decode to. The bench plays:
//   fetch    blocks of 16 bytes as M4_FETCH gives them: the starts, the half
//            across blocks (hin), a taken transfer ending the block, its next
//            pc; a block starts only with fq_ok and comes out 4 cycles later
//   rename   takes a prefix of R1 (M4_RENAME's rule: none, all, or up to a
//            checkpoint when ck_ok is low)
//   commit   releases a block once its last µop is taken (random delay)
//   back end a redirect to a taken µop's block, and a flush, now and then
// Each µop taken is checked against the program in fetch order: pc, the
// instruction, its FTQ id, last-of-block, predicted taken, rvc, ck, class,
// rd, rs1 / rs2 (when used), nonspec, the x0 port's unit (x0k). Also: a rare
// µop only in slot 0, at most one ck in R1, not x0 µops in all 3 slots
// (P1 S1.3), and the FTQ's read port against the blocks written.
//---------------------------------------------------------------------------
module tb_M4_DECODE #(parameter bit BYP = 1'b1);
    import M4_PKG::*;
    localparam int HL = 80;
    localparam int NCYC = 200000;
    localparam int PSZ = 32768;                  // parcels: 64 KB

    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;

    logic                f_v = 0, f_hin = 0, f_taken = 0;
    logic [1:0]          f_flt = 2'b00;            // (P1 S3.2: a fetch's fault, tested on the core)
    logic [VA-1:1]       f_pc = '0, f_next = '0;
    logic [127:0]        f_data = '0;
    logic [7:0]          f_st = '0;
    logic [HL-1:0]       f_hist = '0;
    logic                fq_ok;
    logic                rd_v = 0, flush = 0;
    logic [4:0]          rd_ftq = '0, rq_id = '0;
    logic [1:0]          rel_n = '0, in_n = '0;
    logic                in_adv = 1'b0, in_adv_d = 1'b0;
    logic [VA-1:4]       rq_base;
    logic                rq_taken;
    logic [VA-1:1]       rq_next;
    // the training's and the restore's fields: derived from the block's history and next pc
    logic [HL-1:0]       rs_hist, tq_hist;
    logic [4:0]          q_head;
    logic [3:0]          f_rptr, rs_rptr;
    logic [VA-1:1]       f_rtop, f_rsec, rs_rtop, rs_rsec;
    logic [4:0]          tq_id;
    assign f_rptr = f_hist[3:0]; assign f_rtop = f_next; assign f_rsec = ~f_next;
    assign tq_id = rq_id;
    logic [2:0]          r1_v;
    uop_t [2:0]          r1_u;

    // the FP state (P1 S4.2; M4_CORE's lock-step has the rest: FS off, the reserved modes)
    logic                fs_off = 1'b0, vs_off = 1'b0;
    logic [2:0]          frm = 3'd2;

    M4_DECODE #(.HL(HL), .BYP(BYP)) dut (.*);

    function automatic logic [HL-1:0] hx(logic [63:0] h);   // a block's history from its 64 bits
        return {~h[15:0], h};
    endfunction

    //-----------------------------------------------------------------------
    // the program
    //-----------------------------------------------------------------------
    typedef struct {
        bit         start;
        bit         is32, xfer, rare, ck, ill, nonspec, u1, u2;
        logic [31:0] inst;
        logic [2:0]  cls;
        logic [4:0]  rd, rs1, rs2;
    } pi_t;
    logic [15:0] mem [PSZ];
    pi_t         pin [PSZ];
    int          starts [$];

    function automatic logic [4:0] rr(); return 5'($urandom_range(0, 31)); endfunction
    function automatic logic [2:0] rc(); return 3'($urandom_range(0, 7)); endfunction   // x8 .. x15
    // registers 1..31 written (x0 gives rd 0)
    task automatic put32(int p, logic [31:0] i, logic [2:0] cls, logic [4:0] rd, logic [4:0] rs1, logic [4:0] rs2,
                         bit u1, bit u2, bit xfer = 0, bit rare = 0, bit ck = 0, bit ill = 0, bit ns = 0);
        pi_t e;
        e = '{start: 1, is32: 1, xfer: xfer, rare: rare, ck: ck, ill: ill, nonspec: ns, u1: u1, u2: u2,
              inst: i, cls: cls, rd: rd, rs1: rs1, rs2: rs2};
        mem[p] = i[15:0]; mem[p + 1] = i[31:16];
        pin[p] = e; pin[p + 1] = '{default: 0};
        starts.push_back(p);
    endtask
    task automatic put16(int p, logic [15:0] i, logic [2:0] cls, logic [4:0] rd, logic [4:0] rs1, logic [4:0] rs2,
                         bit u1, bit u2, bit xfer = 0, bit rare = 0, bit ck = 0);
        pi_t e;
        e = '{start: 1, is32: 0, xfer: xfer, rare: rare, ck: ck, ill: 0, nonspec: 0, u1: u1, u2: u2,
              inst: {16'h0, i}, cls: cls, rd: rd, rs1: rs1, rs2: rs2};
        mem[p] = i; pin[p] = e;
        starts.push_back(p);
    endtask

    task automatic gen();
        int p = 0;
        while (p < PSZ - 2) begin
            int k = $urandom_range(0, 99);
            logic [4:0] d = rr(), s1 = rr(), s2 = rr();
            logic [2:0] cd = rc(), c1 = rc();
            if (k < 50) begin                                 // 32-bit
                int j = $urandom_range(0, 99);
                if (j < 3)       put32(p, {7'b0000001, s2, s1, 3'b111, d, 7'b1010011}, C_FP, 0, 0, 0, 0, 0);          // fadd.d, dynamic (P1 S4.2)
                else if (j < 4)  put32(p, {5'($urandom), 2'b10, s2, s1, 3'b001, d, 7'b1000011}, C_FP, 0, 0, 0, 0, 0); // fmadd.h, rtz
                else if (j < 5)  put32(p, {12'($urandom), s1, 3'b011, d, 7'b0000111}, C_LD, 0, s1, 0, 1, 0);          // fld
                else if (j < 6)  put32(p, {7'($urandom), s2, s1, 3'b010, 5'($urandom), 7'b0100111}, C_ST, 0, s1, 0, 1, 0); // fsw
                else if (j < 7)  put32(p, {12'hf20, s1, 3'b000, d, 7'b1010011}, C_X0, 0, s1, 0, 1, 0);                // fmv.d.x
                else if (j < 8)  put32(p, {7'b1010000, s2, s1, 3'b010, d, 7'b1010011}, C_X0, d, 0, 0, 0, 0);          // feq.s
                else if (j < 9)  put32(p, {7'b0000001, s2, s1, 3'b101, d, 7'b1010011}, C_NONE, 0, 0, 0, 0, 0, 0, 0, 0, 1); // a reserved mode
                else if (j < 14) begin                                                                                 // vectors (P2 V1.3)
                    logic [4:0] s0 = (s1 == 0) ? 5'd3 : s1;
                    case ($urandom_range(0, 9))
                        0, 1, 2: put32(p, {7'b0000001, s2, s1, 3'b000, d, 7'b1010111}, C_X0, 0, 0, 0, 0, 0);           // vadd.vv
                        3:       put32(p, {7'b0000001, s2, s1, 3'b011, d, 7'b1010111}, C_X0, 0, 0, 0, 0, 0);           // vadd.vi
                        4:       put32(p, {7'b0000001, s2, s1, 3'b100, d, 7'b1010111}, C_X0, 0, s1, 0, 1, 0);          // vadd.vx
                        5:       put32(p, {7'b0100001, s2, 5'd0, 3'b010, d, 7'b1010111}, C_X0, d, 0, 0, 0, 0);         // vmv.x.s
                        6:       put32(p, {1'b0, 11'h0d8, s0, 3'b111, d, 7'b1010111}, C_X0, d, s0, 0, 1, 0);          // vsetvli rs1
                        7:       put32(p, {1'b0, 11'h0d8, 5'd0, 3'b111, d, 7'b1010111}, C_ALU, d, 0, 0, 0, 0);        // vsetvli x0
                        8:       put32(p, {2'b11, 10'h0d8, s1, 3'b111, d, 7'b1010111}, C_ALU, d, 0, 0, 0, 0);         // vsetivli
                        default: put32(p, {7'b1000000, s2, s1, 3'b111, d, 7'b1010111}, C_AMO, d, s1, s2, 1, 1, 0, 1, 1, 0, 1); // vsetvl
                    endcase
                end
                else if (j < 18) put32(p, {7'b0000000, s2, s1, 3'b000, d, 7'b0110011}, C_ALU, d, s1, s2, 1, 1);      // add
                else if (j < 22) put32(p, {7'b0100000, s2, s1, 3'b000, d, 7'b0110011}, C_ALU, d, s1, s2, 1, 1);      // sub
                else if (j < 28) put32(p, {12'($urandom), s1, 3'b000, d, 7'b0010011}, C_ALU, d, s1, 0, 1, 0);        // addi
                else if (j < 31) put32(p, {7'b0000000, s2, s1, 3'b001, d, 7'b0110011}, C_X0, d, s1, s2, 1, 1);       // sll (the slow ALU)
                else if (j < 32) put32(p, {12'h600, s1, 3'b001, d, 7'b0010011}, C_X0, d, s1, 0, 1, 0);               // clz
                else if (j < 33) put32(p, {6'b011000, 6'($urandom), s1, 3'b101, d, 7'b0010011}, C_X0, d, s1, 0, 1, 0); // rori
                else if (j < 34) put32(p, {6'b000000, 6'($urandom), s1, 3'b101, d, 7'b0010011}, C_ALU, d, s1, 0, 1, 0); // srli
                else if (j < 35) put32(p, {12'h604, s1, 3'b001, d, 7'b0010011}, C_ALU, d, s1, 0, 1, 0);              // sext.b (predecoded x0)
                else if (j < 36) put32(p, {7'b0000111, s2, s1, 3'b101, d, 7'b0110011}, C_ALU, d, s1, s2, 1, 1);      // czero.eqz
                else if (j < 40) put32(p, {20'($urandom), d, 7'b0110111}, C_ALU, d, 0, 0, 0, 0);                     // lui
                else if (j < 42) put32(p, {20'($urandom), d, 7'b0010111}, C_ALU, d, 0, 0, 0, 0);                     // auipc
                else if (j < 52) put32(p, {12'($urandom), s1, 3'b011, d, 7'b0000011}, C_LD, d, s1, 0, 1, 0);         // ld
                else if (j < 58) put32(p, {7'($urandom), s2, s1, 3'b011, 5'($urandom), 7'b0100011}, C_ST, 0, s1, s2, 1, 1);   // sd
                else if (j < 70) put32(p, {7'($urandom), s2, s1, 3'b001, 5'($urandom), 7'b1100011}, C_BR, 0, s1, s2, 1, 1, 1, 0, 1); // bne
                else if (j < 75) put32(p, {20'($urandom), d, 7'b1101111}, C_BR, d, 0, 0, 0, 0, 1);                   // jal
                else if (j < 79) put32(p, {12'($urandom), s1, 3'b000, d, 7'b1100111}, C_BR, d, s1, 0, 1, 0, 1, 0, 1); // jalr
                else if (j < 83) put32(p, {7'b0000001, s2, s1, 3'b000, d, 7'b0110011}, C_X0, d, s1, s2, 1, 1);       // mul
                else if (j < 85) put32(p, {7'b0000001, s2, s1, 3'b100, d, 7'b0110011}, C_X0, d, s1, s2, 1, 1);       // div
                else if (j < 88) put32(p, {12'h340, s1, 3'b001, d, 7'b1110011}, C_AMO, d, s1, s1, 1, 0, 0, 1, 1, 0, 1); // csrrw mscratch (P1 S3.1: rs1 as an atomic's data, a checkpoint after it)
                else if (j < 90) begin                            // fence: without I and O a no-op of the ALU's (P1 8.30), alone all the same
                    logic [7:0] ps = $urandom_range(0, 1) != 0 ? 8'($urandom) : 8'($urandom) & 8'h33;
                    bit io = |(ps & 8'hcc);
                    put32(p, {4'b0000, ps, 5'd0, 3'b000, 5'd0, 7'b0001111}, io ? C_X0 : C_ALU, 0, 0, 0, 0, 0, 0, 1, 0, 0, io);
                end
                else if (j < 92) put32(p, {5'b00000, 2'b00, s2, s1, 3'b011, d, 7'b0101111}, C_AMO, d, s1, s2, 1, 1, 0, 1, 0, 0, 1); // amoadd.d
                else if (j < 94) put32(p, 32'h00000073, C_NONE, 0, 0, 0, 0, 0, 0, 1);                                // ecall
                else if (j < 95) put32(p, 32'h00100073, C_NONE, 0, 0, 0, 0, 0, 0, 1);                                // ebreak
                else if (j < 97) put32(p, {25'($urandom), 7'b1111111}, C_NONE, 0, 0, 0, 0, 0, 0, 0, 0, 1);           // illegal
                else             put32(p, {12'($urandom), s1, 3'b010, d, 7'b0000011}, C_LD, d, s1, 0, 1, 0);         // lw
                p += 2;
            end else begin                                    // RVC
                int j = $urandom_range(0, 99);
                logic [4:0] dn = (d == 0) ? 5'd1 : d, sn = (s2 == 0) ? 5'd2 : s2;
                if (j < 16)      put16(p, {3'b000, 1'($urandom), dn, 5'($urandom), 2'b01}, C_ALU, dn, dn, 0, 1, 0);   // c.addi
                else if (j < 26) put16(p, {3'b010, 1'($urandom), dn, 5'($urandom), 2'b01}, C_ALU, dn, 0, 0, 0, 0);    // c.li
                else if (j < 38) put16(p, {4'b1000, dn, sn, 2'b10}, C_ALU, dn, 0, sn, 0, 1);                          // c.mv
                else if (j < 48) put16(p, {4'b1001, dn, sn, 2'b10}, C_ALU, dn, dn, sn, 1, 1);                         // c.add
                else if (j < 56) put16(p, {3'b010, 3'($urandom), c1, 2'($urandom), cd, 2'b00}, C_LD, {2'b01, cd}, {2'b01, c1}, 0, 1, 0); // c.lw
                else if (j < 62) put16(p, {3'b011, 3'($urandom), c1, 2'($urandom), cd, 2'b00}, C_LD, {2'b01, cd}, {2'b01, c1}, 0, 1, 0); // c.ld
                else if (j < 67) put16(p, {3'b111, 3'($urandom), c1, 2'($urandom), cd, 2'b00}, C_ST, 0, {2'b01, c1}, {2'b01, cd}, 1, 1); // c.sd
                else if (j < 72) put16(p, {3'b101, 11'($urandom), 2'b01}, C_BR, 0, 0, 0, 0, 0, 1);                   // c.j
                else if (j < 80) put16(p, {3'b110, 3'($urandom), c1, 5'($urandom), 2'b01}, C_BR, 0, {2'b01, c1}, 0, 1, 1, 1, 0, 1); // c.beqz
                else if (j < 85) put16(p, {3'b111, 3'($urandom), c1, 5'($urandom), 2'b01}, C_BR, 0, {2'b01, c1}, 0, 1, 1, 1, 0, 1); // c.bnez
                else if (j < 89) put16(p, {4'b1000, dn, 5'd0, 2'b10}, C_BR, 0, dn, 0, 1, 0, 1, 0, 1);                // c.jr
                else if (j < 92) put16(p, {4'b1001, dn, 5'd0, 2'b10}, C_BR, 5'd1, dn, 0, 1, 0, 1, 0, 1);             // c.jalr
                else if (j < 93) put16(p, 16'h9002, C_NONE, 0, 0, 0, 0, 0, 0, 1);                                    // c.ebreak
                else             put16(p, {3'b000, 1'b0, dn, 5'($urandom_range(1, 31)), 2'b10}, C_ALU, dn, dn, 0, 1, 0); // c.slli
                p += 1;
            end
        end
        while (p < PSZ) begin put16(p, 16'h0001, C_ALU, 0, 0, 0, 1, 0); p++; end          // c.nop
    endtask

    //-----------------------------------------------------------------------
    // the model
    //-----------------------------------------------------------------------
    typedef struct {
        longint pc;
        int     par;                              // the start parcel in mem
        int     blk;                              // the block's sequence number
        bit     blast, pt;
    } ex_t;
    typedef struct {
        longint base, next;
        bit     taken, done;
        logic [63:0] hist;                        // (64 of the HL bits: Verilator 5.020 and wide fields)
    } bk_t;
    typedef struct {
        int            t;                          // the cycle it comes out
        longint        pc, next;
        logic [127:0]  data;
        logic [7:0]    st;
        bit            hin, taken;
        logic [2:0]    endp;
        logic [63:0] hist;                        // (64 of the HL bits: Verilator 5.020 and wide fields)
        int            ni;                         // its instructions in fins
    } fb_t;
    ex_t    exq [$];                              // µops to come, in order
    bk_t    bks [int];                            // live blocks by sequence number
    int     m_head = 0, m_tail = 0;               // block sequence numbers
    fb_t    fq [$];                               // fetch's blocks in flight
    fb_t    nb, cb;                               // a new block, the block due
    ex_t    fins [$];                             // the instructions of the blocks in fq, in order
    longint e_pc;                                 // fetch's next block
    bit     e_hin;
    int     inflight [$];                         // blocks of taken µops (for redirects)
    int     last_uop = 0;                       // the watchdog: µops expected, none taken
    int     cyc = 0, n_err = 0, n_uop = 0, n_blk = 0, n_red = 0, n_fl = 0, n_hin = 0, n_part = 0, n_g3 = 0;
    int     rs_seq = -1;
    int     n_rare = 0, n_ck = 0, n_rq = 0, n_rel = 0, n_x0 = 0, n_x0p = 0, n_m2 = 0;
    int     rq_seq = -1, n_drop = 0, n_vec = 0;

    task automatic err(string s);
        n_err++;
        if (n_err <= 10) $display("ERROR cyc %0d: %s", cyc, s);
    endtask

    function automatic int plen(int p); return (mem[p][1:0] == 2'b11) ? 2 : 1; endfunction

    // a fetch block from e_pc, as M4_FETCH gives it
    task automatic mk_block(output fb_t b);
        longint base;
        int s, p, q;
        bit taken;
        base = e_pc & ~longint'(15);
        s = int'((e_pc >> 1) & 7);
        b.pc = e_pc; b.t = cyc + 4; b.hin = e_hin && s == 0; b.hist = {$urandom, $urandom};
        for (q = 0; q < 8; q++) b.data[16*q +: 16] = mem[int'(base >> 1) + q];
        b.st = '0;
        p = b.hin ? 1 : s;
        while (p < 8) begin b.st[p] = 1; p += plen(int'(base >> 1) + p); end
        taken = 0; b.endp = 7; b.next = base + 16;
        b.ni = 0;
        p = b.hin ? -1 : s;
        while (p < 8 && !taken) begin
            int ip, lp;
            ex_t e;
            ip = int'(base >> 1) + p;
            if (p >= 0 && p == 7 && plen(ip) == 2) break;     // a first half
            lp = (p == -1) ? 0 : p + plen(ip) - 1;
            e.pc = base + 2 * p; e.par = ip; e.blast = 0; e.pt = 0;
            if (pin[ip].xfer && $urandom_range(0, 9) < 4) begin
                taken = 1; b.endp = 3'(lp);
                b.next = longint'(starts[$urandom_range(0, starts.size() - 1)]) * 2;
            end
            fins.push_back(e); b.ni++;
            p = lp + 1;
        end
        if (b.ni > 0) begin
            fins[fins.size() - 1].blast = 1;
            fins[fins.size() - 1].pt = taken;
        end
        b.taken = taken;
        e_hin = !taken && b.st[7] && plen(int'(base >> 1) + 7) == 2;
        e_pc  = b.next;
        if (b.hin) n_hin++;
    endtask

    task automatic restart();
        fq = {}; fins = {};
        e_pc = longint'(starts[$urandom_range(0, starts.size() - 1)]) * 2;
        e_hin = 0;
        exq = {};
    endtask

    // the µop k of R1 against the next expected
    task automatic chk(int k);
        ex_t e;
        pi_t i;
        uop_t u;
        u = r1_u[k];
        if (exq.size() == 0) begin err("a µop not expected"); return; end
        e = exq.pop_front();
        i = pin[e.par];
        if ((longint'(u.pc) << 1) != e.pc) err($sformatf("pc %h, expected %h", longint'(u.pc) << 1, e.pc));
        if (u.inst !== i.inst)           err($sformatf("inst %h, expected %h (pc %h)", u.inst, i.inst, e.pc));
        if (int'(u.ftq) != e.blk % 32)   err($sformatf("ftq %0d, expected %0d (pc %h)", u.ftq, e.blk % 32, e.pc));
        if (u.blast !== e.blast)         err($sformatf("blast (pc %h)", e.pc));
        if (u.pt !== e.pt)               err($sformatf("pt (pc %h)", e.pc));
        if (u.rvc !== !i.is32)           err("rvc");
        if (u.ck !== i.ck)               err($sformatf("ck (pc %h, inst %h)", e.pc, i.inst));
        if (u.cls !== i.cls)             err($sformatf("cls %0d, expected %0d (inst %h)", u.cls, i.cls, i.inst));
        if (u.ill !== i.ill)             err($sformatf("ill (inst %h)", i.inst));
        if (u.rd !== i.rd)               err($sformatf("rd %0d, expected %0d (inst %h)", u.rd, i.rd, i.inst));
        if (i.u1 && (u.use_rs1 !== 1'b1 || u.rs1 !== i.rs1)) err($sformatf("rs1 (inst %h)", i.inst));
        if (i.u2 && (u.use_rs2 !== 1'b1 || u.rs2 !== i.rs2)) err($sformatf("rs2 (inst %h)", i.inst));
        if (i.inst[6:0] == 7'b1110011 && i.inst[13:12] != 2'b00 && !i.inst[14] && u.rs2 !== i.rs1) err($sformatf("a CSR's rs2 (inst %h)", i.inst));
        if (u.nonspec !== i.nonspec)     err($sformatf("nonspec (inst %h)", i.inst));
        begin
            logic [1:0] xk;                       // the x0 port's unit expected
            if (i.cls == C_FP && (u.fp_we_rd !== 1'b1 || u.frd !== i.inst[11:7] || u.fp_fmt !== i.inst[26:25] || u.fp_rm !== (i.inst[12 +: 3] == 3'd7 ? frm : i.inst[12 +: 3])
                || u.use_fs !== {i.inst[6:0] == 7'b1000011, 2'b11})) err($sformatf("FP fields (inst %h)", i.inst));
            if (u.vc !== (i.inst[6:0] == 7'b1010111 && !i.rare) || u.vsl !== (i.inst[6:0] == 7'b1010111 && i.rare)) err("vc, vsl");
            if (i.inst[6:0] == 7'b1010111 && i.inst[14:12] == 3'b111 && i.cls != C_AMO) begin
                // (e64, m1: VLMAX 4)
                if (u.imm !== (i.inst[31] && i.inst[19:15] < 5'd4 ? 32'(i.inst[19:15]) : 32'd4) || u.vk !== (i.cls == C_X0 ? FK_VX : FK_NONE)) err("vset's constant");
            end
            if (i.cls != C_X0 || i.rare || i.inst[6:0] == 7'b1010011 || (i.inst[6:0] == 7'b1010111 && i.inst[14:12] != 3'b111))                              xk = X_NONE;
            else if (i.inst[6:0] == 7'b0110011 && i.inst[31:25] == 7'b0000001)
                xk = (i.inst[14:12] == 3'b000) ? X_MUL : X_MDU;
            else                                                      xk = X_ALUR;
            if (u.x0k !== xk) err($sformatf("x0k %0d, expected %0d (inst %h)", u.x0k, xk, i.inst));
            if (xk != X_NONE) n_x0++;
        end
        if (i.rare) n_rare++;
        if (i.ck) n_ck++;
        n_uop++; last_uop = cyc;
        if (e.blast) bks[e.blk].done = 1;
        inflight.push_back(e.blk);
        if (inflight.size() > 64) void'(inflight.pop_front());
    endtask

    //-----------------------------------------------------------------------
    // the cycle
    //-----------------------------------------------------------------------
    initial begin
        gen();
        restart();
        repeat (3) @(posedge clk);
        rst_n = 1;
        for (cyc = 0; cyc < NCYC; cyc++) begin
            bit red, fl, ckok, due;
            int ndone, tk, nck;
            @(negedge clk);

            // checks of R1 as it is
            for (int k = 1; k < 3; k++)
                if (r1_v[k] && pin[int'(r1_u[k].pc)].rare) err($sformatf("a rare µop in slot %0d", k));
            nck = 0;
            for (int k = 0; k < 3; k++) if (r1_v[k] && r1_u[k].vc) nck++;
            if (nck > 1) err("two vector instructions in R1");
            n_vec += nck;
            nck = 0;
            for (int k = 0; k < 3; k++) if (r1_v[k] && r1_u[k].ck) nck++;
            if (nck > 1) err("two checkpoints in R1");
            if (r1_v == 3'b111 && r1_u[0].cls == C_X0 && r1_u[1].cls == C_X0 && r1_u[2].cls == C_X0) err("x0 µops in all 3 slots");
            if (r1_v[0] && r1_v[1] && r1_u[0].x0k != X_NONE && r1_u[1].x0k != X_NONE) n_x0p++;
            if (r1_v == 3'b111 && (r1_u[0].cls == C_LD || r1_u[0].cls == C_ST) && (r1_u[1].cls == C_LD || r1_u[1].cls == C_ST)
                               && (r1_u[2].cls == C_LD || r1_u[2].cls == C_ST)) err("memory µops in all 3 slots");
            if (r1_v[1] && (r1_u[0].cls == C_LD || r1_u[0].cls == C_ST) && (r1_u[1].cls == C_LD || r1_u[1].cls == C_ST)) n_m2++;
            if ((r1_v & ~(r1_v >> 1)) != 3'b0 && r1_v != 3'b001 && r1_v != 3'b011 && r1_v != 3'b111 && r1_v != 0)
                err($sformatf("r1_v not a prefix: %b", r1_v));
            // the FTQ read set last cycle
            if (rq_seq >= 0 && bks.exists(rq_seq) && rq_seq >= m_head) begin
                if (longint'(rq_base) != bks[rq_seq].base >> 4 || rq_taken !== bks[rq_seq].taken ||
                    (longint'(rq_next) << 1) != bks[rq_seq].next || tq_hist !== hx(bks[rq_seq].hist))
                    err($sformatf("FTQ read of block %0d", rq_seq));
                n_rq++;
            end

            // the restore's read (of the block set in the last cycle's rd_ftq)
            if (rs_seq >= m_head && bks.exists(rs_seq)) begin
                logic [63:0] h;
                h = bks[rs_seq].hist;
                if (rs_hist !== hx(h) || rs_rptr !== h[3:0] || (longint'(rs_rtop) << 1) != bks[rs_seq].next || rs_rsec !== ~rs_rtop)
                    err($sformatf("the restore's read of block %0d", rs_seq));
            end
            rs_seq = -1;
            if (rst_n && int'(q_head) != m_head % 32) err($sformatf("q_head %0d, expected %0d", q_head, m_head % 32));
            // releases: done blocks at the head
            ndone = 0;
            while (ndone < 3 && m_head + ndone < m_tail && bks[m_head + ndone].done) ndone++;
            rel_n = 2'($urandom_range(0, ndone));
            for (int b = 0; b < int'(rel_n); b++) bks.delete(m_head + b);
            m_head += int'(rel_n); n_rel += int'(rel_n);

            // the block due now (presented even in a redirect's cycle, as M4_FETCH's out_v can be)
            due = 0;
            if (fq.size() > 0 && fq[0].t <= cyc) begin cb = fq.pop_front(); due = 1; end

            // a redirect or a flush
            red = 0; fl = 0;
            if ($urandom_range(0, 999) < 2) fl = 1;
            else if ($urandom_range(0, 999) < 8 && inflight.size() > 0) begin
                int b = inflight[$urandom_range(0, inflight.size() - 1)];
                if (b >= m_head && b < m_tail) begin red = 1; rd_ftq = 5'(b % 32); end
                if (red) begin
                    for (int x = b + 1; x < m_tail; x++) bks.delete(x);
                    m_tail = b + 1;
                    bks[b].done = 1;                   // its last µop is the branch now
                    rs_seq = b;
                    n_red++;
                end
            end
            if (fl) begin
                for (int x = m_head; x < m_tail; x++) bks.delete(x);
                m_tail = m_head; n_fl++;
            end
            rd_v = red; flush = fl;
            if (red || fl) begin restart(); inflight = {}; end

            if (exq.size() == 0 || red || fl) last_uop = cyc;
            else if (cyc - last_uop > 200) begin err("no µop for 200 cycles, some expected"); last_uop = cyc; end

            // renaming takes a prefix
            ckok = $urandom_range(0, 9) != 0;
            tk = 0;
            if (!red && !fl && $urandom_range(0, 9) != 0)
                for (int k = 0; k < 3; k++) begin
                    if (!r1_v[k]) break;
                    if (r1_u[k].ck && !ckok) break;
                    tk++;
                end
            if (tk > 0 && tk < (int'(r1_v[0]) + int'(r1_v[1]) + int'(r1_v[2]))) n_part++;
            if (tk == 3) n_g3++;
            for (int k = 0; k < tk; k++) chk(k);
            // (nothing taken: in_adv low with any prefix offered, or in_n 0)
            in_n = 2'(tk); in_adv = tk > 0;
            if (tk == 0 && $urandom_range(0, 1) != 0) in_n = 2'($urandom_range(0, int'(r1_v[0]) + int'(r1_v[1]) + int'(r1_v[2])));
            else if (tk == 0) in_adv = 1'b1;
            // (R1's data may be written in a redirect's or a flush's cycle too, as M4_RENAME's adv1_d)
            in_adv_d = in_adv || ((red || fl) && $urandom_range(0, 1) != 0);

            // fetch: the block due now, then a new one
            f_v = 0;
            if (due) begin
                f_v = 1; f_pc = cb.pc[VA-1:1]; f_data = cb.data; f_hin = cb.hin;
                f_st = (cb.st | 8'(cb.hin)) & (8'hFF >> (3'd7 - cb.endp));      // (as M4_FETCH gives it)
                if (cb.data[113:112] == 2'b11) f_st[7] = 1'b0;
                f_taken = cb.taken; f_next = cb.next[VA-1:1]; f_hist = hx(cb.hist);
                if (red || fl) n_drop++;
                else if (cb.ni > 0) begin
                    bks[m_tail] = '{base: cb.pc & ~longint'(15), next: cb.next, taken: cb.taken, done: 0, hist: cb.hist};
                    for (int i = 0; i < cb.ni; i++) begin ex_t e = fins.pop_front(); e.blk = m_tail; exq.push_back(e); end
                    m_tail++; n_blk++;
                end
            end
            if (fq_ok && !red && !fl && $urandom_range(0, 9) < 8) begin
                mk_block(nb);
                fq.push_back(nb);
            end
            // the FTQ read: a live block
            rq_seq = -1;
            if (m_tail > m_head) begin rq_seq = $urandom_range(m_head, m_tail - 1); rq_id = 5'(rq_seq % 32); end
        end
        $display("%0d µops, %0d blocks, %0d redirects, %0d flushes, %0d hin, %0d partial takes, %0d groups of 3, %0d rare, %0d ck, %0d FTQ reads, %0d released, %0d blocks dropped at a redirect, %0d x0 (%0d in slots 0 and 1), %0d groups with memory µops in slots 0 and 1, %0d vector ones",
                 n_uop, n_blk, n_red, n_fl, n_hin, n_part, n_g3, n_rare, n_ck, n_rq, n_rel, n_drop, n_x0, n_x0p, n_m2, n_vec);
        if (n_err == 0) $display("PASS"); else $display("FAIL (%0d errors)", n_err);
        if (n_err != 0) $fatal(1);          // (the exit code: the bug injection reads it)
        $finish;
    end
endmodule
