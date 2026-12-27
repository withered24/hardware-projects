// lt_pipe: N plain flop stages (DFFLQN, no reset). Valids are low after reset because the source is held low for longer than N.
module lt_pipe #(parameter int W = 1, parameter int N = 1) (
  input  logic         clk,
  input  logic [W-1:0] d,
  output logic [W-1:0] q
);
  if (N == 0) begin : g0
    assign q = d;
  end else begin : g
    logic [W-1:0] s [N];
    always_ff @(posedge clk) begin
      s[0] <= d;
      for (int i = 1; i < N; i++) s[i] <= s[i-1];
    end
    assign q = s[N-1];
  end
endmodule
