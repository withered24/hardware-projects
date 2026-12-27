// as_ctl.sv: host control of a free-running design over JTAG
//
// Three JTAG-visible RAMs (rt_ram, In-System Memory Content Editor):
//   CTRL (16 words, host writes)   STAT (16 words, host reads)   BUF (2**BUF_AW words)
//
// The host writes CTRL[1..15], then a new token to CTRL[0]. The controller
// executes the command and copies the token to STAT[0] when it is done.
//   CTRL[1] cmd   1 WRITE: target[sel][addr + i] = BUF[i], i < count
//                 2 READ:  BUF[i] = target[sel][addr + i], i < count
//                 3 RUN:   release the design's reset, then pulse `run`
//                          (run_arg = CTRL[8..11]); the cycle counter starts
//                          at the pulse and stops at the first `done`
//                 4 RESET: hold the design in reset
//                 0 / other: nothing (a ping)
//   CTRL[2] sel   CTRL[3] addr (in target words)   CTRL[4] count
// WRITE and READ are meant for a design held in reset (or idle); the
// controller does not check.
//
// STAT, rewritten one word per cycle:
//   [0] last token   [1] {.., err, done, running}   [2] MAGIC   [3] ID
//   [4] clock in kHz [5] cycles (low) [6] cycles (high) [7] runs since power-up
//   [8..15] res[0..7], design-specific results
//
// Target port: t_addr/t_wdata/t_we/t_re, held for RL cycles; t_rdata is
// sampled RL cycles after t_re rises.

module as_ctl #(
    parameter logic [31:0] ID       = 32'h0,
    parameter logic [31:0] FREQ_KHZ = 32'd50000,
    parameter int          BUF_AW   = 12,
    parameter int          RL       = 2
) (
    input  logic          clk,
    input  logic          rst,                 // synchronous, e.g. PLL not locked
    output logic          dut_rst,
    output logic          run,                 // one cycle, a few cycles after reset release
    output logic [127:0]  run_arg,             // CTRL[11:8], CTRL[8] in the low word
    input  logic          done,
    input  logic [255:0]  res,                 // res[0] in the low word
    output logic [3:0]    t_sel,
    output logic [31:0]   t_addr,
    output logic [31:0]   t_wdata,
    output logic          t_we,
    output logic          t_re,
    input  logic [31:0]   t_rdata,
    output logic          running,
    output logic          done_l
);
    localparam logic [31:0] MAGIC = 32'h5EB1_A702;

    // ---------------------------------------------------------------- RAMs
    logic [3:0]  ctrl_a, ctrl_ar, stat_a;
    logic [31:0] ctrl_q, stat_d, buf_q, buf_d;
    logic [BUF_AW-1:0] buf_a;
    logic        buf_we;

    rt_ram #(.AW(4), .NAME("CTRL")) u_ctrl (.clk(clk), .addr(ctrl_a), .we(1'b0), .wdata(32'd0), .q(ctrl_q));
    rt_ram #(.AW(4), .NAME("STAT")) u_stat (.clk(clk), .addr(stat_a), .we(1'b1), .wdata(stat_d), .q());
    rt_ram #(.AW(BUF_AW), .NAME("BUF")) u_buf (.clk(clk), .addr(buf_a), .we(buf_we), .wdata(buf_d), .q(buf_q));

    // ---------------------------------------------------------------- state
    logic [31:0] cw [16];                       // shadow of CTRL
    logic [31:0] last_tok, tok, cyc_lo, cyc_hi, runs;
    logic [31:0] i, cnt, addr;
    logic [3:0]  cmd;
    logic [4:0]  sweep;
    logic [3:0]  w;
    logic        err;

    typedef enum logic [2:0] { S_IDLE, S_SWEEP, S_EXEC, S_WR, S_RD, S_RUN, S_ACK } st_t;
    st_t st;

    initial begin
        dut_rst = 1'b1; run = 1'b0; running = 1'b0; done_l = 1'b0; err = 1'b0;
        last_tok = '0; tok = '0; cyc_lo = '0; cyc_hi = '0; runs = '0;
        st = S_IDLE; ctrl_a = '0; ctrl_ar = '0; stat_a = '0; sweep = '0; w = '0;
        t_we = 1'b0; t_re = 1'b0; buf_we = 1'b0; buf_a = '0; i = '0;
        for (int k = 0; k < 16; k++) cw[k] = '0;
    end

    // CTRL: read every word in turn, forever, into the shadow
    always_ff @(posedge clk) begin
        ctrl_a  <= ctrl_a + 4'd1;
        ctrl_ar <= ctrl_a;
        cw[ctrl_ar] <= ctrl_q;
    end

    // STAT: one word per cycle
    always_ff @(posedge clk) stat_a <= stat_a + 4'd1;
    always_comb
        case (stat_a)
            4'd0:    stat_d = last_tok;
            4'd1:    stat_d = {29'd0, err, done_l, running};
            4'd2:    stat_d = MAGIC;
            4'd3:    stat_d = ID;
            4'd4:    stat_d = FREQ_KHZ;
            4'd5:    stat_d = cyc_lo;
            4'd6:    stat_d = cyc_hi;
            4'd7:    stat_d = runs;
            default: stat_d = res[32 * (stat_a - 4'd8) +: 32];
        endcase

    // cycle counter: from the run pulse to the first done
    // (a RESET stops the count but keeps done_l and the cycles readable)
    always_ff @(posedge clk)
        if (rst) begin
            running <= 1'b0; done_l <= 1'b0;
        end else if (run) begin
            cyc_lo <= '0; cyc_hi <= '0; running <= 1'b1; done_l <= 1'b0;
        end else if (running) begin
            if (dut_rst) begin
                running <= 1'b0;
            end else if (done) begin
                running <= 1'b0; done_l <= 1'b1;
            end else begin
                cyc_lo <= cyc_lo + 32'd1;
                if (cyc_lo == 32'hFFFF_FFFF) cyc_hi <= cyc_hi + 32'd1;
            end
        end

    assign t_sel   = cw[2][3:0];
    assign t_wdata = buf_q;

    // ---------------------------------------------------------------- commands
    always_ff @(posedge clk) begin
        run    <= 1'b0;
        buf_we <= 1'b0;
        if (rst) begin
            st <= S_IDLE; dut_rst <= 1'b1; t_we <= 1'b0; t_re <= 1'b0;
        end else
        case (st)
            S_IDLE:
                // a new token: wait one full CTRL sweep so every word the host
                // wrote before it is in the shadow, then run the command
                if (ctrl_ar == 4'd0 && ctrl_q != last_tok) begin
                    tok   <= ctrl_q;
                    sweep <= 5'd0;
                    st    <= S_SWEEP;
                end
            S_SWEEP: begin
                sweep <= sweep + 5'd1;
                if (sweep == 5'd20) begin
                    cmd  <= cw[1][3:0];
                    addr <= cw[3];
                    cnt  <= cw[4];
                    i    <= '0;
                    st   <= S_EXEC;
                end
            end
            S_EXEC: begin
                buf_a <= '0;
                w     <= '0;
                case (cmd)
                    4'd1: if (cnt == 0) st <= S_ACK; else st <= S_WR;
                    4'd2: if (cnt == 0) st <= S_ACK; else st <= S_RD;
                    4'd3: begin
                        dut_rst <= 1'b0;
                        run_arg <= {cw[11], cw[10], cw[9], cw[8]};
                        st      <= S_RUN;
                    end
                    4'd4: begin dut_rst <= 1'b1; st <= S_ACK; end
                    default: st <= S_ACK;
                endcase
            end
            // WRITE: buf_a = i; one cycle later BUF[i] is on t_wdata; hold t_we
            // with a fixed address for RL cycles (one write, repeated)
            S_WR: begin
                w <= w + 4'd1;
                t_addr <= addr + i;
                if (w == 4'd1) t_we <= 1'b1;
                if (w == 4'(RL + 1)) begin
                    t_we <= 1'b0;
                    w    <= '0;
                    i    <= i + 32'd1;
                    buf_a <= BUF_AW'(i + 32'd1);
                    if (i + 32'd1 == cnt) st <= S_ACK;
                end
            end
            // READ: present the address, sample RL cycles later, store in BUF[i]
            S_RD: begin
                w <= w + 4'd1;
                t_addr <= addr + i;
                t_re <= 1'b1;
                if (w == 4'(RL + 1)) begin
                    buf_a  <= BUF_AW'(i);
                    buf_d  <= t_rdata;
                    buf_we <= 1'b1;
                    t_re   <= 1'b0;
                    w      <= '0;
                    i      <= i + 32'd1;
                    if (i + 32'd1 == cnt) st <= S_ACK;
                end
            end
            S_RUN: begin
                w <= w + 4'd1;
                if (w == 4'd8) begin
                    run  <= 1'b1;
                    runs <= runs + 32'd1;
                    st   <= S_ACK;
                end
            end
            default: begin                      // S_ACK
                t_we     <= 1'b0;
                t_re     <= 1'b0;
                last_tok <= tok;
                st       <= S_IDLE;
            end
        endcase
    end

endmodule
