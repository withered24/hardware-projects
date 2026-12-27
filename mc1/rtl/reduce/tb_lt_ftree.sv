// tb_lt_ftree: lt_ftree / lt_funit (the strip's fold tree and fold-group root) against lt-golden's rule TS vectors
// (ARITH_SPEC v2.2 1.4; ref/lightning/vectors/tree_expert.npz, tree_fp8.npz, converted by lanes/gen/nvtree_vec.py:
// the same hex files tb_nvtree uses). The inputs are golden's level-1 nodes (kind A) and TREE32 leaves (FP8), i.e. what
// the lane engine emits (proved bit for bit by lt-moe's tb_nvtree); the outputs must be golden's row results.
//   uT  lt_ftree N 42               T_lo, T_hi of expert up (K 2,688) and of FP8 in_proj
//   uA  lt_funit N 42, NT 2, RELU   bank A: acc = RN32(T_lo + T_hi), up = acc x ts, act = bf16(relu2(up)); FP8 acc
//   uB  lt_funit N 29, NT 1         bank B: routed down half: T, y = bf16(T x ts)
//   uC  lt_funit N 32, NT 2, NMIN 26  bank C: shared down half (58 nodes: 32 + 26): T, y; FP8 out_proj half (64 leaves): T
// Three passes over every row: lane timing (8 rows, 8 idle cycles), back to back in a scrambled order, random gaps
// (uA: one root mode per run of rows, 8 idle cycles at a mode change; the RTL's $error catches a collision)
// (some long enough to close the clock gate). Positions that are not valid carry 32'hDEADBEEF. rt_ts is driven through
// a TB delay line of LTREE cycles and is garbage for rows that are not scaled.
// Plusargs: +dir=<vector dir>; +neg=1 swaps tree positions 5 and 6 at uB; +neg=2 presents rt_ts one cycle early.
// Both must end in RESULT FAIL (the run script checks that).
`timescale 1ns/1ps
module tb_lt_ftree;
  import gd_fpp_pkg::*;
  parameter bit CG = 1'b1;
  localparam int NT = 2, O = 16, O8 = 8, KS = 8256, K8S = 6784, TW = 6;
  localparam int LT_T = 6 * LAT_ADD, LT_A = 7 * LAT_ADD, LT_B = 5 * LAT_ADD, LT_C = 6 * LAT_ADD;

  function automatic int kof(input int t);   return (t == 0) ? 2688 : (t == 1) ? 1856 : 3712;  endfunction
  function automatic int kb(input int t);    return (t == 0) ? 0 : (t == 1) ? 2688 : 4544;  endfunction
  function automatic int k8of(input int t);  return (t == 0) ? 2688 : 4096;  endfunction
  function automatic int k8b(input int t);   return (t == 0) ? 0 : 2688;  endfunction

  logic [31:0] vn1 [KS];
  logic [31:0] vo  [3*NT*O*5];
  logic [31:0] vts [3];
  logic [31:0] vbp [NT*O8*K8S/32];
  logic [31:0] vo8 [2*NT*O8*3];
  function automatic logic [31:0] n1(input int t, input int hf, input int tok, input int row, input int i);
    return vn1[kb(t) + ((hf*NT + tok)*O + row)*(kof(t)/64) + i];
  endfunction
  function automatic logic [31:0] bp(input int t, input int tok, input int row, input int b);
    return vbp[NT*O8*k8b(t)/32 + (tok*O8 + row)*(k8of(t)/32) + b];
  endfunction
  function automatic int ob(input int t, input int tok, input int row);   return ((t*NT + tok)*O + row)*5;  endfunction
  function automatic int ob8(input int t, input int tok, input int row);  return ((t*NT + tok)*O8 + row)*3;  endfunction

  logic clk = 0, rst_n = 0;
  always #0.5 clk = ~clk;
  int neg;

  // ---------------- DUTs
  logic [41:0]      t_v;   logic [TW-1:0] t_tag;  logic [42*32-1:0] t_y;
  logic             t_ov;  logic [TW-1:0] t_ot;   logic [31:0] t_oy;
  lt_ftree #(.N(42), .TW(TW)) uT (.clk, .rst_n, .in_vld(t_v), .in_tag(t_tag), .in_y(t_y), .out_vld(t_ov), .out_tag(t_ot),
    .out_y(t_oy));

  logic             a_v;   logic [83:0] a_pv;  logic [2:0] a_m;  logic [TW-1:0] a_tag;  logic [84*32-1:0] a_y;
  logic [31:0]      a_ts, a_rts;
  logic             a_ov;  logic [TW-1:0] a_ot;  logic [2:0] a_om;  logic [31:0] a_oy;
  lt_funit #(.N(42), .NT(2), .RELU(1'b1), .TW(TW), .CG(CG)) uA (.clk, .rst_n, .cg_en(1'b0), .in_vld(a_v), .in_pv(a_pv),
    .in_mode(a_m), .in_tag(a_tag), .in_y(a_y), .rt_ts(a_rts), .out_vld(a_ov), .out_tag(a_ot), .out_mode(a_om), .out_y(a_oy));

  logic             b_v;   logic [28:0] b_pv;  logic [2:0] b_m;  logic [TW-1:0] b_tag;  logic [29*32-1:0] b_y;
  logic [31:0]      b_ts, b_rts;
  logic             b_ov;  logic [TW-1:0] b_ot;  logic [2:0] b_om;  logic [31:0] b_oy;
  lt_funit #(.N(29), .NT(1), .RELU(1'b0), .TW(TW), .CG(CG)) uB (.clk, .rst_n, .cg_en(1'b0), .in_vld(b_v), .in_pv(b_pv),
    .in_mode(b_m), .in_tag(b_tag), .in_y(b_y), .rt_ts(b_rts), .out_vld(b_ov), .out_tag(b_ot), .out_mode(b_om), .out_y(b_oy));

  logic             c_v;   logic [63:0] c_pv;  logic [2:0] c_m;  logic [TW-1:0] c_tag;  logic [64*32-1:0] c_y;
  logic [31:0]      c_ts, c_rts;
  logic             c_ov;  logic [TW-1:0] c_ot;  logic [2:0] c_om;  logic [31:0] c_oy;
  lt_funit #(.N(32), .NT(2), .NMIN(26), .RELU(1'b0), .TW(TW), .CG(CG)) uC (.clk, .rst_n, .cg_en(1'b0), .in_vld(c_v),
    .in_pv(c_pv), .in_mode(c_m), .in_tag(c_tag), .in_y(c_y), .rt_ts(c_rts), .out_vld(c_ov), .out_tag(c_ot),
    .out_mode(c_om), .out_y(c_oy));

  // rt_ts: the sequencer's strip-level delay line, LTREE cycles (neg = 2: one cycle short)
  logic [31:0] a_d [64], b_d [64], c_d [64];
  always_ff @(posedge clk) begin
    a_d[0] <= a_ts;  b_d[0] <= b_ts;  c_d[0] <= c_ts;
    for (int i = 1; i < 64; i++) begin a_d[i] <= a_d[i-1];  b_d[i] <= b_d[i-1];  c_d[i] <= c_d[i-1]; end
  end
  assign a_rts = a_d[LT_A - 1 - ((neg == 2) ? 1 : 0)];
  assign b_rts = b_d[LT_B - 1 - ((neg == 2) ? 1 : 0)];
  assign c_rts = c_d[LT_C - 1 - ((neg == 2) ? 1 : 0)];

  // ---------------- expected results, in order, per DUT
  typedef struct packed { logic [31:0] y; logic [TW-1:0] tag; logic [2:0] m; } ex_t;
  logic [$bits(ex_t)-1:0] qT [$], qA [$], qB [$], qC [$];
  int nT, nA, nB, nC, badT, badA, badB, badC;
  ex_t e_m;
`define LT_CHK(WHO, Q, N, BAD, Y, TAG, M, HASM)     if (Q.size() == 0) begin       if (BAD < 10) $display("MISMATCH %s: result with no row expected (%08x)", WHO, Y);       BAD++;     end else begin       e_m = Q.pop_front();       N++;       if (Y !== e_m.y || TAG !== e_m.tag || (HASM && M !== e_m.m)) begin         if (BAD < 10) $display("MISMATCH %s row %0d: rtl %08x golden %08x tag %0d/%0d mode %b/%b", WHO, N - 1, Y, e_m.y,                                TAG, e_m.tag, M, e_m.m);         BAD++;       end     end
  always @(negedge clk) if (rst_n) begin
    if (t_ov) begin `LT_CHK("uT", qT, nT, badT, t_oy, t_ot, 3'b0, 1'b0) end
    if (a_ov) begin `LT_CHK("uA", qA, nA, badA, a_oy, a_ot, a_om, 1'b1) end
    if (b_ov) begin `LT_CHK("uB", qB, nB, badB, b_oy, b_ot, b_om, 1'b1) end
    if (c_ov) begin `LT_CHK("uC", qC, nC, badC, c_oy, c_ot, c_om, 1'b1) end
  end

  // gated-clock activity
  int onA, offA, onB, offB, onC, offC;
  always @(posedge clk) if (rst_n) begin
    #0.2;
    if (uA.gclk) onA++; else offA++;
    if (uB.gclk) onB++; else offB++;
    if (uC.gclk) onC++; else offC++;
  end

  // ---------------- rows
  localparam int RT = 96, RA = 112, RB = 128, RC = 160;
  task automatic row_T(input int r, input int tag);
    int tok, row, hf, q;
    ex_t e;
    t_v = '1;  t_tag = TW'(tag);
    if (r < 64) begin
      tok = r / 32;  row = (r / 2) % 16;  hf = r % 2;
      for (int i = 0; i < 42; i++) t_y[32*i +: 32] = n1(0, hf, tok, row, i);
      e.y = vo[ob(0, tok, row) + hf];
    end else begin
      q = r - 64;  tok = q / 16;  row = (q / 2) % 8;  hf = q % 2;
      for (int i = 0; i < 42; i++) t_y[32*i +: 32] = bp(0, tok, row, 42*hf + i);
      e.y = vo8[ob8(0, tok, row) + hf];
    end
    e.tag = TW'(tag);  e.m = 3'b0;
    qT.push_back(e);
  endtask
  task automatic row_A(input int r, input int tag);
    int tok, row, m, q;
    ex_t e;
    a_v = 1;  a_pv = '1;  a_tag = TW'(tag);
    if (r < 96) begin
      m = r / 32;  tok = (r / 16) % 2;  row = r % 16;
      for (int i = 0; i < 84; i++) a_y[32*i +: 32] = n1(0, i / 42, tok, row, i % 42);
      a_m = (m == 0) ? 3'b000 : (m == 1) ? 3'b001 : 3'b111;
      e.y = vo[ob(0, tok, row) + 2 + m];
    end else begin
      q = r - 96;  tok = q / 8;  row = q % 8;
      for (int i = 0; i < 84; i++) a_y[32*i +: 32] = bp(0, tok, row, i);
      a_m = 3'b000;
      e.y = vo8[ob8(0, tok, row) + 2];
    end
    a_ts = a_m[0] ? vts[0] : 32'hDEADBEEF;
    e.tag = TW'(tag);  e.m = a_m;
    qA.push_back(e);
  endtask
  task automatic row_B(input int r, input int tag);
    int tok, row, hf, m, j;
    ex_t e;
    tok = r / 64;  row = (r / 4) % 16;  hf = (r / 2) % 2;  m = r % 2;
    b_v = 1;  b_pv = '1;  b_tag = TW'(tag);
    for (int i = 0; i < 29; i++) begin
      j = (neg == 1 && i == 5) ? 6 : (neg == 1 && i == 6) ? 5 : i;
      b_y[32*i +: 32] = n1(1, hf, tok, row, j);
    end
    b_m = m ? 3'b101 : 3'b000;
    b_ts = b_m[0] ? vts[1] : 32'hDEADBEEF;
    e.y = vo[ob(1, tok, row) + (m ? 2 : 0) + hf];
    e.tag = TW'(tag);  e.m = b_m;
    qB.push_back(e);
  endtask
  task automatic row_C(input int r, input int tag);
    int tok, row, hf, m, q;
    ex_t e;
    c_v = 1;  c_tag = TW'(tag);
    if (r < 128) begin                                   // shared down half: 58 nodes = lo 32 + hi 26
      tok = r / 64;  row = (r / 4) % 16;  hf = (r / 2) % 2;  m = r % 2;
      c_pv = {6'b0, {58{1'b1}}};
      for (int i = 0; i < 64; i++) c_y[32*i +: 32] = (i < 58) ? n1(2, hf, tok, row, i) : 32'hDEADBEEF;
      c_m = m ? 3'b101 : 3'b000;
      e.y = vo[ob(2, tok, row) + (m ? 2 : 0) + hf];
    end else begin                                       // FP8 out_proj half: 64 leaves
      q = r - 128;  tok = q / 16;  row = (q / 2) % 8;  hf = q % 2;
      c_pv = '1;
      for (int i = 0; i < 64; i++) c_y[32*i +: 32] = bp(1, tok, row, 64*hf + i);
      c_m = 3'b000;
      e.y = vo8[ob8(1, tok, row) + hf];
    end
    c_ts = c_m[0] ? vts[2] : 32'hDEADBEEF;
    e.tag = TW'(tag);  e.m = c_m;
    qC.push_back(e);
  endtask
  task automatic idle(input int who);
    case (who)
      0: begin t_v = '0;  t_y = {42{32'hDEADBEEF}};  t_tag = '1; end
      1: begin a_v = 0;  a_y = {84{32'hDEADBEEF}};  a_ts = 32'hDEADBEEF;  a_m = 3'b111;  a_tag = '1; end
      2: begin b_v = 0;  b_y = {29{32'hDEADBEEF}};  b_ts = 32'hDEADBEEF;  b_m = 3'b111;  b_tag = '1; end
      3: begin c_v = 0;  c_y = {64{32'hDEADBEEF}};  c_ts = 32'hDEADBEEF;  c_m = 3'b111;  c_tag = '1; end
    endcase
  endtask
  // stimulus changes just after the rising edge, as a flop output does (gd_icg samples its enable in the low phase)
  task automatic tick;
    @(posedge clk);
    #0.1;
  endtask
  function automatic int modeA(input int r);   return (r < 96) ? r / 32 : 0;  endfunction
  // one DUT's three passes. uA: 8 idle cycles at every root-mode change (interface assumption 6: a relu2 row leaves
  // LAT_MUL cycles later than a plain row, so rows of different modes are never closer than 8 cycles)
  task automatic run(input int who, input int nr, input int mult, input int seed);
    int r, tag, gap, s, lm;
    s = seed;  tag = 0;  lm = -1;
    for (int pass = 0; pass < 3; pass++) begin
      for (int k = 0; k < nr; k++) begin
        r = (pass == 0) ? k : (k * mult + pass) % nr;
        if (who == 1 && lm >= 0 && modeA(r) != lm) begin
          tick();
          idle(who);
          repeat (8) tick();
        end else tick();
        lm = modeA(r);
        case (who)
          0: row_T(r, tag);
          1: row_A(r, tag);
          2: row_B(r, tag);
          3: row_C(r, tag);
        endcase
        tag++;
        gap = 0;
        if (pass == 0 && k % 8 == 7) gap = 8;
        if (pass == 2) begin
          s = (s * 1103515245 + 12345) & 32'h7FFFFFFF;
          gap = ((s >> 8) % 16 == 0) ? 90 : ((s >> 12) % 4);
        end
        if (gap != 0) begin
          tick();
          idle(who);
          repeat (gap - 1) tick();
        end
      end
      tick();
      idle(who);
      repeat (120) tick();
    end
  endtask

  string dir;
  int bad;
  initial begin : p_main
    if (!$value$plusargs("dir=%s", dir)) dir = ".";
    if (!$value$plusargs("neg=%d", neg)) neg = 0;
    $readmemh($sformatf("%s/nvt_n1.hex", dir), vn1);  $readmemh($sformatf("%s/nvt_o.hex", dir), vo);
    $readmemh($sformatf("%s/nvt_ts.hex", dir), vts);  $readmemh($sformatf("%s/nvt8_bp.hex", dir), vbp);
    $readmemh($sformatf("%s/nvt8_o.hex", dir), vo8);
    nT = 0; nA = 0; nB = 0; nC = 0; badT = 0; badA = 0; badB = 0; badC = 0;
    onA = 0; offA = 0; onB = 0; offB = 0; onC = 0; offC = 0;
    for (int w = 0; w < 4; w++) idle(w);
    a_pv = '1;  b_pv = '1;  c_pv = '1;
    if ($isunknown(vn1[KS-1]) || $isunknown(vo[3*NT*O*5-1]) || $isunknown(vts[2]) || $isunknown(vbp[NT*O8*K8S/32-1]) ||
        $isunknown(vo8[2*NT*O8*3-1])) begin
      $display("RESULT FAIL lt_ftree (vector files missing or short in %s)", dir);
      $finish;
    end
    if (uA.LTREE != LT_A || uB.LTREE != LT_B || uC.LTREE != LT_C) begin
      $display("RESULT FAIL lt_ftree (LTREE %0d %0d %0d differs from the TB's %0d %0d %0d)", uA.LTREE, uB.LTREE,
               uC.LTREE, LT_A, LT_B, LT_C);
      $finish;
    end
    repeat (4) @(posedge clk);
    rst_n <= 1;
    repeat (4) @(posedge clk);
    fork
      run(0, RT, 37, 11);
      run(1, RA, 45, 22);
      run(2, RB, 37, 33);
      run(3, RC, 37, 44);
    join
    repeat (200) @(negedge clk);
    bad = badT + badA + badB + badC;
    if (qT.size() + qA.size() + qB.size() + qC.size() != 0) begin
      $display("MISMATCH: rows never answered: uT %0d uA %0d uB %0d uC %0d", qT.size(), qA.size(), qB.size(), qC.size());
      bad++;
    end
    $display("uT (tree 42: T_lo, T_hi): %0d rows, %0d bad", nT, badT);
    $display("uA (bank A unit: acc, up, act, FP8 acc): %0d rows, %0d bad; clocked %0d of %0d cycles", nA, badA, onA, onA + offA);
    $display("uB (bank B unit: T, y of routed down halves): %0d rows, %0d bad; clocked %0d of %0d cycles", nB, badB, onB, onB + offB);
    $display("uC (bank C unit: T, y of shared down halves, FP8 out halves): %0d rows, %0d bad; clocked %0d of %0d cycles", nC,
             badC, onC, onC + offC);
    if (bad == 0 && nT == 3*RT && nA == 3*RA && nB == 3*RB && nC == 3*RC && (!CG || (offA > 0 && offB > 0 && offC > 0)))
      $display("RESULT PASS lt_ftree CG=%0d neg=%0d (rows %0d)", CG, neg, nT + nA + nB + nC);
    else $display("RESULT FAIL lt_ftree CG=%0d neg=%0d (bad %0d)", CG, neg, bad);
    $finish;
  end
  initial begin : p_tmo
    #2.0e5;
    $display("RESULT FAIL timeout");
    $finish;
  end
endmodule
