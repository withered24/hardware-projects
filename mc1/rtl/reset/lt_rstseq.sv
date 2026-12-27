// lt_rstseq: reset sequencing of one die. No async-reset flops exist in the kit (D232), so por_n must be held low until the
// PLL clock runs. io_rst_n (host block and its placeholders) releases first; core_rst_n (lt_die_integ.rst_n) HOLD clocks later.
// Strip settings (owner 169, D1210): ld and cfg_load come once in every core reset, the first one included. HOLD must be >= 24.
// soft_rst (host CSR) resets only the core: the D937 host contract (>= 2 clocks low) is met by HOLD.
// LAT (owner 193): clocks from core_rst_n to the leaves (lt_rsttree N). The settings must not move before the leaves are in reset, so ld and
// cfg_load come LAT later; cfg_load then rides the tree. LAT = 0 is the sequence before the tree, clock for clock.
module lt_rstseq #(parameter int HOLD = 32, parameter int LAT = 0) (
  input  logic clk,
  input  logic por_n,        // pad, asynchronous
  input  logic pll_lock,     // LT_PLL lock, asynchronous
  input  logic soft_rst,     // 1-clock pulse, clk domain
  output logic good,         // por_n && lock, synchronised: the only clear of the frame counter (D1210)
  output logic lock_s,       // synchronised lock, for the ROM strips
  output logic ld,           // 1 clock early in every core reset: the strip settings go live
  output logic cfg_load,     // 4 clocks, 12 after ld and 12 before core_rst_n rises: the strips sample their settings
  output logic cold_rst,     // power-up reset of the ROM strips' clock ramp (owner 179): high from por_n low until the first lock after it; a later
                             // loss of lock does not raise it. Rises with the pad, falls on clk. por_n low must last at least 4 clk.
  output logic io_rst_n,
  output logic core_rst_n
);
  // 24: cfg_load must end inside the hold. This also covers lt_die_integ, whose rst_n must be low for at least 3 clocks (owner 176, RSTGEN).
  if (HOLD < LAT + 24) $error("lt_rstseq: HOLD is below 24 + LAT");
  localparam int CW = $clog2(HOLD);
  logic [1:0]    sp, sl;
  logic [CW-1:0] ci, cc;
  assign good   = sp[1] && sl[1];
  assign lock_s = sl[1];
  logic cold_q;
  assign cold_rst = cold_q || !por_n;      // por_n is the pad cell's output (c_por_n)
  wire hold = good && io_rst_n && !core_rst_n && !soft_rst;
  always_ff @(posedge clk) begin
    ld       <= hold && (cc == CW'(LAT + 4));
    cfg_load <= hold && (cc >= CW'(LAT + 16)) && (cc < CW'(LAT + 20));
    sp <= {sp[0], por_n};
    sl <= {sl[0], pll_lock};
    if (!sp[1])     cold_q <= 1'b1;
    else if (sl[1]) cold_q <= 1'b0;
    if (!good) begin
      ci <= '0; cc <= '0; io_rst_n <= 1'b0; core_rst_n <= 1'b0;
    end else begin
      if (!io_rst_n) begin
        ci <= ci + CW'(1);
        if (ci == CW'(HOLD - 1)) io_rst_n <= 1'b1;
      end
`ifdef H_SRST
      if (!io_rst_n) begin
`else
      if (!io_rst_n || soft_rst) begin
`endif
        cc <= '0; core_rst_n <= 1'b0;
      end else if (!core_rst_n) begin
        cc <= cc + CW'(1);
        if (cc == CW'(HOLD - 1)) core_rst_n <= 1'b1;
      end
    end
  end
endmodule

// lt_lkrst (owner 234, D1375, D1379): restart of die B over the link, and the 16-bit state word that every die sends to the other one.
//   Die B (is_b, chip number strap): when its link was up in this life of the core and is lost (lk_bad: link fault, or the replay limit), it
//   resets its own core through lt_rstseq, W clocks later. W: the error words have settled and are copied first. A bad word is repaired by a
//   replay and touches neither flag. Never before the first link of a life, so no reset loop while die A is away.
//   sta = {[15:11] held event, [10] held event valid, [9] this die was reset by link down, [8:7] restarts mod 4, [6] halted, [5] any error, [4:0] first event}
//   [15:7] are cleared by por_n only. Held event = the newest one that is not just the link fault (event 0) itself.
module lt_lkrst #(parameter int W = 32) (
  input  logic clk, input logic por_n,       // pad, asynchronous
  input  logic is_b,                         // static strap
  input  logic core_rst_n, input logic core_up,   // root (lt_rstseq) and hub leaf (lt_rsttree) of the core reset
  input  logic lk_up, input logic lk_bad,
  input  logic [6:0] dst,                    // lt_dsta
  output logic rst_req,                      // 1 clock, into lt_rstseq.soft_rst
  output logic [15:0] sta
);
  logic [1:0] sp, rc;
  logic [$clog2(W):0] wc;
  logic was, cr_q, lkr, hv;
  logic [4:0] hn;
  wire bad = is_b && core_rst_n && core_up && was && lk_bad;
  always_ff @(posedge clk) begin
    sp   <= {sp[0], por_n};
    cr_q <= core_rst_n;
    was  <= core_up && (was || lk_up);
    wc   <= bad ? wc + 1'b1 : '0;
`ifdef LKR_NEG_KEEP                          // negative only: die B keeps its state (the RTL before D1375)
    rst_req <= 1'b0;
`else
    rst_req <= bad && (wc == ($clog2(W)+1)'(W - 1));
`endif
    if (!sp[1]) begin rc <= '0; lkr <= 1'b0; hv <= 1'b0; hn <= '0; was <= 1'b0; wc <= '0; rst_req <= 1'b0; end
`ifdef LKR_NEG_CLR                           // negative only: the reason goes with the core reset
    else if (!core_rst_n && !rst_req) begin lkr <= 1'b0; hv <= 1'b0; hn <= '0; end
`endif
    else begin
      if (cr_q && !core_rst_n) rc <= rc + 1'b1;
      if (rst_req) begin
        lkr <= 1'b1;
        if (!hv || dst[4:0] != 5'd0) begin hv <= dst[5]; hn <= dst[4:0]; end
      end
    end
    sta <= {hn, hv, lkr, rc, dst};
  end
endmodule
// lt_dsta (owner 234): {halted, any error, first event} of this die for the other one, from lt_errw's sticky word. Left out: 25 (part load on
// purpose), 27 and 28 (they come from the other die: sending them back would lock both dies).
module lt_dsta (
  input  logic clk, input logic rst_n, input logic [31:0] stk, output logic [6:0] dst
);
  logic [31:0] e;
  logic [4:0]  lo;
  assign e = stk & 32'hE5FF_FFFF;
  always_comb begin lo = 5'd0; for (int i = 31; i >= 0; i--) if (e[i]) lo = 5'(i); end
  always_ff @(posedge clk)
    if (!rst_n) dst <= '0;
    else begin dst[6] <= stk[31]; if (!dst[5] && (e != '0)) begin dst[5] <= 1'b1; dst[4:0] <= lo; end end
endmodule
