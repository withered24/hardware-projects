// as_tb.sv: runs an at-speed op file against as_top in simulation, the way
// atspeed.tcl does over JTAG, by writing and reading the CTRL/STAT/BUF arrays.
//
//   +OPS=<file>   one op per line (written by atspeed.py):
//     W <sel> <addr> <count> <hexfile>   BUF <- file, then WRITE
//     R <sel> <addr> <count> <hexfile>   READ, then file <- BUF
//     ARGS <a0> <a1> <a2> <a3>           CTRL[8..11] for the next RUN (hex)
//     RUN <max cycles>                   RUN, then wait for done (or give up)
//     RST                                RESET
//     STAT <hexfile>                     file <- STAT[0..15]
//   Numbers are hex. Prints AS-OK at the end, or AS-FAIL.

`timescale 1ns/1ps
module as_tb;
    logic clk = 1'b0;
    always #10 clk = ~clk;
    as_top #(.ID(32'h0)) dut (.CLOCK_50(clk), .LEDG());
    // the controller's clock: the PLL output, or (GPU) the gated GPU clock;
    // every wait below counts its cycles, as the hardware's limits do
    wire hclk = dut.u_ctl.clk;

    `define CTRL dut.u_ctl.u_ctrl.mem
    `define STAT dut.u_ctl.u_stat.mem
    `define BUFM dut.u_ctl.u_buf.mem

    logic [31:0] tok = 0;
    task automatic cmd(input logic [31:0] c, sel, addr, cnt);
        int t;
        `CTRL[1] = c; `CTRL[2] = sel; `CTRL[3] = addr; `CTRL[4] = cnt;
        repeat (20) @(posedge hclk);
        tok = tok + 1;
        `CTRL[0] = tok;
        t = 0;
        while (`STAT[0] !== tok) begin
            @(posedge hclk);
            t++;
            if (t > 1000000) begin $display("AS-FAIL no ack for cmd %0d", c); $finish; end
        end
        repeat (20) @(posedge hclk);       // STAT settles
    endtask

    initial begin
        string ops, op, fn;
        int fd, n, k;
        logic [31:0] a, b, c, d;
        longint maxc, cyc;
        logic [31:0] tmp [0:4095];
        if (!$value$plusargs("OPS=%s", ops)) begin $display("AS-FAIL no +OPS"); $finish; end
        fd = $fopen(ops, "r");
        if (fd == 0) begin $display("AS-FAIL cannot open %s", ops); $finish; end
        repeat (50) @(posedge hclk);
        if (`STAT[2] !== 32'h5EB1A702) begin $display("AS-FAIL STAT[2] = %h", `STAT[2]); $finish; end
        while ($fscanf(fd, "%s", op) == 1) begin
            if (op == "W") begin
                n = $fscanf(fd, "%h %h %h %s", a, b, c, fn);
                $readmemh(fn, tmp, 0, c - 1);
                for (k = 0; k < c; k++) `BUFM[k] = tmp[k];
                cmd(1, a, b, c);
                $display("[as_tb] W sel %0d addr %h: %0d words", a, b, c);
            end else if (op == "R") begin
                n = $fscanf(fd, "%h %h %h %s", a, b, c, fn);
                cmd(2, a, b, c);
                for (k = 0; k < c; k++) tmp[k] = `BUFM[k];
                $writememh(fn, tmp, 0, c - 1);
                $display("[as_tb] R sel %0d addr %h: %0d words", a, b, c);
            end else if (op == "ARGS") begin
                n = $fscanf(fd, "%h %h %h %h", a, b, c, d);
                `CTRL[8] = a; `CTRL[9] = b; `CTRL[10] = c; `CTRL[11] = d;
            end else if (op == "RUN") begin
                n = $fscanf(fd, "%h", maxc);
                cmd(3, 0, 0, 0);
                cyc = 0;
                while (`STAT[1][1] !== 1'b1 && cyc < maxc) begin
                    repeat (1000) @(posedge hclk);
                    cyc += 1000;
                end
                repeat (40) @(posedge hclk);
                $display("[as_tb] RUN: done=%0d after %0d cycles (STAT[5] %0d)", `STAT[1][1], cyc, `STAT[5]);
            end else if (op == "RST") begin
                cmd(4, 0, 0, 0);
            end else if (op == "STAT") begin
                n = $fscanf(fd, "%s", fn);
                for (k = 0; k < 16; k++) tmp[k] = `STAT[k];
                $writememh(fn, tmp, 0, 15);
            end else begin
                $display("AS-FAIL unknown op %s", op); $finish;
            end
        end
        $display("AS-OK");
        $finish;
    end
endmodule
