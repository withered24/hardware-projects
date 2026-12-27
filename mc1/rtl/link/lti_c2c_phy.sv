// lti_c2c_phy.sv (owner 169, 21 Dec 2026): die-to-die PHY wrapper. NMOD + NSP placeholder macros LT_PHY_C2C (lt_phy.lef, D203), one per
// module word, behind goss_xl's lo_* / li_* (lt-c2c-link-spec 12: this wrapper owns the alignment between the modules and the 0 on
// parked modules; lane deskew, word alignment and the phase FIFOs are inside the PHY, which is lclk-synchronous, D22).
// Alignment: a word of an active module waits until every active module has its word (AD deep). 0 cycles when the modules are level,
// else the largest skew. A word that waits more than AD cycles has lost its partners: al_err, sticky until rst_n; ph_done then
// drops, which goss_lt_ctop reports as a link fault. lm_act (goss_xl_tx) names the same physical modules for both directions.
module lti_c2c_phy #(parameter int FW = 2048, parameter int NMOD = 4, parameter int NSP = 1, parameter int NPAD = 44,
                     parameter int AD = 4, localparam int NM = NMOD + NSP, localparam int MW = FW / NMOD, localparam int PW = NM * MW) (
  input  logic               clk,
  input  logic               rst_n,       // alignment logic
  input  logic               phy_rst_n,   // the PHYs (D1375): die A its core reset, die B only the reset of the chip, so its link stays alive
  input  logic               lo_valid,
  input  logic [PW-1:0]      lo_data,
  output logic               li_valid,
  output logic [PW-1:0]      li_data,
  output logic               ph_done,
  output logic [NM-1:0]      lm_up,
  input  logic [NM-1:0]      lm_act,
  inout  wire  [NM-1:0]      cal,       // calibration resistor pin, one a PHY (D1293 e)
  inout  wire  [NM*NPAD-1:0] pad
);
  localparam int AW = $clog2(AD);
  logic [NM-1:0] pv, pd, have;
  logic [AW:0]   age;
  logic          al_err, run, go;
  assign run      = &pd;
  assign ph_done  = run && !al_err;
`ifdef PHY_MUT_NOALIGN
  assign go       = |(pv & lm_act);
`else
  assign go       = (&(have | ~lm_act)) && (|lm_act);
`endif
  assign li_valid = go;
  always_ff @(posedge clk) begin
    if (!rst_n || !run) age <= '0;
    else if (go || !(|have)) age <= '0;
    else if (age != (AW+1)'(AD)) age <= age + 1'b1;
    if (!rst_n) al_err <= 1'b0;
`ifndef PHY_MUT_NOAGE
    else if (run && (|have) && !go && age == (AW+1)'(AD)) al_err <= 1'b1;
`endif
  end
  for (genvar m = 0; m < NM; m++) begin : g_m
    logic [MW-1:0] rd, q [AD];
    logic [AW-1:0] wp, rp;
    logic [AW:0]   n;
    wire push = pv[m] && lm_act[m] && run;
    wire pop  = go && lm_act[m];
    LT_PHY_C2C u_phy (.clk, .rst_n(phy_rst_n), .lo_valid(lo_valid && lm_act[m]), .lo_data(lo_data[MW*m +: MW]), .li_valid(pv[m]), .li_data(rd),
      .lm_act(lm_act[m]), .lm_up(lm_up[m]), .ph_done(pd[m]), .PAD(pad[NPAD*m +: NPAD]), .CAL(cal[m]));
    `ifndef SYNTHESIS   // event 3 (D1468): in its reset the PHY holds ph_done and li_valid at 0 (PHY_SHEET325, R5)
    lt_pwrchk #(.W(2)) u_pwr (.clk, .rst_n(phy_rst_n), .z({pd[m], pv[m]}));
    `endif
    assign have[m] = push || (n != '0);
    assign li_data[MW*m +: MW] = ((n != '0) ? q[rp] : rd) & {MW{pop}};
    always_ff @(posedge clk) begin
      if (push) q[wp] <= rd;
      if (!rst_n || !run) begin wp <= '0; rp <= '0; n <= '0; end
      else begin
        if (push) wp <= wp + 1'b1;
        if (pop)  rp <= rp + 1'b1;
        n <= n + (AW+1)'(push) - (AW+1)'(pop);
      end
    end
  end
endmodule
