// lt_lcmd.sv (owner 289, 22 Dec 2026, D1441 and main's order of 03:1x): lane command chain, hub -> every engine pin. Needs lt_abus_pkg (lt_abus.sv of 259) compiled before it.
// WHAT   ln_vld, its next-clock copy, aload, kind, tag, rhi, rip, gate enables, strobes and the lane resets are ONE word of W bits. Until now each was one flop to all engines.
// COUNT  Every bit of the word passes the same number of registers to every engine: LCN = lt_abus_pkg::LB = LEG legs + corner + 9 along the strip + tap, the count of the activation trunk.
//        Segment n (n = 0..9 from the strip centre, borders lt_abus_pkg::hub_hi) has n hops and 9 - n pads. The fold takes all engines in one cycle (lt_fold.sv line 7), so no segment may stand elsewhere.
//        If the sum of a segment is not LB, elaboration stops on a module that does not exist: a hard error in every tool, also with -Wno-fatal.
// HOP    As lt_abus_leg: bare flops, one more on the falling edge about 8 columns after the sending register. It costs no clock and holds the old word until the next segment's
//        later clock edge (lag 665 / 525 / 425 ps/mm) has passed. clk[n] = strip clock at segment n's registers, ckm[n] = strip clock at the middle flop of hop n. One clock net; ports for the taps.
// RESET  Resets are data like the rest (D1410 a). No register here has a reset: a reset of LB + 5 clocks at the sender flushes the chain, as in the act trunk.
//        gop[n][i], for every reset bit i in RSM: high in each clk in which the reset stands low at the pins, and one clk longer (D1410 c): enable term of a latch + AND2 gate.
// SPLIT  With the read split (LAG 8) the word carries both sets, ln_x_e and ln_x; every segment picks its own. The chain does not know it: the count is LB for both sets. The act trunk makes its early group with fewer pads.
// Mutants (bench only): LC_MUT_*.
package lt_lcmd_pkg;
  import lt_abus_pkg::*;
  localparam int LCN = LB;                                               // THE count, hub flop to engine pin
  localparam int NTC = 4;                                                // copies of the tap a segment: {side, outer half}; 20 to 22 engines each
  // word of today's die text (no ramp)
  localparam int B_RSTN = 0, B_RSTE = 1, B_VLDD = 2, B_CGD = 3, B_VLD = 4, B_ALOAD = 5, B_KIND = 6, B_TAG = 8, B_RIP = 9, B_RHI = 10, WB = 16;
  // index of the copy that serves lane p (strip-major, place as in lt_abus.sv: column = (p % 1632) / 4, strip 1 east to west, side = p[1])
  function automatic int lc_copy(input int p);
    int s, x, h, n, g;
    s = p / 1632; x = (p % 1632) / 4; if (s == 1) x = 407 - x;
    h = x / NCOLH; n = h == 0 ? NCOLH - 1 - x : x - NCOLH;
    g = 0; for (int k = 1; k < NSG; k++) if (n >= hub_hi(k)) g = k;
    return ((s * NHALF + h) * NSG + g) * NTC + 2 * ((p / 2) % 2) + (2 * n >= hub_hi(g) + hub_hi(g + 1) ? 1 : 0);
  endfunction
endpackage

// hub to strip centre: the legs beside the activation trunk's
module lt_lcmd_legs import lt_abus_pkg::*; #(parameter int W = 16, LEGS = LEG) (input logic clk, input logic [W-1:0] d, output logic [W-1:0] q);
  logic [LEGS:0][W-1:0] l;
  assign l[0] = d; assign q = l[LEGS];
  for (genvar k = 0; k < LEGS; k++) begin : g_l
    logic [W-1:0] m, r;
    always_ff @(negedge clk) m <= l[k];
    always_ff @(posedge clk) r <= m;
    assign l[k+1] = r;
  end
endmodule

// one half strip. CRNREG 1: the corner register stands here. 0: d is the output register of the strip's down FIFO (lt_xbr), which takes the corner's place in this chain and in the act trunk alike.
module lt_lcmd_half import lt_abus_pkg::*; import lt_lcmd_pkg::*; #(parameter int W = 16, parameter logic [W-1:0] RSM = W'(3), parameter bit CRNREG = 1'b1, parameter int LEGS = LEG) (
  input  logic [NSG-1:0] clk, input logic [NSG-1:1] ckm, input logic [W-1:0] d,
  output logic [NSG-1:0][NTC-1:0][W-1:0] q, output logic [NSG-1:0][W-1:0] gop);
  logic [NSG-1:0][W-1:0] t;
  if (CRNREG) begin : g_crn
    logic [W-1:0] c;
    always_ff @(posedge clk[0]) c <= d;
    assign t[0] = c;
  end else begin : g_fifo
    assign t[0] = d;
  end
  for (genvar n = 1; n < NSG; n++) begin : g_hop
    logic [W-1:0] m, r;
`ifdef LC_MUT_NOMID
    if (n == 5) assign m = t[n-1]; else                                  // planted: hop 5 without the holding flop
`endif
    always_ff @(negedge ckm[n]) m <= t[n-1];
    always_ff @(posedge clk[n]) r <= m;
    assign t[n] = r;
  end
  for (genvar n = 0; n < NSG; n++) begin : g_seg
    localparam int NP = NSG - 1 - n;                                     // pads: every segment sees the same clock
    if (LEGS + CRN + n + NP + 1 != LCN) begin : g_stop lt_lcmd_count_differs_from_act_trunk u_stop (); end
    logic [NP:0][W-1:0] p; logic [NTC-1:0][W-1:0] o; logic [W-1:0] g, x;
    assign p[0] = t[n];
    for (genvar k = 0; k < NP; k++) begin : g_p
      logic [W-1:0] r;
      always_ff @(posedge clk[n]) r <= p[k];
      assign p[k+1] = r;
    end
`ifdef LC_MUT_LATE
    logic late;
    always_ff @(posedge clk[n]) late <= p[NP][`LC_MUT_LATE];
`endif
    always_comb begin
      x = p[NP];
`ifdef LC_MUT_SHORT
      if (n == 4) x[B_KIND] = p[NP-1][B_KIND];                           // planted: one word a register short in segment 4
`endif
`ifdef LC_MUT_LATE
      if (n == 9) x[`LC_MUT_LATE] = late;                                // planted: the engine reset (bit given by the bench) one register more in segment 9
`endif
    end
    always_ff @(posedge clk[n]) begin
      for (int c = 0; c < NTC; c++) o[c] <= x;
      g <= ~(x & o[0]) & RSM;
    end
    assign q[n] = o; assign gop[n] = g;
  end
endmodule

// whole die on one clock (today's die text): three strips, two halves. With one clock a strip (D1409) the die top uses legs, FIFO and lt_lcmd_half itself.
module lt_lcmd import lt_abus_pkg::*; import lt_lcmd_pkg::*; #(parameter int W = 16, parameter logic [W-1:0] RSM = W'(3)) (
  input  logic clk, input logic [W-1:0] d, output logic [NSTRIP*NHALF*NSG*NTC-1:0][W-1:0] q, output logic [NSTRIP*NHALF*NSG-1:0][W-1:0] gop);
`ifdef LC_MUT_LEG
  localparam int LG = LEG - 1;                                           // planted: must stop the elaboration
`else
  localparam int LG = LEG;
`endif
  for (genvar s = 0; s < NSTRIP; s++) begin : g_s
    logic [W-1:0] e;
    lt_lcmd_legs #(.W(W), .LEGS(LG)) u_l (.clk, .d, .q(e));
    for (genvar h = 0; h < NHALF; h++) begin : g_h
      lt_lcmd_half #(.W(W), .RSM(RSM), .LEGS(LG)) u_h (.clk({NSG{clk}}), .ckm({(NSG-1){clk}}), .d(e),
        .q(q[(s*NHALF+h)*NSG*NTC +: NSG*NTC]), .gop(gop[(s*NHALF+h)*NSG +: NSG]));
    end
  end
endmodule
