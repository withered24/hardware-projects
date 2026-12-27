// lt_hostio (owner 164; split by owner 203, D1293 c, d, e): the host path of one die. Same ports to the die as before, plus the calibration and
// PERST# pins. Three parts at three places and a registered link between them; one per die (same netlist).
//   lt_hosthub  in the hub beside the PLL: lt_rstseq, lt_stripcfg, the thermal sensor placeholder, the hub end of the link
//   lt_hostfar  south-east, beside the PCIe PHY: lt_host and the PCIe placeholders, the host end of the link
//   lt_hostld   beside lti_bload in the C2C link box, x 23,316 y 16,250 (191, 204): the end of the embedding stream
// STAGES (owner 286, kit-high wires, 241_lag2): against the clock 0.549 mm a stage, with it 0.823 on M4 / 0.917 on M7 with hold cells. 24.9 mm host to hub
// [derived]: NU 47, ND 30. Host to loader 15 mm: NS 29, NSB 17. Hub to loader 9.9 mm: NL 12. One stage more than the length needs where a gate ends the way.
// SD 16 words over a loop of about 51 clocks: 0.3 beats a clock, about 0.08 s for the whole embedding, once at boot [derived].
module lt_hostio #(parameter int NU = 47, parameter int ND = 30, parameter int NS = 29, parameter int NSB = 17, parameter int NL = 12,
                   parameter int CD = 4, parameter int TD = 4, parameter int SD = 16) (
  input  logic clk, input logic por_n, input logic pll_lock, output logic core_rst_n,
  input  logic core_up,             // hub leaf of the reset tree: the core has really left reset (owner 193)
  output logic h_cmd_valid, input logic h_cmd_ready, output logic [3:0] h_cmd_op, output logic [31:0] h_cmd_data,
  input  logic h_tok_valid, output logic h_tok_ready, input logic [16:0] h_tok_id, input logic [17:0] h_tok_pos,
  input  logic h_busy, input logic [15:0] h_err, input logic [3:0] x_err, input logic halted, input logic [17:0] err_code, input logic [31:0] err_stk, input logic [47:0] lk_cnt, input logic [9:0] boot_st,
  output logic hs_valid, input logic hs_ready, output logic [255:0] hs_data, output logic hs_last,
  input  logic is_b, input logic lk_up, input logic lk_bad, input logic [6:0] dst, input logic [16:0] p_st, output logic [15:0] sta, output logic io_up,   // lt_lkrst (owner 234)
  // frame and strip settings (owner 169, D1210)
  output logic good, output logic lock_s, output logic cold_rst, output logic cfg_load, output logic [31:0] sc_live, input logic ln_ok,
  input  logic perst_n,             // PERST# pin of the PCIe slot, core side of its pad cell; goes to the PCIe placeholder only
  inout  wire  CAL,                 // calibration resistor pin of the PCIe PHY
  inout  wire  [71:0] PAD
);
  localparam int UW = 72, DW = 75;
  logic [UW-1:0] u0, u1;
  logic [DW-1:0] d0, d1;
  logic          s_v0, s_v1, s_cr0, s_cr1, s_up0, s_up1, s_ov0, s_ov1, cu_l;
  logic [256:0]  s_d0, s_d1;
  // the hub end brings out only the 20 setting bits that exist (kit-clean, D232: no constant output bits); the unused bits of the word are put back here
  logic [19:0]   sc_st;
  assign sc_live = {1'b0, sc_st[19:13], 10'd0, sc_st[12:11], 1'b0, sc_st[10:0]};
  lt_hosthub #(.NU(NU), .ND(ND), .CD(CD), .TD(TD)) u_hub (.*, .u(u1), .d(d0));
  lt_pipe #(.W(UW),  .N(NU))  u_pu (.clk, .d(u0), .q(u1));
  lt_pipe #(.W(DW),  .N(ND))  u_pd (.clk, .d(d0), .q(d1));
  lt_hostfar #(.NU(NU), .ND(ND), .CD(CD), .TD(TD), .SD(SD)) u_far (.clk, .u(u0), .d(d1), .s_v(s_v0), .s_d(s_d0), .s_cr(s_cr1), .s_up(s_up1), .s_ov(s_ov1), .perst_n, .CAL, .PAD);
  lt_pipe #(.W(258), .N(NS))  u_ps (.clk, .d({s_v0, s_d0}), .q({s_v1, s_d1}));
  lt_pipe #(.W(3),   .N(NSB)) u_pb (.clk, .d({s_cr0, s_up0, s_ov0}), .q({s_cr1, s_up1, s_ov1}));
  lt_pipe #(.W(1),   .N(NL))  u_pl (.clk, .d(core_up), .q(cu_l));
  lt_hostld #(.T(NS + NSB + 4), .SD(SD)) u_ld (.clk, .rst_n(cu_l), .s_v(s_v1), .s_d(s_d1), .s_cr(s_cr0), .s_up(s_up0), .s_ov(s_ov0), .hs_valid, .hs_ready, .hs_data, .hs_last);
endmodule

module lt_hosthub #(parameter int NU = 47, parameter int ND = 30, parameter int CD = 4, parameter int TD = 4) (
  input  logic clk, input logic por_n, input logic pll_lock, output logic core_rst_n, input logic core_up,
  output logic h_cmd_valid, input logic h_cmd_ready, output logic [3:0] h_cmd_op, output logic [31:0] h_cmd_data,
  input  logic h_tok_valid, output logic h_tok_ready, input logic [16:0] h_tok_id, input logic [17:0] h_tok_pos,
  input  logic h_busy, input logic [15:0] h_err, input logic [3:0] x_err, input logic halted, input logic [17:0] err_code, input logic [31:0] err_stk, input logic [47:0] lk_cnt, input logic [9:0] boot_st,
  input  logic is_b, input logic lk_up, input logic lk_bad, input logic [6:0] dst, input logic [16:0] p_st, output logic [15:0] sta, output logic io_up,   // lt_lkrst (owner 234)
  output logic good, output logic lock_s, output logic cold_rst, output logic cfg_load, output logic [19:0] sc_st, input logic ln_ok,   // sc_st = {gate_cfg 7, strap_rel 2, strip_cfg 11}
  input  logic [71:0] u, output logic [74:0] d
);
  logic        h_srst, rst_req, soft_rst, io_rst_n, ld, sc_we, e_up, e_ld, up, c_v, c_cr, c_ov, t_cr, t_v, t_idle, ts_vld;
  logic [31:0] sc_wd, sc_sh, sc_live, w;
  logic [35:0] c_d;
  logic [34:0] t_d;
  logic [11:0] ts_val;
  logic [2:0]  ix;
  assign {h_srst, sc_we, sc_wd, c_v, c_d, t_cr} = u;
  assign soft_rst = h_srst || rst_req;
  assign io_up = io_rst_n;
  lt_lkrst u_lkr (.*);
  lt_rstseq #(.HOLD(64), .LAT(18)) u_rst (.*);   // LAT = lt_rsttree N
  lt_stripcfg u_cfg (.rst_n(io_rst_n), .we(sc_we), .wd(sc_wd), .sh(sc_sh), .live(sc_live), .*);
  assign sc_st = {sc_live[30:24], sc_live[13:12], sc_live[10:0]};              // the bits of MSK in lt_stripcfg.sv, in order; a new setting bit must be added here too
  LT_TSENS u_ts (.clk, .rst_n(io_rst_n), .val(ts_val), .vld(ts_vld));      // PLACEHOLDER (D1293 e); nothing on the die acts on the value
`ifdef L_NODRAIN
  lt_lkup #(.T(1)) u_up (.clk, .rst_n(core_up), .up);                      // negative only: opens before the old words have arrived
`else
  lt_lkup #(.T(NU + ND + 4)) u_up (.clk, .rst_n(core_up), .up);
`endif
  lt_lkrx #(.W(36), .D(CD)) u_c (.clk, .up, .f_v(c_v), .f_d(c_d), .m_valid(h_cmd_valid), .m_ready(h_cmd_ready), .m_data({h_cmd_op, h_cmd_data}), .cr(c_cr), .ovf(c_ov));
  lt_lktx #(.W(35), .D(TD)) u_t (.clk, .up, .s_valid(h_tok_valid), .s_ready(h_tok_ready), .s_data({h_tok_pos, h_tok_id}), .f_v(t_v), .f_d(t_d), .cr(t_cr), .idle(t_idle));
  // slow status words, one a clock in turn: static or sticky values, at most 8 + ND + 1 clocks old at the host block
  always_ff @(posedge clk) begin
    ix <= !io_rst_n ? 3'd0 : ix + 3'd1;
    case (ix)
      3'd0:    w <= {8'd0, e_ld, e_up, ln_ok, halted, x_err, h_err};
      3'd1:    w <= {14'd0, err_code};        // lt_errw has 18 bits (entry BU); lt_host puts them at their places
      3'd2:    w <= err_stk;
      3'd3:    w <= sc_sh;
      3'd4:    w <= sc_live;
      3'd5:    w <= {c_ov, p_st[16:2], ts_vld, 1'b0, p_st[1:0], ts_val};
      3'd6:    w <= lk_cnt[31:0];
      default: w <= {6'd0, boot_st, lk_cnt[47:32]};
    endcase
  end
  logic [2:0] ix_q;
  logic       io_q, up_q, by_q, cr_q;
  always_ff @(posedge clk) begin ix_q <= ix; io_q <= io_rst_n; up_q <= up; by_q <= h_busy; cr_q <= c_cr; end
  // busy, credit and token leave in the order in which they arose: cr_q rises in the clock in which by_q shows the command, never earlier
`ifdef L_BUSY
  assign d = {io_q, up_q, 1'b0, cr_q, t_v, t_d, ix_q, w};                 // negative only: busy level lost
`else
  assign d = {io_q, up_q, by_q, cr_q, t_v, t_d, ix_q, w};
`endif
endmodule

module lt_hostfar #(parameter int NU = 47, parameter int ND = 30, parameter int CD = 4, parameter int TD = 4, parameter int SD = 16) (
  input  logic clk, output logic [71:0] u, input logic [74:0] d,
  output logic s_v, output logic [256:0] s_d, input logic s_cr, input logic s_up, input logic s_ov,
  input  logic perst_n, inout wire CAL, inout wire [71:0] PAD
);
  // An access that follows a write to CTRL or to the strip settings waits STALL clocks, so the host never reads a status older than its own write.
  // By then the core reset it asked for shows here, and it has not ended yet.
  localparam int STALL = 128, SEEN = NU + ND + 26;
  if (STALL < SEEN || STALL >= SEEN - 8 + 64) $error("lt_hostfar: STALL does not fit the number of stages");
  logic io_rst_n, up, by, c_cr, t_v, c_v, t_cr, t_ov, c_idle, core_ok, core_rst_n, soft_rst, sc_we, sc_we_q, link_up, mm_valid, mm_ready, mm_we, mm_rvalid;
  logic st_valid, st_ready, st_last, st_abort, irq, h_cmd_valid, h_cmd_ready, h_tok_valid, h_tok_ready, h_busy, hs_valid, hs_ready, hs_last, s_idle;
  logic [1:0]   pq;
  logic [2:0]   ix;
  logic [3:0]   h_cmd_op, x_err;
  logic [4:0]   mm_addr;
  logic [15:0]  h_err;
  logic [16:0]  h_tok_id;
  logic [17:0]  h_tok_pos;
  logic [31:0]  h_cmd_data, w, mm_wdata, mm_rdata, wd_q, w0, w1, w2, w3, w4, w5, w6, w7, err_stk, health;
  logic [17:0]  err_code;
  logic [16:0]  peer_st;
  logic [34:0]  t_d;
  logic [35:0]  c_d;
  logic [255:0] st_data, hs_data;
  logic [159:0] pp_tx, pp_rx;
  assign {io_rst_n, up, by, c_cr, t_v, t_d, ix, w} = d;
  assign u = {soft_rst, sc_we_q, wd_q, c_v, c_d, t_cr};
  assign core_ok = up && io_rst_n;
  assign core_rst_n = core_ok;
  always_ff @(posedge clk) begin
    sc_we_q <= sc_we && io_rst_n; if (sc_we) wd_q <= mm_wdata;
    pq <= {pq[0], perst_n};
    if (!core_ok) begin w0 <= '0; w1 <= '0; w2 <= '0; w6 <= '0; w7 <= '0; end
    else begin if (ix == 3'd0) w0 <= w; if (ix == 3'd1) w1 <= w; if (ix == 3'd2) w2 <= w; if (ix == 3'd6) w6 <= w; if (ix == 3'd7) w7 <= w; end
    if (!io_rst_n) begin w3 <= '0; w4 <= '0; w5 <= '0; end
    else begin if (ix == 3'd3) w3 <= w; if (ix == 3'd4) w4 <= w; if (ix == 3'd5) w5 <= w; end
  end
  assign err_code = w1[17:0];
  assign err_stk  = w2;
  assign h_err    = w0[15:0];
  assign x_err    = w0[19:16];
  assign health   = {w5[31] || t_ov || s_ov, 15'd0, w5[15], 3'd0, w5[11:0]};
  assign peer_st  = {w5[30:16], w5[13:12]};             // word 0F: state of the other die
  // busy as the host must see it: also while a command is still on its way or a token has not reached the token queue yet
`ifdef L_BUSY2
  assign h_busy   = !core_ok || by || h_tok_valid;                         // negative only: a command on its way is not counted
`else
  assign h_busy   = !core_ok || by || !c_idle || h_tok_valid;
`endif
  lt_lktx #(.W(36), .D(CD)) u_c (.clk, .up(core_ok), .s_valid(h_cmd_valid), .s_ready(h_cmd_ready), .s_data({h_cmd_op, h_cmd_data}), .f_v(c_v), .f_d(c_d), .cr(c_cr), .idle(c_idle));
  lt_lkrx #(.W(35), .D(TD)) u_t (.clk, .up(core_ok), .f_v(t_v), .f_d(t_d), .m_valid(h_tok_valid), .m_ready(h_tok_ready), .m_data({h_tok_pos, h_tok_id}), .cr(t_cr), .ovf(t_ov));
  lt_lktx #(.W(257), .D(SD)) u_s (.clk, .up(s_up && core_ok), .s_valid(hs_valid), .s_ready(hs_ready), .s_data({hs_last, hs_data}), .f_v(s_v), .f_d(s_d), .cr(s_cr), .idle(s_idle));
  lt_host #(.STALL(STALL)) u_host (.rst_n(io_rst_n), .halted(w0[20]), .ln_ok(w0[21]), .e_up(w0[22]), .e_ld(w0[23]), .sc_sh(w3), .sc_live(w4), .lk_cnt({w7[15:0], w6}), .boot_st(w7[25:16]), .*);
  LT_PCIE_PROT u_prot (.rst_n(io_rst_n), .perst_n(pq[1]), .*);
  LT_PHY_PCIE5X4 u_phy (.clk, .rst_n(io_rst_n), .pp_tx, .pp_rx, .PAD, .CAL);
endmodule

module lt_hostld #(parameter int T = 50, parameter int SD = 16) (
  input  logic clk, input logic rst_n, input logic s_v, input logic [256:0] s_d, output logic s_cr, output logic s_up, output logic s_ov,
  output logic hs_valid, input logic hs_ready, output logic [255:0] hs_data, output logic hs_last
);
  lt_lkup #(.T(T)) u_up (.clk, .rst_n, .up(s_up));
  lt_lkrx #(.W(257), .D(SD)) u_s (.clk, .up(s_up), .f_v(s_v), .f_d(s_d), .m_valid(hs_valid), .m_ready(hs_ready), .m_data({hs_last, hs_data}), .cr(s_cr), .ovf(s_ov));
endmodule
