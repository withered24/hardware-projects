// lt_pwrchk.sv (owner 349, 22 Dec 2026, D1468): a condition on a block that we do not make, as a check that stops the simulation.
// The bits of z must read 0 at the end of every reset of the block. LAST = 0: also in every clock of the reset from the MINL-th on (events 1 and 3:
// GDDR7 protocol block, die-to-die PHY). LAST = 1: only at the end of the reset (event 11: the lanes, which may still run dirty before it).
// An unknown value counts as a fault. A reset shorter than MINL clocks is a fault once a full one has been seen.
// Simulation only: the instances stand under `ifndef SYNTHESIS, the netlist does not change. A file list without this file stops at elaboration.
// Last line of a run, one an instance: "LT_PWRCHK <path> resets N start S". A judge wants N > 0 and S not zero: flops that all start at 0 cannot show the fault.
module lt_pwrchk #(parameter int W = 1, parameter int MINL = 32, parameter bit LAST = 1'b0) (
  input logic clk, input logic rst_n, input logic [W-1:0] z
);
  int          low = 0, n = 0;
  logic [31:0] cnt = '0;
  logic [31:0] cana;                             // never set in a run: shows with which values the flops of this run start
  task automatic flt(input string m);
    $display("LT_PWRCHK FAULT %m %s, z = %b", m, z);
    $fatal(1, "LT_PWRCHK");
  endtask
  always @(posedge clk) begin
    cnt <= cnt + 32'd1;
    if (&cnt) cana <= '0;
    if (rst_n === 1'b0) begin
      if (low < MINL) low <= low + 1;
      else if (!LAST && z !== '0) flt("not 0 under reset");
    end else begin
      low <= 0;
      if (low >= MINL) begin
        n <= n + 1;
        if (z !== '0) flt("not 0 at the end of the reset");
      end else if (low != 0 && n != 0) flt("reset too short");
    end
  end
  string s;
  final begin
    s = "random"; if (^cana === 1'bx) s = "unknown"; else if (cana == '0) s = "zero";
    $display("LT_PWRCHK %m resets %0d start %s", n, s);
  end
endmodule
