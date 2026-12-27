// lt_abus (owner 259 from 160's 25c61777, 21 Dec 2026): activation broadcast from the hub to the 4,896 lane engines, and the result bus back.
// Form S of D713 (each side of a strip carries its own 16 words), LEG = 10 legs with a middle flop on the falling edge (241, D1392), half-word arms (W2, D1193) into owner 172's lane register
// gl_lane_areg_h, and one lockup latch per activation bit at the engine pins (D725 cure L).
//   A beat at lt_abus_tx's inputs in cycle c is in the tap register of the late group in c + LB (LB = LEG + 11 = 21); the engine pin flop captures it at the
//   end of cycle c + LB + 2 (hold 0) or c + LB + 3 (hold 1). The latches add no cycle.
//   Two capture groups (D1391): the early group (strip 1, and 40 columns beside the hub gap in each half of strips 0 and 2) gets everything ED = 8 cycles sooner.
//   Strips 0 / 2: segments 0 and 1 have 8 pads less. Strip 1: 8 legs less (LEG - 8 = 2; one of them may stand as a pad at the corner).
//   No back pressure. One lane may not get beats in two cycles in a row (owner 172's feeder keeps that). Reset clears strobes only; hold it >= LB + 5 clocks.
//   Bank B (routed down, 29 words) goes as two half beats, so an input B beat must be followed by a cycle without a beat.
// Place of lane p (strip-major): strip = p / 1632, column = (p % 1632) / 4 (strip 1 runs east to west), side = p[1], row = p[0].
// Mutants (bench only): ABUS_MUT_*.
// package lt_abus_pkg: lt_abus_pkg.sv (321)

// one bus register: strobes on the root clock; low halves, index and hold on one soft gate (latch + AND2) that opens on a beat, high halves on a second one that
// opens a cycle later: a beat's high halves run one cycle behind its strobes and low halves from the root on.
// Used in the taps. MASK = 1 only behind bare flops (rule G1: AND between an ungated flop and a gated one): a tap without pads.
module lt_abus_reg import lt_abus_pkg::*; #(parameter bit MASK = 1'b0) (
  input  logic clk, input logic rst_n, input logic [SW-1:0] d, output logic [SW-1:0] q);
  logic [STW-1:0] s;
  wire any = |d[SW-1 -: STW];
  always_ff @(posedge clk) s <= d[SW-1 -: STW] & {STW{rst_n}};
  logic ck, ch; logic [4:0] c; logic [15:0][15:0] lo, hi;
  wire anh = |s;
  gl_icg u_g (.clk, .en(any), .gclk(ck));
  gl_icg u_h (.clk, .en(anh), .gclk(ch));
  always_ff @(posedge ck) c <= d[DW +: 5] & {5{any | ~MASK}};
  for (genvar i = 0; i < 16; i++) begin : g_w
    always_ff @(posedge ck) lo[i] <= d[32*i +: 16] & {16{any | ~MASK}};
    always_ff @(posedge ch) hi[i] <= d[32*i + 16 +: 16] & {16{anh | ~MASK}};
    assign q[32*i +: 32] = {hi[i], lo[i]};
  end
  assign q[SW-1:DW] = {s, c};
endmodule

// one stage of the bus between root and pads (vertical leg, corner, hop along the strip): bare flops, no gate, no mask, no reset (a gate or mask costs 45 ps the
// wire does not have, 230 / 241 / 264). Data mean something only with a strobe; the first gated register behind (pads or tap) masks. Strobes are flushed by a
// reset of LB + 5 clocks with the sender's strobes at 0. MID: one more flop a wire on the falling edge (DFFLQNx1 on the plain clock, 54 % of the length), strobes too.
// It costs no cycle.
module lt_abus_leg import lt_abus_pkg::*; #(parameter bit MID = 1'b1) (input logic clk, input logic [SW-1:0] d, output logic [SW-1:0] q);
  logic [SW-1:0] m;
  if (MID) begin : g_m
`ifdef ABUS_MUT_MID
    always_ff @(posedge clk) m <= d;                                     // planted: the middle flop on the same edge costs a cycle
`else
    always_ff @(negedge clk) m <= d;
`endif
  end else begin : g_n
    assign m = d;
  end
  always_ff @(posedge clk) q <= m;
endmodule

// N pad registers in a row, at one place in the strip centre. Each stage stores the inverse of the one before: the kit flop inverts (DFFLQN), so there is no inverter
// between two stages, only behind the last one. The first stage masks (rule G1: the trunk in front is ungated).
module lt_abus_pads import lt_abus_pkg::*; #(parameter int N = 1) (
  input  logic clk, input logic rst_n, input logic [SW-1:0] d, output logic [SW-1:0] q);
  if (N == 0) begin : g_0
    assign q = d;
  end else begin : g_n
    wire [N:0][STW-1:0] s; logic [N-1:0][4:0] c; logic [N-1:0][15:0][15:0] lo, hi;
    assign s[0] = d[SW-1 -: STW];
    for (genvar k = 0; k < N; k++) begin : g_k
      logic ck, ch; logic [STW-1:0] sr;                                  // 326: one flop word a stage, assigned to the vector: Icarus takes no vector driven by flops and assigns
      gl_icg u_g (.clk, .en(|s[k]), .gclk(ck));
      gl_icg u_h (.clk, .en(|s[k+1]), .gclk(ch));
      always_ff @(posedge clk) sr <= s[k] & {STW{rst_n}};
      assign s[k+1] = sr;
      always_ff @(posedge ck) c[k] <= k == 0 ? d[DW +: 5] & {5{|s[k]}} : ~c[k == 0 ? 0 : k-1];
      for (genvar i = 0; i < 16; i++) begin : g_w
        always_ff @(posedge ck) lo[k][i] <= k == 0 ? d[32*i +: 16] & {16{|s[k]}} : ~lo[k == 0 ? 0 : k-1][i];
        always_ff @(posedge ch) hi[k][i] <= k == 0 ? d[32*i + 16 +: 16] & {16{|s[k+1]}} : ~hi[k == 0 ? 0 : k-1][i];
      end
    end
    localparam bit INV = (N % 2) == 0;
    assign q[SW-1:DW] = {s[N], c[N-1] ^ {5{INV}}};
    for (genvar i = 0; i < 16; i++) begin : g_o assign q[32*i +: 32] = {hi[N-1][i], lo[N-1][i]} ^ {32{INV}}; end
  end
endmodule

// hub end: one 32-word beat (strobes C1 C0 B A2 A1 A0) -> two sides of 16 words. No register for A / C; B keeps words 16..28 one cycle.
// The word mux is AND-OR, so the bare legs carry zeros while there is no beat; the high halves leave one cycle later (256 flops a side).
module lt_abus_tx import lt_abus_pkg::*; (
  input  logic clk, input logic rst_n,
  input  logic [5:0] st, input logic [3:0] idx, input logic hold, input logic [1023:0] data,
  output logic [NSIDE-1:0][SW-1:0] o, output logic err);              // first leg: this mux stands in front of it (264: 80 ps -> 1.13 mm, limit about 150 ps)
  logic pend; logic [3:0] ix; logic [415:0] hi; logic ck;
  wire b = st[3];
  gl_icg u_g (.clk, .en(b), .gclk(ck));
  always_ff @(posedge ck) begin hi <= data[928-1 -: 416] & {416{b}}; ix <= idx & {4{b}}; end
  always_ff @(posedge clk) begin
    pend <= rst_n & b;
    if (!rst_n) err <= 1'b0; else if ((pend && |st) || |(st & (st - 6'd1)) || (b && hold)) err <= 1'b1;
  end
  for (genvar s = 0; s < NSIDE; s++) begin : g_s
    logic [DW-1:0] w; logic [15:0][15:0] h1;
`ifdef ABUS_MUT_QUIET
    wire ac = ~b & ~pend;                                                // planted: the data go out without a beat
`else
    wire ac = (|st[2:0] | |st[5:4]) & ~pend;
`endif
    for (genvar i = 0; i < 16; i++) begin : g_w
      localparam int J = 4 * (i / 2) + 2 * s + i % 2;
      wire [31:0] w1;
      if (i < 13) assign w1 = hi[32*i +: 32]; else assign w1 = 32'b0;
      wire [31:0] x = (w1 & {32{pend}}) | (data[32*i +: 32] & {32{b & ~pend}}) | (data[32*J +: 32] & {32{ac}});
      always_ff @(posedge clk) h1[i] <= x[31:16];
`ifdef ABUS_MUT_STAG
      assign w[32*i +: 32] = x;                                          // planted: the high halves leave with the low halves
`else
      assign w[32*i +: 32] = {h1[i], x[15:0]};
`endif
    end
`ifdef ABUS_MUT_BHOLD
    wire h = hold;
`else
    wire h = hold | (b & ~pend);
`endif
    assign o[s] = {st[5:4] & {2{~pend}}, pend, b & ~pend, st[2:0] & {3{~pend}}, h & ~pend & |st, (ix & {4{pend}}) | (idx & {4{(|st) & ~pend}}), w};
  end
endmodule

// 37 lockup latches at the engine's activation pins, open while clk is low (cure L)
module lt_abus_lock #(parameter int LK = 1) (
  input  logic clk, input logic ald, input logic [3:0] apr, input logic [31:0] a,
  output logic q_ald, output logic [3:0] q_apr, output logic [31:0] q_a);
  if (LK != 0) begin : g_l                                               // gm2_lul: DLLx2 on the root clock (the kit's lockup form, D327)
    gm2_lul #(.W(37)) u_l (.clk, .d({ald, apr, a}), .q({q_ald, q_apr, q_a}));
  end else begin : g_n
    assign {q_ald, q_apr, q_a} = {ald, apr, a};
  end
endmodule

// one lane at the engine: 22 arm wires -> owner 172's half-word lane register -> lockup latches. Two forms only (HOLD), 4,896 copies.
module lt_abus_lane #(parameter bit HOLD = 1'b0, parameter int LK = 1) (
  input  logic clk, input logic st, input logic hold, input logic [3:0] b_apr, input logic [15:0] w,
  output logic ald, output logic [3:0] apr, output logic [31:0] a);
  logic r_ald; logic [3:0] r_apr; logic [31:0] r_a;
  gl_lane_areg_h #(.HOLD(HOLD)) u_r (.clk, .st({2'b00, st}), .b_apr, .hold(hold & HOLD), .w({32'b0, w}), .ald(r_ald), .apr(r_apr), .a(r_a));
  lt_abus_lock #(.LK(LK)) u_l (.clk, .ald(r_ald), .apr(r_apr), .a(r_a), .q_ald(ald), .q_apr(apr), .q_a(a));
endmodule

// one tap (W2, D1193): bus register and one 16-wire arm a lane (low half in the register's cycle, high half in the
// next, when the staggered bus brings it; no holding flops). Lanes: columns C0 .. C0 + NC - 1 of the half strip, rows 0 and 1, one side. This is the piece that hardens in the lane column.
module lt_abus_tap import lt_abus_pkg::*; #(parameter int STRIP = 0, HALF = 0, SIDE = 0, C0 = 0, NC = 5, parameter bit MASK = 1'b0) (
  input  logic clk, input logic rst_n, input logic [SW-1:0] d,
  output logic [2*NC-1:0] st, output logic hold, output logic [3:0] idx, output logic [2*NC-1:0][15:0] w);
  logic [SW-1:0] q; logic [STW-1:0] sq; logic [15:0][15:0] hh;
  lt_abus_reg #(.MASK(MASK)) u_q (.clk, .rst_n, .d, .q);
  wire [STW-1:0] s = q[SW-1 -: STW];
  assign hold = q[DW + 4];
  assign idx  = q[DW +: 4];
  always_ff @(posedge clk) sq <= s;
  for (genvar i = 0; i < 16; i++) begin : g_h
`ifdef ABUS_MUT_HLATE
    if (STRIP == 2 && HALF == 1 && SIDE == 0 && C0 == 0) always_ff @(posedge clk) hh[i] <= q[32*i + 16 +: 16]; else      // planted: high half one clock late at one tap
`endif
`ifdef ABUS_MUT_HEARLY
    if (STRIP == 2 && HALF == 1 && SIDE == 0 && C0 == 0) assign hh[i] = d[32*i + 16 +: 16]; else                         // planted: one clock early at one tap
`endif
    assign hh[i] = q[32*i + 16 +: 16];
  end
  for (genvar c = 0; c < NC; c++) begin : g_c
    for (genvar r = 0; r < 2; r++) begin : g_r
      localparam int X = HALF * NCOLH + C0 + c;                          // column from the west
      localparam int P = 1632 * STRIP + 4 * (STRIP == 1 ? 407 - X : X) + 2 * SIDE + r;
`ifdef ABUS_MUT_PLACE
      localparam int Q = P % 1632, JA = P == 1717 ? (P + 1) % 84 : P % 84, JB = Q % 29, JC = Q % 64;
`else
      localparam int Q = P % 1632, JA = P % 84, JB = Q % 29, JC = Q % 64;
`endif
      logic [2:0] e, f; logic [15:0] x;                                  // strobe of the lane's place in banks A, B, C, and one cycle later
      assign e[0] = s[JA / 32]; assign f[0] = sq[JA / 32];
      if (Q < 1624) begin : g_b assign e[1] = s[3 + JB / 16]; assign f[1] = sq[3 + JB / 16]; end
      else begin : g_nb assign e[1] = 1'b0; assign f[1] = 1'b0; end
      if (Q < 1600) begin : g_k assign e[2] = s[5 + JC / 32]; assign f[2] = sq[5 + JC / 32]; end
      else begin : g_nk assign e[2] = 1'b0; assign f[2] = 1'b0; end
      localparam int WA = wire_ac(JA), WB = JB % 16, WC = wire_ac(JC);
`ifdef ABUS_MUT_HALF
      localparam bit SWP = P == 35;                                      // one lane gets the halves in the wrong order
`else
      localparam bit SWP = 1'b0;
`endif
      wire [15:0] la = SWP ? hh[WA] : q[32*WA +: 16];
      assign x = (la & {16{e[0]}}) | (q[32*WB +: 16] & {16{e[1]}}) | (q[32*WC +: 16] & {16{e[2]}})
               | (hh[WA] & {16{f[0]}}) | (hh[WB] & {16{f[1]}}) | (hh[WC] & {16{f[2]}});
      assign st[2*c+r] = |e;
      assign w[2*c+r] = x;
    end
  end
endmodule

// one copy: the tap and its 10 or 12 lane registers
module lt_abus_copy import lt_abus_pkg::*; #(parameter int STRIP = 0, HALF = 0, SIDE = 0, C0 = 0, NC = 5, LK = 1, parameter bit MASK = 1'b0) (
  input  logic clk, input logic rst_n, input logic [SW-1:0] d,
  output logic [2*NC-1:0] ald, output logic [2*NC-1:0][3:0] apr, output logic [2*NC-1:0][31:0] a);
  logic [2*NC-1:0] st; logic hold; logic [3:0] idx; logic [2*NC-1:0][15:0] w;
  lt_abus_tap #(.STRIP(STRIP), .HALF(HALF), .SIDE(SIDE), .C0(C0), .NC(NC), .MASK(MASK)) u_t (.clk, .rst_n, .d, .st, .hold, .idx, .w);
  for (genvar c = 0; c < NC; c++) begin : g_c
    for (genvar r = 0; r < 2; r++) begin : g_r
      localparam int X = HALF * NCOLH + C0 + c, Q = 4 * (STRIP == 1 ? 407 - X : X) + 2 * SIDE + r;
      localparam bit HO = (Q < 1600 && Q % 64 < 32) || (Q < 1624 && Q % 29 < 16);      // first half of a held pair: C0, and B0 of form S
      lt_abus_lane #(.HOLD(HO), .LK(LK)) u_n (.clk, .st(st[2*c+r]), .hold, .b_apr(idx), .w(w[2*c+r]), .ald(ald[2*c+r]), .apr(apr[2*c+r]), .a(a[2*c+r]));
    end
  end
endmodule

// one side of a half strip: corner register, 9 trunk hops (bare, with a middle flop), pads so that every segment sees the same bus cycle
// CRNREG 1: the corner register stands here. 0: d is the output register of the strip's down FIFO (D1409), which takes the corner's place, as in lt_lcmd_half; the count LB stays (259, 22 Dec, for 321).
module lt_abus_half import lt_abus_pkg::*; #(parameter int STRIP = 0, HALF = 0, SIDE = 0, LK = 1, parameter bit CRNREG = 1'b1) (
  input  logic clk, input logic rst_n, input logic [SW-1:0] d,
  output logic [2*NCOLH-1:0] ald, output logic [2*NCOLH-1:0][3:0] apr, output logic [2*NCOLH-1:0][31:0] a);
  logic [NSG-1:0][SW-1:0] t;                                             // t[0] corner, t[n] trunk after hop n (n counts from the hub end)
  for (genvar n = 0; n < NSG; n++) begin : g_t
    if (n == 0 && !CRNREG) begin : g_fifo assign t[0] = d; end
    else begin : g_reg lt_abus_leg #(.MID(n != 0)) u_t (.clk, .d(n == 0 ? d : t[n == 0 ? 0 : n-1]), .q(t[n])); end
    localparam int EP = STRIP != 1 && n < 2 ? ED : 0;                    // early segments of strips 0 / 2
`ifdef ABUS_MUT_PAD
    localparam int NP = NSG - 1 - n - EP - (n == 4 && STRIP == 2 && HALF == 1 && SIDE == 0 ? 1 : 0);
`elsif ABUS_MUT_KEEP
    localparam int NP = NSG - 1 - n - EP + (n == 1 && STRIP == 0 && HALF == 0 && SIDE == 1 ? 1 : 0);   // planted: one pad kept
`else
    localparam int NP = NSG - 1 - n - EP;
`endif
    if (NP < 0) begin : g_stop lt_abus_pads_below_0 u_stop (); end
    logic [SW-1:0] p;
    lt_abus_pads #(.N(NP < 0 ? 0 : NP)) u_p (.clk, .rst_n, .d(t[n]), .q(p));
    localparam int SG = HALF == 0 ? NSG - 1 - n : n;                     // the hub end is the strip centre (gap); half 0 runs west
    for (genvar c = 0; c < NCP; c++) begin : g_c
      localparam int C0 = cp_lo(HALF, SG, c), NC = cp_lo(HALF, SG, c + 1) - C0;
      lt_abus_copy #(.STRIP(STRIP), .HALF(HALF), .SIDE(SIDE), .C0(C0), .NC(NC), .LK(LK), .MASK(NP == 0)) u_c (.clk, .rst_n, .d(p),
        .ald(ald[2*C0 +: 2*NC]), .apr(apr[2*C0 +: 2*NC]), .a(a[2*C0 +: 2*NC]));
    end
  end
endmodule

module lt_abus import lt_abus_pkg::*; #(parameter int LK = 1) (
  input  logic clk, input logic rst_n,
  input  logic [5:0] st, input logic [3:0] idx, input logic hold, input logic [1023:0] data,   // lti_pfeed's bus_d
  output logic [4895:0] ald, output logic [4895:0][3:0] apr, output logic [4895:0][31:0] a, output logic err);
  logic [NSIDE-1:0][SW-1:0] o;
  lt_abus_tx u_tx (.clk, .rst_n, .st, .idx, .hold, .data, .o, .err);
  logic [NSIDE-1:0][SW-1:0] l1;                                          // leg 1 on the south side of the hub: one bundle for strips 0 and 1 (264: 204 um of M7 wanted, 134.8 there)
  for (genvar s = 0; s < NSTRIP; s++) begin : g_s
    for (genvar e = 0; e < NSIDE; e++) begin : g_e
`ifdef ABUS_MUT_S1
      localparam int LG = s == 1 ? LEG - ED + (e == 0 ? 1 : 0) : LEG;    // planted: one leg too many in strip 1, one side
`else
      localparam int LG = s == 1 ? LEG - ED : LEG;                       // strip 1 is early as a whole
`endif
      if (LG < 0) begin : g_stop lt_abus_strip1_legs_below_0 u_stop (); end
      logic [LG:0][SW-1:0] l;
`ifdef ABUS_MUT_SIDE
      assign l[0] = o[s == 0 ? 1 - e : e];
`else
      assign l[0] = o[e];
`endif
      if (s == 0) begin : g_s0 assign l1[e] = l[1]; end                  // strip 0's leg register 1 stands 135 um from strip 1's centre
      for (genvar k = 0; k < LG; k++) begin : g_l                        // strip 1 owns only what follows leg 1; with LEG 10 that is one short leg, no middle flop
        if (s == 1 && k == 0) begin : g_sh
`ifdef ABUS_MUT_SHARE
          lt_abus_leg #(.MID(1'b0)) u_l (.clk, .d(l1[e]), .q(l[1]));     // planted: strip 1 takes the shared leg one register late
`else
          assign l[1] = l1[e];
`endif
        end else begin : g_o lt_abus_leg #(.MID(s != 1 || LG > 2)) u_l (.clk, .d(l[k]), .q(l[k+1])); end
      end
      for (genvar h = 0; h < NHALF; h++) begin : g_h
        logic [2*NCOLH-1:0] x; logic [2*NCOLH-1:0][3:0] y; logic [2*NCOLH-1:0][31:0] z;
`ifdef ABUS_TB_FIFO
        logic [SW-1:0] fo; always_ff @(posedge clk) fo <= l[LG];           // bench only: a plain register where the FIFO's output register will stand
  `ifdef ABUS_MUT_CRN
        lt_abus_half #(.STRIP(s), .HALF(h), .SIDE(e), .LK(LK), .CRNREG(s != 2)) u_h (.clk, .rst_n, .d(fo), .ald(x), .apr(y), .a(z));   // planted: two of the three strips keep the corner too
  `else
        lt_abus_half #(.STRIP(s), .HALF(h), .SIDE(e), .LK(LK), .CRNREG(1'b0)) u_h (.clk, .rst_n, .d(fo), .ald(x), .apr(y), .a(z));
  `endif
`else
        lt_abus_half #(.STRIP(s), .HALF(h), .SIDE(e), .LK(LK)) u_h (.clk, .rst_n, .d(l[LG]), .ald(x), .apr(y), .a(z));
`endif
        for (genvar c = 0; c < NCOLH; c++) begin : g_m
          localparam int X = h * NCOLH + c, B = 1632 * s + 4 * (s == 1 ? 407 - X : X) + 2 * e;
          assign ald[B +: 2] = x[2*c +: 2]; assign apr[B +: 2] = y[2*c +: 2]; assign a[B +: 2] = z[2*c +: 2];
        end
      end
    end
  end
endmodule

// ---- result bus: one half chain = 14 collector nodes, each 512-b beat as two halves on 273 wires {valid, tag 16, 256} (D700, lt-bcast5).
// ld loads all nodes in one cycle (lt_fcstage's registered load); node 0 leaves first, low half first. HOPS registers follow to the hub.
module lt_rbus_half #(parameter int ND = 14, TG = 16, HOPS = 22) (
  input  logic clk, input logic rst_n, input logic ld,
  input  logic [ND-1:0] n_vld, input logic [ND-1:0][TG-1:0] n_tag, input logic [ND-1:0][511:0] n_d,
  output logic o_vld, output logic [TG-1:0] o_tag, output logic [255:0] o_d);
  logic [2*ND-1:0] v; logic [2*ND-1:0][TG+255:0] r;
  for (genvar i = 0; i < 2*ND; i++) begin : g_i
    wire nx = i == 2*ND-1 ? 1'b0 : v[i == 2*ND-1 ? i : i+1];
    wire in_v = (ld & n_vld[i/2]) | (~ld & nx);                          // AND-OR: the kit allows no mux in front of a gate enable
    wire [TG+255:0] in_d = ld ? {n_tag[i/2], n_d[i/2][256*(i%2) +: 256]} : r[i == 2*ND-1 ? i : i+1];
    logic ck; logic [TG+255:0] q;
    gl_icg u_g (.clk, .en(in_v), .gclk(ck));
    always_ff @(posedge clk) v[i] <= rst_n & in_v;
    always_ff @(posedge ck) q <= in_d & {(TG+256){in_v}};
    assign r[i] = q;
  end
  wire [HOPS:0] hv; logic [HOPS:0][TG+255:0] h;
  assign hv[0] = v[0]; assign h[0] = r[0];
  for (genvar k = 0; k < HOPS; k++) begin : g_h
    // legs are bare flops (owner 230, 21 Dec): the zero mask cost 45 ps in front of each flop and was needed only behind a clock gate.
    // o_tag / o_d are therefore valid only with o_vld and are not 0 after reset.
    logic [TG+255:0] q;
    logic hr; always_ff @(posedge clk) hr <= rst_n & hv[k];
    assign hv[k+1] = hr;
`ifdef RBUS_MUT_LEG
    if (k == 3) always_comb q = h[k]; else
`endif
    always_ff @(posedge clk) q <= h[k];
    assign h[k+1] = q;
  end
  assign o_vld = hv[HOPS]; assign {o_tag, o_d} = h[HOPS];
endmodule

// hub end of one strip: two half chains -> today's 512-b collector stream (cb_vld, cb_tag, cb_d of lt_fdie). ph marks the low halves:
// it is ld delayed by the same HOPS + 1 registers, so a node without a beat keeps its two empty places.
module lt_rbus_rx #(parameter int TG = 16) (
  input  logic clk, input logic rst_n, input logic start,             // first low half is on the inputs in this cycle
  input  logic [1:0] i_vld, input logic [1:0][TG-1:0] i_tag, input logic [1:0][255:0] i_d,
  output logic cb_vld, output logic [TG-1:0] cb_tag, output logic [511:0] cb_d);
  logic hi, e_v; logic [1:0][255:0] lo; logic [TG+511:0] e;
  wire h = hi & ~start;                                               // this cycle carries high halves
  always_ff @(posedge clk) begin
    hi <= rst_n & ~h;
    if (!h) begin lo[0] <= i_d[0]; lo[1] <= i_d[1]; end
    e_v <= rst_n & h & i_vld[1];
    if (h) e <= {i_tag[1], i_d[1], lo[1]};
    cb_vld <= rst_n & (h ? i_vld[0] : e_v);
`ifdef RBUS_MUT_ORDER
    {cb_tag, cb_d} <= h ? {i_tag[0], lo[0], i_d[0]} : e;
`else
    {cb_tag, cb_d} <= h ? {i_tag[0], i_d[0], lo[0]} : e;
`endif
  end
endmodule
