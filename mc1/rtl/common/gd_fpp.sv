// gd_fpp.sv -- pipelined versions of the FP primitives (REPORT.md "FP pipelining scheme", decided 2026-11-25).
//
// Each unit computes exactly the same function as its combinational twin in gd_fp.sv / gd_fp2.sv / gd_iexp.sv:
// the same operations in the same order, cut into phases with an optional register between phases. Values are
// therefore bit-identical at every latency (tests: tb/tb_fpp.sv, every LAT, against the same golden vectors).
//
// Common interface:  clk, rst_n (synchronous, valid only), in_vld, in_tag, operands  ->  out_vld, out_tag, y.
//   One operation per cycle, no stall, fixed latency LAT. LAT = 0 is purely combinational (out = f(in)).
//   LAT >= 1: the last register is always at the output; the other LAT-1 registers go between phases, spread by the
//   phase weights below (an estimate of each phase's delay). LAT above the phase count adds output registers.
//   CUTS != 0 overrides the placement: bit j = register after phase j (bit NPH-1 = output register), and then
//   LAT must equal popcount(CUTS) plus any extra output registers (checked at elaboration).
// Style as gd_dot32: data flops capture every cycle, only the valid is reset.

// ---------------------------------------------------------------------------------------------------------------
// Cut placement. W packs one 4-bit weight per phase (phase 0 in W[3:0]). Returns the phase mask (bit j = register
// after phase j) for LAT registers over N phases; LAT >= N gives all N bits.
// ---------------------------------------------------------------------------------------------------------------
package gd_fpp_pkg;
  // Latency profile used by every block (and by default by the units below). Default: all 0 = the v0
  // combinational units (every v0 test applies unchanged). +define+GD_LAT1G: the 1 GHz plan (REPORT.md).
  // GD_LAT1G (published 2026-11-25, "TT-estimate; SS open"): >= 100 ps TT slack after OpenROAD repair, zero wire
  // load (REPORT.md, timing section). EXP 27 (D67): the 27-phase iexp_p (block-sum adds, gd_rp2g round;
  // SS-compliant), was 21. LAT_EXP is the one exported exp latency: users take gd_fpp_pkg::LAT_EXP, never a number.
  // GD_LAT1G_SHORT: the shorter TT-only values (MULX 3, I2F 2), kept switchable.
`ifdef GD_LAT1G_SHORT
  localparam int LAT_ADD = 6, LAT_MUL = 7, LAT_MULX = 3, LAT_EXP = 27, LAT_DIV = 31, LAT_SQRT = 31, LAT_I2F = 2;
`elsif GD_LAT1G
  localparam int LAT_ADD = 6, LAT_MUL = 7, LAT_MULX = 4, LAT_EXP = 27, LAT_DIV = 31, LAT_SQRT = 31, LAT_I2F = 3;
`else
  localparam int LAT_ADD = 0, LAT_MUL = 0, LAT_MULX = 0, LAT_EXP = 0, LAT_DIV = 0, LAT_SQRT = 0, LAT_I2F = 0;
`endif

  function automatic logic [31:0] cutmask(input int lat, input int n, input logic [127:0] w);
    logic [31:0] r;
    int tot, cum, k, placed;
    r = '0;
    if (lat <= 0) return r;
    if (lat >= n) begin
      for (int j = 0; j < n; j++) r[j] = 1'b1;
      return r;
    end
    r[n-1] = 1'b1;                                   // output register
    tot = 0;
    for (int j = 0; j < n; j++) tot += int'(w[4*j +: 4]);
    cum = 0; k = 1; placed = 1;
    for (int j = 0; j < n - 1; j++) begin
      cum += int'(w[4*j +: 4]);
      if (k < lat && cum * lat >= k * tot) begin r[j] = 1'b1; k++; placed++; end
    end
    for (int j = n - 2; j >= 0 && placed < lat; j--)  // too few boundaries crossed: fill from the back
      if (!r[j]) begin r[j] = 1'b1; placed++; end
    return r;
  endfunction

  function automatic int popc(input logic [31:0] m);
    int c = 0;
    for (int i = 0; i < 32; i++) c += int'(m[i]);
    return c;
  endfunction
endpackage

// ---------------------------------------------------------------------------------------------------------------
// gd_cut: a register (EN = 1) or a wire (EN = 0) for one phase boundary; valid and tag travel with the data.
// ---------------------------------------------------------------------------------------------------------------
module gd_cut #(
  parameter int W  = 1,
  parameter int TW = 1,
  parameter bit EN = 1'b1
) (
  input  logic          clk,
  input  logic          rst_n,
  input  logic          iv,
  input  logic [TW-1:0] it,
  input  logic [W-1:0]  id,
  output logic          ov,
  output logic [TW-1:0] ot,
  output logic [W-1:0]  od
);
  if (EN) begin : g_r
    always_ff @(posedge clk) begin
      if (!rst_n) ov <= 1'b0;
      else        ov <= iv;
      ot <= it;
      od <= id;
    end
  end else begin : g_w
    assign ov = iv;
    assign ot = it;
    assign od = id;
  end
endmodule

// gd_dly: N registers (N = 0: wire). Used for the extra output registers and by callers for side-band data.
module gd_dly #(
  parameter int W  = 1,
  parameter int TW = 1,
  parameter int N  = 1
) (
  input  logic          clk,
  input  logic          rst_n,
  input  logic          iv,
  input  logic [TW-1:0] it,
  input  logic [W-1:0]  id,
  output logic          ov,
  output logic [TW-1:0] ot,
  output logic [W-1:0]  od
);
  if (N == 0) begin : g_w
    assign ov = iv;
    assign ot = it;
    assign od = id;
  end else begin : g_r
    logic          v [N];
    logic [TW-1:0] t [N];
    logic [W-1:0]  d [N];
    always_ff @(posedge clk) begin
      if (!rst_n) for (int i = 0; i < N; i++) v[i] <= 1'b0;
      else begin
        v[0] <= iv;
        for (int i = 1; i < N; i++) v[i] <= v[i-1];
      end
      t[0] <= it;
      d[0] <= id;
      for (int i = 1; i < N; i++) begin t[i] <= t[i-1]; d[i] <= d[i-1]; end
    end
    assign ov = v[N-1];
    assign ot = t[N-1];
    assign od = d[N-1];
  end
endmodule

// ---------------------------------------------------------------------------------------------------------------
// gd_rndpack split in two phases (a literal split of gd_rndpack in gd_fp.sv; same function when chained).
//   gd_rp1: subnormal right shift, guard / sticky, biased exponent, overflow flag.
//   gd_rp2: round increment (carry into the exponent) and pack; overflow -> inf.
// ---------------------------------------------------------------------------------------------------------------
module gd_rp1 #(
  parameter int EW = 8,
  parameter int MW = 23,
  parameter int W  = 2*(MW+1)+3,
  parameter int XW = EW+4
) (
  input  logic                 sign,
  input  logic signed [XW-1:0] e,
  input  logic [W-1:0]         m,
  input  logic                 sticky_in,
  output logic [MW:0]          top,
  output logic                 g,
  output logic                 st,
  output logic [EW-1:0]        ef,
  output logic                 ovf
);
  localparam int BIAS = (1 << (EW-1)) - 1;
  localparam int EMIN = 1 - BIAS;
  localparam int EMAX = BIAS;
  localparam int SHMAX = MW + 3;
  logic [W-1:0] ms;
  logic         sub;
  logic signed [31:0] sh;
  always_comb begin
    sub = (e < EMIN);
    sh  = sub ? ((EMIN - e > SHMAX) ? SHMAX : int'(EMIN - e)) : 0;
    ms  = m >> sh;
    st  = sticky_in;
    for (int i = 0; i < W; i++) if (i < sh && m[i]) st = 1'b1;
    top = ms[W-1 -: MW+1];
    g   = ms[W-MW-2];
    for (int i = 0; i < W-MW-2; i++) if (ms[i]) st = 1'b1;
    ef  = sub ? '0 : EW'(e + BIAS);
    ovf = (e > EMAX);
  end
endmodule

module gd_rp2 #(
  parameter int EW = 8,
  parameter int MW = 23
) (
  input  logic          sign,
  input  logic [MW:0]   top,
  input  logic          g,
  input  logic          st,
  input  logic [EW-1:0] ef,
  input  logic          ovf,
  output logic [EW+MW:0] y
);
  logic             inc;
  logic [EW+MW-1:0] mag;
  always_comb begin
    inc = g & (st | top[0]);
    mag = {ef, top[MW-1:0]} + (EW+MW)'(inc);
    if (ovf) y = {sign, {EW{1'b1}}, {MW{1'b0}}};
    else     y = {sign, mag};
  end
endmodule

// gd_rp2g: gd_rp2 with the round carry split into RG-bit groups. ao[k] = &{ef, top[MW-1:0]}[k*RG +: RG], computed
// and registered one phase earlier, so the carry into group k is inc & ao[k-1:0] and the longest ripple is RG bits
// (abc mapped gd_rp2's 31-bit increment as a 12-deep OR chain: fmul_p phase 6, SS -8 ps). Same function as gd_rp2.
module gd_rp2g #(
  parameter int EW  = 8,
  parameter int MW  = 23,
  parameter int RG  = 8,
  parameter int NGA = (EW + MW + RG - 1) / RG - 1
) (
  input  logic           sign,
  input  logic [MW:0]    top,
  input  logic           g,
  input  logic           st,
  input  logic [EW-1:0]  ef,
  input  logic           ovf,
  input  logic [NGA-1:0] ao,
  output logic [EW+MW:0] y
);
  localparam int N = EW + MW;
  logic         inc, cy;
  logic [N-1:0] x, mag;
  always_comb begin
    inc = g & (st | top[0]);
    x   = {ef, top[MW-1:0]};
    mag = x;
    for (int k = 0; k <= NGA; k++) begin
      cy = inc;
      for (int j = 0; j < NGA; j++) if (j < k) cy = cy & ao[j];
      for (int i = 0; i < RG; i++) if (k*RG + i < N) begin
        mag[k*RG + i] = x[k*RG + i] ^ cy;
        cy            = cy & x[k*RG + i];
      end
    end
    if (ovf) y = {sign, {EW{1'b1}}, {MW{1'b0}}};
    else     y = {sign, mag};
  end
endmodule

// gd_rpao: the all-ones group flags gd_rp2g takes, from gd_rp1's ef / top. Sits in the gd_rp1 phase (the phase before
// gd_rp2g), so the flags are registered with the gd_rp1 outputs. Used by gd_fadd_p and gd_fmulx_p (gd_fmul_p has the
// same logic written inline).
module gd_rpao #(
  parameter int EW  = 8,
  parameter int MW  = 23,
  parameter int RG  = 8,
  parameter int NGA = (EW + MW + RG - 1) / RG - 1
) (
  input  logic [MW:0]    top,
  input  logic [EW-1:0]  ef,
  output logic [NGA-1:0] ao
);
  logic [EW+MW-1:0] x;
  logic             a1;
  always_comb begin
    x = {ef, top[MW-1:0]};
    for (int k = 0; k < NGA; k++) begin
      a1 = 1'b1;
      for (int i = 0; i < RG; i++) a1 = a1 & x[k*RG + i];
      ao[k] = a1;
    end
  end
endmodule

// ---------------------------------------------------------------------------------------------------------------
// gd_fadd_p: y = a + b (gd_fadd), 6 phases:
//   0 unpack / compare / swap, 1 align shift + sticky, 2 add / subtract, 3 leading-zero count + normalise,
//   4 rounding prep (gd_rp1) + all-ones flags of the round-carry groups (gd_rpao), 5 round + pack + special select
//   (gd_rp2g: same function as gd_rp2; gd_rp2's increment mapped as a 14 to 16-gate OR chain, SS -61 to -95 ps in
//   the Mamba scan cell).
// ---------------------------------------------------------------------------------------------------------------
module gd_fadd_p #(
  parameter int          EW   = 8,
  parameter int          MW   = 23,
  parameter int          LAT  = 6,
  parameter logic [31:0] CUTS = '0,
  parameter int          TW   = 1,
  parameter int          FA   = 0      // 521: 0 = plain adders, 1 = prefix adders (gd_kadd), same function and latency
) (
  input  logic           clk,
  input  logic           rst_n,
  input  logic           in_vld,
  input  logic [TW-1:0]  in_tag,
  input  logic [EW+MW:0] a,
  input  logic [EW+MW:0] b,
  output logic           out_vld,
  output logic [TW-1:0]  out_tag,
  output logic [EW+MW:0] y
);
  import gd_fpp_pkg::*;
  localparam int NPH = 6;
  localparam logic [127:0] WGT = {104'b0, 4'd2, 4'd2, 4'd3, 4'd2, 4'd3, 4'd2};   // phase 5 .. 0
  localparam logic [31:0] M  = (CUTS != 0) ? CUTS : cutmask(LAT, NPH, WGT);
  localparam int XTRA = LAT - popc(M);
  localparam int BIAS = (1 << (EW-1)) - 1;
  localparam int F    = MW + 4;
  localparam int XW   = EW + 4;
  localparam int DW   = $clog2(F + 1);
  localparam int RG   = 8;                   // round-carry group width (gd_rp2g)
  localparam int NGA  = (EW + MW + RG - 1) / RG - 1;   // all-ones flags registered in phase 4
  localparam logic [EW+MW:0] QNAN = {1'b0, {EW{1'b1}}, 1'b1, {(MW-1){1'b0}}};
  if (XTRA < 0) begin : g_bad $error("gd_fadd_p: LAT smaller than popcount(CUTS)"); end

  // fields carried to the end: special result, zero sign
  typedef struct packed { logic spec; logic [EW+MW:0] specv; logic zs; } fin_t;
  typedef struct packed { fin_t f; logic effsub; logic sx; logic [EW-1:0] ex; logic [MW:0] mx, my; logic [DW-1:0] dc; } s0_t;
  typedef struct packed { fin_t f; logic effsub; logic sx; logic [EW-1:0] ex; logic [F-1:0] fx, fy; } s1_t;
  typedef struct packed { fin_t f; logic sx; logic [EW-1:0] ex; logic [F:0] s; } s2_t;
  typedef struct packed { fin_t f; logic sx; logic zero_r; logic signed [XW-1:0] e_msb; logic [F:0] sn; } s3_t;
  typedef struct packed { fin_t f; logic sx; logic zero_r; logic [MW:0] top; logic g, st; logic [EW-1:0] ef; logic ovf;
                          logic [NGA-1:0] ao; } s4_t;

  s0_t c0, q0;  s1_t c1, q1;  s2_t c2, q2;  s3_t c3, q3;  s4_t c4, q4;
  logic [EW+MW:0] c5, q5;
  logic v0, v1, v2, v3, v4, v5;
  logic [TW-1:0] t0, t1, t2, t3, t4, t5;

  // phase 0: unpack, specials, swap so |x| >= |y|, exponent difference (clamped to F: F or more aligns y to sticky)
  always_comb begin
    logic sa, sb, nan_a, nan_b, inf_a, inf_b, swap;
    logic [EW-1:0] ea, eb, eya, eyb, ey;
    logic [MW:0] ma, mb;
    logic signed [31:0] d;
    sa = a[EW+MW]; ea = a[EW+MW-1:MW];
    sb = b[EW+MW]; eb = b[EW+MW-1:MW];
    ma = {(ea != 0), a[MW-1:0]};
    mb = {(eb != 0), b[MW-1:0]};
    nan_a = (&ea) && (a[MW-1:0] != 0);  inf_a = (&ea) && (a[MW-1:0] == 0);
    nan_b = (&eb) && (b[MW-1:0] != 0);  inf_b = (&eb) && (b[MW-1:0] == 0);
    eya = (ea == 0) ? EW'(1) : ea;
    eyb = (eb == 0) ? EW'(1) : eb;
    swap = ({eyb, mb} > {eya, ma});
    c0.sx = swap ? sb : sa;  c0.ex = swap ? eyb : eya;  c0.mx = swap ? mb : ma;
    ey    = swap ? eya : eyb;                            c0.my = swap ? ma : mb;
    c0.effsub = sa ^ sb;
    d = int'(c0.ex) - int'(ey);
    c0.dc = (d >= F) ? DW'(F) : DW'(d);
    c0.f.zs = sa & sb;
    c0.f.spec  = nan_a || nan_b || inf_a || inf_b;
    c0.f.specv = (nan_a || nan_b || (inf_a && inf_b && (sa ^ sb))) ? QNAN : (inf_a ? a : b);
  end
  gd_cut #(.W($bits(s0_t)), .TW(TW), .EN(M[0])) u_c0 (.clk, .rst_n, .iv(in_vld), .it(in_tag), .id(c0), .ov(v0), .ot(t0), .od(q0));

  // phase 1: align the smaller operand, sticky folded into the LSB
  always_comb begin
    logic sty;
    logic [F-1:0] fy;
    c1.f = q0.f; c1.effsub = q0.effsub; c1.sx = q0.sx; c1.ex = q0.ex;
    c1.fx = {q0.mx, {(F-MW-1){1'b0}}};
    fy = {q0.my, {(F-MW-1){1'b0}}};
    // lt-attn-q (D132 cause B): ternary form, no if/else (yosys gave x legs on the if/else muxes); same function:
    // for dc >= F the loop result is overridden by (my != 0) and fy = 0, exactly as the old if-branch.
    sty = 1'b0;
    for (int i = 0; i < F; i++) sty = sty | ((i < int'(q0.dc)) & fy[i]);
    sty = (int'(q0.dc) >= F) ? (q0.my != 0) : sty;
    fy  = (int'(q0.dc) >= F) ? '0 : (fy >> q0.dc);
    fy[0] = fy[0] | sty;
    c1.fy = fy;
  end
  // G1: the low ZX = F-MW-1 bits of fx are constant 0 (fx = {mx, 0..0}): they are not registered
  localparam int ZX = F - MW - 1;
  localparam int W1 = $bits(s1_t);
  logic [W1-1:0] c1v;
  logic [W1-(ZX)-1:0] c1s, q1s;
  assign c1v = c1;
  assign c1s = {c1v[W1-1:F+ZX], c1v[F-1:0]};
  gd_cut #(.W(W1-(ZX)), .TW(TW), .EN(M[1])) u_c1 (.clk, .rst_n, .iv(v0), .it(t0), .id(c1s), .ov(v1), .ot(t1), .od(q1s));
  assign q1 = {q1s[W1-ZX-1:F], {ZX{1'b0}}, q1s[F-1:0]};

  // phase 2: add or subtract (x >= y, so the difference is never negative)
  logic [F:0] as;
  if (FA != 0) begin : g_as1
    logic co;                                  // x + y, or x + ~y + 1 with the carry out turned over (x >= y: 0)
    gd_kadd #(.W(F), .CI(2), .PA(0)) u_a (.a(q1.fx), .b(q1.fy ^ {F{q1.effsub}}), .ci(q1.effsub), .s(as[F-1:0]), .co(co), .pa());
    assign as[F] = co ^ q1.effsub;
  end else begin : g_as0
    assign as = q1.effsub ? ({1'b0, q1.fx} - {1'b0, q1.fy}) : ({1'b0, q1.fx} + {1'b0, q1.fy});
  end
  always_comb begin
    c2.f = q1.f; c2.sx = q1.sx; c2.ex = q1.ex;
    c2.s = as;
  end
  gd_cut #(.W($bits(s2_t)), .TW(TW), .EN(M[2])) u_c2 (.clk, .rst_n, .iv(v1), .it(t1), .id(c2), .ov(v2), .ot(t2), .od(q2));

  // phase 3: normalise
  always_comb begin
    logic signed [31:0] lz;
    logic signed [XW-1:0] ex_u;
    logic [F:0] s;
    s = q2.s;
    c3.f = q2.f; c3.sx = q2.sx;
    c3.zero_r = (s == 0);
    lz = 0;
    for (int i = 0; i <= F; i++) if (s[i]) lz = F - i;
    c3.sn = s << lz;
    ex_u = XW'(int'(q2.ex)) - XW'(BIAS);
    c3.e_msb = ex_u + XW'(1) - XW'(lz);
  end
  gd_cut #(.W($bits(s3_t)), .TW(TW), .EN(M[3])) u_c3 (.clk, .rst_n, .iv(v2), .it(t2), .id(c3), .ov(v3), .ot(t3), .od(q3));

  // phase 4: rounding prep + all-ones flags of the round-carry groups
  logic [MW:0] r_top; logic r_g, r_st, r_ovf; logic [EW-1:0] r_ef; logic [NGA-1:0] r_ao;
  gd_rp1 #(.EW(EW), .MW(MW), .W(F+1), .XW(XW)) u_rp1 (
    .sign(q3.sx), .e(q3.e_msb), .m(q3.sn), .sticky_in(1'b0), .top(r_top), .g(r_g), .st(r_st), .ef(r_ef), .ovf(r_ovf));
  gd_rpao #(.EW(EW), .MW(MW), .RG(RG), .NGA(NGA)) u_rpao (.top(r_top), .ef(r_ef), .ao(r_ao));
  always_comb begin
    c4.f = q3.f; c4.sx = q3.sx; c4.zero_r = q3.zero_r;
    c4.top = r_top; c4.g = r_g; c4.st = r_st; c4.ef = r_ef; c4.ovf = r_ovf; c4.ao = r_ao;
  end
  gd_cut #(.W($bits(s4_t)), .TW(TW), .EN(M[4])) u_c4 (.clk, .rst_n, .iv(v3), .it(t3), .id(c4), .ov(v4), .ot(t4), .od(q4));

  // phase 5: round, pack, select
  logic [EW+MW:0] rp;
  gd_rp2g #(.EW(EW), .MW(MW), .RG(RG), .NGA(NGA)) u_rp2 (.sign(q4.sx), .top(q4.top), .g(q4.g), .st(q4.st), .ef(q4.ef),
    .ovf(q4.ovf), .ao(q4.ao), .y(rp));
  // lt-attn-q (D132 cause B): one ternary, same priority (spec, then zero_r, then rp)
  always_comb c5 = q4.f.spec ? q4.f.specv : q4.zero_r ? {q4.f.zs, {(EW+MW){1'b0}}} : rp;
  gd_cut #(.W(EW+MW+1), .TW(TW), .EN(M[5])) u_c5 (.clk, .rst_n, .iv(v4), .it(t4), .id(c5), .ov(v5), .ot(t5), .od(q5));
  gd_dly #(.W(EW+MW+1), .TW(TW), .N(XTRA)) u_x (.clk, .rst_n, .iv(v5), .it(t5), .id(q5), .ov(out_vld), .ot(out_tag), .od(y));
endmodule

// ---------------------------------------------------------------------------------------------------------------
// gd_fmul_p: y = a * b (gd_fmul), 7 phases:
//   0 unpack / specials / exponent sum (alone in stage 1 at LAT >= 7: the block drives the inputs),
//   1 carry-save partial-product tree (rows of ma reduced 3:2 to sum + carry) and the leading-zero counts of ma, mb,
//   2 carry-propagate add of the low half, 3 high half, 4 normalise (shift by lz(ma) + lz(mb), then 1-bit fix-up:
//   the product has lz(ma) + lz(mb) or one more leading zeros), 5 rounding prep, 6 round + pack + select.
//   The product is the exact integer ma * mb in every layout, so every LAT gives gd_fmul's result bit for bit.
// ---------------------------------------------------------------------------------------------------------------
module gd_fmul_p #(
  parameter int          EW   = 8,
  parameter int          MW   = 23,
  parameter int          LAT  = 7,
  parameter logic [31:0] CUTS = '0,
  parameter int          TW   = 1,
  parameter int          FA   = 0      // 521: 0 = plain adders, 1 = prefix adders (gd_kadd), same function and latency
) (
  input  logic           clk,
  input  logic           rst_n,
  input  logic           in_vld,
  input  logic [TW-1:0]  in_tag,
  input  logic [EW+MW:0] a,
  input  logic [EW+MW:0] b,
  output logic           out_vld,
  output logic [TW-1:0]  out_tag,
  output logic [EW+MW:0] y
);
  import gd_fpp_pkg::*;
  localparam int NPH = 7;
  localparam logic [127:0] WGT = {100'b0, 4'd2, 4'd2, 4'd2, 4'd2, 4'd2, 4'd3, 4'd1};
  localparam logic [31:0] M  = (CUTS != 0) ? CUTS : cutmask(LAT, NPH, WGT);
  localparam int XTRA = LAT - popc(M);
  localparam int BIAS = (1 << (EW-1)) - 1;
  localparam int N0   = MW + 1;              // partial-product rows
  localparam int P    = 2*(MW+1);
  localparam int PL   = P / 2;               // low half of the final add
  localparam int LW   = $clog2(P);           // shift amount width
  localparam int XW   = EW + 4;
  localparam int NLV  = 12;                  // 3:2 levels generated (2 rows after <= 10 levels for N0 <= 64)
  localparam int RG   = 8;                   // round-carry group width (gd_rp2g)
  localparam int NGA  = (EW + MW + RG - 1) / RG - 1;   // all-ones flags registered in phase 5
  localparam logic [EW+MW:0] QNAN = {1'b0, {EW{1'b1}}, 1'b1, {(MW-1){1'b0}}};
  if (XTRA < 0) begin : g_bad $error("gd_fmul_p: LAT smaller than popcount(CUTS)"); end
  if (N0 > 64)  begin : g_big $error("gd_fmul_p: MW too large for the 3:2 tree depth"); end

  function automatic int nrow(input int lv);  // rows left after lv 3:2 levels
    int n;
    n = N0;
    for (int i = 0; i < lv; i++) if (n > 2) n = (n / 3) * 2 + n % 3;
    return n;
  endfunction
  function automatic logic [LW-1:0] lzc(input logic [MW:0] m);   // leading zeros of a nonzero mantissa
    lzc = '0;
    for (int i = 0; i <= MW; i++) if (m[i]) lzc = LW'(MW - i);
  endfunction

  typedef struct packed { logic spec; logic [EW+MW:0] specv; logic sy; logic signed [XW-1:0] esum; } fin_t;
  typedef struct packed { fin_t f; logic [MW:0] ma, mb; } s0_t;
  typedef struct packed { fin_t f; logic [P-1:0] s, c; logic [LW-1:0] ls; } s1_t;
  typedef struct packed { fin_t f; logic [P-PL-1:0] sh, ch; logic [PL:0] lo; logic [LW-1:0] ls; } s2_t;
  typedef struct packed { fin_t f; logic [P-1:0] p; logic [LW-1:0] ls; } s3_t;
  typedef struct packed { fin_t f; logic signed [XW-1:0] e_msb; logic [P-1:0] pn; } s4_t;
  typedef struct packed { fin_t f; logic [MW:0] top; logic g, st; logic [EW-1:0] ef; logic ovf; logic [NGA-1:0] ao; } s5_t;

  s0_t c0, q0;  s1_t c1, q1;  s2_t c2, q2;  s3_t c3, q3;  s4_t c4, q4;  s5_t c5, q5;
  logic [EW+MW:0] c6, q6;
  logic v0, v1, v2, v3, v4, v5, v6;
  logic [TW-1:0] t0, t1, t2, t3, t4, t5, t6;

  always_comb begin
    logic sa, sb, nan_a, nan_b, inf_a, inf_b, zero_a, zero_b;
    logic [EW-1:0] ea, eb;
    sa = a[EW+MW]; ea = a[EW+MW-1:MW];
    sb = b[EW+MW]; eb = b[EW+MW-1:MW];
    c0.f.sy = sa ^ sb;
    c0.ma = {(ea != 0), a[MW-1:0]};
    c0.mb = {(eb != 0), b[MW-1:0]};
    nan_a = (&ea) && (a[MW-1:0] != 0);  inf_a = (&ea) && (a[MW-1:0] == 0);  zero_a = (ea == 0) && (a[MW-1:0] == 0);
    nan_b = (&eb) && (b[MW-1:0] != 0);  inf_b = (&eb) && (b[MW-1:0] == 0);  zero_b = (eb == 0) && (b[MW-1:0] == 0);
    c0.f.esum = XW'(int'((ea == 0) ? 1 : ea)) + XW'(int'((eb == 0) ? 1 : eb)) - XW'(2*BIAS) + XW'(1);
    c0.f.spec = nan_a || nan_b || inf_a || inf_b || zero_a || zero_b;
    if (nan_a || nan_b || (inf_a && zero_b) || (inf_b && zero_a)) c0.f.specv = QNAN;
    else if (inf_a || inf_b) c0.f.specv = {sa ^ sb, {EW{1'b1}}, {MW{1'b0}}};
    else                     c0.f.specv = {sa ^ sb, {(EW+MW){1'b0}}};
  end
  gd_cut #(.W($bits(s0_t)), .TW(TW), .EN(M[0])) u_c0 (.clk, .rst_n, .iv(in_vld), .it(in_tag), .id(c0), .ov(v0), .ot(t0), .od(q0));

  // 1: rows ma * mb[j] << j, reduced by 3:2 carry-save levels (mod 2^P, exact since ma * mb < 2^P). Written as
  // loops over one row array (constant bounds, guarded), not as generate levels: a simulator keeps it as a loop, and
  // synthesis unrolls it into the same 3:2 tree (same grouping: rows 3k..3k+2 -> 2k, 2k+1; leftovers pass through).
  always_comb begin
    logic [P-1:0] r [N0];
    logic [P-1:0] x, w, z;
    logic [MW:0]  ma, mb;
    c1 = '0; x = '0; w = '0; z = '0;                    // defaults: no inferred storage on any path
    ma = q0.ma; mb = q0.mb;
    for (int j = 0; j < N0; j++) r[j] = mb[j] ? (P'(ma) << j) : '0;
    for (int lv = 1; lv <= NLV; lv++) begin
      if (nrow(lv - 1) > 2) begin
        for (int k = 0; k < N0 / 3; k++) if (k < nrow(lv - 1) / 3) begin
          x = r[3*k]; w = r[3*k+1]; z = r[3*k+2];
          r[2*k]   = x ^ w ^ z;
          r[2*k+1] = ((x & w) | (x & z) | (w & z)) << 1;
        end
        for (int k = 0; k < 2; k++) if (k < nrow(lv - 1) % 3)
          r[2*(nrow(lv - 1) / 3) + k] = r[3*(nrow(lv - 1) / 3) + k];
      end
    end
    c1.f  = q0.f;
    c1.s  = r[0];
    c1.c  = r[1];
    c1.ls = lzc(q0.ma) + lzc(q0.mb);
  end
  if (nrow(NLV) != 2) begin : g_dep $error("gd_fmul_p: 3:2 tree did not reach 2 rows"); end
  // G1: c[0] is constant 0 (the carry row of the last 3:2 level is shifted left by one): it is not registered
  localparam int W1 = $bits(s1_t);
  logic [W1-1:0] c1v;
  logic [W1-(1)-1:0] c1s, q1s;
  assign c1v = c1;
  assign c1s = {c1v[W1-1:LW+1], c1v[LW-1:0]};
  gd_cut #(.W(W1-(1)), .TW(TW), .EN(M[1])) u_c1 (.clk, .rst_n, .iv(v0), .it(t0), .id(c1s), .ov(v1), .ot(t1), .od(q1s));
  assign q1 = {q1s[W1-2:LW], 1'b0, q1s[LW-1:0]};

  always_comb begin                                     // 2: low half of s + c
    c2.f  = q1.f;
    c2.ls = q1.ls;
    c2.lo = (PL+1)'(q1.s[PL-1:0]) + (PL+1)'(q1.c[PL-1:0]);
    c2.sh = q1.s[P-1:PL];
    c2.ch = q1.c[P-1:PL];
  end
  gd_cut #(.W($bits(s2_t)), .TW(TW), .EN(M[2])) u_c2 (.clk, .rst_n, .iv(v1), .it(t1), .id(c2), .ov(v2), .ot(t2), .od(q2));

  logic [P-PL-1:0] hi;
  if (FA != 0) begin : g_hi1
    gd_kadd #(.W(P-PL), .CI(2), .GP(0), .PA(0)) u_a (.a(q2.sh), .b(q2.ch), .ci(q2.lo[PL]), .s(hi), .co(), .pa());
  end else begin : g_hi0
    assign hi = q2.sh + q2.ch + (P-PL)'(q2.lo[PL]);
  end
  always_comb begin                                     // 3: high half + carry
    c3.f  = q2.f;
    c3.ls = q2.ls;
    c3.p  = {hi, q2.lo[PL-1:0]};
  end
  gd_cut #(.W($bits(s3_t)), .TW(TW), .EN(M[3])) u_c3 (.clk, .rst_n, .iv(v2), .it(t2), .id(c3), .ov(v3), .ot(t3), .od(q3));

  // 521, FA 1: the exponents for no last shift (esum - ls) and for a last shift (esum - ls - 1) side by side; the top bit after the shift only selects
  logic signed [XW-1:0] e0, e1;
  if (FA != 0) begin : g_e1
    gd_kadd #(.W(XW), .CI(1), .GP(0), .PA(0)) u_e0 (.a(q3.f.esum), .b(~XW'(q3.ls)), .ci(1'b0), .s(e0), .co(), .pa());
    gd_kadd #(.W(XW), .CI(0), .GP(0), .PA(0)) u_e1 (.a(q3.f.esum), .b(~XW'(q3.ls)), .ci(1'b0), .s(e1), .co(), .pa());
  end else begin : g_e0
    assign e0 = '0;
    assign e1 = '0;
  end
  always_comb begin                                     // 4: normalise (MSB to bit P-1)
    logic [P-1:0] t;
    logic signed [31:0] lz;
    c4.f = q3.f;
    t  = q3.p << q3.ls;
    lz = int'(q3.ls);
    if (!t[P-1]) lz = lz + 1;
    c4.e_msb = (FA == 0) ? q3.f.esum - XW'(lz) : t[P-1] ? e0 : e1;
    if (!t[P-1]) t = t << 1;
    c4.pn    = t;
  end
  gd_cut #(.W($bits(s4_t)), .TW(TW), .EN(M[4])) u_c4 (.clk, .rst_n, .iv(v3), .it(t3), .id(c4), .ov(v4), .ot(t4), .od(q4));

  logic [MW:0] r_top; logic r_g, r_st, r_ovf; logic [EW-1:0] r_ef;
  gd_rp1 #(.EW(EW), .MW(MW), .W(P), .XW(XW)) u_rp1 (
    .sign(q4.f.sy), .e(q4.e_msb), .m(q4.pn), .sticky_in(1'b0), .top(r_top), .g(r_g), .st(r_st), .ef(r_ef), .ovf(r_ovf));
  always_comb begin                                     // 5: gd_rp1 + all-ones flags of the round-carry groups
    logic [EW+MW-1:0] x5;
    logic [NGA-1:0]   ao;
    logic             a1;
    c5.f = q4.f;
    c5.top = r_top; c5.g = r_g; c5.st = r_st; c5.ef = r_ef; c5.ovf = r_ovf;
    x5 = {r_ef, r_top[MW-1:0]};
    for (int k = 0; k < NGA; k++) begin
      a1 = 1'b1;
      for (int i = 0; i < RG; i++) a1 = a1 & x5[k*RG + i];
      ao[k] = a1;
    end
    c5.ao = ao;
  end
  gd_cut #(.W($bits(s5_t)), .TW(TW), .EN(M[5])) u_c5 (.clk, .rst_n, .iv(v4), .it(t4), .id(c5), .ov(v5), .ot(t5), .od(q5));

  logic [EW+MW:0] rp;
  gd_rp2g #(.EW(EW), .MW(MW), .RG(RG), .NGA(NGA)) u_rp2 (.sign(q5.f.sy), .top(q5.top), .g(q5.g), .st(q5.st), .ef(q5.ef),
    .ovf(q5.ovf), .ao(q5.ao), .y(rp));
  assign c6 = q5.f.spec ? q5.f.specv : rp;
  gd_cut #(.W(EW+MW+1), .TW(TW), .EN(M[6])) u_c6 (.clk, .rst_n, .iv(v5), .it(t5), .id(c6), .ov(v6), .ot(t6), .od(q6));
  gd_dly #(.W(EW+MW+1), .TW(TW), .N(XTRA)) u_x (.clk, .rst_n, .iv(v6), .it(t6), .id(q6), .ov(out_vld), .ot(out_tag), .od(y));
endmodule

// ---------------------------------------------------------------------------------------------------------------
// gd_fmulx_p: y = RN(a * b), mixed widths (gd_fmulx; BF16 x BF16 -> F32), 4 phases:
//   0 unpack / specials / small product, 1 normalise, 2 rounding prep + all-ones flags of the round-carry groups
//   (gd_rpao), 3 round + pack + select (gd_rp2g: same function as gd_rp2, whose increment mapped as a 16-gate OR
//   chain once the product rounds, i.e. MA + MB + 2 > MO + 1: SS -100 ps with MA 23 in the Mamba scan cell).
// Wide products (CSH: MA + MB > 14, e.g. F32 x BF16 23 x 7): phase 0 ends at the carry-save pair. Phase 0 = unpack +
//   3:2 tree of the partial-product rows (the narrower operand selects the rows) + the operand leading-zero sum
//   ls = lz(ma) + lz(mb); phase 1 = the carry-propagate add + normalise by ls + 1-bit fix-up (the product has ls or
//   ls + 1 leading zeros, as gd_fmul_p). Reason: the whole 24 x 8 product incl. its final add was ~935 ps SS in
//   phase 0 (lt-mamba2-t, 1 Dec). The exact integer product, the shift and the exponent are those of the BF16 form,
//   so every width and LAT gives gd_fmulx's result bit for bit. BF16 x BF16 (7 x 7) keeps the original phase 0 / 1.
// ---------------------------------------------------------------------------------------------------------------
module gd_fmulx_p #(
  parameter int          EW   = 8,
  parameter int          MA   = 7,
  parameter int          MB   = 7,
  parameter int          MO   = 23,
  parameter int          LAT  = 3,
  parameter logic [31:0] CUTS = '0,
  parameter int          TW   = 1
) (
  input  logic           clk,
  input  logic           rst_n,
  input  logic           in_vld,
  input  logic [TW-1:0]  in_tag,
  input  logic [EW+MA:0] a,
  input  logic [EW+MB:0] b,
  output logic           out_vld,
  output logic [TW-1:0]  out_tag,
  output logic [EW+MO:0] y
);
  import gd_fpp_pkg::*;
  localparam int NPH = 4;
  localparam logic [127:0] WGT = {112'b0, 4'd2, 4'd2, 4'd2, 4'd3};
  localparam logic [31:0] M  = (CUTS != 0) ? CUTS : cutmask(LAT, NPH, WGT);
  localparam int XTRA = LAT - popc(M);
  localparam int BIAS = (1 << (EW-1)) - 1;
  localparam int P0   = MA + MB + 2;
  localparam int P    = (P0 > MO + 3) ? P0 : MO + 3;
  localparam int XW   = EW + 4;
  localparam int RG   = 8;                   // round-carry group width (gd_rp2g)
  localparam int NGA  = (EW + MO + RG - 1) / RG - 1;   // all-ones flags registered in phase 2
  localparam logic [EW+MO:0] QNAN = {1'b0, {EW{1'b1}}, 1'b1, {(MO-1){1'b0}}};
  localparam bit CSH  = (MA + MB > 14);       // carry-save hand-off from phase 0 to phase 1 (see the header)
  localparam int NR   = ((MA < MB) ? MA : MB) + 1;   // CSH: partial-product rows
  localparam int NR2  = (NR < 2) ? 2 : NR;
  localparam int NLV  = 10;                   // CSH: 3:2 levels generated (2 rows after <= 8 levels for NR <= 64)
  localparam int LW   = $clog2(P0);           // CSH: ls <= MA + MB < P0
  if (XTRA < 0) begin : g_bad $error("gd_fmulx_p: LAT smaller than popcount(CUTS)"); end
  if (CSH && NR > 64) begin : g_big $error("gd_fmulx_p: operands too wide for the 3:2 tree depth"); end

  typedef struct packed { logic spec; logic [EW+MO:0] specv; logic sy; } fin_t;
  typedef struct packed { fin_t f; logic signed [XW-1:0] e_msb; logic [P-1:0] pn; } s1_t;
  typedef struct packed { fin_t f; logic [MO:0] top; logic g, st; logic [EW-1:0] ef; logic ovf; logic [NGA-1:0] ao; } s2_t;

  s1_t c1, q1;  s2_t c2, q2;
  logic [EW+MO:0] c3, q3;
  logic v0, v1, v2, v3;
  logic [TW-1:0] t0, t1, t2, t3;

  function automatic int nrow(input int lv);  // CSH: rows left after lv 3:2 levels
    int n;
    n = NR;
    for (int i = 0; i < lv; i++) if (n > 2) n = (n / 3) * 2 + n % 3;
    return n;
  endfunction
  function automatic logic [LW-1:0] lzw(input logic [P0-1:0] m, input int w);  // leading zeros of nonzero m[w-1:0]
    lzw = '0;
    for (int i = 0; i < P0; i++) if (i < w && m[i]) lzw = LW'(w - 1 - i);
  endfunction

  if (!CSH) begin : g_pl
  typedef struct packed { fin_t f; logic signed [XW-1:0] esum; logic [P0-1:0] p0; } s0_t;
  s0_t c0, q0;
  always_comb begin
    logic sa, sb, nan_a, nan_b, inf_a, inf_b, zero_a, zero_b;
    logic [EW-1:0] ea, eb;
    logic [MA:0] ma;
    logic [MB:0] mb;
    sa = a[EW+MA]; ea = a[EW+MA-1:MA];
    sb = b[EW+MB]; eb = b[EW+MB-1:MB];
    c0.f.sy = sa ^ sb;
    ma = {(ea != 0), a[MA-1:0]};
    mb = {(eb != 0), b[MB-1:0]};
    nan_a = (&ea) && (a[MA-1:0] != 0);  inf_a = (&ea) && (a[MA-1:0] == 0);  zero_a = (ea == 0) && (a[MA-1:0] == 0);
    nan_b = (&eb) && (b[MB-1:0] != 0);  inf_b = (&eb) && (b[MB-1:0] == 0);  zero_b = (eb == 0) && (b[MB-1:0] == 0);
    c0.p0 = ma * mb;
    c0.esum = XW'(int'((ea == 0) ? 1 : ea)) + XW'(int'((eb == 0) ? 1 : eb)) - XW'(2*BIAS) + XW'(1);
    c0.f.spec = nan_a || nan_b || inf_a || inf_b || zero_a || zero_b;
    if (nan_a || nan_b || (inf_a && zero_b) || (inf_b && zero_a)) c0.f.specv = QNAN;
    else if (inf_a || inf_b) c0.f.specv = {sa ^ sb, {EW{1'b1}}, {MO{1'b0}}};
    else                     c0.f.specv = {sa ^ sb, {(EW+MO){1'b0}}};
  end
  gd_cut #(.W($bits(s0_t)), .TW(TW), .EN(M[0])) u_c0 (.clk, .rst_n, .iv(in_vld), .it(in_tag), .id(c0), .ov(v0), .ot(t0), .od(q0));

  always_comb begin
    logic signed [31:0] lz;
    logic [P-1:0] p;
    c1.f = q0.f;
    p = {q0.p0, {(P-P0){1'b0}}};
    lz = 0;
    for (int i = 0; i <= P-1; i++) if (p[i]) lz = P-1-i;
    c1.pn = p << lz;
    c1.e_msb = q0.esum - XW'(lz);
  end
  end else begin : g_cs
  // phase 0: rows nr[j] ? wd << j (mod 2^P0, exact since ma * mb < 2^P0), reduced by 3:2 carry-save levels (same
  // loop form and grouping as gd_fmul_p phase 1: rows 3k..3k+2 -> 2k, 2k+1; leftovers pass through), and ls.
  typedef struct packed { fin_t f; logic signed [XW-1:0] esum; logic [P0-1:0] ps, pc; logic [LW-1:0] ls; } s0_t;
  s0_t c0, q0;
  always_comb begin
    logic sa, sb, nan_a, nan_b, inf_a, inf_b, zero_a, zero_b;
    logic [EW-1:0] ea, eb;
    logic [P0-1:0] xa, xb, wd, nr, x, w, z;
    logic [P0-1:0] r [NR2];
    c0 = '0; x = '0; w = '0; z = '0;                    // defaults: no inferred storage on any path
    sa = a[EW+MA]; ea = a[EW+MA-1:MA];
    sb = b[EW+MB]; eb = b[EW+MB-1:MB];
    c0.f.sy = sa ^ sb;
    xa = P0'({(ea != 0), a[MA-1:0]});
    xb = P0'({(eb != 0), b[MB-1:0]});
    nan_a = (&ea) && (a[MA-1:0] != 0);  inf_a = (&ea) && (a[MA-1:0] == 0);  zero_a = (ea == 0) && (a[MA-1:0] == 0);
    nan_b = (&eb) && (b[MB-1:0] != 0);  inf_b = (&eb) && (b[MB-1:0] == 0);  zero_b = (eb == 0) && (b[MB-1:0] == 0);
    wd = (MB <= MA) ? xa : xb;
    nr = (MB <= MA) ? xb : xa;
    for (int j = 0; j < NR2; j++) r[j] = (j < NR && nr[j]) ? (wd << j) : '0;
    for (int lv = 1; lv <= NLV; lv++) begin
      if (nrow(lv - 1) > 2) begin
        for (int k = 0; k < NR2 / 3; k++) if (k < nrow(lv - 1) / 3) begin
          x = r[3*k]; w = r[3*k+1]; z = r[3*k+2];
          r[2*k]   = x ^ w ^ z;
          r[2*k+1] = ((x & w) | (x & z) | (w & z)) << 1;
        end
        for (int k = 0; k < 2; k++) if (k < nrow(lv - 1) % 3)
          r[2*(nrow(lv - 1) / 3) + k] = r[3*(nrow(lv - 1) / 3) + k];
      end
    end
    c0.ps = r[0];
    c0.pc = r[1];
    c0.ls = lzw(xa, MA + 1) + lzw(xb, MB + 1);
    c0.esum = XW'(int'((ea == 0) ? 1 : ea)) + XW'(int'((eb == 0) ? 1 : eb)) - XW'(2*BIAS) + XW'(1);
    c0.f.spec = nan_a || nan_b || inf_a || inf_b || zero_a || zero_b;
    if (nan_a || nan_b || (inf_a && zero_b) || (inf_b && zero_a)) c0.f.specv = QNAN;
    else if (inf_a || inf_b) c0.f.specv = {sa ^ sb, {EW{1'b1}}, {MO{1'b0}}};
    else                     c0.f.specv = {sa ^ sb, {(EW+MO){1'b0}}};
  end
  if (nrow(NLV) != 2) begin : g_dep $error("gd_fmulx_p: 3:2 tree did not reach 2 rows"); end
  gd_cut #(.W($bits(s0_t)), .TW(TW), .EN(M[0])) u_c0 (.clk, .rst_n, .iv(in_vld), .it(in_tag), .id(c0), .ov(v0), .ot(t0), .od(q0));

  // phase 1: carry-propagate add, shift by ls (<= the product's leading zeros: no bit is lost), 1-bit fix-up.
  // Product 0 only with a zero operand (spec): the output is then specv whatever pn / e_msb hold.
  always_comb begin
    logic [P0-1:0] s;
    logic [P-1:0]  t;
    logic signed [XW-1:0] e0, e1;
    c1.f = q0.f;
    s  = q0.ps + q0.pc;
    t  = {s, {(P-P0){1'b0}}} << q0.ls;
    e0 = q0.esum - XW'(q0.ls);
    e1 = e0 - XW'(1);
    c1.pn    = t[P-1] ? t : (t << 1);
    c1.e_msb = t[P-1] ? e0 : e1;
  end
  end
  gd_cut #(.W($bits(s1_t)), .TW(TW), .EN(M[1])) u_c1 (.clk, .rst_n, .iv(v0), .it(t0), .id(c1), .ov(v1), .ot(t1), .od(q1));

  logic [MO:0] r_top; logic r_g, r_st, r_ovf; logic [EW-1:0] r_ef; logic [NGA-1:0] r_ao;
  gd_rp1 #(.EW(EW), .MW(MO), .W(P), .XW(XW)) u_rp1 (
    .sign(q1.f.sy), .e(q1.e_msb), .m(q1.pn), .sticky_in(1'b0), .top(r_top), .g(r_g), .st(r_st), .ef(r_ef), .ovf(r_ovf));
  gd_rpao #(.EW(EW), .MW(MO), .RG(RG), .NGA(NGA)) u_rpao (.top(r_top), .ef(r_ef), .ao(r_ao));
  always_comb begin
    c2.f = q1.f;
    c2.top = r_top; c2.g = r_g; c2.st = r_st; c2.ef = r_ef; c2.ovf = r_ovf; c2.ao = r_ao;
  end
  gd_cut #(.W($bits(s2_t)), .TW(TW), .EN(M[2])) u_c2 (.clk, .rst_n, .iv(v1), .it(t1), .id(c2), .ov(v2), .ot(t2), .od(q2));

  logic [EW+MO:0] rp;
  gd_rp2g #(.EW(EW), .MW(MO), .RG(RG), .NGA(NGA)) u_rp2 (.sign(q2.f.sy), .top(q2.top), .g(q2.g), .st(q2.st), .ef(q2.ef),
    .ovf(q2.ovf), .ao(q2.ao), .y(rp));
  assign c3 = q2.f.spec ? q2.f.specv : rp;
  gd_cut #(.W(EW+MO+1), .TW(TW), .EN(M[3])) u_c3 (.clk, .rst_n, .iv(v2), .it(t2), .id(c3), .ov(v3), .ot(t3), .od(q3));
  gd_dly #(.W(EW+MO+1), .TW(TW), .N(XTRA)) u_x (.clk, .rst_n, .iv(v3), .it(t3), .id(q3), .ov(out_vld), .ot(out_tag), .od(y));
endmodule

// ---------------------------------------------------------------------------------------------------------------
// gd_iexp_p: ARITH_SPEC 2 iexp (gd_iexp), 27 phases, no carry-propagate add wider than 16 bits and no array
//   multiplier in a phase. Every wide add is a 2-phase block add (bka: four independent 16-bit block sums with their
//   carry-out and all-ones flags, registered; bkb: the 4-block carry ripple and the 16-bit conditional increments).
//   0 range compares + clamp + frexp, 1 carry-save mg * LOG2E (- 1 if x < 0), 2a / 2b the X add and
//   T = neg ? ~X : X, 3 shift (Tq), k, j, r, 4a / 4b / 4c u = (r * LN2_Q28) >> 38, 5..8 the four Horner steps
//   (a carry-save p * u, b 3:2 + block sums, c block add), 9a / 9m / 9b / 9c R = EXP2_TBL_Q30[j] * p (two half
//   trees, 4 -> 2 rows, block sums, block add), 10 normalise,
//   11 rounding prep (sticky forced on), 12 round + pack + overflow / underflow select.
// ---------------------------------------------------------------------------------------------------------------
module gd_iexp_p #(
  parameter int          LAT  = 12,
  parameter logic [31:0] CUTS = '0,
  parameter int          TW   = 1,
  parameter int          FA   = 0      // 521: 0 = plain adders, 1 = prefix adders (gd_kadd), same function and latency
) (
  input  logic          clk,
  input  logic          rst_n,
  input  logic          in_vld,
  input  logic [TW-1:0] in_tag,
  input  logic [31:0]   x,
  output logic          out_vld,
  output logic [TW-1:0] out_tag,
  output logic [31:0]   y
);
  import gd_fpp_pkg::*;
  localparam int NPH = 27;
  localparam logic [127:0] WGT = {20'b0, 4'd1, {24{4'd2}}, 4'd3, 4'd3};
  localparam logic [31:0] M  = (CUTS != 0) ? CUTS : cutmask(LAT, NPH, WGT);
  localparam int XTRA = LAT - popc(M);
  if (XTRA < 0) begin : g_bad $error("gd_iexp_p: LAT smaller than popcount(CUTS)"); end

  localparam logic [63:0] LOG2E_Q37 = 64'd198282496599;
  localparam logic [63:0] LN2_Q28   = 64'd186065279;
  localparam logic [63:0] IF0 = 64'd1073741824;
  localparam logic [63:0] IF1 = 64'd1073741824;
  localparam logic [63:0] IF2 = 64'd536870912;
  localparam logic [63:0] IF3 = 64'd178956971;
  localparam logic [63:0] IF4 = 64'd44739243;
  localparam logic [31:0] F_POS126 = 32'h42FC0000;
  localparam logic [31:0] F_NEG126 = 32'hC2FC0000;
  localparam logic [31:0] F_88P8   = 32'h42B1999A;
  localparam logic [31:0] F_NEG110 = 32'hC2DC0000;
  localparam int LS = 19;                         // LOG2E split point: low 19 bits / high 19 bits

  function automatic logic [63:0] tbl(input logic [5:0] j);
    case (j)
       0: tbl=64'd1073741824;  1: tbl=64'd1085434106;  2: tbl=64'd1097253708;  3: tbl=64'd1109202018;
       4: tbl=64'd1121280436;  5: tbl=64'd1133490379;  6: tbl=64'd1145833280;  7: tbl=64'd1158310587;
       8: tbl=64'd1170923762;  9: tbl=64'd1183674286; 10: tbl=64'd1196563654; 11: tbl=64'd1209593378;
      12: tbl=64'd1222764986; 13: tbl=64'd1236080024; 14: tbl=64'd1249540052; 15: tbl=64'd1263146652;
      16: tbl=64'd1276901417; 17: tbl=64'd1290805962; 18: tbl=64'd1304861917; 19: tbl=64'd1319070932;
      20: tbl=64'd1333434672; 21: tbl=64'd1347954824; 22: tbl=64'd1362633090; 23: tbl=64'd1377471191;
      24: tbl=64'd1392470869; 25: tbl=64'd1407633882; 26: tbl=64'd1422962010; 27: tbl=64'd1438457051;
      28: tbl=64'd1454120821; 29: tbl=64'd1469955159; 30: tbl=64'd1485961921; 31: tbl=64'd1502142985;
      32: tbl=64'd1518500250; 33: tbl=64'd1535035634; 34: tbl=64'd1551751076; 35: tbl=64'd1568648537;
      36: tbl=64'd1585730000; 37: tbl=64'd1602997467; 38: tbl=64'd1620452965; 39: tbl=64'd1638098541;
      40: tbl=64'd1655936265; 41: tbl=64'd1673968228; 42: tbl=64'd1692196547; 43: tbl=64'd1710623359;
      44: tbl=64'd1729250827; 45: tbl=64'd1748081133; 46: tbl=64'd1767116489; 47: tbl=64'd1786359126;
      48: tbl=64'd1805811301; 49: tbl=64'd1825475297; 50: tbl=64'd1845353420; 51: tbl=64'd1865448001;
      52: tbl=64'd1885761398; 53: tbl=64'd1906295993; 54: tbl=64'd1927054196; 55: tbl=64'd1948038440;
      56: tbl=64'd1969251188; 57: tbl=64'd1990694927; 58: tbl=64'd2012372174; 59: tbl=64'd2034285470;
      60: tbl=64'd2056437387; 61: tbl=64'd2078830522; 62: tbl=64'd2101467502; default: tbl=64'd2124350982;
    endcase
  endfunction

  // Block adder, phase 1: a + b (mod 2^64) as four independent 16-bit block sums s, with g = block carry-out and
  // p = (block sum all ones). Returns {g, p, s}.
  function automatic logic [71:0] bka(input logic [63:0] a, input logic [63:0] b);
    logic [16:0] w;
    logic [63:0] s;
    logic [3:0]  g, p;
    for (int k = 0; k < 4; k++) begin
      w = 17'(a[16*k +: 16]) + 17'(b[16*k +: 16]);
      s[16*k +: 16] = w[15:0];
      g[k] = w[16];
      p[k] = &w[15:0];
    end
    bka = {g, p, s};
  endfunction
  // Block adder, phase 2: carry into block k = g[k-1] | (p[k-1] & carry into block k-1) (0 into block 0), and each
  // block sum + its carry-in (no carry leaves a block: g = 1 means the block sum is at most 2^16 - 2). = a + b mod 2^64.
  function automatic logic [63:0] bkb(input logic [71:0] x);
    logic [63:0] s;
    logic [3:0]  g, p;
    logic        c;
    {g, p, s} = x;
    c = 1'b0;
    for (int k = 0; k < 4; k++) begin
      bkb[16*k +: 16] = s[16*k +: 16] + 16'(c);
      c = g[k] | (p[k] & c);
    end
  endfunction
  // 3:2 carry-save step: x + y + z = s + c (mod 2^64)
  function automatic logic [127:0] csa3(input logic [63:0] x, input logic [63:0] y, input logic [63:0] z);
    csa3 = {x ^ y ^ z, ((x & y) | (x & z) | (y & z)) << 1};
  endfunction
  // leading zeros of a 64-bit value as a 6-level tree (0 for x == 0, as the old priority loop gave)
  function automatic logic [6:0] lzc64(input logic [63:0] x);
    logic [6:0] c [32];
    logic       z [32];
    for (int g = 0; g < 32; g++) begin z[g] = ~(x[2*g+1] | x[2*g]); c[g] = {6'b0, ~x[2*g+1]}; end
    for (int L = 2; L <= 6; L++)
      for (int g = 0; g < (64 >> L); g++) begin
        c[g] = z[2*g+1] ? ((7'(1) << (L - 1)) | c[2*g]) : c[2*g+1];
        z[g] = z[2*g+1] & z[2*g];
      end
    lzc64 = z[0] ? 7'd0 : c[0];
  endfunction

  typedef struct packed { logic ovr, udr; } fin_t;           // overflow to +inf / underflow to +0
  typedef struct packed { fin_t f; logic neg; logic [23:0] mg; logic [7:0] sh; } s0_t;   // 422: sh = e + 3 is -170 .. -14 for every x (clamp 126): bits 9:8 are 11, not kept
  // Value ranges (exact, from the constants): mg * LOG2E_Q37 < 2^62, r < 2^34, r * LN2_Q28 < 2^62,
  // u = (r * LN2_Q28) >> 38 < 2^24; Horner p < 2^26, 2^28, 2^30, 2^31, 2^31 and p * u < 2^55; tbl(j) < 2^31, so
  // R = tbl * p < 2^62. Carry-save pairs are exact mod 2^W with W above every true value.
  typedef struct packed { fin_t f; logic neg; logic [63:0] ts, tc; logic [7:0] sh; } s1_t;
  typedef struct packed { fin_t f; logic neg; logic [71:0] xb; logic [7:0] sh; } s2a_t;
  typedef struct packed { fin_t f; logic signed [63:0] T; logic [7:0] sh; } s2_t;
  typedef struct packed { fin_t f; logic signed [13:0] k; logic [5:0] j; logic [63:0] r; } s3_t;
  typedef struct packed { fin_t f; logic signed [13:0] k; logic [5:0] j; logic [63:0] us, uc; } s4a_t;
  typedef struct packed { fin_t f; logic signed [13:0] k; logic [5:0] j; logic [71:0] ub; } s4b_t;
  typedef struct packed { fin_t f; logic signed [13:0] k; logic [5:0] j; logic [23:0] u; logic [30:0] p; } s4_t;  // also 5..7
  typedef struct packed { fin_t f; logic signed [13:0] k; logic [5:0] j; logic [23:0] u; logic [61:0] hs, hc; } sh_t;
  typedef struct packed { fin_t f; logic signed [13:0] k; logic [5:0] j; logic [23:0] u; logic [71:0] pb; } sb_t;
  typedef struct packed { fin_t f; logic signed [13:0] k; logic [30:0] tv, p; } s8_t;
  typedef struct packed { fin_t f; logic signed [13:0] k; logic [63:0] ls, lc, hs, hc; } s9h_t;
  typedef struct packed { fin_t f; logic signed [13:0] k; logic [63:0] rs, rc; } s9a_t;
  typedef struct packed { fin_t f; logic signed [13:0] k; logic [71:0] rb; } s9b_t;
  typedef struct packed { fin_t f; logic signed [13:0] k; logic [63:0] R; } s9_t;
  typedef struct packed { fin_t f; logic signed [13:0] e_msb; logic [63:0] Rn; } s10_t;
  localparam int NGA = (8 + 23 + 7) / 8 - 1;   // gd_rp2g round-carry group flags
  typedef struct packed { fin_t f; logic [23:0] top; logic g, st; logic [7:0] ef; logic ovf; logic [NGA-1:0] ao; } s11_t;

  s0_t c0, q0;  s1_t c1, q1;  s2a_t c2a, q2a;  s2_t c2, q2;  s3_t c3, q3;  s4a_t c4a, q4a;  s4b_t c4b, q4b;
  s4_t c4, q4, c5, q5, c6, q6, c7, q7;  s8_t c8, q8;
  sh_t c5a, q5a, c6a, q6a, c7a, q7a, c8a, q8a;  sb_t c5b, q5b, c6b, q6b, c7b, q7b, c8b, q8b;
  s9h_t c9a, q9a;  s9a_t c9m, q9m;  s9b_t c9b, q9b;  s9_t c9, q9;  s10_t c10, q10;  s11_t c11, q11;
  logic [31:0] c12, q12;
  logic v0, v1, v2a, v2, v3, v4a, v4b, v4, v5a, v5b, v5, v6a, v6b, v6, v7a, v7b, v7, v8a, v8b, v8, v9a, v9m, v9b, v9;
  logic v10, v11, v12;
  logic [TW-1:0] t0, t1, t2a, t2, t3, t4a, t4b, t4, t5a, t5b, t5, t6a, t6b, t6, t7a, t7b, t7, t8a, t8b, t8, t9a, t9m, t9b, t9;
  logic [TW-1:0] t10, t11, t12;

  // phase 0: compares, clamp to [-126, 126], frexp (mg in [2^23, 2^24), xc = mg * 2^e), sh = e + 3
  logic gt_hi, lt_lo, is_big, is_small;
  gd_fgt u_g0 (.a(x), .b(F_POS126), .gt(gt_hi));
  gd_fgt u_g1 (.a(F_NEG126), .b(x), .gt(lt_lo));
  gd_fgt u_g2 (.a(x), .b(F_88P8), .gt(is_big));
  gd_fgt u_g3 (.a(F_NEG110), .b(x), .gt(is_small));
  always_comb begin
    logic [31:0] xc;
    logic [7:0]  ex;
    logic [22:0] fr;
    logic [6:0] lzf;
    logic signed [31:0] e;
    xc = gt_hi ? F_POS126 : (lt_lo ? F_NEG126 : x);
    ex = xc[30:23];
    fr = xc[22:0];
    lzf = 0;
    if (ex != 0) begin
      c0.mg = {1'b1, fr};
      e = int'(ex) - 150;
    end else if (fr != 0) begin
      lzf = lzc64({fr, 41'b0});                         // leading zeros of the 23-bit fraction (fr != 0)
      c0.mg = {1'b0, fr} << (lzf + 1);
      e = -150 - lzf;
    end else begin
      c0.mg = '0;
      e = -24;
    end
    c0.neg = xc[31];
    c0.sh  = 8'(e + 3);
    c0.f.ovr = is_big;  c0.f.udr = is_small;
  end
  gd_cut #(.W($bits(s0_t)), .TW(TW), .EN(M[0])) u_c0 (.clk, .rst_n, .iv(in_vld), .it(in_tag), .id(c0), .ov(v0), .ot(t0), .od(q0));

  // csa_t: mg * LOG2E_Q37 - neg (mg < 2^24: product < 2^62); 21 rows, 3:2 compressors, s + c = sum (mod 2^64)
  function automatic logic [127:0] csa_t(input logic [23:0] mg, input logic neg);
    logic [63:0] r0, r1, r2, r3, r4, r5, r6, r7, r8, r9, r10, r11, r12, r13, r14, r15, r16, r17, r18, r19, r20, s0_0, c0_0, s0_1, c0_1, s0_2, c0_2, s0_3, c0_3, s0_4, c0_4, s0_5, c0_5, s0_6, c0_6, s1_0, c1_0, s1_1, c1_1, s1_2, c1_2, s1_3, c1_3, s2_0, c2_0, s2_1, c2_1, s2_2, c2_2, s3_0, c3_0, s3_1, c3_1, s4_0, c4_0, s5_0, c5_0, s6_0, c6_0;
    r0 = (64'(mg) << 0);
    r1 = (64'(mg) << 1);
    r2 = (64'(mg) << 2);
    r3 = (64'(mg) << 4);
    r4 = (64'(mg) << 6);
    r5 = (64'(mg) << 9);
    r6 = (64'(mg) << 11);
    r7 = (64'(mg) << 14);
    r8 = (64'(mg) << 15);
    r9 = (64'(mg) << 17);
    r10 = (64'(mg) << 18);
    r11 = (64'(mg) << 19);
    r12 = (64'(mg) << 23);
    r13 = (64'(mg) << 25);
    r14 = (64'(mg) << 27);
    r15 = (64'(mg) << 29);
    r16 = (64'(mg) << 33);
    r17 = (64'(mg) << 34);
    r18 = (64'(mg) << 35);
    r19 = (64'(mg) << 37);
    r20 = {64{neg}};
    s0_0 = r0 ^ r1 ^ r2;
    c0_0 = ((r0 & r1) | (r0 & r2) | (r1 & r2)) << 1;
    s0_1 = r3 ^ r4 ^ r5;
    c0_1 = ((r3 & r4) | (r3 & r5) | (r4 & r5)) << 1;
    s0_2 = r6 ^ r7 ^ r8;
    c0_2 = ((r6 & r7) | (r6 & r8) | (r7 & r8)) << 1;
    s0_3 = r9 ^ r10 ^ r11;
    c0_3 = ((r9 & r10) | (r9 & r11) | (r10 & r11)) << 1;
    s0_4 = r12 ^ r13 ^ r14;
    c0_4 = ((r12 & r13) | (r12 & r14) | (r13 & r14)) << 1;
    s0_5 = r15 ^ r16 ^ r17;
    c0_5 = ((r15 & r16) | (r15 & r17) | (r16 & r17)) << 1;
    s0_6 = r18 ^ r19 ^ r20;
    c0_6 = ((r18 & r19) | (r18 & r20) | (r19 & r20)) << 1;
    s1_0 = s0_0 ^ c0_0 ^ s0_1;
    c1_0 = ((s0_0 & c0_0) | (s0_0 & s0_1) | (c0_0 & s0_1)) << 1;
    s1_1 = c0_1 ^ s0_2 ^ c0_2;
    c1_1 = ((c0_1 & s0_2) | (c0_1 & c0_2) | (s0_2 & c0_2)) << 1;
    s1_2 = s0_3 ^ c0_3 ^ s0_4;
    c1_2 = ((s0_3 & c0_3) | (s0_3 & s0_4) | (c0_3 & s0_4)) << 1;
    s1_3 = c0_4 ^ s0_5 ^ c0_5;
    c1_3 = ((c0_4 & s0_5) | (c0_4 & c0_5) | (s0_5 & c0_5)) << 1;
    s2_0 = s1_0 ^ c1_0 ^ s1_1;
    c2_0 = ((s1_0 & c1_0) | (s1_0 & s1_1) | (c1_0 & s1_1)) << 1;
    s2_1 = c1_1 ^ s1_2 ^ c1_2;
    c2_1 = ((c1_1 & s1_2) | (c1_1 & c1_2) | (s1_2 & c1_2)) << 1;
    s2_2 = s1_3 ^ c1_3 ^ s0_6;
    c2_2 = ((s1_3 & c1_3) | (s1_3 & s0_6) | (c1_3 & s0_6)) << 1;
    s3_0 = s2_0 ^ c2_0 ^ s2_1;
    c3_0 = ((s2_0 & c2_0) | (s2_0 & s2_1) | (c2_0 & s2_1)) << 1;
    s3_1 = c2_1 ^ s2_2 ^ c2_2;
    c3_1 = ((c2_1 & s2_2) | (c2_1 & c2_2) | (s2_2 & c2_2)) << 1;
    s4_0 = s3_0 ^ c3_0 ^ s3_1;
    c4_0 = ((s3_0 & c3_0) | (s3_0 & s3_1) | (c3_0 & s3_1)) << 1;
    s5_0 = s4_0 ^ c4_0 ^ c3_1;
    c5_0 = ((s4_0 & c4_0) | (s4_0 & c3_1) | (c4_0 & c3_1)) << 1;
    s6_0 = s5_0 ^ c5_0 ^ c0_6;
    c6_0 = ((s5_0 & c5_0) | (s5_0 & c0_6) | (c5_0 & c0_6)) << 1;
    return {s6_0, c6_0};  // 7 levels
  endfunction
  // csa_u: r * LN2_Q28 (r < 2^34: product < 2^62); 16 rows, 3:2 compressors, s + c = sum (mod 2^64)
  function automatic logic [127:0] csa_u(input logic [33:0] r);
    logic [63:0] r0, r1, r2, r3, r4, r5, r6, r7, r8, r9, r10, r11, r12, r13, r14, r15, s0_0, c0_0, s0_1, c0_1, s0_2, c0_2, s0_3, c0_3, s0_4, c0_4, s1_0, c1_0, s1_1, c1_1, s1_2, c1_2, s2_0, c2_0, s2_1, c2_1, s3_0, c3_0, s3_1, c3_1, s4_0, c4_0, s5_0, c5_0;
    r0 = (64'(r) << 0);
    r1 = (64'(r) << 1);
    r2 = (64'(r) << 2);
    r3 = (64'(r) << 3);
    r4 = (64'(r) << 4);
    r5 = (64'(r) << 5);
    r6 = (64'(r) << 6);
    r7 = (64'(r) << 8);
    r8 = (64'(r) << 13);
    r9 = (64'(r) << 16);
    r10 = (64'(r) << 17);
    r11 = (64'(r) << 18);
    r12 = (64'(r) << 20);
    r13 = (64'(r) << 24);
    r14 = (64'(r) << 25);
    r15 = (64'(r) << 27);
    s0_0 = r0 ^ r1 ^ r2;
    c0_0 = ((r0 & r1) | (r0 & r2) | (r1 & r2)) << 1;
    s0_1 = r3 ^ r4 ^ r5;
    c0_1 = ((r3 & r4) | (r3 & r5) | (r4 & r5)) << 1;
    s0_2 = r6 ^ r7 ^ r8;
    c0_2 = ((r6 & r7) | (r6 & r8) | (r7 & r8)) << 1;
    s0_3 = r9 ^ r10 ^ r11;
    c0_3 = ((r9 & r10) | (r9 & r11) | (r10 & r11)) << 1;
    s0_4 = r12 ^ r13 ^ r14;
    c0_4 = ((r12 & r13) | (r12 & r14) | (r13 & r14)) << 1;
    s1_0 = s0_0 ^ c0_0 ^ s0_1;
    c1_0 = ((s0_0 & c0_0) | (s0_0 & s0_1) | (c0_0 & s0_1)) << 1;
    s1_1 = c0_1 ^ s0_2 ^ c0_2;
    c1_1 = ((c0_1 & s0_2) | (c0_1 & c0_2) | (s0_2 & c0_2)) << 1;
    s1_2 = s0_3 ^ c0_3 ^ s0_4;
    c1_2 = ((s0_3 & c0_3) | (s0_3 & s0_4) | (c0_3 & s0_4)) << 1;
    s2_0 = s1_0 ^ c1_0 ^ s1_1;
    c2_0 = ((s1_0 & c1_0) | (s1_0 & s1_1) | (c1_0 & s1_1)) << 1;
    s2_1 = c1_1 ^ s1_2 ^ c1_2;
    c2_1 = ((c1_1 & s1_2) | (c1_1 & c1_2) | (s1_2 & c1_2)) << 1;
    s3_0 = s2_0 ^ c2_0 ^ s2_1;
    c3_0 = ((s2_0 & c2_0) | (s2_0 & s2_1) | (c2_0 & s2_1)) << 1;
    s3_1 = c2_1 ^ c0_4 ^ r15;
    c3_1 = ((c2_1 & c0_4) | (c2_1 & r15) | (c0_4 & r15)) << 1;
    s4_0 = s3_0 ^ c3_0 ^ s3_1;
    c4_0 = ((s3_0 & c3_0) | (s3_0 & s3_1) | (c3_0 & s3_1)) << 1;
    s5_0 = s4_0 ^ c4_0 ^ c3_1;
    c5_0 = ((s4_0 & c4_0) | (s4_0 & c3_1) | (c4_0 & c3_1)) << 1;
    return {s5_0, c5_0};  // 6 levels
  endfunction
  // csa_pu: p * u (p < 2^31, u < 2^24: product < 2^55); 24 rows, 3:2 compressors, s + c = sum (mod 2^62)
  function automatic logic [123:0] csa_pu(input logic [30:0] p, input logic [23:0] u);
    logic [61:0] r0, r1, r2, r3, r4, r5, r6, r7, r8, r9, r10, r11, r12, r13, r14, r15, r16, r17, r18, r19, r20, r21, r22, r23, s0_0, c0_0, s0_1, c0_1, s0_2, c0_2, s0_3, c0_3, s0_4, c0_4, s0_5, c0_5, s0_6, c0_6, s0_7, c0_7, s1_0, c1_0, s1_1, c1_1, s1_2, c1_2, s1_3, c1_3, s1_4, c1_4, s2_0, c2_0, s2_1, c2_1, s2_2, c2_2, s3_0, c3_0, s3_1, c3_1, s4_0, c4_0, s4_1, c4_1, s5_0, c5_0, s6_0, c6_0;
    r0 = (u[0] ? (62'(p) << 0) : '0);
    r1 = (u[1] ? (62'(p) << 1) : '0);
    r2 = (u[2] ? (62'(p) << 2) : '0);
    r3 = (u[3] ? (62'(p) << 3) : '0);
    r4 = (u[4] ? (62'(p) << 4) : '0);
    r5 = (u[5] ? (62'(p) << 5) : '0);
    r6 = (u[6] ? (62'(p) << 6) : '0);
    r7 = (u[7] ? (62'(p) << 7) : '0);
    r8 = (u[8] ? (62'(p) << 8) : '0);
    r9 = (u[9] ? (62'(p) << 9) : '0);
    r10 = (u[10] ? (62'(p) << 10) : '0);
    r11 = (u[11] ? (62'(p) << 11) : '0);
    r12 = (u[12] ? (62'(p) << 12) : '0);
    r13 = (u[13] ? (62'(p) << 13) : '0);
    r14 = (u[14] ? (62'(p) << 14) : '0);
    r15 = (u[15] ? (62'(p) << 15) : '0);
    r16 = (u[16] ? (62'(p) << 16) : '0);
    r17 = (u[17] ? (62'(p) << 17) : '0);
    r18 = (u[18] ? (62'(p) << 18) : '0);
    r19 = (u[19] ? (62'(p) << 19) : '0);
    r20 = (u[20] ? (62'(p) << 20) : '0);
    r21 = (u[21] ? (62'(p) << 21) : '0);
    r22 = (u[22] ? (62'(p) << 22) : '0);
    r23 = (u[23] ? (62'(p) << 23) : '0);
    s0_0 = r0 ^ r1 ^ r2;
    c0_0 = ((r0 & r1) | (r0 & r2) | (r1 & r2)) << 1;
    s0_1 = r3 ^ r4 ^ r5;
    c0_1 = ((r3 & r4) | (r3 & r5) | (r4 & r5)) << 1;
    s0_2 = r6 ^ r7 ^ r8;
    c0_2 = ((r6 & r7) | (r6 & r8) | (r7 & r8)) << 1;
    s0_3 = r9 ^ r10 ^ r11;
    c0_3 = ((r9 & r10) | (r9 & r11) | (r10 & r11)) << 1;
    s0_4 = r12 ^ r13 ^ r14;
    c0_4 = ((r12 & r13) | (r12 & r14) | (r13 & r14)) << 1;
    s0_5 = r15 ^ r16 ^ r17;
    c0_5 = ((r15 & r16) | (r15 & r17) | (r16 & r17)) << 1;
    s0_6 = r18 ^ r19 ^ r20;
    c0_6 = ((r18 & r19) | (r18 & r20) | (r19 & r20)) << 1;
    s0_7 = r21 ^ r22 ^ r23;
    c0_7 = ((r21 & r22) | (r21 & r23) | (r22 & r23)) << 1;
    s1_0 = s0_0 ^ c0_0 ^ s0_1;
    c1_0 = ((s0_0 & c0_0) | (s0_0 & s0_1) | (c0_0 & s0_1)) << 1;
    s1_1 = c0_1 ^ s0_2 ^ c0_2;
    c1_1 = ((c0_1 & s0_2) | (c0_1 & c0_2) | (s0_2 & c0_2)) << 1;
    s1_2 = s0_3 ^ c0_3 ^ s0_4;
    c1_2 = ((s0_3 & c0_3) | (s0_3 & s0_4) | (c0_3 & s0_4)) << 1;
    s1_3 = c0_4 ^ s0_5 ^ c0_5;
    c1_3 = ((c0_4 & s0_5) | (c0_4 & c0_5) | (s0_5 & c0_5)) << 1;
    s1_4 = s0_6 ^ c0_6 ^ s0_7;
    c1_4 = ((s0_6 & c0_6) | (s0_6 & s0_7) | (c0_6 & s0_7)) << 1;
    s2_0 = s1_0 ^ c1_0 ^ s1_1;
    c2_0 = ((s1_0 & c1_0) | (s1_0 & s1_1) | (c1_0 & s1_1)) << 1;
    s2_1 = c1_1 ^ s1_2 ^ c1_2;
    c2_1 = ((c1_1 & s1_2) | (c1_1 & c1_2) | (s1_2 & c1_2)) << 1;
    s2_2 = s1_3 ^ c1_3 ^ s1_4;
    c2_2 = ((s1_3 & c1_3) | (s1_3 & s1_4) | (c1_3 & s1_4)) << 1;
    s3_0 = s2_0 ^ c2_0 ^ s2_1;
    c3_0 = ((s2_0 & c2_0) | (s2_0 & s2_1) | (c2_0 & s2_1)) << 1;
    s3_1 = c2_1 ^ s2_2 ^ c2_2;
    c3_1 = ((c2_1 & s2_2) | (c2_1 & c2_2) | (s2_2 & c2_2)) << 1;
    s4_0 = s3_0 ^ c3_0 ^ s3_1;
    c4_0 = ((s3_0 & c3_0) | (s3_0 & s3_1) | (c3_0 & s3_1)) << 1;
    s4_1 = c3_1 ^ c1_4 ^ c0_7;
    c4_1 = ((c3_1 & c1_4) | (c3_1 & c0_7) | (c1_4 & c0_7)) << 1;
    s5_0 = s4_0 ^ c4_0 ^ s4_1;
    c5_0 = ((s4_0 & c4_0) | (s4_0 & s4_1) | (c4_0 & s4_1)) << 1;
    s6_0 = s5_0 ^ c5_0 ^ c4_1;
    c6_0 = ((s5_0 & c5_0) | (s5_0 & c4_1) | (c5_0 & c4_1)) << 1;
    return {s6_0, c6_0};  // 7 levels
  endfunction  // 521 round 4: csa_pu with two copies of each operand (p = pb, u = ub): p for rows 0 to 11, pb for 12 to 23; u for the bits below 12, ub for the rest
  function automatic logic [123:0] csa_pq(input logic [30:0] p, input logic [30:0] pb, input logic [23:0] u, input logic [23:0] ub);
    logic [61:0] r0, r1, r2, r3, r4, r5, r6, r7, r8, r9, r10, r11, r12, r13, r14, r15, r16, r17, r18, r19, r20, r21, r22, r23, s0_0, c0_0, s0_1, c0_1, s0_2, c0_2, s0_3, c0_3, s0_4, c0_4, s0_5, c0_5, s0_6, c0_6, s0_7, c0_7, s1_0, c1_0, s1_1, c1_1, s1_2, c1_2, s1_3, c1_3, s1_4, c1_4, s2_0, c2_0, s2_1, c2_1, s2_2, c2_2, s3_0, c3_0, s3_1, c3_1, s4_0, c4_0, s4_1, c4_1, s5_0, c5_0, s6_0, c6_0;
    r0 = 62'({p[30:12] & {19{ub[0]}}, p[11:0] & {12{u[0]}}}) << 0;
    r1 = 62'({p[30:12] & {19{ub[1]}}, p[11:0] & {12{u[1]}}}) << 1;
    r2 = 62'({p[30:12] & {19{ub[2]}}, p[11:0] & {12{u[2]}}}) << 2;
    r3 = 62'({p[30:12] & {19{ub[3]}}, p[11:0] & {12{u[3]}}}) << 3;
    r4 = 62'({p[30:12] & {19{ub[4]}}, p[11:0] & {12{u[4]}}}) << 4;
    r5 = 62'({p[30:12] & {19{ub[5]}}, p[11:0] & {12{u[5]}}}) << 5;
    r6 = 62'({p[30:12] & {19{ub[6]}}, p[11:0] & {12{u[6]}}}) << 6;
    r7 = 62'({p[30:12] & {19{ub[7]}}, p[11:0] & {12{u[7]}}}) << 7;
    r8 = 62'({p[30:12] & {19{ub[8]}}, p[11:0] & {12{u[8]}}}) << 8;
    r9 = 62'({p[30:12] & {19{ub[9]}}, p[11:0] & {12{u[9]}}}) << 9;
    r10 = 62'({p[30:12] & {19{ub[10]}}, p[11:0] & {12{u[10]}}}) << 10;
    r11 = 62'({p[30:12] & {19{ub[11]}}, p[11:0] & {12{u[11]}}}) << 11;
    r12 = 62'({pb[30:12] & {19{ub[12]}}, pb[11:0] & {12{u[12]}}}) << 12;
    r13 = 62'({pb[30:12] & {19{ub[13]}}, pb[11:0] & {12{u[13]}}}) << 13;
    r14 = 62'({pb[30:12] & {19{ub[14]}}, pb[11:0] & {12{u[14]}}}) << 14;
    r15 = 62'({pb[30:12] & {19{ub[15]}}, pb[11:0] & {12{u[15]}}}) << 15;
    r16 = 62'({pb[30:12] & {19{ub[16]}}, pb[11:0] & {12{u[16]}}}) << 16;
    r17 = 62'({pb[30:12] & {19{ub[17]}}, pb[11:0] & {12{u[17]}}}) << 17;
    r18 = 62'({pb[30:12] & {19{ub[18]}}, pb[11:0] & {12{u[18]}}}) << 18;
    r19 = 62'({pb[30:12] & {19{ub[19]}}, pb[11:0] & {12{u[19]}}}) << 19;
    r20 = 62'({pb[30:12] & {19{ub[20]}}, pb[11:0] & {12{u[20]}}}) << 20;
    r21 = 62'({pb[30:12] & {19{ub[21]}}, pb[11:0] & {12{u[21]}}}) << 21;
    r22 = 62'({pb[30:12] & {19{ub[22]}}, pb[11:0] & {12{u[22]}}}) << 22;
    r23 = 62'({pb[30:12] & {19{ub[23]}}, pb[11:0] & {12{u[23]}}}) << 23;
    s0_0 = r0 ^ r1 ^ r2;
    c0_0 = ((r0 & r1) | (r0 & r2) | (r1 & r2)) << 1;
    s0_1 = r3 ^ r4 ^ r5;
    c0_1 = ((r3 & r4) | (r3 & r5) | (r4 & r5)) << 1;
    s0_2 = r6 ^ r7 ^ r8;
    c0_2 = ((r6 & r7) | (r6 & r8) | (r7 & r8)) << 1;
    s0_3 = r9 ^ r10 ^ r11;
    c0_3 = ((r9 & r10) | (r9 & r11) | (r10 & r11)) << 1;
    s0_4 = r12 ^ r13 ^ r14;
    c0_4 = ((r12 & r13) | (r12 & r14) | (r13 & r14)) << 1;
    s0_5 = r15 ^ r16 ^ r17;
    c0_5 = ((r15 & r16) | (r15 & r17) | (r16 & r17)) << 1;
    s0_6 = r18 ^ r19 ^ r20;
    c0_6 = ((r18 & r19) | (r18 & r20) | (r19 & r20)) << 1;
    s0_7 = r21 ^ r22 ^ r23;
    c0_7 = ((r21 & r22) | (r21 & r23) | (r22 & r23)) << 1;
    s1_0 = s0_0 ^ c0_0 ^ s0_1;
    c1_0 = ((s0_0 & c0_0) | (s0_0 & s0_1) | (c0_0 & s0_1)) << 1;
    s1_1 = c0_1 ^ s0_2 ^ c0_2;
    c1_1 = ((c0_1 & s0_2) | (c0_1 & c0_2) | (s0_2 & c0_2)) << 1;
    s1_2 = s0_3 ^ c0_3 ^ s0_4;
    c1_2 = ((s0_3 & c0_3) | (s0_3 & s0_4) | (c0_3 & s0_4)) << 1;
    s1_3 = c0_4 ^ s0_5 ^ c0_5;
    c1_3 = ((c0_4 & s0_5) | (c0_4 & c0_5) | (s0_5 & c0_5)) << 1;
    s1_4 = s0_6 ^ c0_6 ^ s0_7;
    c1_4 = ((s0_6 & c0_6) | (s0_6 & s0_7) | (c0_6 & s0_7)) << 1;
    s2_0 = s1_0 ^ c1_0 ^ s1_1;
    c2_0 = ((s1_0 & c1_0) | (s1_0 & s1_1) | (c1_0 & s1_1)) << 1;
    s2_1 = c1_1 ^ s1_2 ^ c1_2;
    c2_1 = ((c1_1 & s1_2) | (c1_1 & c1_2) | (s1_2 & c1_2)) << 1;
    s2_2 = s1_3 ^ c1_3 ^ s1_4;
    c2_2 = ((s1_3 & c1_3) | (s1_3 & s1_4) | (c1_3 & s1_4)) << 1;
    s3_0 = s2_0 ^ c2_0 ^ s2_1;
    c3_0 = ((s2_0 & c2_0) | (s2_0 & s2_1) | (c2_0 & s2_1)) << 1;
    s3_1 = c2_1 ^ s2_2 ^ c2_2;
    c3_1 = ((c2_1 & s2_2) | (c2_1 & c2_2) | (s2_2 & c2_2)) << 1;
    s4_0 = s3_0 ^ c3_0 ^ s3_1;
    c4_0 = ((s3_0 & c3_0) | (s3_0 & s3_1) | (c3_0 & s3_1)) << 1;
    s4_1 = c3_1 ^ c1_4 ^ c0_7;
    c4_1 = ((c3_1 & c1_4) | (c3_1 & c0_7) | (c1_4 & c0_7)) << 1;
    s5_0 = s4_0 ^ c4_0 ^ s4_1;
    c5_0 = ((s4_0 & c4_0) | (s4_0 & s4_1) | (c4_0 & s4_1)) << 1;
    s6_0 = s5_0 ^ c5_0 ^ c4_1;
    c6_0 = ((s5_0 & c5_0) | (s5_0 & c4_1) | (c5_0 & c4_1)) << 1;
    return {s6_0, c6_0};  // 7 levels
  endfunction
  // csa_tpl: rows 0..15 of tbl * p (tbl, p < 2^31); 3:2 compressors, s + c = that part (mod 2^64)
  function automatic logic [127:0] csa_tpl(input logic [30:0] tv, input logic [30:0] p);
    logic [63:0] r0, r1, r2, r3, r4, r5, r6, r7, r8, r9, r10, r11, r12, r13, r14, r15, s0_0, c0_0, s0_1, c0_1, s0_2, c0_2, s0_3, c0_3, s0_4, c0_4, s1_0, c1_0, s1_1, c1_1, s1_2, c1_2, s2_0, c2_0, s2_1, c2_1, s3_0, c3_0, s3_1, c3_1, s4_0, c4_0, s5_0, c5_0;
    r0 = (p[0] ? (64'(tv) << 0) : '0);
    r1 = (p[1] ? (64'(tv) << 1) : '0);
    r2 = (p[2] ? (64'(tv) << 2) : '0);
    r3 = (p[3] ? (64'(tv) << 3) : '0);
    r4 = (p[4] ? (64'(tv) << 4) : '0);
    r5 = (p[5] ? (64'(tv) << 5) : '0);
    r6 = (p[6] ? (64'(tv) << 6) : '0);
    r7 = (p[7] ? (64'(tv) << 7) : '0);
    r8 = (p[8] ? (64'(tv) << 8) : '0);
    r9 = (p[9] ? (64'(tv) << 9) : '0);
    r10 = (p[10] ? (64'(tv) << 10) : '0);
    r11 = (p[11] ? (64'(tv) << 11) : '0);
    r12 = (p[12] ? (64'(tv) << 12) : '0);
    r13 = (p[13] ? (64'(tv) << 13) : '0);
    r14 = (p[14] ? (64'(tv) << 14) : '0);
    r15 = (p[15] ? (64'(tv) << 15) : '0);
    s0_0 = r0 ^ r1 ^ r2;
    c0_0 = ((r0 & r1) | (r0 & r2) | (r1 & r2)) << 1;
    s0_1 = r3 ^ r4 ^ r5;
    c0_1 = ((r3 & r4) | (r3 & r5) | (r4 & r5)) << 1;
    s0_2 = r6 ^ r7 ^ r8;
    c0_2 = ((r6 & r7) | (r6 & r8) | (r7 & r8)) << 1;
    s0_3 = r9 ^ r10 ^ r11;
    c0_3 = ((r9 & r10) | (r9 & r11) | (r10 & r11)) << 1;
    s0_4 = r12 ^ r13 ^ r14;
    c0_4 = ((r12 & r13) | (r12 & r14) | (r13 & r14)) << 1;
    s1_0 = s0_0 ^ c0_0 ^ s0_1;
    c1_0 = ((s0_0 & c0_0) | (s0_0 & s0_1) | (c0_0 & s0_1)) << 1;
    s1_1 = c0_1 ^ s0_2 ^ c0_2;
    c1_1 = ((c0_1 & s0_2) | (c0_1 & c0_2) | (s0_2 & c0_2)) << 1;
    s1_2 = s0_3 ^ c0_3 ^ s0_4;
    c1_2 = ((s0_3 & c0_3) | (s0_3 & s0_4) | (c0_3 & s0_4)) << 1;
    s2_0 = s1_0 ^ c1_0 ^ s1_1;
    c2_0 = ((s1_0 & c1_0) | (s1_0 & s1_1) | (c1_0 & s1_1)) << 1;
    s2_1 = c1_1 ^ s1_2 ^ c1_2;
    c2_1 = ((c1_1 & s1_2) | (c1_1 & c1_2) | (s1_2 & c1_2)) << 1;
    s3_0 = s2_0 ^ c2_0 ^ s2_1;
    c3_0 = ((s2_0 & c2_0) | (s2_0 & s2_1) | (c2_0 & s2_1)) << 1;
    s3_1 = c2_1 ^ c0_4 ^ r15;
    c3_1 = ((c2_1 & c0_4) | (c2_1 & r15) | (c0_4 & r15)) << 1;
    s4_0 = s3_0 ^ c3_0 ^ s3_1;
    c4_0 = ((s3_0 & c3_0) | (s3_0 & s3_1) | (c3_0 & s3_1)) << 1;
    s5_0 = s4_0 ^ c4_0 ^ c3_1;
    c5_0 = ((s4_0 & c4_0) | (s4_0 & c3_1) | (c4_0 & c3_1)) << 1;
    return {s5_0, c5_0};  // 6 levels
  endfunction
  // csa_tph: rows 16..30 of tbl * p; 3:2 compressors, s + c = that part (mod 2^64)
  function automatic logic [127:0] csa_tph(input logic [30:0] tv, input logic [30:0] p);
    logic [63:0] r16, r17, r18, r19, r20, r21, r22, r23, r24, r25, r26, r27, r28, r29, r30, s0_0, c0_0, s0_1, c0_1, s0_2, c0_2, s0_3, c0_3, s0_4, c0_4, s1_0, c1_0, s1_1, c1_1, s1_2, c1_2, s2_0, c2_0, s2_1, c2_1, s3_0, c3_0, s4_0, c4_0, s5_0, c5_0;
    r16 = (p[16] ? (64'(tv) << 16) : '0);
    r17 = (p[17] ? (64'(tv) << 17) : '0);
    r18 = (p[18] ? (64'(tv) << 18) : '0);
    r19 = (p[19] ? (64'(tv) << 19) : '0);
    r20 = (p[20] ? (64'(tv) << 20) : '0);
    r21 = (p[21] ? (64'(tv) << 21) : '0);
    r22 = (p[22] ? (64'(tv) << 22) : '0);
    r23 = (p[23] ? (64'(tv) << 23) : '0);
    r24 = (p[24] ? (64'(tv) << 24) : '0);
    r25 = (p[25] ? (64'(tv) << 25) : '0);
    r26 = (p[26] ? (64'(tv) << 26) : '0);
    r27 = (p[27] ? (64'(tv) << 27) : '0);
    r28 = (p[28] ? (64'(tv) << 28) : '0);
    r29 = (p[29] ? (64'(tv) << 29) : '0);
    r30 = (p[30] ? (64'(tv) << 30) : '0);
    s0_0 = r16 ^ r17 ^ r18;
    c0_0 = ((r16 & r17) | (r16 & r18) | (r17 & r18)) << 1;
    s0_1 = r19 ^ r20 ^ r21;
    c0_1 = ((r19 & r20) | (r19 & r21) | (r20 & r21)) << 1;
    s0_2 = r22 ^ r23 ^ r24;
    c0_2 = ((r22 & r23) | (r22 & r24) | (r23 & r24)) << 1;
    s0_3 = r25 ^ r26 ^ r27;
    c0_3 = ((r25 & r26) | (r25 & r27) | (r26 & r27)) << 1;
    s0_4 = r28 ^ r29 ^ r30;
    c0_4 = ((r28 & r29) | (r28 & r30) | (r29 & r30)) << 1;
    s1_0 = s0_0 ^ c0_0 ^ s0_1;
    c1_0 = ((s0_0 & c0_0) | (s0_0 & s0_1) | (c0_0 & s0_1)) << 1;
    s1_1 = c0_1 ^ s0_2 ^ c0_2;
    c1_1 = ((c0_1 & s0_2) | (c0_1 & c0_2) | (s0_2 & c0_2)) << 1;
    s1_2 = s0_3 ^ c0_3 ^ s0_4;
    c1_2 = ((s0_3 & c0_3) | (s0_3 & s0_4) | (c0_3 & s0_4)) << 1;
    s2_0 = s1_0 ^ c1_0 ^ s1_1;
    c2_0 = ((s1_0 & c1_0) | (s1_0 & s1_1) | (c1_0 & s1_1)) << 1;
    s2_1 = c1_1 ^ s1_2 ^ c1_2;
    c2_1 = ((c1_1 & s1_2) | (c1_1 & c1_2) | (s1_2 & c1_2)) << 1;
    s3_0 = s2_0 ^ c2_0 ^ s2_1;
    c3_0 = ((s2_0 & c2_0) | (s2_0 & s2_1) | (c2_0 & s2_1)) << 1;
    s4_0 = s3_0 ^ c3_0 ^ c2_1;
    c4_0 = ((s3_0 & c3_0) | (s3_0 & c2_1) | (c3_0 & c2_1)) << 1;
    s5_0 = s4_0 ^ c4_0 ^ c0_4;
    c5_0 = ((s4_0 & c4_0) | (s4_0 & c0_4) | (c4_0 & c0_4)) << 1;
    return {s5_0, c5_0};  // 6 levels
  endfunction

  // phase 1: carry-save mg * LOG2E_Q37, minus 1 if negative (all-ones row): ts + tc = X (mod 2^64)
  always_comb begin
    c1.f = q0.f; c1.sh = q0.sh; c1.neg = q0.neg;
    {c1.ts, c1.tc} = csa_t(q0.mg, q0.neg);
  end
  // G1: tc[0] is constant 0 (carry row): not registered
  localparam int W1 = $bits(s1_t);
  logic [W1-1:0] c1v;
  logic [W1-(1)-1:0] c1s, q1s;
  assign c1v = c1;
  assign c1s = {c1v[W1-1:9], c1v[7:0]};
  gd_cut #(.W(W1-(1)), .TW(TW), .EN(M[1])) u_c1 (.clk, .rst_n, .iv(v0), .it(t0), .id(c1s), .ov(v1), .ot(t1), .od(q1s));
  assign q1 = {q1s[W1-2:8], 1'b0, q1s[7:0]};

  // phase 2a: X = ts + tc (mod 2^64), block sums
  logic [71:0] xb_w;
  if (FA != 0) begin : g_xb1
    gd_kbka #(.LO(0), .SU(64'hFFFF_FFFF_FFFF_FFFF), .W3(16)) u_a (.a(q1.ts), .b(q1.tc), .x(xb_w));
  end else begin : g_xb0
    assign xb_w = bka(q1.ts, q1.tc);
  end
  always_comb begin
    c2a.f = q1.f; c2a.sh = q1.sh; c2a.neg = q1.neg;
    c2a.xb = xb_w;
  end
  gd_cut #(.W($bits(s2a_t)), .TW(TW), .EN(M[2])) u_c2a (.clk, .rst_n, .iv(v1), .it(t1), .id(c2a), .ov(v2a), .ot(t2a), .od(q2a));

  // phase 2b: X (block carries); T = m * LOG2E_Q37 = neg ? ~X : X (~(S - 1) = -S mod 2^64)
  logic [63:0] x_w;
  assign x_w = bkb(q2a.xb);
  always_comb begin
    logic [63:0] X;
    X = x_w;
    c2.f = q2a.f; c2.sh = q2a.sh;
    c2.T = $signed(X ^ {64{q2a.neg}});
  end
  gd_cut #(.W($bits(s2_t)), .TW(TW), .EN(M[3])) u_c2 (.clk, .rst_n, .iv(v2a), .it(t2a), .id(c2), .ov(v2), .ot(t2), .od(q2));

  // phase 3: Tq = T shifted by sh, k = Tq >>> 40, j / r from the 40-bit fraction
  always_comb begin
    logic signed [63:0] Tq, k;
    logic signed [31:0] sh;
    sh = int'($signed({2'b11, q2.sh}));
    if (sh >= 0) Tq = $signed(q2.T) <<< ((sh > 62) ? 62 : sh);
    else         Tq = $signed(q2.T) >>> ((-sh > 63) ? 63 : -sh);
    k = Tq >>> 40;
    c3.f = q2.f;
    c3.k = 14'(k);
    c3.j = Tq[39:34];
    c3.r = {30'b0, Tq[33:0]};
  end
  // G1: r[63:34] is constant 0: not registered
  localparam int W3 = $bits(s3_t);
  logic [W3-1:0] c3v;
  logic [W3-(30)-1:0] c3s, q3s;
  assign c3v = c3;
  assign c3s = {c3v[W3-1:64], c3v[33:0]};
  gd_cut #(.W(W3-(30)), .TW(TW), .EN(M[4])) u_c3 (.clk, .rst_n, .iv(v2), .it(t2), .id(c3s), .ov(v3), .ot(t3), .od(q3s));
  assign q3 = {q3s[W3-31:34], 30'b0, q3s[33:0]};

  // phase 4a / 4b / 4c: u = (r * LN2_Q28) >> 38 (carry-save, block sums, block carries); p starts at IF4
  always_comb begin
    c4a.f = q3.f; c4a.k = q3.k; c4a.j = q3.j;
    {c4a.us, c4a.uc} = csa_u(q3.r[33:0]);
  end
  // G1: uc[0] is constant 0 (carry row): not registered
  localparam int W4A = $bits(s4a_t);
  logic [W4A-1:0] c4av;
  logic [W4A-(1)-1:0] c4as, q4as;
  assign c4av = c4a;
  assign c4as = c4av[W4A-1:1];
  gd_cut #(.W(W4A-(1)), .TW(TW), .EN(M[5])) u_c4a (.clk, .rst_n, .iv(v3), .it(t3), .id(c4as), .ov(v4a), .ot(t4a), .od(q4as));
  assign q4a = {q4as, 1'b0};
  logic [71:0] ub_w;
  if (FA != 0) begin : g_ub1
    gd_kbka #(.LO(7), .SU(64'hFFFF_FFFF_0000_0000), .W3(14)) u_a (.a(q4a.us), .b(q4a.uc), .x(ub_w));
  end else begin : g_ub0
    assign ub_w = bka(q4a.us, q4a.uc);
  end
  always_comb begin
    c4b.f = q4a.f; c4b.k = q4a.k; c4b.j = q4a.j;
    c4b.ub = ub_w;
  end
  gd_cut #(.W($bits(s4b_t)), .TW(TW), .EN(M[6])) u_c4b (.clk, .rst_n, .iv(v4a), .it(t4a), .id(c4b), .ov(v4b), .ot(t4b), .od(q4b));
  logic [63:0] u_w;
  assign u_w = bkb(q4b.ub);
  always_comb begin
    c4.f = q4b.f; c4.k = q4b.k; c4.j = q4b.j;
    c4.u = 24'(u_w >> 38);
    c4.p = 31'(IF4);
  end
  // G1: p starts at the constant IF4: not registered
  localparam int W4 = $bits(s4_t);
  logic [W4-1:0] c4v;
  logic [W4-(31)-1:0] c4s, q4s;
  assign c4v = c4;
  assign c4s = c4v[W4-1:31];
  gd_cut #(.W(W4-(31)), .TW(TW), .EN(M[7])) u_c4 (.clk, .rst_n, .iv(v4b), .it(t4b), .id(c4s), .ov(v4), .ot(t4), .od(q4s));
  assign q4 = {q4s, IF4[30:0]};

  // phases 5..8 (a: p * u in carry-save form; b: 3:2 with c * 2^30, block sums; c: block carries,
  // p = (hs + hc + c * 2^30) mod 2^62 >> 30 = c + (p * u >> 30)), c = IF3, IF2, IF1, IF0
  function automatic sh_t hpart(input s4_t q);
    sh_t r;
    r.f = q.f; r.k = q.k; r.j = q.j; r.u = q.u;
    {r.hs, r.hc} = csa_pu(q.p, q.u);
    return r;
  endfunction
  function automatic sb_t hsb(input sh_t q, input logic [63:0] c);
    sb_t r;
    logic [127:0] sc;
    r.f = q.f; r.k = q.k; r.j = q.j; r.u = q.u;
    sc   = csa3(64'(q.hs), 64'(q.hc), 64'(62'(c) << 30));
    r.pb = bka(sc[127:64], sc[63:0]);
    return r;
  endfunction
  // 521: hsb's two rows before its block adder
  function automatic logic [127:0] hsr(input logic [61:0] s, input logic [61:0] c, input logic [63:0] k);
    return csa3(64'(s), 64'(c), 64'(62'(k) << 30));
  endfunction
  function automatic s4_t hsc(input sb_t q);
    s4_t r;
    r.f = q.f; r.k = q.k; r.j = q.j; r.u = q.u;
    r.p = 31'(bkb(q.pb) >> 30);
    return r;
  endfunction
  // 521 round 4: hpart with the second copies
  function automatic sh_t hpar2(input s4_t q, input logic [30:0] pb, input logic [23:0] ub);
    sh_t r;
    r.f = q.f; r.k = q.k; r.j = q.j; r.u = q.u;
    {r.hs, r.hc} = csa_pq(q.p, pb, q.u, ub);
    return r;
  endfunction
  // 422 (constants designed out): p5 .. p8 depend on u (24 bits) alone and never fall with it, so p(0) = IFk and p(2^24 - 1) bound them:
  // p5 = IF3 + 0 .. 699,050; p6 = IF2 + 0 .. 2,807,125; p7 = IF1 + 0 .. 8,432,468; p8 = IF0 + 0 .. 16,908,972. The bits from PFk up are those of IFk:
  // they are not registered, and of the block sums only the bits below 30 + PFk are kept (nothing above is read).
  localparam int PF5 = 21, PF6 = 22, PF7 = 24, PF8 = 25;
  if (FA != 0) begin : g_p25
    logic [23:0] un;                     // inverted, so that no tool joins it with the first copy
    gd_cut #(.W(24), .TW(1), .EN(M[7])) u_u2 (.clk, .rst_n, .iv(1'b0), .it(1'b0), .id(~c4.u), .ov(), .ot(), .od(un));
    assign c5a = hpar2(q4, 31'(IF4), ~un);
  end else begin : g_p15
    assign c5a = hpart(q4);
  end
  // G1: hc[0] is constant 0 (carry row): not registered
  localparam int W5A = $bits(sh_t);
  logic [W5A-1:0] c5av;
  logic [W5A-(1)-1:0] c5as, q5as;
  assign c5av = c5a;
  assign c5as = c5av[W5A-1:1];
  gd_cut #(.W(W5A-(1)), .TW(TW), .EN(M[8]))  u_c5a (.clk, .rst_n, .iv(v4),  .it(t4),  .id(c5as), .ov(v5a), .ot(t5a), .od(q5as));
  assign q5a = {q5as, 1'b0};
  if (FA != 0) begin : g_5b1
    logic [127:0] sc;
    assign sc = hsr(q5a.hs, q5a.hc, IF3);
    assign c5b.f = q5a.f;  assign c5b.k = q5a.k;  assign c5b.j = q5a.j;  assign c5b.u = q5a.u;
    gd_kbka #(.LO(9), .SU(64'hFFFF_FFFF_FFFF_0000), .W3(PF5 - 18)) u_a (.a(sc[127:64]), .b(sc[63:0]), .x(c5b.pb));
  end else begin : g_5b0
    assign c5b = hsb(q5a, IF3);
  end
  // kept: f k j u, carry and all-ones flags of blocks 2:0, sum bits 30 + PF5 - 1 : 0
  localparam int W5B = $bits(sb_t) - 2 - (34 - PF5);
  logic [W5B-1:0] c5bs, q5bs;
  assign c5bs = {c5b.f, c5b.k, c5b.j, c5b.u, c5b.pb[70:68], c5b.pb[66:64], c5b.pb[30+PF5-1:0]};
  gd_cut #(.W(W5B), .TW(TW), .EN(M[9])) u_c5b (.clk, .rst_n, .iv(v5a), .it(t5a), .id(c5bs), .ov(v5b), .ot(t5b), .od(q5bs));
  assign q5b = {q5bs[W5B-1:36+PF5], 1'b0, q5bs[35+PF5:33+PF5], 1'b0, q5bs[32+PF5:30+PF5], {(34-PF5){1'b0}}, q5bs[30+PF5-1:0]};
  assign c5 = hsc(q5b);
  logic [W4-1:0] c5v;
  logic [W4-(31-PF5)-1:0] c5s, q5s;
  assign c5v = c5;
  assign c5s = {c5v[W4-1:31], c5v[PF5-1:0]};
  gd_cut #(.W(W4-(31-PF5)), .TW(TW), .EN(M[10])) u_c5  (.clk, .rst_n, .iv(v5b), .it(t5b), .id(c5s),  .ov(v5),  .ot(t5),  .od(q5s));
  assign q5 = {q5s[W4-(31-PF5)-1:PF5], IF3[30:PF5], q5s[PF5-1:0]};
  if (FA != 0) begin : g_p26
    logic [23:0]   un;
    logic [PF5-1:0] pn;
    gd_cut #(.W(24 + PF5), .TW(1), .EN(M[10])) u_u2 (.clk, .rst_n, .iv(1'b0), .it(1'b0), .id(~{c5.u, c5.p[PF5-1:0]}), .ov(), .ot(), .od({un, pn}));
    assign c6a = hpar2(q5, {IF3[30:PF5], ~pn}, ~un);
  end else begin : g_p16
    assign c6a = hpart(q5);
  end
  // G1: hc[0] is constant 0 (carry row): not registered
  localparam int W6A = $bits(sh_t);
  logic [W6A-1:0] c6av;
  logic [W6A-(1)-1:0] c6as, q6as;
  assign c6av = c6a;
  assign c6as = c6av[W6A-1:1];
  gd_cut #(.W(W6A-(1)), .TW(TW), .EN(M[11])) u_c6a (.clk, .rst_n, .iv(v5),  .it(t5),  .id(c6as), .ov(v6a), .ot(t6a), .od(q6as));
  assign q6a = {q6as, 1'b0};
  if (FA != 0) begin : g_6b1
    logic [127:0] sc;
    assign sc = hsr(q6a.hs, q6a.hc, IF2);
    assign c6b.f = q6a.f;  assign c6b.k = q6a.k;  assign c6b.j = q6a.j;  assign c6b.u = q6a.u;
    gd_kbka #(.LO(9), .SU(64'hFFFF_FFFF_FFFF_0000), .W3(PF6 - 18)) u_a (.a(sc[127:64]), .b(sc[63:0]), .x(c6b.pb));
  end else begin : g_6b0
    assign c6b = hsb(q6a, IF2);
  end
  // kept: f k j u, carry and all-ones flags of blocks 2:0, sum bits 30 + PF6 - 1 : 0
  localparam int W6B = $bits(sb_t) - 2 - (34 - PF6);
  logic [W6B-1:0] c6bs, q6bs;
  assign c6bs = {c6b.f, c6b.k, c6b.j, c6b.u, c6b.pb[70:68], c6b.pb[66:64], c6b.pb[30+PF6-1:0]};
  gd_cut #(.W(W6B), .TW(TW), .EN(M[12])) u_c6b (.clk, .rst_n, .iv(v6a), .it(t6a), .id(c6bs), .ov(v6b), .ot(t6b), .od(q6bs));
  assign q6b = {q6bs[W6B-1:36+PF6], 1'b0, q6bs[35+PF6:33+PF6], 1'b0, q6bs[32+PF6:30+PF6], {(34-PF6){1'b0}}, q6bs[30+PF6-1:0]};
  assign c6 = hsc(q6b);
  logic [W4-1:0] c6v;
  logic [W4-(31-PF6)-1:0] c6s, q6s;
  assign c6v = c6;
  assign c6s = {c6v[W4-1:31], c6v[PF6-1:0]};
  gd_cut #(.W(W4-(31-PF6)), .TW(TW), .EN(M[13])) u_c6  (.clk, .rst_n, .iv(v6b), .it(t6b), .id(c6s),  .ov(v6),  .ot(t6),  .od(q6s));
  assign q6 = {q6s[W4-(31-PF6)-1:PF6], IF2[30:PF6], q6s[PF6-1:0]};
  if (FA != 0) begin : g_p27
    logic [23:0]   un;
    logic [PF6-1:0] pn;
    gd_cut #(.W(24 + PF6), .TW(1), .EN(M[13])) u_u2 (.clk, .rst_n, .iv(1'b0), .it(1'b0), .id(~{c6.u, c6.p[PF6-1:0]}), .ov(), .ot(), .od({un, pn}));
    assign c7a = hpar2(q6, {IF2[30:PF6], ~pn}, ~un);
  end else begin : g_p17
    assign c7a = hpart(q6);
  end
  // G1: hc[0] is constant 0 (carry row): not registered
  localparam int W7A = $bits(sh_t);
  logic [W7A-1:0] c7av;
  logic [W7A-(1)-1:0] c7as, q7as;
  assign c7av = c7a;
  assign c7as = c7av[W7A-1:1];
  gd_cut #(.W(W7A-(1)), .TW(TW), .EN(M[14])) u_c7a (.clk, .rst_n, .iv(v6),  .it(t6),  .id(c7as), .ov(v7a), .ot(t7a), .od(q7as));
  assign q7a = {q7as, 1'b0};
  if (FA != 0) begin : g_7b1
    logic [127:0] sc;
    assign sc = hsr(q7a.hs, q7a.hc, IF1);
    assign c7b.f = q7a.f;  assign c7b.k = q7a.k;  assign c7b.j = q7a.j;  assign c7b.u = q7a.u;
    gd_kbka #(.LO(9), .SU(64'hFFFF_FFFF_FFFF_0000), .W3(PF7 - 18)) u_a (.a(sc[127:64]), .b(sc[63:0]), .x(c7b.pb));
  end else begin : g_7b0
    assign c7b = hsb(q7a, IF1);
  end
  // kept: f k j u, carry and all-ones flags of blocks 2:0, sum bits 30 + PF7 - 1 : 0
  localparam int W7B = $bits(sb_t) - 2 - (34 - PF7);
  logic [W7B-1:0] c7bs, q7bs;
  assign c7bs = {c7b.f, c7b.k, c7b.j, c7b.u, c7b.pb[70:68], c7b.pb[66:64], c7b.pb[30+PF7-1:0]};
  gd_cut #(.W(W7B), .TW(TW), .EN(M[15])) u_c7b (.clk, .rst_n, .iv(v7a), .it(t7a), .id(c7bs), .ov(v7b), .ot(t7b), .od(q7bs));
  assign q7b = {q7bs[W7B-1:36+PF7], 1'b0, q7bs[35+PF7:33+PF7], 1'b0, q7bs[32+PF7:30+PF7], {(34-PF7){1'b0}}, q7bs[30+PF7-1:0]};
  assign c7 = hsc(q7b);
  logic [W4-1:0] c7v;
  logic [W4-(31-PF7)-1:0] c7s, q7s;
  assign c7v = c7;
  assign c7s = {c7v[W4-1:31], c7v[PF7-1:0]};
  gd_cut #(.W(W4-(31-PF7)), .TW(TW), .EN(M[16])) u_c7  (.clk, .rst_n, .iv(v7b), .it(t7b), .id(c7s),  .ov(v7),  .ot(t7),  .od(q7s));
  assign q7 = {q7s[W4-(31-PF7)-1:PF7], IF1[30:PF7], q7s[PF7-1:0]};
  if (FA != 0) begin : g_p28
    logic [23:0]   un;
    logic [PF7-1:0] pn;
    gd_cut #(.W(24 + PF7), .TW(1), .EN(M[16])) u_u2 (.clk, .rst_n, .iv(1'b0), .it(1'b0), .id(~{c7.u, c7.p[PF7-1:0]}), .ov(), .ot(), .od({un, pn}));
    assign c8a = hpar2(q7, {IF1[30:PF7], ~pn}, ~un);
  end else begin : g_p18
    assign c8a = hpart(q7);
  end
  // G1: hc[0] is constant 0 (carry row): not registered
  localparam int W8A = $bits(sh_t);
  logic [W8A-1:0] c8av;
  logic [W8A-(1)-1:0] c8as, q8as;
  assign c8av = c8a;
  assign c8as = c8av[W8A-1:1];
  gd_cut #(.W(W8A-(1)), .TW(TW), .EN(M[17])) u_c8a (.clk, .rst_n, .iv(v7),  .it(t7),  .id(c8as), .ov(v8a), .ot(t8a), .od(q8as));
  assign q8a = {q8as, 1'b0};
  if (FA != 0) begin : g_8b1
    logic [127:0] sc;
    assign sc = hsr(q8a.hs, q8a.hc, IF0);
    assign c8b.f = q8a.f;  assign c8b.k = q8a.k;  assign c8b.j = q8a.j;  assign c8b.u = q8a.u;
    gd_kbka #(.LO(9), .SU(64'hFFFF_FFFF_FFFF_0000), .W3(PF8 - 18)) u_a (.a(sc[127:64]), .b(sc[63:0]), .x(c8b.pb));
  end else begin : g_8b0
    assign c8b = hsb(q8a, IF0);
  end
  // kept: f k j u, carry and all-ones flags of blocks 2:0, sum bits 30 + PF8 - 1 : 0
  localparam int W8B = $bits(sb_t) - 2 - (34 - PF8);
  logic [W8B-1:0] c8bs, q8bs;
  assign c8bs = {c8b.f, c8b.k, c8b.j, c8b.u, c8b.pb[70:68], c8b.pb[66:64], c8b.pb[30+PF8-1:0]};
  gd_cut #(.W(W8B), .TW(TW), .EN(M[18])) u_c8b (.clk, .rst_n, .iv(v8a), .it(t8a), .id(c8bs), .ov(v8b), .ot(t8b), .od(q8bs));
  assign q8b = {q8bs[W8B-1:36+PF8], 1'b0, q8bs[35+PF8:33+PF8], 1'b0, q8bs[32+PF8:30+PF8], {(34-PF8){1'b0}}, q8bs[30+PF8-1:0]};
  // phase 8c: last Horner block add; the table value 2^(j/64) (Q30) is looked up here, beside it
  s4_t h8_w;
  assign h8_w = hsc(q8b);
  always_comb begin
    s4_t h;
    logic [63:0] tv;
    h = h8_w;
    tv = tbl(q8b.j);
    c8.f = h.f; c8.k = h.k; c8.p = h.p; c8.tv = tv[30:0];
  end
  // tbl(j) is 2^30 .. 2^31 - 1: bit 30 is 1, not registered; p8 as above
  localparam int W8 = $bits(s8_t);
  logic [W8-1:0] c8v;
  logic [W8-1-(31-PF8)-1:0] c8s, q8s;
  assign c8v = c8;
  assign c8s = {c8v[W8-1:62], c8v[60:31], c8v[PF8-1:0]};
  gd_cut #(.W(W8-1-(31-PF8)), .TW(TW), .EN(M[19])) u_c8  (.clk, .rst_n, .iv(v8b), .it(t8b), .id(c8s),  .ov(v8),  .ot(t8),  .od(q8s));
  assign q8 = {q8s[W8-1-(31-PF8)-1:PF8+30], 1'b1, q8s[PF8+29:PF8], IF0[30:PF8], q8s[PF8-1:0]};

  // phase 9a / 9m / 9b / 9c: R = tbl * p: two half trees, 4 -> 2 rows, then the 64-bit add as block sums and
  // block carries
  always_comb begin
    c9a.f = q8.f; c9a.k = q8.k;
    {c9a.ls, c9a.lc} = csa_tpl(q8.tv, q8.p);
    {c9a.hs, c9a.hc} = csa_tph(q8.tv, q8.p);
  end
  // G1: lc[0] and hc[0] are constant 0 (carry rows): not registered
  localparam int W9A = $bits(s9h_t);
  logic [W9A-1:0] c9av;
  logic [W9A-(2)-1:0] c9as, q9as;
  assign c9av = c9a;
  assign c9as = {c9av[W9A-1:129], c9av[127:1]};
  gd_cut #(.W(W9A-(2)), .TW(TW), .EN(M[20])) u_c9a (.clk, .rst_n, .iv(v8), .it(t8), .id(c9as), .ov(v9a), .ot(t9a), .od(q9as));
  assign q9a = {q9as[W9A-3:127], 1'b0, q9as[126:0], 1'b0};
  logic [127:0] m1_w, m2_w;
  assign m1_w = csa3(q9a.ls, q9a.lc, q9a.hs);
  assign m2_w = csa3(m1_w[127:64], m1_w[63:0], q9a.hc);
  always_comb begin
    c9m.f = q9a.f; c9m.k = q9a.k;
    {c9m.rs, c9m.rc} = m2_w;
  end
  // G1: rc[0] is constant 0 (carry row): not registered
  localparam int W9M = $bits(s9a_t);
  logic [W9M-1:0] c9mv;
  logic [W9M-(1)-1:0] c9ms, q9ms;
  assign c9mv = c9m;
  assign c9ms = c9mv[W9M-1:1];
  gd_cut #(.W(W9M-(1)), .TW(TW), .EN(M[21])) u_c9m (.clk, .rst_n, .iv(v9a), .it(t9a), .id(c9ms), .ov(v9m), .ot(t9m), .od(q9ms));
  assign q9m = {q9ms, 1'b0};
  logic [71:0] rb_w;
  if (FA != 0) begin : g_rb1
    gd_kbka #(.LO(9), .SU(64'hFFFF_FFFF_0000_0000), .W3(14)) u_a (.a(q9m.rs), .b(q9m.rc), .x(rb_w));
  end else begin : g_rb0
    assign rb_w = bka(q9m.rs, q9m.rc);
  end
  always_comb begin
    c9b.f = q9m.f; c9b.k = q9m.k;
    c9b.rb = rb_w;
  end
  gd_cut #(.W($bits(s9b_t)), .TW(TW), .EN(M[22])) u_c9b (.clk, .rst_n, .iv(v9m), .it(t9m), .id(c9b), .ov(v9b), .ot(t9b), .od(q9b));
  logic [63:0] r_w;
  assign r_w = bkb(q9b.rb);
  always_comb begin
    c9.f = q9b.f; c9.k = q9b.k;
    c9.R = r_w;
  end
  gd_cut #(.W($bits(s9_t)), .TW(TW), .EN(M[23])) u_c9 (.clk, .rst_n, .iv(v9b), .it(t9b), .id(c9), .ov(v9), .ot(t9), .od(q9));

  // phase 10: normalise R; value R * 2^(k-60), leading one at bit 63-rlz. R = tbl(j) * p with tbl(j) in [2^30, 2^31)
  // (table) and p in [2^30, 2^31) (p = IF0 + (p * u >> 30) >= IF0 = 2^30; p < 2^31 above), so R is in [2^60, 2^62):
  // the leading one is bit 61 (rlz = 2) or bit 60 (rlz = 3), for every input. e_msb = k + 3 - rlz.
  always_comb begin
    logic [63:0] R;
    R = q9.R;
    c10.f = q9.f;
    c10.Rn = R[61] ? (R << 2) : (R << 3);
    c10.e_msb = q9.k + 14'(R[61]);
  end
  gd_cut #(.W($bits(s10_t)), .TW(TW), .EN(M[24])) u_c10 (.clk, .rst_n, .iv(v9), .it(t9), .id(c10), .ov(v10), .ot(t10), .od(q10));

  // phase 11: rounding prep (sticky forced on: the exact exp is irrational)
  logic [23:0] r_top; logic r_g, r_st, r_ovf; logic [8-1:0] r_ef;
  gd_rp1 #(.EW(8), .MW(23), .W(64), .XW(14)) u_rp1 (
    .sign(1'b0), .e(q10.e_msb), .m(q10.Rn), .sticky_in(1'b1), .top(r_top), .g(r_g), .st(r_st), .ef(r_ef), .ovf(r_ovf));
  logic [NGA-1:0] r_ao;
  gd_rpao #(.EW(8), .MW(23), .NGA(NGA)) u_rpao (.top(r_top), .ef(r_ef), .ao(r_ao));
  always_comb begin
    c11.f = q10.f;
    c11.top = r_top; c11.g = r_g; c11.st = r_st; c11.ef = r_ef; c11.ovf = r_ovf; c11.ao = r_ao;
  end
  // G1: st is constant 1 (sticky forced on): not registered
  localparam int W11 = $bits(s11_t);
  logic [W11-1:0] c11v;
  logic [W11-(1)-1:0] c11s, q11s;
  assign c11v = c11;
  assign c11s = {c11v[W11-1:NGA+10], c11v[NGA+8:0]};
  gd_cut #(.W(W11-(1)), .TW(TW), .EN(M[25])) u_c11 (.clk, .rst_n, .iv(v10), .it(t10), .id(c11s), .ov(v11), .ot(t11), .od(q11s));
  assign q11 = {q11s[W11-2:NGA+9], 1'b1, q11s[NGA+8:0]};

  // phase 12: round (gd_rp2g), pack, range select
  logic [31:0] rp;
  gd_rp2g #(.EW(8), .MW(23), .NGA(NGA)) u_rp2 (.sign(1'b0), .top(q11.top), .g(q11.g), .st(q11.st), .ef(q11.ef), .ovf(q11.ovf), .ao(q11.ao), .y(rp));
  assign c12 = q11.f.ovr ? 32'h7F800000 : (q11.f.udr ? 32'h00000000 : rp);
  gd_cut #(.W(32), .TW(TW), .EN(M[26])) u_c12 (.clk, .rst_n, .iv(v11), .it(t11), .id(c12), .ov(v12), .ot(t12), .od(q12));
  gd_dly #(.W(32), .TW(TW), .N(XTRA)) u_x (.clk, .rst_n, .iv(v12), .it(t12), .id(q12), .ov(out_vld), .ot(out_tag), .od(y));
endmodule

// ---------------------------------------------------------------------------------------------------------------
// gd_fdiv_p: y = RN(a / b) (gd_fdiv), restoring digit recurrence, one quotient bit per phase:
//   0 unpack / specials / normalise both significands, 1..S+1 quotient bits S..0 (compare, subtract, shift),
//   S+2 quotient normalise + sticky (remainder != 0), S+3 rounding prep, S+4 round + pack + select.
//   S = MW + 3, so 31 phases for F32 (15 for BF16). Same floor quotient and remainder as gd_fdiv's / and %.
// ---------------------------------------------------------------------------------------------------------------
module gd_fdiv_p #(
  parameter int          EW   = 8,
  parameter int          MW   = 23,
  parameter int          LAT  = 10,
  parameter logic [31:0] CUTS = '0,
  parameter int          TW   = 1,
  parameter int          FA   = 0      // 521: 0 = plain adders, 1 = prefix adders (gd_kadd), same function and latency
) (
  input  logic           clk,
  input  logic           rst_n,
  input  logic           in_vld,
  input  logic [TW-1:0]  in_tag,
  input  logic [EW+MW:0] a,
  input  logic [EW+MW:0] b,
  output logic           out_vld,
  output logic [TW-1:0]  out_tag,
  output logic [EW+MW:0] y
);
  import gd_fpp_pkg::*;
  localparam int S    = MW + 3;
  localparam int W    = S + 1;
  localparam int XW   = EW + 4;
  localparam int RW   = MW + 2;             // remainder < 2 * den
  localparam int NPH  = S + 5;
  localparam int BIAS = (1 << (EW-1)) - 1;
  localparam logic [EW+MW:0] QNAN = {1'b0, {EW{1'b1}}, 1'b1, {(MW-1){1'b0}}};
  function automatic logic [127:0] wgt();
    logic [127:0] w;
    w = '0;
    w[3:0] = 4'd3;
    for (int j = 1; j <= S + 1; j++) w[4*j +: 4] = 4'd1;
    w[4*(S+2) +: 4] = 4'd1;  w[4*(S+3) +: 4] = 4'd2;  w[4*(S+4) +: 4] = 4'd2;
    return w;
  endfunction
  localparam logic [31:0] M  = (CUTS != 0) ? CUTS : cutmask(LAT, NPH, wgt());
  localparam int XTRA = LAT - popc(M);
  if (XTRA < 0) begin : g_bad $error("gd_fdiv_p: LAT smaller than popcount(CUTS)"); end

  typedef struct packed { logic spec; logic [EW+MW:0] specv; logic sy; logic signed [XW-1:0] e_q; } fin_t;
  typedef struct packed { fin_t f; logic [MW:0] den; logic [RW-1:0] rem; logic [S:0] q; } it_t;
  typedef struct packed { fin_t f; logic signed [XW-1:0] e_msb; logic [W-1:0] qn; logic st; } nm_t;
  localparam int RG  = 8;                              // round-carry group width (gd_rp2g)
  localparam int NGA = (EW + MW + RG - 1) / RG - 1;    // all-ones flags registered with the gd_rp1 outputs
  typedef struct packed { fin_t f; logic [MW:0] top; logic g, st; logic [EW-1:0] ef; logic ovf; logic [NGA-1:0] ao; } rp_t;

  // phase 0. Its register holds only what is not constant: the quotient starts at 0 and the top remainder bit is 0
  // (the significand is MW+1 bits), so they are not flops (no flop with a constant D input: G1).
  localparam int LZB = $clog2(MW + 1);       // lz is 0..MW: lzb - lza fits LZB+1 bits (two's complement)
  typedef struct packed { fin_t f; logic [MW:0] den; logic [RW-2:0] rem; logic [LZB:0] lzd; } s0_t;
  s0_t c0, q0s;
  it_t q0;
  logic v0;  logic [TW-1:0] t0;
  always_comb begin
    logic sa, sb, nan_a, nan_b, inf_a, inf_b, zero_a, zero_b;
    logic [EW-1:0] ea, eb;
    logic [MW:0] ma, mb;
    logic signed [31:0] lza, lzb;
    sa = a[EW+MW]; ea = a[EW+MW-1:MW];
    sb = b[EW+MW]; eb = b[EW+MW-1:MW];
    c0.f.sy = sa ^ sb;
    ma = {(ea != 0), a[MW-1:0]};
    mb = {(eb != 0), b[MW-1:0]};
    nan_a = (&ea) && (a[MW-1:0] != 0);  inf_a = (&ea) && (a[MW-1:0] == 0);  zero_a = (ea == 0) && (a[MW-1:0] == 0);
    nan_b = (&eb) && (b[MW-1:0] != 0);  inf_b = (&eb) && (b[MW-1:0] == 0);  zero_b = (eb == 0) && (b[MW-1:0] == 0);
    lza = 0; for (int i = 0; i <= MW; i++) if (ma[i]) lza = MW-i;
    lzb = 0; for (int i = 0; i <= MW; i++) if (mb[i]) lzb = MW-i;
    c0.rem = ma << lza;
    c0.den = mb << lzb;
    // e_q = ea' - lza - eb' + lzb, split over cut 0 (timing): ea' - eb' here, + (lzb - lza) after the register.
    // Same sum mod 2^XW, so the same bits.
    c0.f.e_q = XW'(int'((ea == 0) ? 1 : ea)) - XW'(int'((eb == 0) ? 1 : eb));
    c0.lzd = (LZB+1)'(lzb - lza);
    c0.f.spec = nan_a || nan_b || inf_a || inf_b || zero_a || zero_b;
    if (nan_a || nan_b || (zero_a && zero_b) || (inf_a && inf_b)) c0.f.specv = QNAN;
    else if (inf_a || zero_b) c0.f.specv = {sa ^ sb, {EW{1'b1}}, {MW{1'b0}}};
    else                      c0.f.specv = {sa ^ sb, {(EW+MW){1'b0}}};
  end
  gd_cut #(.W($bits(s0_t)), .TW(TW), .EN(M[0])) u_c0 (.clk, .rst_n, .iv(in_vld), .it(in_tag), .id(c0), .ov(v0), .ot(t0), .od(q0s));
  always_comb begin
    q0.f = q0s.f; q0.den = q0s.den; q0.rem = {1'b0, q0s.rem}; q0.q = '0;
    q0.f.e_q = q0s.f.e_q + {{(XW-LZB-1){q0s.lzd[LZB]}}, q0s.lzd};
  end

  // phases 1..S+1: quotient bit S+1-k; the first step compares the significand itself (man < 2 * den)
  for (genvar k = 1; k <= S + 1; k++) begin : g_it
    it_t c, q, p;
    logic vp, vq;  logic [TW-1:0] tp, tq;
    if (k == 1) begin : g_f assign p = q0; assign vp = v0; assign tp = t0; end
    else        begin : g_n assign p = g_it[k-1].q; assign vp = g_it[k-1].vq; assign tp = g_it[k-1].tq; end
    if (FA != 0 && k > 1) begin : g_s1          // 521: r2 - den as r2 + ~den + 1; r2 < 2 * den, so the top bit is r2's top bit & carry out
      logic [RW-1:0] r2;
      logic [MW:0]   df;
      logic          co;
      (* keep *) logic ge;
      assign r2 = {p.rem[RW-2:0], 1'b0};
      gd_kadd #(.W(MW + 1), .CI(1), .PA(0)) u_a (.a(r2[MW:0]), .b(~p.den), .ci(1'b0), .s(df), .co(co), .pa());
      assign ge = r2[RW-1] | co;
      always_comb begin
        c = p;
        c.rem = {r2[RW-1] & co, ge ? df : r2[MW:0]};
        c.q   = {p.q[S-1:0], ge};
      end
    end else begin : g_s0
      always_comb begin
        logic [RW-1:0] r2, rm;
        logic [MW:0]   dn;
        logic [S:0]    qv;
        logic          ge;
        c = p;
        rm = p.rem; dn = p.den; qv = p.q;
        r2 = (k == 1) ? rm : (rm << 1);
        ge = (r2 >= RW'(dn));
        c.rem = ge ? (r2 - RW'(dn)) : r2;
        c.q   = {qv[S-1:0], ge};
      end
    end
    // after step k the quotient has k bits: only those are registered (the upper S+1-k are 0, not flops: G1)
    localparam int HW = $bits(it_t) - (S + 1);     // f, den, rem
    logic [HW+k-1:0] cs, qs;
    assign cs = {c.f, c.den, c.rem, c.q[k-1:0]};
    gd_cut #(.W(HW+k), .TW(TW), .EN(M[k])) u_c (.clk, .rst_n, .iv(vp), .it(tp), .id(cs), .ov(vq), .ot(tq), .od(qs));
    if (k == S + 1) begin : g_w assign q = qs; end
    else            begin : g_z assign q = {qs[HW+k-1:k], {(S+1-k){1'b0}}, qs[k-1:0]}; end
  end

  // phase S+2: normalise the quotient (q in [2^(S-1), 2^(S+1)))
  nm_t cn, qn_;
  logic vn;  logic [TW-1:0] tn;
  always_comb begin
    it_t p;
    logic [S:0] qv;
    p = g_it[S+1].q;
    qv = p.q;
    cn.f = p.f;
    cn.st = (p.rem != 0);
    if (qv[S]) begin cn.qn = qv;                cn.e_msb = p.f.e_q;          end
    else       begin cn.qn = {qv[S-1:0], 1'b0}; cn.e_msb = p.f.e_q - XW'(1); end
  end
  gd_cut #(.W($bits(nm_t)), .TW(TW), .EN(M[S+2])) u_cn (.clk, .rst_n, .iv(g_it[S+1].vq), .it(g_it[S+1].tq), .id(cn), .ov(vn), .ot(tn), .od(qn_));

  // phase S+3: rounding prep
  rp_t cr, qr;
  logic vr;  logic [TW-1:0] tr;
  logic [MW:0] r_top; logic r_g, r_st, r_ovf; logic [EW-1:0] r_ef;
  gd_rp1 #(.EW(EW), .MW(MW), .W(W), .XW(XW)) u_rp1 (
    .sign(qn_.f.sy), .e(qn_.e_msb), .m(qn_.qn), .sticky_in(qn_.st), .top(r_top), .g(r_g), .st(r_st), .ef(r_ef), .ovf(r_ovf));
  logic [NGA-1:0] r_ao;
  gd_rpao #(.EW(EW), .MW(MW), .RG(RG), .NGA(NGA)) u_rpao (.top(r_top), .ef(r_ef), .ao(r_ao));
  always_comb begin
    cr.f = qn_.f;
    cr.top = r_top; cr.g = r_g; cr.st = r_st; cr.ef = r_ef; cr.ovf = r_ovf; cr.ao = r_ao;
  end
  gd_cut #(.W($bits(rp_t)), .TW(TW), .EN(M[S+3])) u_cr (.clk, .rst_n, .iv(vn), .it(tn), .id(cr), .ov(vr), .ot(tr), .od(qr));

  // phase S+4: round, pack, select
  logic [EW+MW:0] rp, cy, qy;
  logic vy;  logic [TW-1:0] ty;
  gd_rp2g #(.EW(EW), .MW(MW), .RG(RG), .NGA(NGA)) u_rp2 (.sign(qr.f.sy), .top(qr.top), .g(qr.g), .st(qr.st), .ef(qr.ef), .ovf(qr.ovf), .ao(qr.ao), .y(rp));
  assign cy = qr.f.spec ? qr.f.specv : rp;
  gd_cut #(.W(EW+MW+1), .TW(TW), .EN(M[S+4])) u_cy (.clk, .rst_n, .iv(vr), .it(tr), .id(cy), .ov(vy), .ot(ty), .od(qy));
  gd_dly #(.W(EW+MW+1), .TW(TW), .N(XTRA)) u_x (.clk, .rst_n, .iv(vy), .it(ty), .id(qy), .ov(out_vld), .ot(out_tag), .od(y));
endmodule

// ---------------------------------------------------------------------------------------------------------------
// gd_fsqrt_p: y = RN(sqrt(a)) (gd_fsqrt), restoring integer square root, one root bit per phase:
//   0 unpack / specials / normalise / even exponent, 1..RB root bits, RB+1 root normalise + sticky,
//   RB+2 rounding prep, RB+3 round + pack + select. RB = 27 for F32 (31 phases), 11 for BF16.
// ---------------------------------------------------------------------------------------------------------------
module gd_fsqrt_p #(
  parameter int          EW   = 8,
  parameter int          MW   = 23,
  parameter int          LAT  = 10,
  parameter logic [31:0] CUTS = '0,
  parameter int          TW   = 1
) (
  input  logic           clk,
  input  logic           rst_n,
  input  logic           in_vld,
  input  logic [TW-1:0]  in_tag,
  input  logic [EW+MW:0] a,
  output logic           out_vld,
  output logic [TW-1:0]  out_tag,
  output logic [EW+MW:0] y
);
  import gd_fpp_pkg::*;
  localparam int BIAS = (1 << (EW-1)) - 1;
  localparam int K2   = MW + 5 + ((MW + 5) % 2);
  localparam int XB   = MW + 2 + K2;
  localparam int RB   = (XB + 1) / 2;
  localparam int XW   = EW + 4;
  localparam int NPH  = RB + 4;
  localparam logic [EW+MW:0] QNAN = {1'b0, {EW{1'b1}}, 1'b1, {(MW-1){1'b0}}};
  function automatic logic [127:0] wgt();
    logic [127:0] w;
    w = '0;
    w[3:0] = 4'd3;
    for (int j = 1; j <= RB; j++) w[4*j +: 4] = 4'd1;
    w[4*(RB+1) +: 4] = 4'd2;  w[4*(RB+2) +: 4] = 4'd2;  w[4*(RB+3) +: 4] = 4'd2;
    return w;
  endfunction
  localparam logic [31:0] M  = (CUTS != 0) ? CUTS : cutmask(LAT, NPH, wgt());
  localparam int XTRA = LAT - popc(M);
  if (XTRA < 0) begin : g_bad $error("gd_fsqrt_p: LAT smaller than popcount(CUTS)"); end

  typedef struct packed { logic spec; logic [EW+MW:0] specv; logic signed [XW-1:0] eo; } fin_t;
  localparam int QW   = RB + 3;               // remainder width: rem <= 2 * root < 2^(RB+1), shifted by 2
  typedef struct packed { fin_t f; logic [XB+1:0] x; logic [QW-1:0] rem; logic [RB-1:0] r; } it_t;
  typedef struct packed { fin_t f; logic signed [XW-1:0] e_msb; logic [RB-1:0] rn; logic st; } nm_t;
  localparam int RG  = 8;                              // round-carry group width (gd_rp2g)
  localparam int NGA = (EW + MW + RG - 1) / RG - 1;    // all-ones flags registered with the gd_rp1 outputs
  typedef struct packed { fin_t f; logic [MW:0] top; logic g, st; logic [EW-1:0] ef; logic ovf; logic [NGA-1:0] ao; } rp_t;

  it_t c0, q0;
  logic v0;  logic [TW-1:0] t0;
  always_comb begin
    logic sa, nan_a, inf_a, zero_a;
    logic [EW-1:0] ea;
    logic [MW:0] ma, man;
    logic signed [31:0] lz, eu, eo;
    sa = a[EW+MW]; ea = a[EW+MW-1:MW];
    ma = {(ea != 0), a[MW-1:0]};
    nan_a  = (&ea) && (a[MW-1:0] != 0);
    inf_a  = (&ea) && (a[MW-1:0] == 0);
    zero_a = (ea == 0) && (a[MW-1:0] == 0);
    lz = 0; for (int i = 0; i <= MW; i++) if (ma[i]) lz = MW-i;
    man = ma << lz;
    eu  = int'((ea == 0) ? 1 : ea) - BIAS - lz - MW;
    if (eu % 2 != 0) begin c0.x = (XB+2)'(man) << (K2 + 1); eo = (eu - 1 - K2) / 2; end
    else             begin c0.x = (XB+2)'(man) << K2;       eo = (eu - K2) / 2;     end
    c0.f.eo = XW'(eo);
    c0.rem = '0;
    c0.r   = '0;
    c0.f.spec  = nan_a || (sa && !zero_a) || zero_a || inf_a;
    c0.f.specv = (nan_a || (sa && !zero_a)) ? QNAN : a;
  end
  // G1: rem and r start at 0: phase 0 registers only f and x
  localparam int W0 = $bits(it_t);
  logic [W0-1:0] c0v;
  logic [W0-(QW+RB)-1:0] c0s, q0s;
  assign c0v = c0;
  assign c0s = c0v[W0-1:QW+RB];
  gd_cut #(.W(W0-(QW+RB)), .TW(TW), .EN(M[0])) u_c0 (.clk, .rst_n, .iv(in_vld), .it(in_tag), .id(c0s), .ov(v0), .ot(t0), .od(q0s));
  assign q0 = {q0s, {(QW+RB){1'b0}}};

  // phases 1..RB: root bit i = RB - k
  for (genvar k = 1; k <= RB; k++) begin : g_it
    localparam int I = RB - k;
    it_t c, q, p;
    logic vp, vq;  logic [TW-1:0] tp, tq;
    if (k == 1) begin : g_f assign p = q0; assign vp = v0; assign tp = t0; end
    else        begin : g_n assign p = g_it[k-1].q; assign vp = g_it[k-1].vq; assign tp = g_it[k-1].tq; end
    always_comb begin
      logic [XB+1:0] x;
      logic [QW-1:0] rem, trial;
      logic [RB-1:0] r;
      c = p;
      x = p.x; r = p.r; rem = p.rem;
      rem   = (rem << 2) | QW'((x >> (2*I)) & 2'b11);
      trial = QW'({r, 2'b01});
      if (rem >= trial) begin rem = rem - trial; r = (r << 1) | RB'(1); end
      else              r = r << 1;
      c.rem = rem;
      c.r   = r;
    end
    gd_cut #(.W($bits(it_t)), .TW(TW), .EN(M[k])) u_c (.clk, .rst_n, .iv(vp), .it(tp), .id(c), .ov(vq), .ot(tq), .od(q));
  end

  nm_t cn, qn_;
  logic vn;  logic [TW-1:0] tn;
  always_comb begin
    it_t p;
    logic [RB-1:0] r;
    logic signed [31:0] rlz;
    p = g_it[RB].q;
    r = p.r;
    cn.f = p.f;
    cn.st = (p.rem != 0);
    rlz = 0; for (int i = 0; i <= RB-1; i++) if (r[i]) rlz = RB-1-i;
    cn.rn    = r << rlz;
    cn.e_msb = p.f.eo + XW'(RB - 1 - rlz);
  end
  gd_cut #(.W($bits(nm_t)), .TW(TW), .EN(M[RB+1])) u_cn (.clk, .rst_n, .iv(g_it[RB].vq), .it(g_it[RB].tq), .id(cn), .ov(vn), .ot(tn), .od(qn_));

  rp_t cr, qr;
  logic vr;  logic [TW-1:0] tr;
  logic [MW:0] r_top; logic r_g, r_st, r_ovf; logic [EW-1:0] r_ef;
  gd_rp1 #(.EW(EW), .MW(MW), .W(RB), .XW(XW)) u_rp1 (
    .sign(1'b0), .e(qn_.e_msb), .m(qn_.rn), .sticky_in(qn_.st), .top(r_top), .g(r_g), .st(r_st), .ef(r_ef), .ovf(r_ovf));
  logic [NGA-1:0] r_ao;
  gd_rpao #(.EW(EW), .MW(MW), .RG(RG), .NGA(NGA)) u_rpao (.top(r_top), .ef(r_ef), .ao(r_ao));
  always_comb begin
    cr.f = qn_.f;
    cr.top = r_top; cr.g = r_g; cr.st = r_st; cr.ef = r_ef; cr.ovf = r_ovf; cr.ao = r_ao;
  end
  gd_cut #(.W($bits(rp_t)), .TW(TW), .EN(M[RB+2])) u_cr (.clk, .rst_n, .iv(vn), .it(tn), .id(cr), .ov(vr), .ot(tr), .od(qr));

  logic [EW+MW:0] rp, cy, qy;
  logic vy;  logic [TW-1:0] ty;
  gd_rp2g #(.EW(EW), .MW(MW), .RG(RG), .NGA(NGA)) u_rp2 (.sign(1'b0), .top(qr.top), .g(qr.g), .st(qr.st), .ef(qr.ef), .ovf(qr.ovf), .ao(qr.ao), .y(rp));
  assign cy = qr.f.spec ? qr.f.specv : rp;
  gd_cut #(.W(EW+MW+1), .TW(TW), .EN(M[RB+3])) u_cy (.clk, .rst_n, .iv(vr), .it(tr), .id(cy), .ov(vy), .ot(ty), .od(qy));
  gd_dly #(.W(EW+MW+1), .TW(TW), .N(XTRA)) u_x (.clk, .rst_n, .iv(vy), .it(ty), .id(qy), .ov(out_vld), .ot(out_tag), .od(y));
endmodule

// ---------------------------------------------------------------------------------------------------------------
// gd_i2f_p: signed IW-bit integer -> F32 (gd_i2f), 4 phases: 0 magnitude + leading-zero count, 1 shift,
//   2 rounding prep, 3 round + pack (+0 for 0).
// ---------------------------------------------------------------------------------------------------------------
module gd_i2f_p #(
  parameter int          IW   = 32,
  parameter int          LAT  = 2,
  parameter logic [31:0] CUTS = '0,
  parameter int          TW   = 1
) (
  input  logic                 clk,
  input  logic                 rst_n,
  input  logic                 in_vld,
  input  logic [TW-1:0]        in_tag,
  input  logic signed [IW-1:0] a,
  output logic                 out_vld,
  output logic [TW-1:0]        out_tag,
  output logic [31:0]          y
);
  import gd_fpp_pkg::*;
  localparam int NPH = 4;
  localparam logic [127:0] WGT = {112'b0, 4'd2, 4'd2, 4'd2, 4'd3};
  localparam logic [31:0] M  = (CUTS != 0) ? CUTS : cutmask(LAT, NPH, WGT);
  localparam int XTRA = LAT - popc(M);
  localparam int W = (IW > 26) ? IW : 26;
  if (XTRA < 0) begin : g_bad $error("gd_i2f_p: LAT smaller than popcount(CUTS)"); end

  typedef struct packed { logic sg, zero; logic [IW-1:0] mag; logic [7:0] lz; } s0_t;
  typedef struct packed { logic sg, zero; logic signed [11:0] e_msb; logic [W-1:0] mn; } s1_t;
  localparam int RG  = 8;                              // round-carry group width (gd_rp2g)
  localparam int NGA = (8 + 23 + RG - 1) / RG - 1;     // all-ones flags registered in phase 2
  typedef struct packed { logic sg, zero; logic [23:0] top; logic g, st; logic [7:0] ef; logic ovf; logic [NGA-1:0] ao; } s2_t;

  s0_t c0, q0;  s1_t c1, q1;  s2_t c2, q2;
  logic [31:0] c3, q3;
  logic v0, v1, v2, v3;
  logic [TW-1:0] t0, t1, t2, t3;

  always_comb begin
    logic [IW-1:0] mag;
    logic signed [31:0] lz;
    mag = a[IW-1] ? IW'(-a) : IW'(a);
    lz = 0; for (int i = 0; i <= IW-1; i++) if (mag[i]) lz = IW-1-i;
    c0.sg = a[IW-1];  c0.zero = (a == 0);  c0.mag = mag;  c0.lz = 8'(lz);
  end
  gd_cut #(.W($bits(s0_t)), .TW(TW), .EN(M[0])) u_c0 (.clk, .rst_n, .iv(in_vld), .it(in_tag), .id(c0), .ov(v0), .ot(t0), .od(q0));

  always_comb begin
    c1.sg = q0.sg;  c1.zero = q0.zero;
    c1.mn = W'(q0.mag) << (W - IW + int'(q0.lz));
    c1.e_msb = 12'(IW - 1 - int'(q0.lz));
  end
  gd_cut #(.W($bits(s1_t)), .TW(TW), .EN(M[1])) u_c1 (.clk, .rst_n, .iv(v0), .it(t0), .id(c1), .ov(v1), .ot(t1), .od(q1));

  logic [23:0] r_top; logic r_g, r_st, r_ovf; logic [7:0] r_ef;
  gd_rp1 #(.EW(8), .MW(23), .W(W), .XW(12)) u_rp1 (
    .sign(q1.sg), .e(q1.e_msb), .m(q1.mn), .sticky_in(1'b0), .top(r_top), .g(r_g), .st(r_st), .ef(r_ef), .ovf(r_ovf));
  logic [NGA-1:0] r_ao;
  gd_rpao #(.EW(8), .MW(23), .RG(RG), .NGA(NGA)) u_rpao (.top(r_top), .ef(r_ef), .ao(r_ao));
  always_comb begin
    c2.sg = q1.sg;  c2.zero = q1.zero;
    c2.top = r_top; c2.g = r_g; c2.st = r_st; c2.ef = r_ef; c2.ovf = r_ovf; c2.ao = r_ao;
  end
  gd_cut #(.W($bits(s2_t)), .TW(TW), .EN(M[2])) u_c2 (.clk, .rst_n, .iv(v1), .it(t1), .id(c2), .ov(v2), .ot(t2), .od(q2));

  logic [31:0] rp;
  gd_rp2g #(.EW(8), .MW(23), .RG(RG), .NGA(NGA)) u_rp2 (.sign(q2.sg), .top(q2.top), .g(q2.g), .st(q2.st), .ef(q2.ef), .ovf(q2.ovf), .ao(q2.ao), .y(rp));
  assign c3 = q2.zero ? 32'h0 : rp;
  gd_cut #(.W(32), .TW(TW), .EN(M[3])) u_c3 (.clk, .rst_n, .iv(v2), .it(t2), .id(c3), .ov(v3), .ot(t3), .od(q3));
  gd_dly #(.W(32), .TW(TW), .N(XTRA)) u_x (.clk, .rst_n, .iv(v3), .it(t3), .id(q3), .ov(out_vld), .ot(out_tag), .od(y));
endmodule

// ---------------------------------------------------------------------------------------------------------------
// Data-only unit variants (lt-attn-kc3, 10 Dec 2026; D232.4 / D321 R2 / D502 ruling 2). For callers that carry valid
// and tag in their own side band and never read the unit's out_vld / out_tag (gd_dot32, gd_hattn_ks g_pp): the
// unit's in_vld / in_tag / rst_n pins are designed out of the port list, so no constant drives a unit (box) pin.
// Same unit inside, same y on every cycle (y never depends on rst_n / in_vld / in_tag: data flops capture every
// cycle, only the valid is reset; proven by equivalence with those pins free). The valid / tag stages have no load
// here and synthesis removes them, so the unit netlist holds the data path only. Same LAT, CUTS.
// ---------------------------------------------------------------------------------------------------------------
module gd_faddd_p #(
  parameter int          EW   = 8,
  parameter int          MW   = 23,
  parameter int          LAT  = 6,
  parameter logic [31:0] CUTS = '0
) (
  input  logic           clk,
  input  logic [EW+MW:0] a,
  input  logic [EW+MW:0] b,
  output logic [EW+MW:0] y
);
  gd_fadd_p #(.EW(EW), .MW(MW), .LAT(LAT), .CUTS(CUTS), .TW(1)) u (.clk, .rst_n(1'b1), .in_vld(1'b0), .in_tag(1'b0),
    .a, .b, .out_vld(), .out_tag(), .y);
endmodule

module gd_fmuld_p #(
  parameter int          EW   = 8,
  parameter int          MW   = 23,
  parameter int          LAT  = 7,
  parameter logic [31:0] CUTS = '0
) (
  input  logic           clk,
  input  logic [EW+MW:0] a,
  input  logic [EW+MW:0] b,
  output logic [EW+MW:0] y
);
  gd_fmul_p #(.EW(EW), .MW(MW), .LAT(LAT), .CUTS(CUTS), .TW(1)) u (.clk, .rst_n(1'b1), .in_vld(1'b0), .in_tag(1'b0),
    .a, .b, .out_vld(), .out_tag(), .y);
endmodule

module gd_fmulxd_p #(
  parameter int          EW   = 8,
  parameter int          MA   = 7,
  parameter int          MB   = 7,
  parameter int          MO   = 23,
  parameter int          LAT  = 3,
  parameter logic [31:0] CUTS = '0
) (
  input  logic           clk,
  input  logic [EW+MA:0] a,
  input  logic [EW+MB:0] b,
  output logic [EW+MO:0] y
);
  gd_fmulx_p #(.EW(EW), .MA(MA), .MB(MB), .MO(MO), .LAT(LAT), .CUTS(CUTS), .TW(1)) u (.clk, .rst_n(1'b1),
    .in_vld(1'b0), .in_tag(1'b0), .a, .b, .out_vld(), .out_tag(), .y);
endmodule

// ---------------------------------------------------------------------------------------------------------------
// gd_kadd (521, 24 Dec 2026): s = a + b + carry-in as a prefix adder whose shape stays through abc: 4-bit groups; group
// generate / propagate, the prefix nodes (Sklansky) and, in the middle groups, the local sum and low-propagate bits are
// kept nets. Same function as the `+` it replaces; only its gate depth is fixed. No register.
//   CI  carry-in: 0 = none, 1 = constant 1, 2 = port ci
//   LO  bits below LO: b is constant 0 there and there is no carry-in (needs CI = 0), so s = a and the groups start at LO
//   SU  sum bits that are read: they get the kept form; the others are a plain `+` that is swept when nobody reads it
//   GP  1 = carry out co is read;  PA 1 = all-ones flag pa is read (needs CI = 0)
// Which nodes exist follows from what is read (needf), so there is no kept net without a reader.
// ---------------------------------------------------------------------------------------------------------------
module gd_kadd #(
  parameter int          W  = 16,
  parameter int          CI = 0,
  parameter int          LO = 0,
  parameter logic [63:0] SU = '1,
  parameter int          GP = 1,
  parameter int          PA = 1
) (
  input  logic [W-1:0] a,
  input  logic [W-1:0] b,
  input  logic         ci,
  output logic [W-1:0] s,
  output logic         co,
  output logic         pa
);
  localparam int NG = (W - LO + 3) / 4;                  // groups
  localparam int LV = (NG > 1) ? $clog2(NG) : 0;         // prefix levels
  if ((LO != 0 || PA != 0) && CI != 0) begin : g_bad $error("gd_kadd: LO and PA need CI = 0"); end
  if ((LV + 1) * NG > 64) begin : g_bad2 $error("gd_kadd: too many groups"); end

  // node (l, i) = generate / propagate of groups [(i >> l) << l .. i]; {propagate read, generate read}, index l*NG + i
  function automatic logic [127:0] needf();
    logic [63:0] g, p;
    int j;
    g = '0;  p = '0;
    for (int i = 0; i < NG; i++) begin
      if (i == NG - 1) g[LV*NG + i] = (GP != 0);
      else for (int k = 0; k < 4; k++) if (LO + 4*i + 4 + k < W) if (SU[LO + 4*i + 4 + k]) g[LV*NG + i] = 1'b1;
      if (PA != 0) p[i] = 1'b1;
    end
    for (int l = LV; l >= 1; l--)
      for (int i = 0; i < NG; i++)
        if (((i >> (l-1)) & 1) != 0) begin
          j = ((i >> (l-1)) << (l-1)) - 1;
          if (g[l*NG + i]) begin g[(l-1)*NG + i] = 1'b1; p[(l-1)*NG + i] = 1'b1; g[(l-1)*NG + j] = 1'b1; end
          if (p[l*NG + i]) begin p[(l-1)*NG + i] = 1'b1; p[(l-1)*NG + j] = 1'b1; end
        end else begin
          if (g[l*NG + i]) g[(l-1)*NG + i] = 1'b1;
          if (p[l*NG + i]) p[(l-1)*NG + i] = 1'b1;
        end
    return {p, g};
  endfunction
  localparam logic [127:0] ND = needf();
  // the level at which node (l, i) is really made (a node without a partner is the one below it)
  function automatic int srcf(input int l, input int i);
    int r;
    r = 0;
    for (int m = 1; m <= l; m++) if (((i >> (m-1)) & 1) != 0) r = m;
    return r;
  endfunction
  // group generate with carry-in c, from the bit generates g and bit propagates o (OR or XOR form)
  function automatic logic ggf(input logic [3:0] g, input logic [3:0] o, input logic c);
    ggf = g[3] | (o[3] & g[2]) | (o[3] & o[2] & g[1]) | (o[3] & o[2] & o[1] & g[0]) | (o[3] & o[2] & o[1] & o[0] & c);
  endfunction

  logic c0;
  if (CI == 2) begin : g_cp assign c0 = ci; end
  else         begin : g_cc assign c0 = (CI == 1); end

  // level 0: the groups. A short last group is filled up with propagate = 1, generate = 0.
  for (genvar i = 0; i < NG; i++) begin : g_p
    localparam int LB = LO + 4*i;
    localparam int N = (W - LB < 4) ? (W - LB) : 4;
    logic [3:0] ga, oa, xa;
    if (N == 4) begin : g_f
      assign ga = a[LB +: N] & b[LB +: N];
      assign oa = a[LB +: N] | b[LB +: N];
      assign xa = a[LB +: N] ^ b[LB +: N];
    end else begin : g_s
      assign ga = {{(4-N){1'b0}}, a[LB +: N] & b[LB +: N]};
      assign oa = {{(4-N){1'b1}}, a[LB +: N] | b[LB +: N]};
      assign xa = {{(4-N){1'b1}}, a[LB +: N] ^ b[LB +: N]};
    end
  end
  for (genvar x = 0; x < (LV + 1) * NG; x++) begin : g_n
    localparam int L = x / NG;
    localparam int I = x % NG;
    if (L == 0) begin : g_0
      if (ND[x]) begin : g_g
        (* keep *) logic gk;
        assign gk = ggf(g_p[I].ga, g_p[I].oa, (I == 0) & c0);
      end
      if (ND[64 + x]) begin : g_q
        (* keep *) logic pk;
        assign pk = (PA != 0) ? (&g_p[I].xa) : (&g_p[I].oa);
      end
    end else if ((((I >> (L-1)) & 1) != 0) && (ND[x] || ND[64 + x])) begin : g_1
      localparam int J  = ((I >> (L-1)) << (L-1)) - 1;
      localparam int XI = srcf(L-1, I) * NG + I;
      localparam int XJ = srcf(L-1, J) * NG + J;
      logic pu;
      if (XI < NG) begin : g_a assign pu = g_n[XI].g_0.g_q.pk; end
      else         begin : g_b assign pu = g_n[XI].g_1.g_q.pk; end
      if (ND[x]) begin : g_g
        (* keep *) logic gk;
        logic gi, gj;
        if (XI < NG) begin : g_a assign gi = g_n[XI].g_0.g_g.gk; end
        else         begin : g_b assign gi = g_n[XI].g_1.g_g.gk; end
        if (XJ < NG) begin : g_c assign gj = g_n[XJ].g_0.g_g.gk; end
        else         begin : g_d assign gj = g_n[XJ].g_1.g_g.gk; end
        assign gk = gi | (pu & gj);
      end
      if (ND[64 + x]) begin : g_q
        (* keep *) logic pk;
        logic pj;
        if (XJ < NG) begin : g_a assign pj = g_n[XJ].g_0.g_q.pk; end
        else         begin : g_b assign pj = g_n[XJ].g_1.g_q.pk; end
        assign pk = pu & pj;
      end
    end
  end

  // sums: group 0 with its carry-in; every other group = local sum ^ (lower bits of the group all propagate & carry in)
  localparam logic [W-1:0] SL = SU[W-1:0];
  logic [W-1:0] sb;
  if (&(SL | W'((64'd1 << LO) - 64'd1))) begin : g_sn assign sb = '0; end
  else                                   begin : g_sp assign sb = a + b + W'(c0); end
  if (LO > 0) begin : g_lo assign s[LO-1:0] = a[LO-1:0]; end
  for (genvar i = 0; i < NG; i++) begin : g_s
    localparam int LB = LO + 4*i;
    localparam int N = (W - LB < 4) ? (W - LB) : 4;
    for (genvar k = 0; k < N; k++) begin : g_k
      // carry into bit k of the group for a group carry-in of 0, and the AND of the propagates below bit k
      logic l0, lp;
      if (k == 0)      begin : g_0 assign l0 = 1'b0;  assign lp = 1'b1; end
      else if (k == 1) begin : g_1 assign l0 = g_p[i].ga[0];  assign lp = g_p[i].oa[0]; end
      else if (k == 2) begin : g_2 assign l0 = g_p[i].ga[1] | (g_p[i].oa[1] & g_p[i].ga[0]);  assign lp = &g_p[i].oa[1:0]; end
      else             begin : g_3 assign l0 = g_p[i].ga[2] | (g_p[i].oa[2] & g_p[i].ga[1]) | (g_p[i].oa[2] & g_p[i].oa[1] & g_p[i].ga[0]);
                                   assign lp = &g_p[i].oa[2:0]; end
      if (!SU[LB + k]) begin : g_u assign s[LB + k] = sb[LB + k]; end
      else if (i == 0) begin : g_z assign s[LB + k] = g_p[i].xa[k] ^ (l0 | (lp & c0)); end
      else begin : g_m
        localparam int XC = srcf(LV, i-1) * NG + (i-1);
        logic cg;
        if (XC < NG) begin : g_a assign cg = g_n[XC].g_0.g_g.gk; end
        else         begin : g_b assign cg = g_n[XC].g_1.g_g.gk; end
        if (i < NG - 1) begin : g_y
          // s = local sum for carry 0 ^ (carry in & the bits below all propagate and none generates)
          (* keep *) logic tk;
          assign tk = g_p[i].xa[k] ^ l0;
          if (k == 0) begin : g_e assign s[LB + k] = tk ^ cg; end
          else begin : g_h
            (* keep *) logic lk;
            if (k == 1)      begin : g_a assign lk = g_p[i].xa[0]; end
            else if (k == 2) begin : g_b assign lk = &g_p[i].xa[1:0]; end
            else             begin : g_c assign lk = &g_p[i].xa[2:0]; end
            assign s[LB + k] = tk ^ (lk & cg);
          end
        end else begin : g_x
          assign s[LB + k] = g_p[i].xa[k] ^ (l0 | (lp & cg));
        end
      end
    end
  end

  // carry out, all-ones flag (block sum all ones <=> every bit propagates and none generates)
  if (GP != 0) begin : g_co
    localparam int XC = srcf(LV, NG-1) * NG + (NG-1);
    if (XC < NG) begin : g_a assign co = g_n[XC].g_0.g_g.gk; end
    else         begin : g_b assign co = g_n[XC].g_1.g_g.gk; end
  end else begin : g_cn assign co = 1'b0; end
  if (PA != 0) begin : g_pa
    logic [NG-1:0] pg;
    for (genvar i = 0; i < NG; i++) begin : g_i assign pg[i] = g_n[i].g_0.g_q.pk; end
    if (LO > 0) begin : g_l assign pa = (&pg) & (&a[LO-1:0]); end
    else        begin : g_n0 assign pa = &pg; end
  end else begin : g_pn assign pa = 1'b0; end
endmodule

// gd_kbka (521): the block adder's phase 1 (bka of gd_iexp_p: four independent 16-bit block sums) with gd_kadd. LO: low bits of b
// that are constant 0 (below 16); SU: sum bits that are read, by whole blocks, because phase 2 adds a carry to a whole block; W3:
// width of block 3 (nothing above 48 + W3 is read). x = {g[3:0], p[3:0], s[63:0]} as bka gives it, with 0 where phase 2 reads
// nothing: the all-ones flag of block 0 (its carry-in is 0) and both flags of block 3.
module gd_kbka #(
  parameter int          LO = 0,
  parameter logic [63:0] SU = '1,
  parameter int          W3 = 16
) (
  input  logic [63:0] a,
  input  logic [63:0] b,
  output logic [71:0] x
);
  logic [63:0]   s;
  logic [3:0]    g, p;
  logic [W3-1:0] s3;
  assign x = {g, p, s};
  for (genvar k = 0; k < 3; k++) begin : g_b
    gd_kadd #(.W(16), .CI(0), .LO((k == 0) ? LO : 0), .SU({48'b0, SU[16*k +: 16]}), .GP(1), .PA((k == 0) ? 0 : 1)) u_a (
      .a(a[16*k +: 16]), .b(b[16*k +: 16]), .ci(1'b0), .s(s[16*k +: 16]), .co(g[k]), .pa(p[k]));
  end
  gd_kadd #(.W(W3), .CI(0), .LO(0), .SU({48'b0, SU[63:48]}), .GP(0), .PA(0)) u_a3 (
    .a(a[48 +: W3]), .b(b[48 +: W3]), .ci(1'b0), .s(s3), .co(g[3]), .pa(p[3]));
  assign s[63:48] = 16'(s3);
endmodule
