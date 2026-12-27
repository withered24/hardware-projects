// lt_ftree.sv -- the lane strip's fold tree and fold-group root (lt-card, 2026-11-28; D27: owner lt-card).
// ARITH_SPEC v2.2 1.4 rule TS / class T (D25): the lane engines (gl_nvfold, SO 3, NG 1, in_tree 1) hand out one tree
// node per row per read (kind A: the scaled level-1 node of a 32-block; F8 / B16 / F32: one TREE32 block). A fold unit
// adds the nodes of the engines of one fold group pairwise by tree position (PTREE) and applies the root.
//
// lt_ftree   one tree over N positions, fixed wiring: the node at level l, index i adds the level l-1 nodes 2i and
//            2i + 1; a missing right node passes the left one unchanged. Positions are valid as a prefix (0 .. n-1),
//            so the result is PTREE(n) of ARITH_SPEC v2.2 for every n the tree is built for:
//              - right node does not exist for any n <= N: a FLAT-cycle register line (gd_dly), no adder;
//              - right node exists for n = N but not for every n >= NMIN: an adder whose b input is -0.0 while the
//                right node is not valid (RN32(a + -0.0) = a for every a that is not a NaN, -0.0 included);
//              - otherwise a plain adder.
//            Latency $clog2(N) x FLAT, one row per cycle, no state between rows.
// lt_funit   one fold unit: NT trees (2: lo and hi, then the halves add; 1: a single tree), the root, one clock gate.
//            Root, selected per row by in_mode (travels with the row):
//              in_mode[0] scale: x in_ts (FP32 tensor scale, gd_fmul_p); 0: x 1.0 (exact, the raw F32 sum)
//              in_mode[1] relu2: relu then square in F32 (gl_relu2 MODE 0); needs RELU = 1
//              in_mode[2] bf16 : round the result to BF16 (out_y[15:0], upper half 0)
//            up / shared up: 3'b111; lm_head: 3'b001; down halves: 3'b101; Mamba, attention, router sums: 3'b000.
//            rt_ts is NOT carried through the tree: the sequencer presents it LTREE cycles after the row it scales
//            (localparam LTREE = tree levels x FLAT + FLAT if NT = 2). One strip-level delay line serves all units.
//            Latency in -> out: LTREE + LAT_MUL + 1, + LAT_MUL more with relu2.
// Clock gate (D12): one gd_icg per unit. On while a row is arriving or in flight (free-running hold counter), under
// cg_en, or in reset. Rule G1: every path from a port into a gated flop has logic on it (valid and tag are ANDed at
// the tree inputs; data enters through the adder's phase 0 or an AND with its valid; rt_ts through the mode select).
// One netlist (D13): no per-die parameter, no $readmemh.
module lt_ftree
  import gd_fpp_pkg::*;
#(
  parameter int N    = 42,          // positions (leaves)
  parameter int NMIN = N,           // smallest number of valid positions the tree is used with
  parameter int TW   = 4,
  parameter int FLAT = LAT_ADD
) (
  input  logic            clk,
  input  logic            rst_n,
  input  logic [N-1:0]    in_vld,   // prefix: in_vld[i] implies in_vld[i-1]
  input  logic [TW-1:0]   in_tag,
  input  logic [N*32-1:0] in_y,
  output logic            out_vld,
  output logic [TW-1:0]   out_tag,
  output logic [31:0]     out_y
);
  localparam int NL = (N > 1) ? $clog2(N) : 0;
  localparam logic [31:0] NEG0 = 32'h8000_0000;
  function automatic int wl(input int l);        // nodes at level l
    int n;
    n = N;
    for (int i = 0; i < l; i++) n = (n + 1) / 2;
    return n;
  endfunction

  wire [31:0]   d  [0:NL][0:N-1];
  wire          v  [0:NL][0:N-1];
  wire [TW-1:0] tg [0:NL];
  for (genvar i = 0; i < N; i++) begin : g_in
    assign v[0][i] = in_vld[i] & rst_n;
    assign d[0][i] = in_y[32*i +: 32];
  end
  assign tg[0] = in_tag & {TW{in_vld[0]}};

  for (genvar l = 0; l < NL; l++) begin : g_l
    for (genvar i = 0; i < wl(l + 1); i++) begin : g_n
      localparam bit HASR = (2*i + 1 < wl(l));
      localparam bit DYN  = HASR && (((2*i + 1) << l) >= NMIN);      // first leaf of the right node >= NMIN
      if (HASR) begin : g_add
        wire [31:0] b;
        assign b = (DYN && !v[l][2*i+1]) ? NEG0 : d[l][2*i+1];
        if (i == 0) begin : g_t
          gd_fadd_p #(.EW(8), .MW(23), .LAT(FLAT), .TW(TW)) u_a (.clk, .rst_n, .in_vld(v[l][0]), .in_tag(tg[l]),
            .a(d[l][0]), .b(b), .out_vld(v[l+1][0]), .out_tag(tg[l+1]), .y(d[l+1][0]));
        end else begin : g_p
          gd_fadd_p #(.EW(8), .MW(23), .LAT(FLAT), .TW(1)) u_a (.clk, .rst_n, .in_vld(v[l][2*i]), .in_tag(1'b0),
            .a(d[l][2*i]), .b(b), .out_vld(v[l+1][i]), .out_tag(), .y(d[l+1][i]));
        end
      end else begin : g_pass
        wire [31:0] pd;
        assign pd = (l == 0) ? (d[l][2*i] & {32{v[l][2*i]}}) : d[l][2*i];
        gd_dly #(.W(32), .TW(1), .N(FLAT)) u_d (.clk, .rst_n, .iv(v[l][2*i]), .it(1'b0), .id(pd), .ov(v[l+1][i]),
          .ot(), .od(d[l+1][i]));
      end
    end
  end
  assign out_vld = v[NL][0];
  assign out_tag = tg[NL];
  assign out_y   = d[NL][0];
endmodule

module lt_funit
  import gd_fpp_pkg::*;
#(
  parameter int N    = 42,          // positions per tree
  parameter int NT   = 2,           // trees: 2 = lo + hi and the halves add; 1 = one tree
  parameter int NMIN = N,           // smallest valid count of the LAST tree (the first tree is always full)
  parameter bit RELU = 1'b1,        // root has the relu2 unit
  parameter int TW   = 4,
  parameter bit CG   = 1'b1,
  parameter int FLAT = LAT_ADD
) (
  input  logic               clk,
  input  logic               rst_n,
  input  logic               cg_en,      // sequencer: keep the unit clocked; 0 = valid-driven only
  input  logic               in_vld,     // a row of nodes this cycle
  input  logic [NT*N-1:0]    in_pv,      // valid positions of this row (a prefix inside each tree; position 0 set)
  input  logic [2:0]         in_mode,    // {bf16, relu2, scale}
  input  logic [TW-1:0]      in_tag,
  input  logic [NT*N*32-1:0] in_y,       // node of tree t, position i at [32*(N*t + i) +: 32]
  input  logic [31:0]        rt_ts,      // tensor scale of the row that leaves the trees this cycle (see header)
  output logic               out_vld,
  output logic [TW-1:0]      out_tag,
  output logic [2:0]         out_mode,
  output logic [31:0]        out_y
);
  localparam int NLV   = (N > 1) ? $clog2(N) : 0;
  localparam int LTREE = NLV * FLAT + ((NT == 2) ? FLAT : 0);
  localparam int LTOT  = LTREE + LAT_MUL + (RELU ? LAT_MUL : 0) + 1;
  localparam int XW    = TW + 3;
  localparam logic [31:0] ONE = 32'h3F80_0000;
  if (NT != 1 && NT != 2) begin : g_bad
    $error("lt_funit: NT must be 1 or 2");
  end

  // ---- clock gate: ungated hold counter; the gate is on from the cycle a row arrives until it has left the unit
  localparam int CGN = LTOT + 2;
  localparam int CGW = $clog2(CGN + 1);
  logic [CGW-1:0] cgc;
  logic           cg_open, gclk;
  always_ff @(posedge clk) begin
    if (!rst_n)           cgc <= '0;
    else if (in_vld)      cgc <= CGW'(CGN);
    else if (cgc != 0)    cgc <= cgc - CGW'(1);
  end
  assign cg_open = !rst_n || cg_en || in_vld || (cgc != 0);
  if (CG) begin : g_icg
    gd_icg u_icg (.clk, .en(cg_open), .gclk);
  end else begin : g_noicg
    assign gclk = clk;
  end

  // ---- trees
  logic [NT-1:0]   tv;
  logic [XW-1:0]   tt;
  logic [NT*32-1:0] ty;
  lt_ftree #(.N(N), .NMIN((NT == 1) ? NMIN : N), .TW(XW), .FLAT(FLAT)) u_t0 (.clk(gclk), .rst_n,
    .in_vld(in_pv[N-1:0] & {N{in_vld}}), .in_tag({in_tag, in_mode}), .in_y(in_y[N*32-1:0]),
    .out_vld(tv[0]), .out_tag(tt), .out_y(ty[31:0]));
  logic            hv;
  logic [XW-1:0]   ht;
  logic [31:0]     hy;
  if (NT == 2) begin : g_hi
    lt_ftree #(.N(N), .NMIN(NMIN), .TW(1), .FLAT(FLAT)) u_t1 (.clk(gclk), .rst_n,
      .in_vld(in_pv[2*N-1:N] & {N{in_vld}}), .in_tag(1'b0), .in_y(in_y[2*N*32-1:N*32]),
      .out_vld(tv[1]), .out_tag(), .out_y(ty[63:32]));
    // the halves add: RN32(T_lo + T_hi) (up form), or the last add of a 33..64-leaf half
    gd_fadd_p #(.EW(8), .MW(23), .LAT(FLAT), .TW(XW)) u_h (.clk(gclk), .rst_n, .in_vld(tv[0]), .in_tag(tt),
      .a(ty[31:0]), .b(ty[63:32]), .out_vld(hv), .out_tag(ht), .y(hy));
`ifndef SYNTHESIS
    always_ff @(posedge gclk) if (rst_n && tv[0] && !tv[1]) $error("lt_funit: lo tree result without a hi tree result");
`endif
  end else begin : g_one
    assign hv = tv[0];
    assign ht = tt;
    assign hy = ty[31:0];
  end

  // ---- root: x ts (or x 1.0), relu2, bf16
  logic            mv, rv;
  logic [XW-1:0]   mt, rt;
  logic [31:0]     my, ry, sel;
  logic [15:0]     selb;
  gd_fmul_p #(.EW(8), .MW(23), .LAT(LAT_MUL), .TW(XW)) u_ts (.clk(gclk), .rst_n, .in_vld(hv), .in_tag(ht), .a(hy),
    .b(ht[0] ? rt_ts : ONE), .out_vld(mv), .out_tag(mt), .y(my));
  if (RELU) begin : g_r2
    gl_relu2 #(.MODE(1'b0), .LAT(LAT_MUL), .TW(XW)) u_r2 (.clk(gclk), .rst_n, .in_vld(mv && mt[1]), .in_tag(mt), .x(my),
      .out_vld(rv), .out_tag(rt), .y(ry));
`ifndef SYNTHESIS
    always_ff @(posedge gclk) if (rst_n && rv && mv && !mt[1]) $error("lt_funit: two results in one cycle");
`endif
  end else begin : g_nr2
    assign rv = 1'b0;
    assign rt = '0;
    assign ry = '0;
`ifndef SYNTHESIS
    always_ff @(posedge gclk) if (rst_n && mv && mt[1]) $error("lt_funit: relu2 asked of a root built without it");
`endif
  end
  assign sel = rv ? ry : my;
  gd_f32_to_bf16 u_bf (.a(sel), .y(selb));
  always_ff @(posedge gclk) begin
    if (!rst_n) out_vld <= 1'b0;
    else        out_vld <= rv || (mv && !mt[1]);
    {out_tag, out_mode} <= rv ? rt : mt;
    out_y <= (rv ? rt[2] : mt[2]) ? {16'h0, selb} : sel;
  end
endmodule
