// lt_lk.sv (owner 203, D1293 d): parts of the registered link between the host block and the hub. Plain flops, synchronous reset, no clock gate.
// Rule of the link: nothing but flop to flop over the distance (lt_pipe). Flow control is by credits: the sender may have D words out, a word's
// credit comes back when the word is TAKEN at the far end. So no ready crosses the distance and the number of stages may change freely.
// Restart: the receiving side of the pair owns "up". It stays down for T clocks after its reset, longer than both ways together, so every old
// word has arrived and been dropped before the first new one can be sent. No word of an earlier run can pass a reset, however short the reset is.
module lt_lkup #(parameter int T = 16) (input logic clk, input logic rst_n, output logic up);
  localparam int CW = $clog2(T + 1);
  logic [CW-1:0] c;
  always_ff @(posedge clk)
    if (!rst_n) begin c <= '0; up <= 1'b0; end
    else if (!up) begin c <= c + 1'b1; if (c == CW'(T - 1)) up <= 1'b1; end
endmodule

module lt_lktx #(parameter int W = 8, parameter int D = 4) (
  input  logic clk, input logic up,           // up = 0: nothing is sent, all credits are back
  input  logic s_valid, output logic s_ready, input logic [W-1:0] s_data,
  output logic f_v, output logic [W-1:0] f_d, // first flop of the way out
  input  logic cr,                            // one clock per word taken at the far end
  output logic idle                           // every word sent has been taken
);
  localparam int CW = $clog2(D + 1);
  logic [CW-1:0] n;
  wire go = s_valid && s_ready;
  assign s_ready = up && (n != '0);
  assign idle    = (n == CW'(D));
  always_ff @(posedge clk) begin
    f_v <= go;
    if (go) f_d <= s_data;
    if (!up) n <= CW'(D);
`ifdef L_CRED
    else n <= n - CW'(go && (n != CW'(1))) + CW'(cr && (n != CW'(D)));       // negative only: the last credit is spent twice
`else
    else n <= n - CW'(go) + CW'(cr);
`endif
  end
endmodule

module lt_lkrx #(parameter int W = 8, parameter int D = 4) (
  input  logic clk, input logic up,           // up = 0: arriving words are dropped, the store is empty
  input  logic f_v, input logic [W-1:0] f_d,
  output logic m_valid, input logic m_ready, output logic [W-1:0] m_data,
  output logic cr, output logic ovf           // ovf: a word came without room; sticky until the next restart, must never happen
);
  localparam int AW = (D > 1) ? $clog2(D) : 1, CW = $clog2(D + 1);
  logic [W-1:0]  q [D];
  logic [AW-1:0] wp, rp;
  logic [CW-1:0] n;
  wire full = (n == CW'(D));
  wire push = f_v && up && !full;
  wire pop  = m_valid && m_ready;
  assign m_valid = up && (n != '0);
  function automatic logic [AW-1:0] inc(input logic [AW-1:0] p); return (p == AW'(D - 1)) ? '0 : p + 1'b1; endfunction
`ifdef L_ORDER
  assign m_data  = q[inc(rp)];                                             // negative only: read one place off
`else
  assign m_data  = q[rp];
`endif
  always_ff @(posedge clk) begin
    if (push) q[wp] <= f_d;
    if (!up) begin wp <= '0; rp <= '0; n <= '0; cr <= 1'b0; ovf <= 1'b0; end
    else begin
      if (push) wp <= inc(wp);
      if (pop)  rp <= inc(rp);
      n  <= n + CW'(push) - CW'(pop);
      cr <= pop;
      if (f_v && full) ovf <= 1'b1;
    end
  end
endmodule
