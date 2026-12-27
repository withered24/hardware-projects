// as_gpu.sv: the SIMT GPU (gpu_top) running free, with an on-chip host
//
//   PLL base clock (clk_b) --dclk_gate, 1 edge in 8--> gclk: gpu_top, as_ctl
//
// gpu_top is the FPGA-patched copy the replay suites use (patches/gpu_v*/):
// its 64 KiB global memory is 32 byte-wide block RAMs time-multiplexed over
// 8 base-clock phases per GPU cycle (fpga_fclk = clk_b, fpga_ph = ph), so the
// GPU's own clock is the base clock divided by 8, exactly as in replay; here
// the phases run back to back instead of waiting for a trace. ph and the
// clock-control enable are the replay harness's (replay_seq.sv): the GPU
// edge E7 ends phase 7.
//
// The host is as_ctl, on the GPU clock. With the GPU idle it plays the role
// of the testbench's GPU driver (tb/gpu.py): it writes kernel code and global
// memory, launches the kernel, and reads memory back.
//
// Targets (as_ctl t_sel), 32-bit words, byte address = 4 x word address:
//   0  instruction memory (write only: 4K words)
//   1  global memory (16K words)
// RUN: start = run, kernel_pc / grid_dim / block_dim / args = run_arg words
// 0..3; done = gpu_top's done pulse.
// res[0] cycles   res[1] warp_instrs   res[2] thread_instrs   res[3] mem_lines
// res[4] error seen during the run
// LEDG0 heartbeat, LEDG1 running, LEDG2 done, LEDG3 done without error.

import gpu_pkg::*;

module as_top #(
    parameter logic [31:0] ID       = 32'h0,
    parameter int          MUL      = 1,
    parameter int          DIV      = 1,
    parameter logic [31:0] FREQ_KHZ = 32'd6250        // the GPU clock: base / 8
) (
    input  logic       CLOCK_50,
    output logic [3:0] LEDG
);
    // ---------------------------------------------------------------- clocks
    logic clk_b, locked_b;
    as_pll #(.MUL(MUL), .DIV(DIV)) u_pll (.inclk(CLOCK_50), .clk(clk_b), .locked_sync(locked_b));

    logic [3:0] ph = 4'd0;
    logic       dclk_en = 1'b0;
    always_ff @(posedge clk_b) begin
        ph      <= (ph == 4'd7) ? 4'd0 : ph + 4'd1;
        dclk_en <= ph == 4'd6;                            // high during phase 7
    end

    logic gclk;
    dclk_gate u_gate (.clk(clk_b), .ena(dclk_en), .gclk(gclk));

    // the PLL lock, into the GPU clock domain (false path in the SDC)
    logic [1:0] lk_s = 2'b00;
    always_ff @(posedge gclk) lk_s <= {lk_s[0], locked_b};
    wire locked = lk_s[1];

    // ---------------------------------------------------------------- host
    logic         dut_rst, run, done, running, done_l, t_we, t_re;
    logic [127:0] run_arg;
    logic [255:0] res;
    logic [3:0]   t_sel;
    logic [31:0]  t_addr, t_wdata, t_rdata;

    as_ctl #(.ID(ID), .FREQ_KHZ(FREQ_KHZ), .BUF_AW(12), .RL(2)) u_ctl (
        .clk(gclk), .rst(!locked), .dut_rst(dut_rst), .run(run), .run_arg(run_arg),
        .done(done), .res(res), .t_sel(t_sel), .t_addr(t_addr), .t_wdata(t_wdata),
        .t_we(t_we), .t_re(t_re), .t_rdata(t_rdata), .running(running), .done_l(done_l));

    // ---------------------------------------------------------------- GPU
    logic        busy, gdone, error;
    logic [31:0] dmem_rdata, cycles, warp_instrs, thread_instrs, mem_lines;

    gpu_top #(.MEM_LATENCY(8)) u_gpu (
        .clk(gclk), .rst(dut_rst),
        .imem_we(dut_rst && t_we && t_sel == 4'd0), .imem_addr({t_addr[29:0], 2'b00}), .imem_wdata(t_wdata),
        .dmem_we(dut_rst && t_we && t_sel == 4'd1), .dmem_addr({t_addr[29:0], 2'b00}), .dmem_wdata(t_wdata),
        .dmem_rdata(dmem_rdata),
        .start(run), .kernel_pc(run_arg[31:0]), .grid_dim(run_arg[63:32]), .block_dim(run_arg[95:64]),
        .args(run_arg[127:96]),
        .busy(busy), .done(gdone), .error(error),
        .cycles(cycles), .warp_instrs(warp_instrs), .thread_instrs(thread_instrs), .mem_lines(mem_lines),
        .fpga_fclk(clk_b), .fpga_ph(ph));

    // global memory reads combinationally (within the cycle); as_ctl samples
    // RL cycles after the address, so any latency up to RL is fine
    assign t_rdata = (t_sel == 4'd1) ? dmem_rdata : 32'd0;

    logic err_seen = 1'b0;
    always_ff @(posedge gclk)
        if (run) err_seen <= 1'b0;
        else if (error) err_seen <= 1'b1;

    assign done = gdone;
    assign res  = {96'd0, 31'd0, err_seen, mem_lines, thread_instrs, warp_instrs, cycles};

    logic [24:0] hb = '0;
    always_ff @(posedge clk_b) hb <= hb + 25'd1;
    assign LEDG = {done_l && !err_seen, done_l, running, hb[24]};
endmodule
