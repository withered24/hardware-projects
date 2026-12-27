// lt_rsttree.sv (owner 193, N13): core reset over the die. L leaves, one chain of N flops each, so every leaf changes in the SAME clk cycle
// (allowed skew 0 cycles). A near leaf spends its spare flops at the root. cfg_load rides along for margin (0 to about 36 flops would do).
// No reset on the chain (DFFLQN): por_n / lock hold the root low for more than N clocks before the first release (lt_rstseq).
module lt_rsttree #(parameter int N = 18, parameter int L = 7) (
  input  logic         clk,
  input  logic         rst_n,        // root: lt_rstseq.core_rst_n
  input  logic         cfg_load,     // root: lt_rstseq.cfg_load
  output logic [L-1:0] q,
  output logic         cfg_q
);
  if (N < 2) $error("lt_rsttree: N is below 2");
  for (genvar l = 0; l < L; l++) begin : g
    (* keep *) logic [N-1:0] c;
    always_ff @(posedge clk) c <= {c[N-2:0], rst_n};
    assign q[l] = c[N-1];
  end
  (* keep *) logic [N-1:0] k;
  always_ff @(posedge clk) k <= {k[N-2:0], cfg_load};
  assign cfg_q = k[N-1];
endmodule
