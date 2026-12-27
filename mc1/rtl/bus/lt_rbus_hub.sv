// lt_rbus_hub.sv (owner 326, 22 Dec 2026, D1451, D1409): hub end of the result bus: crossing, one lt_rbus_rx a strip, and the START of all three, which no die text made before.
// A half beat has no mark of its own (low / high); lt_rbus_rx toggles and start sets the phase, so a start one clk off swaps the halves of every beat. The hub counts the start from its own fd_cl_load:
//   FLEAD + LB   the load stands at the port of the beat registers (trunk word, station pad), L time
//   + XDN        the trunk word crossed down
//   + NREG 1     the beat register takes the load in its own flop (lt_fcnode ld); its n_ld is s_ld of the chains
//   + HOPS       SHOPS sender registers behind the chain's first register, that is chain register 0 and the 22 legs
//   + XUP        up FIFO; its output register IS the end register, number HOPS + 1 behind s_ld
// = FLEAD + WAYH + NREG + HOPS = 27 + 26 + 1 + 23 = 77 (374: LEG 11; fd_cl_load leaves 2 clk earlier, so the beat comes in the same clk as with 25 and 75). One count at every clock phase, because the answer comes back through the up FIFO (D1451). WAYS321 says 74: the flop of lt_fcnode was not in it.
// The numbers of the bus stand in lt_rbus_pkg and nowhere else. Senders: lt_rbus_slot #(.HOPS(SHOPS), .PADS(SPADS)) in strip 1, lt_rbus_half #(.HOPS(SHOPS)) in strips 0 and 2: their slot tables do not move.
// ABUS_XC 0 (merge step, one clock): the bundle carries the bare word on m[0], one plain flop here is the end register; the count is one more than the formula because XUP is 0 then.
// err[2:0]: the two halves of a beat of that strip do not belong together (valid or tag differ): start and bus are out of step. err[5:3]: FIFO. Sticky.
// Compile after lt_abus_pkg.sv, lt_xstart.sv, lt_abus.sv.
package lt_rbus_pkg;
  localparam int RLEGS = 22, HOPS = RLEGS + 1, PADS = 3, ND = 14, TG = 16, HW = 1 + TG + 256, RW = 2 * HW, NREG = 1;   // D1393: 22 legs + end; strip 1: 2 legs + end behind its chain
  localparam int SHOPS = HOPS - 1, SPADS = PADS - 1;                    // the end register stands at the hub
  function automatic int stn(input int flead); return flead + lt_abus_pkg::WAYH + NREG + HOPS + (lt_abus_pkg::XUP == 0 ? 1 : 0); endfunction
endpackage

module lt_rbus_up import lt_rbus_pkg::*; (                              // hub end of the strip, strip clock
  input  logic clk, input logic rst_n, input logic [1:0] o_vld, input logic [1:0][TG-1:0] o_tag, input logic [1:0][255:0] o_d, output logic [5:0][RW:0] m);
  wire [RW-1:0] w = {o_vld[1], o_tag[1], o_d[1], o_vld[0], o_tag[0], o_d[0]};
  if (lt_abus_pkg::XUP != 0) begin : g_x lt_xbw #(.W(RW), .DEP(6)) u_w (.clk, .rst_n, .d(w), .m); end
  else begin : g_d assign m[0] = {1'b0, w}; end
endmodule

module lt_rbus_hub import lt_rbus_pkg::*; #(parameter int FLEAD = lt_ftrunk_pkg::LEAD) (
  input  logic clk, input logic rst_n,
  input  logic rst_r_n,                                                 // read pointers, from lt_xgo_h
  input  logic cl_load,                                                 // lti_lctl fd_cl_load, the same wire that goes into lt_ftx
  input  logic [2:0][5:0][RW:0] m,
  output logic [2:0] cb_vld, output logic [2:0][TG-1:0] cb_tag, output logic [2:0][511:0] cb_d, output logic [5:0] err);
`ifdef RBH_MUT_EARLY
  localparam int ST = stn(FLEAD) - 1;                                   // planted: start one clk early
`elsif RBH_MUT_LATE
  localparam int ST = stn(FLEAD) + 1;                                   // planted: start one clk late
`else
  localparam int ST = stn(FLEAD);
`endif
  logic [ST:1] sr; always_ff @(posedge clk) sr <= {sr[ST-1:1], cl_load} & {ST{rst_n}};
  wire start = sr[ST];
  logic hi; wire h = hi & ~start; always_ff @(posedge clk) hi <= rst_n & ~h;   // the same phase as in lt_rbus_rx, for the check only
  for (genvar s = 0; s < 3; s++) begin : g_s
    logic [RW-1:0] w; logic fe;
    if (lt_abus_pkg::XUP != 0) begin : g_x lt_xbr #(.W(RW), .DEP(6), .RD(lt_abus_pkg::XRD_UP)) u_r (.clk, .rst_n(rst_r_n), .m(m[s]), .q(w), .err(fe)); end
    else begin : g_d always_ff @(posedge clk) begin w <= m[s][0][RW-1:0]; if (!rst_n) begin w[HW-1] <= 1'b0; w[RW-1] <= 1'b0; end end assign fe = 1'b0; end
    wire [1:0] v = {w[RW-1], w[HW-1]}; wire [1:0][TG-1:0] t = {w[HW+256 +: TG], w[256 +: TG]};
    lt_rbus_rx #(.TG(TG)) u_rx (.clk, .rst_n, .start, .i_vld(v), .i_tag(t), .i_d({w[HW +: 256], w[0 +: 256]}), .cb_vld(cb_vld[s]), .cb_tag(cb_tag[s]), .cb_d(cb_d[s]));
    logic [1:0] pv; logic [1:0][TG-1:0] pt; logic e;
    always_ff @(posedge clk) begin
      pv <= v; pt <= t;
      e <= rst_n & h & ((pv != v) | (v[0] & pt[0] != t[0]) | (v[1] & pt[1] != t[1]));
      err[s] <= rst_n & (err[s] | e); err[3+s] <= rst_n & (err[3+s] | fe);
    end
  end
endmodule
