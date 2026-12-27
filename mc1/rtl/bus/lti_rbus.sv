// lti_rbus (owner 390, D1522, entry RB): the way of the results back to lti_disp. ONE bus of 2,048 b for COMBINE, attention, embedding and collector; the
// block norm keeps its own way (it comes from the east) and gets D1520's register here.
//   COMBINE  --(NCM - 1 registers)--+
//   attention, embedding -----------+-- J1 --+-- JC (first of NBS registers) -- ... -- lti_disp       J1, JC: OR of gated words, then a register
//   collector ------------------------------+
//   block norm --(NNM registers)-- lti_disp
// GRANT, no arbiter and no FIFO: lti_disp opens one sink at a time and gives ready to its source only. That ready goes back through registers and opens the source for
// ONE message: after the word with last the source stays shut until it has seen the ready low (the ready is masked in the clk in which the last word arrives, so it is low
// for one clk or more between two messages). lti_disp closes a sink only when the last word has arrived, so words of two sources are never under way together.
// CONDITION: the ready of a message, once high, stays high to its last word. goss_lt_ctop_hub: pay falls with the last word only.
// err (sticky): [0] two sources in one clk at a join, [1] a word arrives and nobody takes it. mute: the words are stopped on purpose (XRGATE), [1] is not judged.
// Data flops have no reset; words of a shut source are 0.
module lti_rb_src #(parameter int G = 2, parameter int NC = 1) (      // grant of one source. G registers from lti_disp's ready to the source, the last one is the source's own
  input  logic          clk, rst_n,
  input  logic          g,                    // ready at lti_disp, masked
  input  logic          valid, last,
  (* keep *) output logic          ready,     // = open
  output logic [NC-1:0] op                    // copies of open for the data slices, one beside each slice
);
  logic         gl;                           // g, G - 1 registers later
  logic         shut;
  if (G < 1) begin : g_stop lti_rb_src_stop_G u_stop (); end
  lti_rb_v #(.W(1), .N(G - 1)) u_g (.clk, .rst_n, .d(g), .q(gl));
  wire sh_n = gl && (shut || (valid && last && ready));
  always_ff @(posedge clk) begin
    shut  <= sh_n && rst_n;
    ready <= gl && !sh_n && rst_n;
  end
  for (genvar i = 0; i < NC; i++) begin : g_op    // one flop, one statement, one keep a copy: 16 equal bits of ONE statement become one flop in synthesis (390_syn, 406)
    (* keep *) logic o;
    always_ff @(posedge clk) o <= gl && !sh_n && rst_n;
    assign op[i] = o;
  end
endmodule

module lti_rb_j #(parameter int W = 128, parameter int NI = 2) (       // one slice of a join
  input  logic                 clk,
  input  logic [NI-1:0]        op,
  input  logic [NI-1:0][W-1:0] d,
  output logic [W-1:0]         q
);
  logic [W-1:0] o;
  always_comb begin o = '0; for (int i = 0; i < NI; i++) o = o | (d[i] & {W{op[i]}}); end
  always_ff @(posedge clk) q <= o;
endmodule

module lti_rb_p #(parameter int W = 128, parameter int N = 1) (        // one slice of plain registers
  input  logic         clk,
  input  logic [W-1:0] d,
  output logic [W-1:0] q
);
  if (N == 0) begin : g0 assign q = d; end
  else begin : g
    logic [W-1:0] s [N];
    always_ff @(posedge clk) begin s[0] <= d; for (int i = 1; i < N; i++) s[i] <= s[i-1]; end
    assign q = s[N-1];
  end
endmodule

module lti_rb_v #(parameter int W = 1, parameter int N = 1) (          // the same with reset: valid, last and grants
  input  logic         clk, rst_n,
  input  logic [W-1:0] d,
  output logic [W-1:0] q
);
  if (N == 0) begin : g0 assign q = d; end
  else begin : g
    logic [W-1:0] s [N];
    always_ff @(posedge clk) if (!rst_n) begin for (int i = 0; i < N; i++) s[i] <= '0; end
      else begin s[0] <= d; for (int i = 1; i < N; i++) s[i] <= s[i-1]; end
    assign q = s[N-1];
  end
endmodule

module lti_rbus #(
  parameter int VB  = 64,
  parameter int NCM = 3,          // COMBINE's registers up to and with J1 (two stand between its groups of columns)
  parameter int NBS = 2,          // registers from the collector to lti_disp: JC (RB) and RD
  parameter int NNM = 1,          // block norm (D1520)
  parameter int GCM = 4, parameter int GAT = 2, parameter int GEM = 2, parameter int GLR = 2, parameter int GNM = 1,      // registers of the grants
  localparam int DW = VB * 32, localparam int HW = VB * 16, localparam int NSL = DW / 128
) (
  input  logic          clk, rst_n, mute,
  // sources (s_*)
  input  logic          cs_valid, output logic cs_ready, input logic [DW-1:0] cs_data, input logic cs_last,      // goss_lt_comb
  input  logic          as_valid, output logic as_ready, input logic [HW-1:0] as_data, input logic as_last,      // attention, BF16
  input  logic          es_valid, output logic es_ready, input logic [HW-1:0] es_data, input logic es_last,      // embedding row
  input  logic          ls_valid, output logic ls_ready, input logic [DW-1:0] ls_data, input logic ls_last,      // lti_lrcol
  input  logic          ns_valid, output logic ns_ready, input logic [HW-1:0] ns_data, input logic ns_last,      // block norm, BF16
  // lti_disp
  output logic          cm_valid, input logic cm_ready, output logic cm_last,
  output logic          at_valid, input logic at_ready, output logic at_last,
  output logic          em_valid, input logic em_ready, output logic em_last,
  output logic          lr_valid, input logic lr_ready, output logic lr_last,
  output logic          nm_valid, input logic nm_ready, output logic nm_last,
  output logic [DW-1:0] bus,                  // collector and COMBINE take all of it, attention and embedding the high half of each 32 b
  output logic [HW-1:0] nm_data,
  output logic [1:0]    err
);
  if (NCM < 1 || NBS < 1 || NNM < 0) begin : g_stop lti_rbus_stop_stages u_stop (); end
  // ---- grants
  logic [NSL-1:0] c_op, a_op, e_op, l_op, n_op;
  lti_rb_src #(.G(GCM), .NC(NSL)) u_gc (.clk, .rst_n, .g(cm_ready && !(cm_valid && cm_last)), .valid(cs_valid), .last(cs_last), .ready(cs_ready), .op(c_op));
  lti_rb_src #(.G(GAT), .NC(NSL)) u_ga (.clk, .rst_n, .g(at_ready && !(at_valid && at_last)), .valid(as_valid), .last(as_last), .ready(as_ready), .op(a_op));
  lti_rb_src #(.G(GEM), .NC(NSL)) u_ge (.clk, .rst_n, .g(em_ready && !(em_valid && em_last)), .valid(es_valid), .last(es_last), .ready(es_ready), .op(e_op));
  lti_rb_src #(.G(GLR), .NC(NSL)) u_gl (.clk, .rst_n, .g(lr_ready && !(lr_valid && lr_last)), .valid(ls_valid), .last(ls_last), .ready(ls_ready), .op(l_op));
  lti_rb_src #(.G(GNM), .NC(NSL)) u_gn (.clk, .rst_n, .g(nm_ready && !(nm_valid && nm_last)), .valid(ns_valid), .last(ns_last), .ready(ns_ready), .op(n_op));
  wire c_go = cs_valid && cs_ready, a_go = as_valid && as_ready, e_go = es_valid && es_ready, l_go = ls_valid && ls_ready, n_go = ns_valid && ns_ready;

  // ---- valid and last: {last, valid}
  logic [1:0]            cvl;                 // COMBINE's, NCM - 1 registers later: at J1
  logic [1:0]            j_c, j_a, j_e;       // J1
  lti_rb_v #(.W(2), .N(NCM - 1)) u_cv (.clk, .rst_n, .d({cs_last && c_go, c_go}), .q(cvl));
  always_ff @(posedge clk) if (!rst_n) begin j_c <= '0; j_a <= '0; j_e <= '0; end
    else begin j_c <= cvl; j_a <= {as_last && a_go, a_go}; j_e <= {es_last && e_go, e_go}; end
  lti_rb_v #(.W(8), .N(NBS)) u_bv (.clk, .rst_n, .d({ls_last && l_go, l_go, j_e, j_a, j_c}), .q({lr_last, lr_valid, em_last, em_valid, at_last, at_valid, cm_last, cm_valid}));
  lti_rb_v #(.W(2), .N(NNM)) u_nv (.clk, .rst_n, .d({ns_last && n_go, n_go}), .q({nm_last, nm_valid}));

  // ---- data, 16 slices of 128 b. COMBINE's words are gated at COMBINE, so they reach J1 as 0 when it is shut; the other two are gated in J1 itself
  for (genvar s = 0; s < NSL; s++) begin : g_s
    logic [127:0] c0, c1, a0, e0, j1, jc;
    always_comb begin
      a0 = '0; e0 = '0;
      for (int k = 0; k < 4; k++) begin a0[32*k + 16 +: 16] = as_data[64*s + 16*k +: 16]; e0[32*k + 16 +: 16] = es_data[64*s + 16*k +: 16]; end
    end
    assign c0 = cs_data[128*s +: 128] & {128{c_op[s]}};
    lti_rb_p #(.W(128), .N(NCM - 1)) u_c (.clk, .d(c0), .q(c1));
    lti_rb_j #(.W(128), .NI(3)) u_j1 (.clk, .op({e_op[s], a_op[s], 1'b1}), .d({e0, a0, c1}), .q(j1));
    lti_rb_j #(.W(128), .NI(2)) u_jc (.clk, .op({l_op[s], 1'b1}), .d({ls_data[128*s +: 128], j1}), .q(jc));
    lti_rb_p #(.W(128), .N(NBS - 1)) u_b (.clk, .d(jc), .q(bus[128*s +: 128]));
    lti_rb_p #(.W(64),  .N(NNM)) u_n (.clk, .d(ns_data[64*s +: 64] & {64{n_op[s]}}), .q(nm_data[64*s +: 64]));
  end

  // ---- errors
  wire two1 = (cvl[0] && a_go) || (cvl[0] && e_go) || (a_go && e_go);
  wire twoc = l_go && (j_c[0] || j_a[0] || j_e[0]);
  wire lost = (cm_valid && !cm_ready) || (at_valid && !at_ready) || (em_valid && !em_ready) || (lr_valid && !lr_ready) || (nm_valid && !nm_ready);
  always_ff @(posedge clk) if (!rst_n) err <= '0; else begin if (two1 || twoc) err[0] <= 1'b1; if (lost && !mute) err[1] <= 1'b1; end
endmodule
