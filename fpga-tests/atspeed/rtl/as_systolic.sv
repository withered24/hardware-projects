// as_systolic.sv: the systolic-accel SoC (soc_top) running free at the PLL clock
//
// Targets (as_ctl t_sel):
//   0  SoC RAM, 64K words: the host loads the program while the core is in reset
//   1  console: the characters the program wrote to PUTCHAR, one per word
// RUN releases the core's reset; `done` is the program's TOHOST write.
// res[0] exit code   res[1] console characters   res[2] TOHOST writes
// LEDG0 heartbeat, LEDG1 running, LEDG2 done, LEDG3 exit code 0.

module as_top #(
    parameter logic [31:0] ID       = 32'h0,
    parameter int          MUL      = 1,
    parameter int          DIV      = 1,
    parameter logic [31:0] FREQ_KHZ = 32'd50000
) (
    input  logic       CLOCK_50,
    output logic [3:0] LEDG
);
    logic clk, locked;
    as_pll #(.MUL(MUL), .DIV(DIV)) u_pll (.inclk(CLOCK_50), .clk(clk), .locked_sync(locked));

    logic         dut_rst, run, done, running, done_l, t_we, t_re;
    logic [127:0] run_arg;
    logic [255:0] res;
    logic [3:0]   t_sel;
    logic [31:0]  t_addr, t_wdata, t_rdata;

    as_ctl #(.ID(ID), .FREQ_KHZ(FREQ_KHZ), .BUF_AW(12), .RL(2)) u_ctl (
        .clk(clk), .rst(!locked), .dut_rst(dut_rst), .run(run), .run_arg(run_arg),
        .done(done), .res(res), .t_sel(t_sel), .t_addr(t_addr), .t_wdata(t_wdata),
        .t_we(t_we), .t_re(t_re), .t_rdata(t_rdata), .running(running), .done_l(done_l));

    // the core leaves reset at the run pulse
    logic go = 1'b0;
    always_ff @(posedge clk)
        if (dut_rst) go <= 1'b0;
        else if (run) go <= 1'b1;

    logic        tohost_valid, putc_valid;
    logic [31:0] tohost_data, host_rdata;
    logic [7:0]  putc_char;

    soc_top u_soc (
        .clk(clk), .rst(dut_rst || !go),
        .tohost_valid(tohost_valid), .tohost_data(tohost_data),
        .putc_valid(putc_valid), .putc_char(putc_char), .accel_irq(),
        .host_en(dut_rst), .host_addr(t_addr), .host_we(t_we && t_sel == 4'd0),
        .host_wdata(t_wdata), .host_rdata(host_rdata));

    assign done = tohost_valid;

    // console
    logic [7:0]  cons [0:4095];
    logic [7:0]  cons_q;
    logic [31:0] n_cons = '0, exit_code = '0, n_tohost = '0;
    always_ff @(posedge clk) begin
        if (run) begin
            n_cons <= '0; n_tohost <= '0;
        end else begin
            if (putc_valid) begin
                if (n_cons < 32'd4096) cons[n_cons[11:0]] <= putc_char;
                n_cons <= n_cons + 32'd1;
            end
            if (tohost_valid) begin
                exit_code <= tohost_data;
                n_tohost  <= n_tohost + 32'd1;
            end
        end
        cons_q <= cons[t_addr[11:0]];
    end

    logic [31:0] cons_qr;
    always_ff @(posedge clk) cons_qr <= {24'd0, cons_q};
    assign t_rdata = (t_sel == 4'd0) ? host_rdata : cons_qr;

    assign res = {160'd0, n_tohost, n_cons, exit_code};

    logic [24:0] hb = '0;
    always_ff @(posedge clk) hb <= hb + 25'd1;
    assign LEDG = {done_l && exit_code == 0, done_l, running, hb[24]};
endmodule
