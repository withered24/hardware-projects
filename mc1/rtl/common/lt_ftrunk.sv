// lt_ftrunk.sv (owner 329 from 322's 62bf8aa8, 22 Dec 2026): both counters of the station are lt_fcnt (counts up to a stop bit, carry into the upper part from a flop), and a group shuts on a flop that was set by the compare
// one clk earlier. Every output is the same in every clk; the zero detection in front of the decrement was the worst path of the old end station (PAD 1: -5.6 ps sized, -49.4 with hold cells, 282_slv). The scale registers that open with fr[0] are masked with the row bits instead of the decoded fr[0] (that was the worst path of 62bf8aa8, -131.3), the first row is told by row = 0 alone (the hub sends row bit 0 = 1 in every clk without a row), and the enable of the strobe pipe is no longer its mask (153 loads).
// lt_ftrunk.sv (owner 322 from 259's 030b109a, 22 Dec 2026, D1453): SEVEN EQUAL CLOCK GATE GROUPS. The trunk word has one wire more, wk: high from WKA clk before the first row of a pass until its last row. It is made in
// front of the registers in which lt_ftx holds the word back (D1447), so it costs no clk. Every station makes seven enables gg[6:0], one a group, each from a flop: group j is on from GO[j] before / after the first row
// until GC[j] after the last one. Sites, roots and pads hang on the bit of their group (generator). "on" (HOLD) stays inside the station for its own pipe and the beat register.
// lt_ftrunk.sv (owner 259 from 261's 0def58f7, 22 Dec 2026, D1447): THE WAY TO THE ENGINES. A lane command reaches every engine pin WAY = lt_abus_pkg::LB registers after the hub (act trunk, lane command
// chain), so an engine word stands at the fold inputs WAY clk later than lti_lctl counts. lt_ftx holds the whole trunk word back by ND = FLEAD + WAY - LEAD registers: lti_lctl sends FLEAD clk ahead, the trunk
// itself takes LEAD, the engines come WAY later. ND is computed, never written down. Compile lt_abus_pkg.sv before this file. D1448: ERL, the lead of the early trees, is lt_abus_pkg::ED (0 or 8), no number of its own. Everything behind lt_ftx is unchanged.
// ECNT = the register count of the lane command chain (lt_lcmd_pkg::LCN), given by the die top: a difference stops elaboration on a missing module, as does a negative ND.
// lt_ftrunk.sv (owner 261: EARLY tap, router strobes one clk earlier). EARLY = 1: outputs e* repeat the strobes of the levels, the root row and the scale ERL = 8 clk before the others, for the trees
// of the early engines (245); ers_* the router strobes for its units; loads and the late tap stay at L time. It needs PAD >= ERL + 1. Nodes 0 to 2 of strips 0 / 2 have PAD 14 to 12; strip 1 gets it from its legs:
// lt_ftrunk_leg #(.LEGS(LEG - ERL)) and PAD = NN - n + ERL there. Payload is held over the pad: at most 22 clk, passes are 28 or more apart. rs_all / rs_ctr are high in T0 - 1.
// lt_ftrunk.sv (owner 230 from 201's d6d76fe8, 21 Dec 2026): fold control trunk, hub -> strips, one register a stage. The crossing is in lt_fxing.sv.
// NFR = 2 fold registers in the wires (160, D1370): behind the engines (in front of level 1) and behind the level 1 sites (in front of level 2). So the strobes of level 1 come 1 clk later,
// those of levels 2 to 7 and of the root 2 clk later than 7 a level: foff(l). XD = lateness of the crossing trees = crossing registers + 4 (16 registers: 20, 21: 25).
// Trunk word TRK: 56 wires a strip, 57 in strip 1 (rs_ctr); wk is the new one. Every field is sent so that it is used LEAD clk after the hub's input:
//   iv, sel 2           a row of nodes at the fold input, clk t
//   row 4, mode 3, ts   at the on-time roots, clk t + LT (49 + NFR); mode 010 = no row (the four modes in use are 000 001 101 111); ts is taken with row 0
//   ld, tag 11          collector load; rs_all, rs_ctr router strobes (T0)
// Payload that stands still (ts, tag) is held, not padded: loads and first rows are at least 28 clk apart, a pad is at most 14.
`ifndef FT_NFR
`define FT_NFR 2
`endif
`ifndef FT_XD
`define FT_XD 25
`endif
package lt_ftrunk_pkg;
  localparam int NFR = `FT_NFR, NLV = 7, FL = 7, LT = NLV * FL + NFR, XD = `FT_XD, NN = 14, LEG = 11, ERL = lt_abus_pkg::ED;                       // LEG 11 (374, 22 Dec 2026; was 9): strip 0 is 11.5 mm from the hub's south edge, 1.058 mm a stage; 196 t2c.out 0c0b161a: 1.062 passes, 1.195 misses. The crossing's word flops are the last leg
  localparam int LEAD = 1 + LEG + NN + 1;                               // hub register, legs, nodes, one pad = 27. Whoever sends into lt_ftx sends LEAD clk ahead (lti_lctl FLEAD = LEAD): then ND stays WAY = 21 and the wake keeps all its WKA = 21 clk
  localparam int WAY = lt_abus_pkg::LB;                                  // hub flop -> engine pin: THE count of D1447 (21)
  localparam logic [2:0] NOROW = 3'b010;
  function automatic int foff(input int l); return l + 1 < NFR ? l + 1 : NFR; endfunction      // l = 0 .. 6: level 1 .. 7
  // D1453. Times in the frame of 259's droop model: clk after the row of region E stands at the fold input; region L stands there ERL later. A site may be in group j if GO[j] <= the clk it takes its first word
  // and GC[j] >= the clk of its last inner register after the last row. The order of the sites is the generator's (droop259.py). GC: 10 clk after the last word of the group, 7 clk between two groups; the last group
  // holds the roots: late root row LT + ERL + XD = 84, relu2 root and beat register 17 more, so 104.
  localparam int NG = 7, WKA = 21, WDW = 7;
  function automatic int go_e(input int j); case (j) 0: return -19; 1: return -12; 2: return -5; 3: return 2; 4: return 9; 5: return 17; default: return 24; endcase endfunction
  function automatic int gc_e(input int j); case (j) 0: return 11; 1: return 19; 2: return 26; 3: return 33; 4: return 40; 5: return 47; default: return 104; endcase endfunction
  typedef struct packed {logic wk; logic iv; logic ld; logic rs_all; logic rs_ctr; logic [1:0] sel; logic [3:0] row; logic [2:0] mode; logic [10:0] tag; logic [31:0] ts;} trk_t;
endpackage

module lt_ftreg import lt_ftrunk_pkg::*; (input logic clk, input logic rst_n, input trk_t d, output trk_t q);
  always_ff @(posedge clk) begin
    q <= d;
    if (!rst_n) begin q.wk <= 1'b0; q.iv <= 1'b0; q.ld <= 1'b0; q.rs_all <= 1'b0; q.rs_ctr <= 1'b0; q.mode <= NOROW; q.row[0] <= 1'b1; end
  end
endmodule

// the same way for strobes that stay at the hub and wait for the fold's answer (lti_rgath's rq_e / rq_tag_e): WAYH = LB + XRD registers,
// because the engines answer XRD later when the words cross into the strip's clock (D1448). The trunk word itself crosses like the lane command, so lt_ftx keeps LB. Reset to 0
module lt_fway import lt_ftrunk_pkg::*; #(parameter int W = 1) (input logic clk, input logic rst_n, input logic [W-1:0] d, output logic [W-1:0] q);
`ifdef FTX_MUT_WAIT
  localparam int NW = WAY;                                              // planted: the hub forgets the FIFO
`else
  localparam int NW = lt_abus_pkg::WAYH;
`endif
  logic [NW:0][W-1:0] w; assign w[0] = d; assign q = w[NW];
  for (genvar k = 0; k < NW; k++) begin : g_w
    logic [W-1:0] r; always_ff @(posedge clk) r <= w[k] & {W{rst_n}};
    assign w[k+1] = r;
  end
endmodule

// hub end: lti_lctl's strobes, LEAD clk before their use in the strips; row and mode wait LT here (one place) instead of at every node
module lt_ftx import lt_ftrunk_pkg::*; #(parameter int FLEAD = LEAD, parameter int ECNT = WAY) (
  input  logic clk, input logic rst_n,
  input  logic in_vld, input logic [1:0] in_sel, input logic [2:0] in_mode, input logic [3:0] in_row,
  input  logic [31:0] rt_ts,                                            // tensor scale of the row, LT clk after in_vld (goss_lt_tsdly, unchanged)
  input  logic cl_load, input logic [10:0] cl_tag, input logic rq_vld, input logic [1:0] rq_tag,
  output trk_t q);
  if (ECNT != WAY) begin : g_stopw lt_fold_way_differs_from_the_engines u_stop (); end
  if (FLEAD + WAY < LEAD) begin : g_stopn lt_fold_strobes_leave_too_late u_stop (); end
`ifdef FTX_MUT_SHORT
  localparam int ND = FLEAD + WAY - LEAD - 1;                           // planted: one register short
`elsif FTX_MUT_LONG
  localparam int ND = FLEAD + WAY - LEAD + 1;                           // planted: one too many
`elsif FTX_MUT_NONE
  localparam int ND = 0;                                                // planted: the text before D1447
`else
  localparam int ND = FLEAD + WAY - LEAD;
`endif
  if (ND < WKA) begin : g_stopk lt_fold_wake_has_no_time u_stop (); end
  logic [LT-1:0][6:0] p; trk_t d; trk_t [ND:0] w; trk_t e;
  logic [4:0] wc; logic wk;                                             // wake: this row or one of the last WKA clk
`ifdef FTX_MUT_NOWK
  assign wk = 1'b0;                                                     // planted: no wake
`else
  assign wk = in_vld | (|wc);
`endif
`ifdef FTX_MUT_WAKE
  localparam int WL = WKA - 1;                                          // planted: the wake is one clk short
`else
  localparam int WL = WKA;
`endif
  always_ff @(posedge clk) wc <= !rst_n ? '0 : in_vld ? 5'(WL) : wc - 5'(|wc);
  logic [ND-WKA:0] wq; assign wq[0] = wk;                               // more time than needed: held back like the word
  for (genvar k = 0; k < ND - WKA; k++) begin : g_k always_ff @(posedge clk) wq[k+1] <= rst_n & wq[k]; end
  logic nr;                                                             // no row in this clk
`ifdef FTX_MUT_ROW
  assign nr = 1'b0;                                                     // planted: the hub leaves the row bit alone
`else
  assign nr = ~(in_vld & rst_n);
`endif
  always_ff @(posedge clk) begin
    p[0] <= {in_row[3:1], in_row[0] | nr, (in_vld & rst_n) ? in_mode : NOROW};       // no row: mode NOROW and row bit 0 high, so row = 0 alone means a first row
  end
  for (genvar k = 1; k < LT; k++) begin : g_p always_ff @(posedge clk) p[k] <= {p[k-1][6:4], p[k-1][3] | ~rst_n, rst_n ? p[k-1][2:0] : NOROW}; end   // generate loop: Icarus takes no slice behind a loop variable
  assign d = {1'b0, in_vld, cl_load, rq_vld & ~rq_tag[1], rq_vld, in_sel, p[LT-1][6:3], p[LT-1][2:0], cl_tag, rt_ts};      // trk_t in member order: wk iv ld rs_all rs_ctr sel row mode tag ts (Icarus takes no named pattern here)
  assign w[0] = d;
  for (genvar k = 0; k < ND; k++) begin : g_w lt_ftreg u_w (.clk, .rst_n, .d(w[k]), .q(w[k+1])); end
  always_comb begin e = w[ND]; e.wk = wq[ND-WKA]; end
  lt_ftreg u_q (.clk, .rst_n, .d(e), .q);
endmodule

// clk since start was last high, in a form with short paths: q goes from S (start) up to 128 and stands there; q[7] = the end is reached, a flop. Three low bits count, their carry comes from a flop of its own
module lt_fcnt #(parameter int S = 0) (input logic clk, input logic start, output logic [7:0] q);
  if (S < 0 || S > 127) begin : g_stop lt_fcnt_start_out_of_range u_stop (); end
  localparam logic [7:0] SV = 8'(S);
  logic c;                                                              // = low part is 7 and counts
  always_ff @(posedge clk) begin
    q[2:0] <= start ? SV[2:0] : q[2:0] + {2'b0, ~q[7]};
    q[7:3] <= start ? SV[7:3] : q[7:3] + {4'b0, c};
`ifdef FC_MUT_CARRY
    c <= start ? (SV[2:0] == 3'd7) : (q[2:0] == 3'd5) & ~q[7];          // planted: the carry comes one clk early
`else
    c <= start ? (SV[2:0] == 3'd7) : (q[2:0] == 3'd6) & ~q[7];
`endif
  end
endmodule

// station at one collector node: PAD = clk between the arrival and the use, at least 1. LATE = 1 only at the two end nodes of strip 1 (second tap XD later).
module lt_fstn import lt_ftrunk_pkg::*; #(parameter int PAD = 1, parameter bit LATE = 1'b0, parameter bit EARLY = 1'b0, parameter int HOLD = 118) (
  input  logic clk, input logic rst_n, input trk_t d,
  output logic [NG-1:0] gg,                                             // enables of the seven clock gate groups (latch + AND2 at the sites), from flops
  output logic gk,                                                      // enable of the beat register's gate: opens with group 6 or by a load, shuts HOLD clk after the last row or load. A load may come long after its rows, when gg is shut
  output logic [NLV-1:0] lv, output logic [2*NLV-1:0] lsel, output logic [NLV-1:0] xv, output logic [2*NLV-1:0] xsel,
  output logic rv, output logic [1:0] rsel, output logic [6:0] rtm, output logic [31:0] rts,
  output logic xrv, output logic [1:0] xrsel, output logic [6:0] xrtm, output logic [31:0] xrts,
  output logic ld, output logic [10:0] tag, output logic xld, output logic [10:0] xtag, output logic rs_all, output logic rs_ctr,
  output logic [NLV-1:0] ev, output logic [2*NLV-1:0] esel, output logic erv, output logic [1:0] ersel, output logic [6:0] ertm, output logic [31:0] erts, output logic ers_all, output logic ers_ctr);
  if (EARLY && PAD < ERL + 1) begin : g_stope lt_fstn_pad_too_short_for_the_early_tap u_stop (); end
  if (PAD + LT + (LATE ? XD : 0) + 2 > HOLD) begin : g_stoph lt_fstn_gate_closes_too_early u_stop (); end
  if (PAD + LT + (LATE ? XD : 0) + 20 > HOLD) begin : g_stopk lt_fstn_beat_gate_closes_too_early u_stop (); end   // root 9 clk, relu2 7 more, beat register, reserve
  if (PAD < 1) begin : g_stop lt_fstn_pad_below_1 u_stop (); end
`ifdef TRK_MUT_LATE
  localparam int X = LATE ? XD - 1 : 0, NP = LT + XD;
`else
  localparam int X = LATE ? XD : 0, NP = LT + X;                        // pipe: p[k] = row k clk after its fold clk
`endif
  logic [PAD:0][12:0] a; logic [PAD:1][12:0] a_q; logic [PAD:1] fr_q;                                                // padded: iv sel ld rs2 row mode
  logic [PAD:0] fr;                                                     // first row of a pass at the root
  assign a = {a_q, d.iv, d.sel, d.ld, d.rs_all, d.rs_ctr, d.row, d.mode};
  assign fr = {fr_q, d.row == 4'd0};
  for (genvar k = 1; k <= PAD; k++) begin : g_a always_ff @(posedge clk) begin a_q[k] <= a[k-1]; if (!rst_n) begin a_q[k][12] <= 1'b0; a_q[k][9:7] <= '0; a_q[k][2:0] <= NOROW; end end end
  always_ff @(posedge clk) fr_q <= {PAD{rst_n}} & fr[PAD-1:0];
  // mask in front of the scale registers that open with fr[0]: fr[0] = 1 means row = 0, so it is all ones in every clk the gate opens; from the trunk's flops, 8 loads a row bit (cg_chk K5 wants a logic gate in front of a gated flop)
  logic [31:0] mk0; assign mk0 = ~{{8{d.row[3]}}, {8{d.row[2]}}, {8{d.row[1]}}, {8{d.row[0]}}};
  // seven groups: gg[j] is high from clk GO - ERL - 1 (one clk in hand for the latch, 326; L time, clk 0 = first row at the fold input) to clk GC - ERL after the last row. A pad too short for that opens at once: earlier than nobody needs, never too late for a word
  function automatic int gdl(input int j); int x; x = go_e(j) - ERL - 2 + PAD + WKA; return x < 0 ? 0 : x; endfunction
  function automatic int gth(input int j);
`ifdef GG_MUT_EARLYSHUT
    return gc_e(j) - ERL + PAD - 1 - (j == 4 ? 1 : 0);                  // planted: group 4 shuts one clk early
`else
    return gc_e(j) - ERL + PAD - 1;
`endif
  endfunction
  localparam int GD = gdl(NG-1);
  if (gth(NG-1) > 2**WDW - 1) begin : g_stopg lt_fstn_group_counter_too_short u_stop (); end
  if (gth(0) < 2) begin : g_stopf lt_fstn_first_group_shuts_too_soon u_stop (); end
  logic [GD:0] wd; logic [GD:1] wd_q; logic [7:0] wt; logic [NG-1:0] ge; logic ws;   // wt: clk since the last wake, stands at 128. ge[j]: wt is gth(j) now, from a flop
  assign ws = ~rst_n | d.wk; lt_fcnt #(.S(0)) u_wt (.clk, .start(ws), .q(wt));
  assign wd = {wd_q, d.wk};
  always_ff @(posedge clk) begin
    wd_q <= {GD{rst_n}} & wd[GD-1:0];
    for (int j = 0; j < NG; j++) ge[j] <= ~ws & (wt == 8'(gth(j) - 1));
    for (int j = 0; j < NG; j++)
`ifdef GG_MUT_LATEOPEN
      gg[j] <= ~rst_n | (j == 2 ? wd[gdl(j)+1] : wd[gdl(j)]) | (gg[j] & ~ge[j]);   // planted: group 2 opens one clk late
`else
      gg[j] <= ~rst_n | wd[gdl(j)] | (gg[j] & ~ge[j]);
`endif
  end
  logic on;
  logic [NP:0][2:0] p; logic [NP:1][2:0] p_q; logic [31:0] ts_a, ts_b; logic [10:0] tg; logic ck, st0, nz; logic [7:0] cnt;
  if (HOLD > 128) begin : g_stopc lt_fstn_hold_too_long u_stop (); end
  assign st0 = ~rst_n | d.iv | d.ld; assign nz = ~cnt[7]; lt_fcnt #(.S(128 - HOLD)) u_cnt (.clk, .start(st0), .q(cnt));   // HOLD clk after the last row or load
  assign p = {p_q, a[PAD][12], a[PAD][11:10] & {2{a[PAD][12]}}};
  always_ff @(posedge clk) begin                                        // counter opens the gates at the arrival, PAD clk before the first use
    on <= st0 | nz;
`ifdef GG_MUT_NOLOAD
    gk <= ~rst_n | wd[GD] | (gk & nz);                              // planted: a load does not open the beat register
`else
    gk <= ~rst_n | wd[GD] | d.ld | (gk & nz);
`endif
  end
  gl_icg u_p (.clk, .en(on), .gclk(ck));
  for (genvar k = 1; k <= NP; k++) begin : g_q always_ff @(posedge ck) p_q[k] <= p[k-1] & {rst_n, {2{p[k-1][2]}}}; end       // sel is zero without its valid: this gate changes nothing, it stands for cg_chk K5
  for (genvar l = 0; l < NLV; l++) begin : g_l
    assign {lv[l], lsel[2*l +: 2]} = p[FL*l + foff(l)];
    if (LATE) begin : g_x assign {xv[l], xsel[2*l +: 2]} = p[FL*l + foff(l) + X]; end else begin : g_nx assign {xv[l], xsel[2*l +: 2]} = 3'b0; end
  end
  logic cfa, cfb, cta;
  gl_icg u_a (.clk, .en(fr[0]), .gclk(cfa)); gl_icg u_b (.clk, .en(fr[PAD-1]), .gclk(cfb)); gl_icg u_t (.clk, .en(d.ld), .gclk(cta));
  always_ff @(posedge cfa) ts_a <= d.ts & mk0;
  if (PAD == 1) begin : g_b1 always_ff @(posedge cfb) ts_b <= d.ts & mk0; end
  else begin : g_bn always_ff @(posedge cfb) ts_b <= ts_a & {32{fr[PAD-1]}}; end
  always_ff @(posedge cta) tg <= d.tag & {11{d.ld}};
  assign rv = p[LT][2]; assign rsel = p[LT][1:0]; assign rtm = a[PAD][6:0] & {7{rv}}; assign rts = ts_b;
  assign ld = a[PAD][9]; assign tag = tg; assign rs_all = a[PAD-1][8]; assign rs_ctr = a[PAD-1][7];       // T0 - 1; always from a flop: a[0] is the trunk's own register
  if (EARLY) begin : g_e
`ifdef TRK_MUT_E7
    localparam int Y = ERL - 1;                                         // planted: 7 instead of 8
`else
    localparam int Y = ERL;
`endif
    for (genvar l = 0; l < NLV; l++) begin : g_el
      localparam int K = FL*l + foff(l) - Y;                            // below 0: still in the pad
      if (K >= 0) begin : g_p assign {ev[l], esel[2*l +: 2]} = p[K]; end
      else begin : g_a assign {ev[l], esel[2*l +: 2]} = {a[PAD+K][12], a[PAD+K][11:10] & {2{a[PAD+K][12]}}}; end
    end
    logic ce; logic [31:0] ts_e;
    gl_icg u_e (.clk, .en(fr[PAD-1-Y]), .gclk(ce));
    if (PAD == Y + 1) begin : g_e1 always_ff @(posedge ce) ts_e <= d.ts & mk0; end
    else begin : g_en always_ff @(posedge ce) ts_e <= ts_a & {32{fr[PAD-1-Y]}}; end
    assign erv = p[LT-Y][2]; assign ersel = p[LT-Y][1:0]; assign ertm = a[PAD-Y][6:0] & {7{erv}}; assign erts = ts_e;
    assign ers_all = a[PAD-1-Y][8]; assign ers_ctr = a[PAD-1-Y][7];     // T0 - 1 - ERL
  end else begin : g_ne assign ev = '0; assign esel = '0; assign erv = 1'b0; assign ersel = '0; assign ertm = '0; assign erts = '0; assign ers_all = 1'b0; assign ers_ctr = 1'b0; end
  if (LATE) begin : g_late                                              // late tap: root, scale and load XD later
    logic [XD:0][6:0] t; logic [XD:0] f, l; logic [XD:1][6:0] t_q; logic [XD:1] f_q, l_q; logic [31:0] ts_x; logic [10:0] tx; logic cx, cl;
    assign t = {t_q, rtm}; assign l = {l_q, ld}; assign f = {f_q, fr[PAD]};
    always_ff @(posedge clk) begin
      for (int k = 1; k <= XD; k++) t_q[k] <= t[k-1];
      l_q <= {XD{rst_n}} & l[XD-1:0]; f_q <= {XD{rst_n}} & f[XD-1:0];
    end
    gl_icg u_x (.clk, .en(f[XD-1]), .gclk(cx)); gl_icg u_l (.clk, .en(ld), .gclk(cl));
    always_ff @(posedge cx) ts_x <= ts_b & {32{f[XD-1]}};
    always_ff @(posedge cl) tx <= tg & {11{ld}};
    assign xrv = p[LT+XD][2]; assign xrsel = p[LT+XD][1:0]; assign xrts = ts_x; assign xrtm = t[XD] & {7{xrv}}; assign xld = l[XD]; assign xtag = tx;
  end else begin : g_nl
    assign xrv = 1'b0; assign xrsel = '0; assign xrtm = '0; assign xrts = '0; assign xld = 1'b0; assign xtag = '0;
  end
endmodule

// leg hub -> strip: LEG registers in every strip (the spare ones of strip 1 stand at the hub), one set of 55 / 56 wires for both halves
// MID (385, 22 Dec 2026): one more flop a wire on the falling edge at 54 to 57 % of the stage, bare, as lt_abus_leg and lt_lcmd_legs have it. It costs no clk. Without it a stage of 1.058 mm with the clock cannot hold on kit wires
// (241_lag2 [M]: delay cells reach 0.993 mm at kit nominal, 0.917 at kit high; with the flop 1.324 and 1.192). lt_ftreg's reset AND stays in front of the end flop.
module lt_ftrunk_leg import lt_ftrunk_pkg::*; #(parameter int LEGS = LEG, parameter bit MID = 1'b1) (input logic clk, input logic rst_n, input trk_t d, output trk_t q);
  trk_t [LEGS:0] g; assign g[0] = d; assign q = g[LEGS];
  for (genvar k = 0; k < LEGS; k++) begin : g_leg
    trk_t m;
    if (MID) begin : g_m
`ifdef TRK_MUT_MID
      always_ff @(posedge clk) m <= g[k];                               // planted: the middle flop on the same edge costs a clk
`else
      always_ff @(negedge clk) m <= g[k];
`endif
    end else begin : g_n assign m = g[k]; end
    lt_ftreg u_l (.clk, .rst_n, .d(m), .q(g[k+1]));
  end
endmodule
// one half strip: one register a node pitch outwards; t[n] = trunk word at node n (0 at the hub end), its station has PAD = NN - n
module lt_ftrunk_half import lt_ftrunk_pkg::*; (input logic clk, input logic rst_n, input trk_t d, output trk_t [NN-1:0] t);
  trk_t [NN:0] c; assign c[0] = d; assign t = c[NN:1];                    // t[n] = c[n+1]
  for (genvar n = 0; n < NN; n++) begin : g_n lt_ftreg u_n (.clk, .rst_n, .d(c[n]), .q(c[n+1])); end
endmodule

// stations without a late tap: no x ports (lt_fstn0: no e ports either), so nothing constant leaves the block
module lt_fstn0 import lt_ftrunk_pkg::*; #(parameter int PAD = 1) (
  input logic clk, input logic rst_n, input trk_t d, output logic [NG-1:0] gg, output logic gk, output logic [NLV-1:0] lv, output logic [2*NLV-1:0] lsel,
  output logic rv, output logic [1:0] rsel, output logic [6:0] rtm, output logic [31:0] rts, output logic ld, output logic [10:0] tag, output logic rs_all, output logic rs_ctr);
  lt_fstn #(.PAD(PAD), .LATE(1'b0)) u (.clk, .rst_n, .d, .gg, .gk, .lv, .lsel, .xv(), .xsel(), .rv, .rsel, .rtm, .rts, .xrv(), .xrsel(), .xrtm(), .xrts(), .ld, .tag, .xld(), .xtag(), .rs_all, .rs_ctr, .ev(), .esel(), .erv(), .ersel(), .ertm(), .erts(), .ers_all(), .ers_ctr());
endmodule
module lt_fstne import lt_ftrunk_pkg::*; #(parameter int PAD = ERL + 1) (
  input logic clk, input logic rst_n, input trk_t d, output logic [NG-1:0] gg, output logic gk, output logic [NLV-1:0] lv, output logic [2*NLV-1:0] lsel,
  output logic rv, output logic [1:0] rsel, output logic [6:0] rtm, output logic [31:0] rts, output logic ld, output logic [10:0] tag, output logic rs_all, output logic rs_ctr,
  output logic [NLV-1:0] ev, output logic [2*NLV-1:0] esel, output logic erv, output logic [1:0] ersel, output logic [6:0] ertm, output logic [31:0] erts, output logic ers_all, output logic ers_ctr);
  lt_fstn #(.PAD(PAD), .LATE(1'b0), .EARLY(1'b1)) u (.clk, .rst_n, .d, .gg, .gk, .lv, .lsel, .xv(), .xsel(), .rv, .rsel, .rtm, .rts, .xrv(), .xrsel(), .xrtm(), .xrts(), .ld, .tag, .xld(), .xtag(), .rs_all, .rs_ctr,
    .ev, .esel, .erv, .ersel, .ertm, .erts, .ers_all, .ers_ctr);
endmodule
