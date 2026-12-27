// Two-step CRC-16/CCITT. Module
// moved out of lti_disp.sv unchanged (14 Dec 2026, DECLFILENAME)
// CRC-16/CCITT (poly 1021, start FFFF) of 234 b, first bit d[233], as XOR masks: 8 partial CRCs (registered by the user), then their sum.
module lti_xcrc (
  input  logic [233:0]     d,
  output logic [7:0][15:0] p,
  input  logic [7:0][15:0] pq,
  output logic [15:0]      crc
);
  function automatic logic [15:0] stp(input logic [15:0] r);       // one shift with a 0 fed
    return {r[14:0], 1'b0} ^ (r[15] ? 16'h1021 : 16'h0);
  endfunction
  function automatic logic [233:0][15:0] colf();                   // what bit i adds to the CRC
    logic [15:0] r; r = 16'h1021;
    for (int i = 0; i < 234; i++) begin colf[i] = r; r = stp(r); end
  endfunction
  function automatic logic [15:0] inif();                          // what the start value adds
    logic [15:0] r; r = 16'hFFFF;
    for (int i = 0; i < 234; i++) r = stp(r);
    return r;
  endfunction
  localparam logic [233:0][15:0] COL = colf();
  localparam logic [15:0]        INI = inif();
  for (genvar c = 0; c < 8; c++) begin : g_c
    localparam int LO = 30 * c, N = (c == 7) ? 24 : 30;
    for (genvar o = 0; o < 16; o++) begin : g_o
      logic [N-1:0] m;
      always_comb for (int i = 0; i < N; i++) m[i] = d[LO + i] && COL[LO + i][o];
      assign p[c][o] = ^m;
    end
  end
  always_comb begin
    crc = INI;
    for (int c = 0; c < 8; c++) crc = crc ^ pq[c];
  end
endmodule
