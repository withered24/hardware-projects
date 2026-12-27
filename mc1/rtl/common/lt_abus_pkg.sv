// lt_abus_pkg.sv (owner 321, 22 Dec 2026, D1447): the ONE package of the way hub -> engine pin. Text of 259's lt_abus.sv 5b7f378a, moved into its own file; compile it first, no other file may hold a copy.
// Version 2b = version 2 + ROMPAD (D1464). Version 2 (D1448). ED = the lead of the early group, ONE constant for lt_abus, lti_lctl LAG, lti_lramp LAG, ROM strips and fold control; nobody has a default of his own, lt_waychk.sv compares them.
// The defaults here are THE DIE: ED 8, crossing in (ABUS_XC 1). A merge step before the split or before D1409 says so on its command line: -DABUS_ED=0, -DABUS_XC=0.
package lt_abus_pkg;
  localparam int NSTRIP = 3, NHALF = 2, NSIDE = 2, NSG = 10, NCP = 4, NCOLH = 204;
`ifndef ABUS_LEG
`define ABUS_LEG 10
`endif
`ifndef ABUS_ED
`define ABUS_ED 8
`endif
  localparam int ED = `ABUS_ED;                                         // cycles the early group is ahead; 0 = one group (the text of owner 160)
  localparam int LEG = `ABUS_LEG, CRN = 1, LB = LEG + CRN + (NSG - 1) + 1;      // legs, corner, trunk hops, tap = 21
  // D1447, THE count hub flop -> engine pin: LB. Chain (lt_lcmd), act trunk and fold trunk (lt_ftrunk WAY) = LB; ROM strip head -> foot = LB - LEG.
  // CROSSING (lt_xstart.sv, DEP 6, RD 2 each way; RD 1 breaks the window either way). XDN = clocks the down FIFO adds (its output register takes the corner's place), XUP = clocks the up FIFO adds to a way back
  // (RD + 1; a way back that gives the FIFO one of its own registers counts itself 1 shorter). Whatever crosses together keeps LB.
  // ONE WAY is no number on the hub's clock: 12 to 14 clk for 11 + XDN = 13, by phase, start and drift. THERE AND BACK through the up FIFO is one number at every phase, because the hub reads the answer by its own count.
  // WAYH: hub flop -> engine pin -> hub, without the registers of the way back itself. Only for answers that come through the up FIFO. A signal that comes back through two flops moves by a clock: levels only.
`ifndef ABUS_XC
`define ABUS_XC 1
`endif
  localparam int XRD_DN = 2, XRD_UP = 2, XDN = `ABUS_XC ? XRD_DN : 0, XUP = `ABUS_XC ? XRD_UP + 1 : 0, XRD = XDN + XUP, WAYH = LB + XRD;
  // Version 2b (owner 327, D1464): registers of the ROM strip from its port to a foot. Corner, hops, tap = LB - LEG; with the crossing the corner is the output flop of lt_xbr, outside the strip: one less. lti_rom_cols PAD takes it from here.
  localparam int ROMPAD = LB - LEG - (XDN != 0 ? 1 : 0);
  localparam int DW = 512, STW = 7, CTW = STW + 5, SW = DW + CTW;       // {strobes C1 C0 B1 B0 A2 A1 A0, hold, index 4, 16 words}
  // columns a trunk segment, counted from the hub end: NW0 for the first two, 20 or so for the rest (owner 245: the early capture group ends at 2 x NW0 = column 40, D1391)
`ifdef ABUS_MUT_LINE
  localparam int NW0 = 21;                                              // planted: the line at column 42
`else
  localparam int NW0 = 20;
`endif
  // 270 (D1406, place270): the full half strip has segments of an EVEN number of columns, because the taps stand every second column
  function automatic int hub_hi(input int n);
`ifdef ABUS_MUT_EDGE
    if (n == 10) return 203;                                            // planted: the outermost column has no copy
`endif
    if (NCOLH == 204 && NSG == 10 && NW0 == 20)
      case (n) 0: return 0; 1: return 20; 2: return 40; 3: return 60; 4: return 80; 5: return 102; 6: return 122; 7: return 142; 8: return 162; 9: return 184; default: return 204; endcase
    return n <= 2 ? n * NW0 : 2 * NW0 + (NCOLH - 2 * NW0) * (n - 2) / (NSG - 2);
  endfunction
  // first column (from the west) of segment sg of a half strip; the hub end is east in half 0, west in half 1
  function automatic int seg_lo(input int h, input int sg); return h == 0 ? NCOLH - hub_hi(NSG - sg) : hub_hi(sg); endfunction
  function automatic int cp_lo(input int h, input int sg, input int c); return seg_lo(h, sg) + (seg_lo(h, sg + 1) - seg_lo(h, sg)) * c / NCP; endfunction
  function automatic int wire_ac(input int j);            return ((j % 32) / 4) * 2 + j % 2; endfunction
endpackage
