// lt_stripcfg.sv (owner 169, D1210 item 3, D1232, D1219): settings of the ROM strips, and the watch that reports a failed strip start.
// One host word (lt_host address 06), written as a whole:
//   [10:0] strip_cfg {en, sel, erow, ncol}   [13:12] strap_rel (one value for the chip, D1232)   [30:24] row clock gate {always on, delay}   rest 0
// sh = what the host wrote (reset: the calibrated default, DEF). live = what the die uses: taken from sh by ld, inside the core reset only,
// so it is static while the core runs. To apply a change the host writes 06 and then asks for a core reset (address 02 bit 0).
// Flags to STATUS and irq: e_ld  cfg_load seen while the core runs, or a core reset released without ld and cfg_load (cleared by the next ld)
//                          e_up  lanes not up TO clocks after core_rst_n rose (cleared by the next core reset)
module lt_stripcfg #(
  parameter int          TO  = 4096,
  // strap_rel 2: derived from 157's edge 3 at phase 425, to be replaced by owner 179's measured value
  parameter logic [31:0] DEF = {1'b0, 7'd0, 8'd0, 2'd0, 2'd2, 1'b0, 11'h608}
) (
  input  logic        clk,
  input  logic        rst_n,          // io_rst_n
  input  logic        core_rst_n,
  input  logic        ld,             // lt_rstseq: 1 clock, inside the core reset
  input  logic        cfg_load,       // lt_rstseq: to the strips, 12 clocks after ld
  input  logic        we,
  input  logic [31:0] wd,
  input  logic        ln_ok,          // lt_die_integ: lane domain up
  output logic [31:0] sh,
  output logic [31:0] live,
  output logic        e_ld,
  output logic        e_up
);
  localparam int          TW = $clog2(TO);
  localparam logic [31:0] MSK = 32'h7F00_37FF;
  logic [TW-1:0] tc;
  logic          got_ld, got, up, crq;
  always_ff @(posedge clk) begin
    if (!rst_n) begin
      sh <= DEF; live <= DEF; e_ld <= 1'b0; e_up <= 1'b0; tc <= '0; up <= 1'b0; got_ld <= 1'b0; got <= 1'b0; crq <= 1'b0;
    end else begin
      crq <= core_rst_n;
      if (we) sh <= wd & MSK;
      if (ld && !core_rst_n) begin live <= sh; e_ld <= 1'b0; end
      else if ((cfg_load && core_rst_n) || (core_rst_n && !crq && !got)) e_ld <= 1'b1;
      if (core_rst_n) begin got_ld <= 1'b0; got <= 1'b0; end
      else begin
        if (ld) begin got_ld <= 1'b1; got <= 1'b0; end
        else if (cfg_load && got_ld) got <= 1'b1;
      end
      if (!core_rst_n) begin tc <= '0; up <= 1'b0; e_up <= 1'b0; end
      else begin
        if (ln_ok) up <= 1'b1;
        if (!up && !ln_ok && !(&tc)) tc <= tc + 1'b1;
        if (!up && !ln_ok && (&tc)) e_up <= 1'b1;
      end
    end
  end
endmodule
