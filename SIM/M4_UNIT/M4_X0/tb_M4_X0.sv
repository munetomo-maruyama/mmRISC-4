`timescale 1ns/1ps
//---------------------------------------------------------------------------
// tb_M4_X0 : M4_X0 (the slow ALU, mul, M4_MDU) against a model written from the
//            ISA; random operations and operands with corners, back to back
//            for the fixed-latency ones. Built twice: the FPGA's M4_MUL32 and
//            the ASIC's (M4_ASIC). Not here: the kill (run_core's programs)
//---------------------------------------------------------------------------
module tb_M4_X0;
    import M4_PKG::*;
    logic clk = 0, rst_n = 0;
    always #5 clk = ~clk;
    logic ex_v = 0, ex_word = 0, ex_uw = 0;
    logic [1:0] ex_k = '0; logic [5:0] ex_op = '0; logic [3:0] ex_mop = '0;
    logic [6:0] ex_dst = '0; logic [5:0] ex_rob = '0;
    logic [1:0][63:0] ex_ab = '0;
    logic b0, xw_v, x0_nv, c_v; logic [4:0] xw_idx; logic [6:0] x0_nt; logic [63:0] x0_d; logic [5:0] c_rob;
    M4_X0 dut (.clk, .rst_n, .ex_v, .ex_sq(1'b0), .ex_k, .ex_op, .ex_word, .ex_uw, .ex_mop, .ex_wr(1'b1), .ex_dst, .ex_rob,
               .ex_idx(5'd3), .ex_ab, .kv(1'b0), .kr(6'd0), .knb(6'd0), .kf(1'b0), .b0, .xw_v, .xw_idx,
               .x0_nv, .x0_nt, .x0_d, .c_v, .c_rob);

    localparam int NOP = 18;
    logic [5:0] ops [NOP] = '{2, 6, 7, 13, 14, 15, 16, 17, 18, 19, 20, 21, 25, 26, 29, 30, 31, 32};
    function automatic logic [63:0] sx32(input logic [31:0] x); return {{32{x[31]}}, x}; endfunction
    function automatic logic [63:0] m_alu(input int op, input logic w, input logic uw, input logic [63:0] a, input logic [63:0] b);
        logic [63:0] r, x; int n, W, c;
        W = w ? 32 : 64; n = w ? int'(b[4:0]) : int'(b[5:0]);
        x = w ? {32'd0, a[31:0]} : a; r = '0;
        case (op)
            2:  r = (uw ? {32'd0, a[31:0]} : a) << n;
            6:  r = x >> n;
            7:  r = w ? 64'($signed(a[31:0]) >>> n) : 64'($signed(a) >>> n);
            13: r = $signed(a) < $signed(b) ? a : b;
            14: r = a < b ? a : b;
            15: r = $signed(a) < $signed(b) ? b : a;
            16: r = a < b ? b : a;
            17: for (int i = 0; i < W; i++) r[(i + n) % W] = x[i];
            18: for (int i = 0; i < W; i++) r[i] = x[(i + n) % W];
            19: begin c = 0; for (int i = W - 1; i >= 0 && !x[i]; i--) c++; r = 64'(c); end
            20: begin c = 0; for (int i = 0; i < W && !x[i]; i++) c++; r = 64'(c); end
            21: begin c = 0; for (int i = 0; i < W; i++) c += int'(x[i]); r = 64'(c); end
            25: for (int i = 0; i < 8; i++) r[8*i +: 8] = a[8*i +: 8] != 0 ? 8'hFF : 8'h00;
            26: for (int i = 0; i < 8; i++) r[8*i +: 8] = a[8*(7-i) +: 8];
            29: begin r = a; r[b[5:0]] = 1'b1; end
            30: begin r = a; r[b[5:0]] = 1'b0; end
            31: begin r = a; r[b[5:0]] = !a[b[5:0]]; end
            32: r = 64'(a[b[5:0]]);
        endcase
        return w ? sx32(r[31:0]) : r;
    endfunction
    function automatic logic [63:0] m_mdu(input logic [3:0] op, input logic w, input logic [63:0] a, input logic [63:0] b);
        logic [127:0] p; logic [63:0] q, r, ua, ub; logic sg;
        if (op[3]) begin
            p = '0;
            for (int i = 0; i < 64; i++) if (b[i]) p ^= {64'd0, a} << i;
            return op[1:0] == 2'd1 ? p[63:0] : op[1:0] == 2'd3 ? p[127:64] : p[126:63];
        end
        if (!op[2]) begin
            p = {{64{a[63] && op[1:0] != 2'd3}}, a} * {{64{b[63] && op[1:0] == 2'd1}}, b};
            return p[127:64];
        end
        sg = !op[0];
        ua = !w ? a : sg ? sx32(a[31:0]) : {32'd0, a[31:0]};
        ub = !w ? b : sg ? sx32(b[31:0]) : {32'd0, b[31:0]};
        if (ub == 0) begin q = '1; r = ua; end
        else if (sg && ub == '1) begin q = 64'd0 - ua; r = '0; end
        else if (sg) begin q = 64'($signed(ua) / $signed(ub)); r = 64'($signed(ua) % $signed(ub)); end
        else begin q = ua / ub; r = ua % ub; end
        q = op[1] ? r : q;
        return w ? sx32(q[31:0]) : q;
    endfunction
    function automatic logic [63:0] rnd();
        logic [63:0] r;
        r = {$urandom, $urandom};
        case ($urandom_range(0, 9))
            0: r = '0;
            1: r = '1;
            2: r = 64'h8000_0000_0000_0000;
            3: r = 64'hFFFF_FFFF_8000_0000;
            4: r = 64'd1 << r[5:0];
            5: r = r >> r[5:0];
            6: r = ~(64'd1 << r[5:0]);
            7: r = {32'd0, r[31:0]};
            default: ;
        endcase
        return r;
    endfunction

    // expected, by ROB index: the value, X for a fixed-latency one
    logic [63:0] ev [64]; logic [6:0] et [64]; int ex [64]; logic pend [64]; string en [64];
    int cyc = 0, bad = 0, ndone = 0, nmdu = 0; logic nv_q = 0; logic [6:0] nt_q = '0;
    always @(posedge clk) cyc <= cyc + 1;
    always @(negedge clk) if (rst_n) begin
        if (c_v) begin
            if (!pend[c_rob] || x0_d !== ev[c_rob] || !nv_q || nt_q != et[c_rob] || (ex[c_rob] != 0 && ex[c_rob] != cyc)) begin
                bad++;
                if (bad < 10) $display("%0d %s: got %h want %h (pend %b nv %b, X %0d)", cyc, en[c_rob], x0_d, ev[c_rob], pend[c_rob], nv_q, ex[c_rob]);
            end
            pend[c_rob] = 0; ndone++;
        end
        nv_q = x0_nv; nt_q = x0_nt;
    end
    initial begin
        logic [5:0] rob; int busy, iss; rob = 0; iss = 0;
        for (int i = 0; i < 64; i++) pend[i] = 0;
        repeat (4) @(posedge clk); #1 rst_n = 1;
        for (int t = 0; t < 600000; t++) begin
            @(posedge clk); #1;
            busy = 0; for (int i = 0; i < 64; i++) if (pend[i] && ex[i] == 0) busy = 1;
            ex_v = $urandom_range(0, 7) != 0 && !pend[rob];
            ex_k = $urandom_range(0, 1) ? X_ALUR : X_MUL;
            if (!busy && $urandom_range(0, 1)) ex_k = X_MDU;
            ex_ab[0] = rnd(); ex_ab[1] = rnd();
            if ($urandom_range(0, 15) == 0) ex_ab[1] = ex_ab[0];
            ex_op = ops[$urandom_range(0, NOP - 1)]; ex_word = 0; ex_uw = 0;
            ex_mop = '0; ex_dst = 7'($urandom); ex_rob = rob;
            if (!ex_v) ;      // (ev[rob] may still be waited for)
            else if (ex_k == X_ALUR) begin
                if (ex_op inside {2, 6, 7, 17, 18, 19, 20, 21}) ex_word = $urandom_range(0, 1);
                if (ex_op == 2 && !ex_word) ex_uw = $urandom_range(0, 1);
                ev[rob] = m_alu(int'(ex_op), ex_word, ex_uw, ex_ab[0], ex_ab[1]);
            end
            else if (ex_k == X_MUL) begin
                ex_word = $urandom_range(0, 1);
                ev[rob] = ex_ab[0] * ex_ab[1];
                if (ex_word) ev[rob] = sx32(ev[rob][31:0]);
            end
            else begin
                ex_mop = 4'($urandom_range(1, 10));
                if (ex_mop > 7) ex_mop = ex_mop == 8 ? 4'd9 : ex_mop == 9 ? 4'd10 : 4'd11;
                ex_word = ex_mop inside {[4:7]} ? 1'($urandom) : 1'b0;
                ev[rob] = m_mdu(ex_mop, ex_word, ex_ab[0], ex_ab[1]);
            end
            if (ex_v) begin
                en[rob] = $sformatf("k%0d op%0d mop%0d w%b uw%b %h %h", ex_k, ex_op, ex_mop, ex_word, ex_uw, ex_ab[0], ex_ab[1]);
                et[rob] = ex_dst; ex[rob] = ex_k == X_MDU ? 0 : cyc + 3; pend[rob] = 1; iss++;
                if (ex_k == X_MDU) nmdu++;
                rob++;
            end
        end
        @(posedge clk); #1 ex_v = 0;
        repeat (100) @(posedge clk);
        if (ndone != iss) begin bad++; $display("%0d issued, %0d done", iss, ndone); end
        $display("tb_M4_X0: %0d operations (%0d on M4_MDU), %0d errors: %s", iss, nmdu, bad, bad == 0 ? "PASS" : "FAIL");
        if (bad != 0) $fatal(1);
        $finish;
    end
endmodule
