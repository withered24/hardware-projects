// lt_rbus_slot.sv (owner 261 from 230's ba6bf416, 21 Dec 2026, D1392 / D1394: THE VALIDS RUN ONE CLK AHEAD OF THE WORD, see EARLY below). 230 from 201's f7162e2c: the places of the nodes on the chain are a table, PLT; the default is the working set of D1393: 22 legs + end, crossing 21): result bus of one half of strip 1, form N (D1257, D1273, D1376).
// Same hub slots as 160's lt_rbus_half with the same HOPS (legs + end). NCH chain registers for 14 nodes, node i at register PL(i) = PLT[i]; behind register 0 stand PADS plain registers (strip 1's own legs + end).
// Reference load s_ld in clk t: the low half of node i is on o_* in clk t + HOPS + 1 + 2 i, the high half one clk later. So node i enters the chain in clk t + SLK(i), SLK(i) = HOPS + 2 i - PADS - PL(i).
// A node may load (n_ld) in any clk t .. t + SLK(i) - 1; working set 19 .. 26. Its beat waits in a 512 b hold register; the direct way of a load in clk t + SLK(i) is gone.
// EARLY: v[k] is high one clk before word x[k] stands in its register. It opens the clock gate of the next capture from a flop beside the gate, and the word masks (sa, sl, sh) come from flops beside the register,
//        so the valid's wire ends at an OR and two flops instead of at a clock gate and 272 masks. The hub's slots do not move (o_vld is put back beside the word by one flop): 0 clk a token. The price is the last clk of the load window.
// err (sticky): [0] load into a hold register that still has a half beat to send, or two beats on one chain register; [1] load outside t .. t + SLK(i) - 1;
//               [2] two reference loads less than GAP clk apart. Reset clears valids and marks only.
module lt_rbus_slot #(
  parameter int ND = 14, TG = 16, PADS = 3, NCH = 20, HOPS = 23,         // D1393: 22 legs + end, 2 legs + end behind strip 1's chain
  parameter int XD = 25, SPARE = 1,                                     // late loads (crossing registers + 4) and the spare a set must have
  parameter int GAP = 32,                                               // D1396 / D1397: the collector's loads are never closer than 32; the chain itself needs 28
  parameter logic [69:0] PLT = {5'd19, 5'd18, 5'd16, 5'd15, 5'd14, 5'd12, 5'd11, 5'd9, 5'd8, 5'd6, 5'd5, 5'd3, 5'd2, 5'd0}   // 230: chain register of node 13 .. 0, 5 bits each (259, 22 Dec: flat vector, iverilog takes no packed array parameters; same values)
) (
  input  logic clk, input logic rst_n,
  input  logic s_ld,                                                    // reference load (registered in the control trunk), the clk of lt_rbus_half's ld
  input  logic [ND-1:0] n_ld,                                           // the node's own load: s_ld, or XD later at a late node
  input  logic [ND-1:0] n_vld, input logic [ND-1:0][TG-1:0] n_tag, input logic [ND-1:0][511:0] n_d,
  output logic o_vld, output logic [TG-1:0] o_tag, output logic [255:0] o_d,
  output logic [2:0] err);
  localparam int W = TG + 256;
  function automatic int pl(input int i);  return int'(PLT[5*i +: 5]); endfunction
  function automatic bit has(input int k); has = 1'b0; for (int i = 0; i < ND; i++) if (pl(i) == k) has = 1'b1; endfunction
  function automatic int slk(input int i); return HOPS + 2 * i - PADS - pl(i); endfunction   // clk of the low slot; last legal load is one clk before
  if (pl(ND - 1) != NCH - 1) begin : g_stop lt_rbus_slot_chain_length u_stop (); end
  // 230: a set of counts that leaves the late node less than SPARE clk, or an on-time node still holding its word at the next load GAP clk later, does not elaborate
  if (slk(ND - 1) - 1 < XD + SPARE) begin : g_stop_l lt_rbus_slot_late_node_without_spare u_stop (); end
  for (genvar i = 0; i < ND; i++) begin : g_hold
    if (slk(i) < 0 || (i < ND - 1 && slk(i) + 1 > GAP)) begin : g_stop_h lt_rbus_slot_word_held_too_long u_stop (); end
    if (i > 0 && pl(i) < pl(i > 0 ? i - 1 : 0)) begin : g_stop_o lt_rbus_slot_nodes_out_of_order u_stop (); end
  end
  logic [ND-1:0] iv, il, ih, eb, el; logic [ND-1:0][W-1:0] lw, hw;      // half beat node i puts on the chain in the NEXT clk (iv = il | ih); its two half words
  for (genvar i = 0; i < ND; i++) begin : g_n
    localparam int S = slk(i);
    logic [S:0] m; logic hi_t, lo_p, hi_p, ck; logic [TG+511:0] h;      // m[S]: low slot of this node; hi_t: high slot
    assign m[0] = s_ld;
    always_ff @(posedge clk) begin m[S:1] <= {S{rst_n}} & m[S-1:0]; hi_t <= rst_n & m[S]; end
    wire ld = n_ld[i] & n_vld[i];
    gl_icg u_g (.clk, .en(ld), .gclk(ck));
    always_ff @(posedge ck) h <= {n_tag[i], n_d[i]} & {(TG+512){ld}};
    always_ff @(posedge clk) begin
      lo_p <= rst_n & (ld ? ~m[S-1] : lo_p & ~m[S-1]);                  // low half waits until one clk before its slot; high half waits
      hi_p <= rst_n & (ld | (hi_p & ~hi_t));
    end
`ifdef SLOT_MUT_LATEN
    if (i == 5) begin : g_ln assign il[i] = m[S] & hi_p; assign ih[i] = hi_t & hi_p; end else   // planted: one node's valids come one clk late
      begin : g_ok assign il[i] = m[S-1] & (lo_p | ld); assign ih[i] = m[S] & hi_p; end
`else
    assign il[i] = m[S-1] & (lo_p | ld); assign ih[i] = m[S] & hi_p;
`endif
    assign iv[i] = il[i] | ih[i];
    assign lw[i] = {h[512 +: TG], h[255:0]}; assign hw[i] = {h[512 +: TG], h[511:256]};
    assign eb[i] = ld & hi_p & ~hi_t;
    assign el[i] = n_ld[i] & ~|m[S-1:0];                                // no reference load in the last S - 1 clk
  end
  wire [NCH:0] v; logic [NCH:0][W-1:0] x; logic [NCH-1:0] ec;          // v[k]: word k stands in the next clk
  assign v[NCH] = 1'b0; assign x[NCH] = '0;
  for (genvar k = 0; k < NCH; k++) begin : g_c
    logic mv; logic [W-1:0] q;
    always_comb begin
      mv = v[k+1]; ec[k] = 1'b0;
      for (int i = 0; i < ND; i++) if (pl(i) == k) begin ec[k] = v[k+1] & iv[i]; mv = mv | iv[i]; end
    end
`ifdef SLOT_MUT_LATEV
    if (k == 9) begin : g_v logic vq, vr; always_ff @(posedge clk) begin vq <= rst_n & mv; vr <= rst_n & vq; end assign v[k] = vr; end else   // planted: on one stage the valid is late, it comes with the word
`endif
    begin : g_v0 logic vr; always_ff @(posedge clk) vr <= rst_n & mv; assign v[k] = vr; end   // iverilog: a vector is driven by flops or by assigns, not by both
    if (has(k)) begin : g_m                                             // a node here: gate and masks from flops of this place
      logic ck, sa; logic [ND-1:0] sl, sh; logic [W-1:0] mx;
      always_ff @(posedge clk) begin sa <= rst_n & v[k+1]; for (int i = 0; i < ND; i++) if (pl(i) == k) begin sl[i] <= rst_n & il[i]; sh[i] <= rst_n & ih[i]; end end
      always_comb begin
        mx = x[k+1] & {W{sa}};
        for (int i = 0; i < ND; i++) if (pl(i) == k) mx = mx | (lw[i] & {W{sl[i]}}) | (hw[i] & {W{sh[i]}});
      end
      gl_icg u_g (.clk, .en(v[k]), .gclk(ck));
      always_ff @(posedge ck) q <= mx;
    end else begin : g_w                                                // plain stage: flop to flop
      always_ff @(posedge clk) q <= x[k+1];
    end
    assign x[k] = q;
  end
  wire [PADS:0] pv; logic [PADS:0][W-1:0] px;
  assign pv[0] = v[0]; assign px[0] = x[0];
  for (genvar k = 0; k < PADS; k++) begin : g_p
    logic [W-1:0] q; logic pr;
    always_ff @(posedge clk) pr <= rst_n & pv[k];
    assign pv[k+1] = pr;
    always_ff @(posedge clk) q <= px[k];
    assign px[k+1] = q;
  end
  logic ov; always_ff @(posedge clk) ov <= rst_n & pv[PADS];            // beside the word again
`ifdef SLOT_MUT_OV
  assign o_vld = pv[PADS]; assign {o_tag, o_d} = px[PADS];              // planted: valid not put back
`elsif SLOT_MUT_1CLK
  logic ovx; logic [W-1:0] oxx; always_ff @(posedge clk) begin ovx <= ov; oxx <= px[PADS]; end
  assign o_vld = ovx; assign {o_tag, o_d} = oxx;                        // planted: the cure costs one clk
`else
  assign o_vld = ov; assign {o_tag, o_d} = px[PADS];
`endif
  logic [$clog2(GAP)-1:0] gc; logic [ND-1:0] eb_q, el_q; logic [NCH-1:0] ec_q; logic eg_q;   // errors: one flop, then the sticky bit
  always_ff @(posedge clk) begin
    gc <= !rst_n ? '0 : s_ld ? $clog2(GAP)'(GAP - 1) : gc - {{($clog2(GAP)-1){1'b0}}, |gc};
    eb_q <= eb & {ND{rst_n}}; el_q <= el & {ND{rst_n}}; ec_q <= ec & {NCH{rst_n}}; eg_q <= rst_n & s_ld & |gc;
    err <= {3{rst_n}} & (err | {eg_q, |el_q, |eb_q | |ec_q});
  end
endmodule
