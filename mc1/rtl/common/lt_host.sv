// lt_host: our half of the host path (owner 164). CSRs, command queue -> goss_host_if h_cmd_*, token queue <- h_tok_*, and the
// embedding stream -> lti_bload (hs_*, l162/bl). The PCIe protocol is behind LT_PCIE_PROT (placeholder).
// Register map (32-bit words, mm_addr = word address):
//   00 R  ID 4C543031            01 R  STATUS (below)         02 W  CTRL [0] soft reset of the core [1] clear overflow
//   03 RW SCRATCH                04 R  TOKEN [31] valid [16:0] id; a read pops it     05 R  position of the token last popped
//   06 RW strip settings (lt_stripcfg.sv has the fields; whole word, live after the next core reset)   07 R  the live settings
//   STATUS [25] lanes up [24] lanes not up in time [23] settings not loaded (owner 169, D1210)
//   09 R  ERR [15:0] h_err (goss_lt_host_if) [19:16] x_err       10-1F W  command op = address[3:0], data = h_cmd_data
//   0A R  first error and error codes, 0B R  sticky errors, both per die, cleared only by a core reset, readable while halted (lt_errw.sv, D1284)
//   0C R  C2C link [31:16] bad frames [15:0] replays, 0D R  [15:0] duplicates (and [25:16], next line): a link that repairs itself shows only here, x_err comes after the last replay
//        0D [23:16] parameter store {code, bank}: the bank waited for or at fault, [24] parameters good, [25] embedding table loaded (D1307)
//   Embedding load: the host streams one header beat + the rows (lti_bload); STATUS busy [29] stays 1 until it ends.
// Reads of 04 have a side effect: the host must map this window non-prefetchable.
//   0E R  die health: [31] fault of the registered link, [15] temperature valid, [11:0] thermal sensor code (placeholder, D1293 e; nothing acts on it)
// An access after a write to 02 or 06 waits STALL clocks: the hub is that far away (lt_hostio.sv, owner 203).
module lt_host #(parameter int CQ = 16, parameter int TQ = 16, parameter int STALL = 128) (
  input  logic         clk,
  input  logic         rst_n,             // io_rst_n
  input  logic         core_rst_n,
  output logic         soft_rst,
  // LT_PCIE_PROT
  input  logic         link_up,
  input  logic         mm_valid,
  output logic         mm_ready,
  input  logic         mm_we,
  input  logic [4:0]   mm_addr,
  input  logic [31:0]  mm_wdata,
  output logic         mm_rvalid,
  output logic [31:0]  mm_rdata,
  input  logic         st_valid,
  output logic         st_ready,
  input  logic [255:0] st_data,
  input  logic         st_last,
  output logic         st_abort,          // core in reset: the placeholder drops the stream in progress
  output logic         irq,
  // die: host port of lt_die_integ
  output logic         h_cmd_valid,
  input  logic         h_cmd_ready,
  output logic [3:0]   h_cmd_op,
  output logic [31:0]  h_cmd_data,
  input  logic         h_tok_valid,
  output logic         h_tok_ready,
  input  logic [16:0]  h_tok_id,
  input  logic [17:0]  h_tok_pos,
  input  logic         h_busy,
  input  logic [15:0]  h_err,
  input  logic [3:0]   x_err,
  input  logic         halted,
  input  logic [17:0]  err_code,           // lt_errw, without its zeros
  input  logic [31:0]  err_stk,
  input  logic [47:0]  lk_cnt,             // {n_dup, n_frame, n_retry} of the C2C link
  input  logic [9:0]   boot_st,            // {emb_loaded, prom_ok, prom_stat}
  input  logic [16:0] peer_st,
  input  logic [31:0]  health,
  // strip settings and start-up watch (lt_stripcfg)
  output logic         sc_we,
  input  logic [31:0]  sc_sh,
  input  logic [31:0]  sc_live,
  input  logic         ln_ok,
  input  logic         e_up,
  input  logic         e_ld,
  // embedding row stream to lti_bload
  output logic         hs_valid,
  input  logic         hs_ready,
  output logic [255:0] hs_data,
  output logic         hs_last
);
  localparam int CA = $clog2(CQ), TA = $clog2(TQ);
  localparam int SW = $clog2(STALL + 1);
  logic [SW-1:0] sw;
`ifdef L_STALL
  assign mm_ready = !mm_rvalid;
`else
  assign mm_ready = !mm_rvalid && (sw == '0);    // one access at a time; a read answers on the next clock
`endif
  wire wr = mm_valid && mm_ready && mm_we;
  wire rd = mm_valid && mm_ready && !mm_we;

  logic [35:0]  cq [CQ];
  logic [CA-1:0] cw, cr;
  logic [CA:0]  cn;
  logic [34:0]  tq [TQ];
  logic [TA-1:0] tw, tr;
  logic [TA:0]  tn;
  logic         ovf;
  logic [31:0]  scr;
  logic [17:0]  lpos;
  wire c_wr = wr && mm_addr[4];
`ifdef H_OVF
  wire c_in = c_wr;
`else
  wire c_in = c_wr && !cn[CA];
`endif
  wire c_out = h_cmd_valid && h_cmd_ready;
  wire t_in  = h_tok_valid && h_tok_ready;
  wire t_rd  = rd && (mm_addr == 5'h04) && (tn != '0);
  assign h_cmd_valid = core_rst_n && (cn != '0);
  assign {h_cmd_op, h_cmd_data} = cq[cr];
  assign h_tok_ready = !tn[TA];
  assign sc_we = wr && (mm_addr == 5'h06);
  wire err_any = (|err_stk) || (|h_err) || (|x_err) || ovf || e_up || e_ld || health[31];
  wire [31:0] status = {link_up, halted, h_busy, core_rst_n, err_any, ovf, ln_ok, e_up, e_ld, 2'b0, cn, 3'b0, tn, 8'(CQ)};

  always_ff @(posedge clk) begin
    if (c_in) cq[cw] <= {mm_addr[3:0], mm_wdata};
    if (t_in) tq[tw] <= {h_tok_pos, h_tok_id};
    if (wr && mm_addr == 5'h03) scr <= mm_wdata;
    case (mm_addr)
      5'h00:   mm_rdata <= 32'h4C54_3031;
      5'h01:   mm_rdata <= status;
`ifdef H_SCR
      5'h03:   mm_rdata <= {scr[31:17], scr[17], scr[15:0]};
`else
      5'h03:   mm_rdata <= scr;
`endif
      5'h04:   mm_rdata <= {tn != '0, 14'd0, tq[tr][16:0]};
      5'h05:   mm_rdata <= {14'd0, lpos};
      5'h06:   mm_rdata <= sc_sh;
      5'h07:   mm_rdata <= sc_live;
      5'h09:   mm_rdata <= {12'd0, x_err, h_err};
      5'h0A:   mm_rdata <= {7'd0, err_code[17:13], 5'd0, err_code[12:6], err_code[5], 2'd0, err_code[4:0]};   // [24] live, [23:20] x_err, [14:12] kv, [11:8] cfg, [7] seen, [4:0] number
      5'h0B:   mm_rdata <= err_stk;
      5'h0C:   mm_rdata <= lk_cnt[31:0];
      5'h0D:   mm_rdata <= {6'd0, boot_st, lk_cnt[47:32]};
      5'h0E:   mm_rdata <= health;
      5'h0F:   mm_rdata <= {peer_st[16], 15'd0, peer_st[15:0]};   // the other die, D1379; layout: lt_lkrst
      default: mm_rdata <= 32'd0;
    endcase
    if (t_rd) lpos <= tq[tr][34:17];
    if (!rst_n) begin
      cw <= '0; cr <= '0; cn <= '0; tw <= '0; tr <= '0; tn <= '0; ovf <= 1'b0;
      mm_rvalid <= 1'b0; soft_rst <= 1'b0; irq <= 1'b0; sw <= '0;
    end else begin
      mm_rvalid <= rd;
      if (wr && (mm_addr == 5'h02 || mm_addr == 5'h06)) sw <= SW'(STALL);
      else if (sw != '0) sw <= sw - 1'b1;
      soft_rst  <= wr && (mm_addr == 5'h02) && mm_wdata[0];
`ifdef H_IRQ
      irq <= (tn > (TA+1)'(1)) || err_any;
`else
      irq <= (tn != '0) || err_any;
`endif
      if (c_wr && cn[CA]) ovf <= 1'b1;
      else if (wr && mm_addr == 5'h02 && mm_wdata[1]) ovf <= 1'b0;
      if (!core_rst_n) begin                             // a core reset empties both queues
        cw <= '0; cr <= '0; cn <= '0; tw <= '0; tr <= '0; tn <= '0;
      end else begin
        if (c_in)  cw <= cw + CA'(1);
        if (c_out) cr <= cr + CA'(1);
        cn <= cn + (CA+1)'(c_in) - (CA+1)'(c_out);
        if (t_in)  tw <= tw + TA'(1);
`ifdef H_TOKDUP
        if (t_rd && !t_in) tr <= tr + TA'(1);
`else
        if (t_rd)  tr <= tr + TA'(1);
`endif
        tn <= tn + (TA+1)'(t_in) - (TA+1)'(t_rd);
      end
    end
  end
  assign hs_valid = st_valid;
  assign st_ready = hs_ready;
  assign hs_data  = st_data;
`ifdef H_HSL
  assign hs_last  = 1'b0;
`else
  assign hs_last  = st_last;
`endif
`ifdef H_ABORT
  assign st_abort = 1'b0;
`else
  always_ff @(posedge clk) st_abort <= !core_rst_n;
`endif
endmodule
