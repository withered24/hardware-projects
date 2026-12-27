// as_ew.sv: the ew-decoder SoC (tb/tb_soc.sv on a board) running free at the PLL clock
//
//   core --imem/dmem--> CPU RAM (64 KiB: driver program, job table, results)
//   core --cop_*------> ew_top --6 AXI ports--> as_dram (256 KB on-chip "DRAM")
//
// The same system as tb_soc.sv, with sim_mem replaced by a block RAM that
// behaves identically (registered reads; a coprocessor wait freezes the data
// port) and axi_mem by as_dram. The `define EW_V2 build sets SRAM = 1.
//
// Targets (as_ctl t_sel):
//   0  CPU RAM, 16K words (byte address = 4 x word address)
//   1  DRAM, 64K 32-bit words (byte address = 4 x word address)
// RUN releases the reset; run_arg[5:0] is the DRAM's bandwidth budget in
// bytes per cycle for that run (0 = unlimited; as_dram.sv); `done` is the driver's write of a nonzero value
// to DONE (0xFFFC).
// res[0] done value   res[1] DONE writes   res[2] instructions retired
// illegal or trapped  res[3] instructions retired
// LEDG0 heartbeat, LEDG1 running, LEDG2 done, LEDG3 done and no bad retire.

module as_top #(
    parameter logic [31:0] ID       = 32'h0,
    parameter int          MUL      = 1,
    parameter int          DIV      = 1,
    parameter logic [31:0] FREQ_KHZ = 32'd50000
) (
    input  logic       CLOCK_50,
    output logic [3:0] LEDG
);
    localparam int L = 8, CODE_BITS = 3, SDW = 16 * L;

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

    logic go = 1'b0;
    always_ff @(posedge clk)
        if (dut_rst) go <= 1'b0;
        else if (run) go <= 1'b1;
    wire srst = dut_rst || !go;

    // ---------------------------------------------------------------- core
    logic [31:0] imem_addr, imem_rdata, dmem_addr, dmem_wdata, dmem_rdata;
    logic [3:0]  dmem_wstrb;
    logic        dmem_re;
    logic        cop_valid, cop_ready;
    logic [2:0]  cop_funct3;
    logic [31:0] cop_rs1, cop_rs2, cop_rdata;
    logic        trace_valid, trace_rd_we, trace_illegal, trace_trap;
    logic [31:0] trace_pc, trace_instr, trace_rd_wdata, trace_cause;
    logic [31:0] trace_mem_addr, trace_mem_wdata;
    logic [4:0]  trace_rd;
    logic [3:0]  trace_mem_wstrb;

    core u_core (
        .clk(clk), .rst(srst),
        .imem_addr(imem_addr), .imem_rdata(imem_rdata),
        .dmem_addr(dmem_addr), .dmem_wdata(dmem_wdata), .dmem_wstrb(dmem_wstrb), .dmem_re(dmem_re),
        .dmem_rdata(dmem_rdata), .dmem_wait(1'b0),
        .cop_valid(cop_valid), .cop_ready(cop_ready), .cop_funct3(cop_funct3),
        .cop_rs1(cop_rs1), .cop_rs2(cop_rs2), .cop_rdata(cop_rdata),
        .trace_valid(trace_valid), .trace_pc(trace_pc), .trace_instr(trace_instr),
        .trace_rd_we(trace_rd_we), .trace_rd(trace_rd), .trace_rd_wdata(trace_rd_wdata),
        .trace_illegal(trace_illegal), .trace_trap(trace_trap), .trace_cause(trace_cause),
        .trace_mem_addr(trace_mem_addr), .trace_mem_wstrb(trace_mem_wstrb),
        .trace_mem_wdata(trace_mem_wdata));

    // CPU RAM: sim_mem #(SYNC_READ = 1) as an M9K pair. Port A: fetch (or
    // the host while in reset); port B: data, frozen while the coprocessor
    // holds the pipeline.
    wire  dhold = cop_valid && !cop_ready;
    logic [31:0] ram_qa;
    as_tdp_ram #(.AW(14)) u_ram (
        .clk(clk),
        .addr_a(dut_rst ? t_addr[13:0] : imem_addr[15:2]),
        .we_a(dut_rst && t_we && t_sel == 4'd0), .wdata_a(t_wdata), .q_a(ram_qa),
        .addr_b(dmem_addr[15:2]), .stall_b(dhold), .be_b(dhold ? 4'b0000 : dmem_wstrb),
        .wdata_b(dmem_wdata), .q_b(dmem_rdata));
    assign imem_rdata = ram_qa;

    // ---------------------------------------------------------------- engine
    localparam int NP = 5;
    logic [NP*32-1:0]  araddr;
    logic [NP*8-1:0]   arlen;
    logic [NP-1:0]     arvalid, arready, rlast, rvalid, rready;
    logic [NP*128-1:0] rdata;
    logic [2:0]        arsize [NP];
    logic [1:0]        arburst [NP];
    logic [31:0]       awaddr;
    logic [7:0]        awlen, wstrb;
    logic [2:0]        awsize;
    logic [1:0]        awburst;
    logic              awvalid, awready, wlast, wvalid, wready, bvalid, bready;
    logic [63:0]       wdata;

    ew_top #(.AW(32), .L(L), .CODE_BITS(CODE_BITS), .PER_TILE_BASE(0), .ESC_FIFO(64)
`ifdef EW_V2
             , .SRAM(1)
`endif
    ) u_eng (
        .clk(clk), .rst_n(!srst),
        .cmd_valid(cop_valid), .cmd_ready(cop_ready), .cmd_funct3(cop_funct3),
        .cmd_rs1(cop_rs1), .cmd_rs2(cop_rs2), .cmd_rdata(cop_rdata),

        .m_code_araddr(araddr[0*32 +: 32]), .m_code_arlen(arlen[0*8 +: 8]), .m_code_arsize(arsize[0]),
        .m_code_arburst(arburst[0]), .m_code_arvalid(arvalid[0]), .m_code_arready(arready[0]),
        .m_code_rdata(rdata[0*128 +: 64]), .m_code_rresp(2'b00), .m_code_rlast(rlast[0]),
        .m_code_rvalid(rvalid[0]), .m_code_rready(rready[0]),

        .m_smr_araddr(araddr[1*32 +: 32]), .m_smr_arlen(arlen[1*8 +: 8]), .m_smr_arsize(arsize[1]),
        .m_smr_arburst(arburst[1]), .m_smr_arvalid(arvalid[1]), .m_smr_arready(arready[1]),
        .m_smr_rdata(rdata[1*128 +: SDW]), .m_smr_rresp(2'b00), .m_smr_rlast(rlast[1]),
        .m_smr_rvalid(rvalid[1]), .m_smr_rready(rready[1]),

        .m_esc_araddr(araddr[2*32 +: 32]), .m_esc_arlen(arlen[2*8 +: 8]), .m_esc_arsize(arsize[2]),
        .m_esc_arburst(arburst[2]), .m_esc_arvalid(arvalid[2]), .m_esc_arready(arready[2]),
        .m_esc_rdata(rdata[2*128 +: 64]), .m_esc_rresp(2'b00), .m_esc_rlast(rlast[2]),
        .m_esc_rvalid(rvalid[2]), .m_esc_rready(rready[2]),

        .m_tb_araddr(araddr[3*32 +: 32]), .m_tb_arlen(arlen[3*8 +: 8]), .m_tb_arsize(arsize[3]),
        .m_tb_arburst(arburst[3]), .m_tb_arvalid(arvalid[3]), .m_tb_arready(arready[3]),
        .m_tb_rdata(rdata[3*128 +: 64]), .m_tb_rresp(2'b00), .m_tb_rlast(rlast[3]),
        .m_tb_rvalid(rvalid[3]), .m_tb_rready(rready[3]),

        .m_x_araddr(araddr[4*32 +: 32]), .m_x_arlen(arlen[4*8 +: 8]), .m_x_arsize(arsize[4]),
        .m_x_arburst(arburst[4]), .m_x_arvalid(arvalid[4]), .m_x_arready(arready[4]),
        .m_x_rdata(rdata[4*128 +: 64]), .m_x_rresp(2'b00), .m_x_rlast(rlast[4]),
        .m_x_rvalid(rvalid[4]), .m_x_rready(rready[4]),

        .m_y_awaddr(awaddr), .m_y_awlen(awlen), .m_y_awsize(awsize), .m_y_awburst(awburst),
        .m_y_awvalid(awvalid), .m_y_awready(awready),
        .m_y_wdata(wdata), .m_y_wstrb(wstrb), .m_y_wlast(wlast), .m_y_wvalid(wvalid), .m_y_wready(wready),
        .m_y_bresp(2'b00), .m_y_bvalid(bvalid), .m_y_bready(bready));

    logic [31:0] dram_q;
    as_dram #(.AWW(14), .DEPTH(4), .PB16(5'b00010)) u_dram (
        .clk(clk), .rst(srst), .bw(run_arg[5:0]),
        .araddr(araddr), .arlen(arlen), .arvalid(arvalid), .arready(arready),
        .rdata(rdata), .rlast(rlast), .rvalid(rvalid), .rready(rready),
        .awaddr(awaddr), .awlen(awlen), .awvalid(awvalid), .awready(awready),
        .wdata(wdata), .wstrb(wstrb), .wlast(wlast), .wvalid(wvalid), .wready(wready),
        .bvalid(bvalid), .bready(bready),
        .host_en(dut_rst), .host_addr(t_addr), .host_we(t_we && t_sel == 4'd1),
        .host_wdata(t_wdata), .host_rdata(dram_q));

    // host reads: CPU RAM port A has one cycle of latency, the DRAM two;
    // as_ctl samples two cycles after the address, so register port A once
    logic [31:0] ram_qr;
    always_ff @(posedge clk) ram_qr <= ram_qa;
    assign t_rdata = (t_sel == 4'd0) ? ram_qr : dram_q;

    // ---------------------------------------------------------------- done, counters
    // The counters freeze at the first nonzero DONE write, as as_ctl's cycle count does: the CPU keeps
    // executing after it (the driver's end loop), and the host reads STAT long after `done`, so a live
    // count never reads the same twice (board run 2026-11-18: "unstable read of STAT[11]").
    logic [31:0] done_val = '0, n_done = '0, n_bad = '0, n_ret = '0;
    logic        stopped = 1'b0;
    wire done_wr = !srst && !dhold && dmem_wstrb != 4'd0 && dmem_addr[15:0] == 16'hFFFC;
    always_ff @(posedge clk) begin
        if (run) begin
            n_done <= '0; n_bad <= '0; n_ret <= '0; done_val <= '0; stopped <= 1'b0;
        end else if (!srst && !stopped) begin
            if (done_wr && dmem_wdata != 32'd0) stopped <= 1'b1;
            if (done_wr) begin
                done_val <= dmem_wdata;
                n_done   <= n_done + 32'd1;
            end
            if (trace_valid) begin
                n_ret <= n_ret + 32'd1;
                if (trace_illegal || trace_trap) n_bad <= n_bad + 32'd1;
            end
        end
    end
    assign done = done_wr && dmem_wdata != 32'd0;

    assign res = {128'd0, n_ret, n_bad, n_done, done_val};

    logic [24:0] hb = '0;
    always_ff @(posedge clk) hb <= hb + 25'd1;
    assign LEDG = {done_l && n_bad == 0, done_l, running, hb[24]};
endmodule
