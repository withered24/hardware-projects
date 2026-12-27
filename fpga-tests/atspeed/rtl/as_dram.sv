// as_dram.sv: the ew engine's DRAM, as on-chip block RAM (synthesizable)
//
// 2**AWW words of 128 bits (AWW = 14: 256 KB, 256 M9K). One read port and
// one write port (simple dual port), shared like this:
//   read:  five AXI4 read ports (code, smr, esc, tb, x), round-robin, one
//          beat per cycle in total; the host's reads while held in reset
//   write: the AXI4 write port (y); the host's writes while held in reset
//
// Each read port takes one burst at a time (arready = no burst active) and
// has a DEPTH-entry output FIFO; a beat is only read from the RAM when its
// FIFO has room, so rready backpressure never loses data. Beats are 8 bytes
// on every port but smr, whose beats are 16 (PB16). Addresses are byte
// addresses taken modulo the RAM size; 8-byte beats pick their half of the
// 128-bit word by addr[3]. Bursts are INCR; arsize/arburst are not checked.
//
// Not a DRAM model: there is no latency to speak of (a beat two cycles after
// its burst starts), so the engine's cycle counts here differ from the repo's
// simulations (tb/axi_mem.sv, LAT = 20).
//
// Bandwidth: with bw = 0 the only limit is one beat per cycle (16 B/cycle for
// smr, 8 for the others). With bw = N (1..32) reads and writes share a budget
// of N bytes per cycle, the way tb/axi_mem.sv's BW_NUM does: a token bucket
// refilled by N each cycle and capped at 32 bytes; a read beat is issued only
// when the bucket holds its size, and wready follows last cycle's bucket
// (>= 8 bytes). bw comes from the host (run_arg) and holds for a whole run.
//
// Host port (32-bit words, word address host_addr): write when host_we,
// read data two cycles after the address.

module as_dram #(
    parameter int        AWW   = 14,
    parameter int        DEPTH = 4,
    parameter logic [4:0] PB16 = 5'b00010     // ports with 16-byte beats (smr)
) (
    input  logic           clk,
    input  logic           rst,
    input  logic [5:0]     bw,                // bytes per cycle, 0 = unlimited

    input  logic [5*32-1:0]  araddr,
    input  logic [5*8-1:0]   arlen,
    input  logic [4:0]       arvalid,
    output logic [4:0]       arready,
    output logic [5*128-1:0] rdata,
    output logic [4:0]       rlast,
    output logic [4:0]       rvalid,
    input  logic [4:0]       rready,

    input  logic [31:0]    awaddr,
    input  logic [7:0]     awlen,
    input  logic           awvalid,
    output logic           awready,
    input  logic [63:0]    wdata,
    input  logic [7:0]     wstrb,
    input  logic           wlast,
    input  logic           wvalid,
    output logic           wready,
    output logic           bvalid,
    input  logic           bready,

    input  logic           host_en,
    input  logic [31:0]    host_addr,
    input  logic           host_we,
    input  logic [31:0]    host_wdata,
    output logic [31:0]    host_rdata
);
    localparam int NP = 5;
    localparam int DW = $clog2(DEPTH);

    // ---------------------------------------------------------------- RAM
    logic [AWW-1:0] ra, wa;
    logic [127:0]   q, wd;
    logic [15:0]    be;

    as_sdp_ram128 #(.AWW(AWW)) u_ram (.clk(clk), .waddr(wa), .be(be), .wdata(wd), .raddr(ra), .q(q));

    // ---------------------------------------------------------------- read ports
    logic         act  [NP];
    logic [31:0]  addr [NP];
    logic [8:0]   left [NP];
    logic [128:0] fq   [NP][DEPTH];          // {last, data}
    logic [DW-1:0] wp  [NP], rp [NP];
    logic [DW:0]  occ  [NP];

    // the beat read from the RAM last cycle, on its way into a FIFO
    logic         inf_v, inf_last, inf_half;
    logic [2:0]   inf_p;

    // bandwidth budget (see the header): credit is the bucket after last
    // cycle's spending, avail the bucket after this cycle's refill
    localparam int CAP = 32;
    wire              limited = bw != 6'd0;
    logic signed [7:0] credit, avail, spend;
    logic             ok8, ok16, wok, wfire;
    always_comb begin
        avail = credit + $signed({2'b00, bw});
        if (avail > CAP) avail = 8'(CAP);
        ok8  = !limited || avail >= 8;
        ok16 = !limited || avail >= 16;
    end

    // pick a port: round-robin from rr over ports with a burst, FIFO room and
    // budget for its beat
    logic [2:0] rr, pick;
    logic       pick_v;
    logic [NP-1:0] elig, push, pop;
    always_comb begin
        for (int p = 0; p < NP; p++) begin
            elig[p] = act[p] && ({1'b0, occ[p]} + ((inf_v && inf_p == 3'(p)) ? 1 : 0) < DEPTH)
                      && (PB16[p] ? ok16 : ok8);
            push[p] = inf_v && inf_p == 3'(p);
            pop[p]  = occ[p] != 0 && rready[p];
        end
        pick_v = 1'b0;
        pick   = '0;
        // the last match wins, so scan from rr + NP - 1 down to rr
        for (int k = NP - 1; k >= 0; k--)
            if (elig[(int'(rr) + k) % NP]) begin
                pick_v = 1'b1;
                pick   = 3'((int'(rr) + k) % NP);
            end
    end

    assign ra = host_en ? host_addr[AWW+1:2] : addr[pick][AWW+3:4];

    for (genvar p = 0; p < NP; p++) begin : g_port
        assign arready[p] = !act[p] && !rst;
        assign rvalid[p]  = occ[p] != 0;
        assign rdata[p*128 +: 128] = fq[p][rp[p]][127:0];
        assign rlast[p]   = fq[p][rp[p]][128];
    end

    logic [127:0] beat;
    always_comb begin
        if (PB16[inf_p]) beat = q;
        else             beat = {64'd0, inf_half ? q[127:64] : q[63:0]};
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            for (int p = 0; p < NP; p++) begin
                act[p] <= 1'b0; wp[p] <= '0; rp[p] <= '0; occ[p] <= '0;
            end
            inf_v <= 1'b0;
            rr    <= '0;
        end else begin
            // issue one beat
            inf_v <= 1'b0;
            if (pick_v) begin
                inf_v    <= 1'b1;
                inf_p    <= pick;
                inf_half <= addr[pick][3];
                inf_last <= left[pick] == 9'd1;
                addr[pick] <= addr[pick] + (PB16[pick] ? 32'd16 : 32'd8);
                left[pick] <= left[pick] - 9'd1;
                if (left[pick] == 9'd1) act[pick] <= 1'b0;
                rr <= (pick == 3'(NP - 1)) ? 3'd0 : pick + 3'd1;
            end
            for (int p = 0; p < NP; p++) begin
                if (push[p]) begin
                    fq[p][wp[p]] <= {inf_last, beat};
                    wp[p] <= wp[p] + 1'b1;
                end
                if (pop[p]) rp[p] <= rp[p] + 1'b1;
                occ[p] <= occ[p] + (push[p] ? 1'b1 : 1'b0) - (pop[p] ? 1'b1 : 1'b0);
                // a new burst (arready is !act, so never while one is active)
                if (arvalid[p] && !act[p]) begin
                    act[p]  <= 1'b1;
                    addr[p] <= araddr[p*32 +: 32];
                    left[p] <= {1'b0, arlen[p*8 +: 8]} + 9'd1;
                end
            end
        end
    end

    // ---------------------------------------------------------------- write port
    logic        w_act, bv;
    logic [31:0] waddr;

    assign awready = !w_act && !bv && !rst;
    assign wready  = w_act && (!limited || wok);
    assign bvalid  = bv;
    assign wfire   = wvalid && wready;

    always_comb begin
        spend = (pick_v ? (PB16[pick] ? 8'sd16 : 8'sd8) : 8'sd0) + (wfire ? 8'sd8 : 8'sd0);
    end
    always_ff @(posedge clk) begin
        if (rst) begin
            credit <= '0;
            wok    <= 1'b0;
        end else begin
            credit <= avail - spend;
            wok    <= avail - spend >= 8;
        end
    end

    always_ff @(posedge clk) begin
        if (rst) begin
            w_act <= 1'b0; bv <= 1'b0;
        end else begin
            if (awvalid && awready) begin
                w_act <= 1'b1;
                waddr <= awaddr;
            end
            if (wfire) begin
                waddr <= waddr + 32'd8;
                if (wlast) begin
                    w_act <= 1'b0;
                    bv    <= 1'b1;
                end
            end
            if (bv && bready) bv <= 1'b0;
        end
    end

    always_comb begin
        if (host_en) begin
            wa = host_addr[AWW+1:2];
            wd = {4{host_wdata}};
            be = host_we ? (16'h000F << (4 * host_addr[1:0])) : 16'h0000;
        end else begin
            wa = waddr[AWW+3:4];
            wd = {2{wdata}};
            be = wfire ? (waddr[3] ? {wstrb, 8'd0} : {8'd0, wstrb}) : 16'h0000;
        end
    end

    // host read: lane of the 128-bit word, registered with the address
    logic [1:0]  lane;
    logic [31:0] hq;
    always_ff @(posedge clk) begin
        lane <= host_addr[1:0];
        hq   <= q[32 * lane +: 32];
    end
    assign host_rdata = hq;
endmodule


// 128-bit simple-dual-port RAM with byte enables, unregistered output
// (read data the cycle after the address). altsyncram in Quartus.
module as_sdp_ram128 #(
    parameter int AWW = 14
) (
    input  logic           clk,
    input  logic [AWW-1:0] waddr,
    input  logic [15:0]    be,
    input  logic [127:0]   wdata,
    input  logic [AWW-1:0] raddr,
    output logic [127:0]   q
);
`ifdef SIM
    logic [127:0] mem [0:(1<<AWW)-1];
    initial for (int i = 0; i < (1 << AWW); i++) mem[i] = '0;
    always_ff @(posedge clk) begin
        q <= mem[raddr];
        for (int b = 0; b < 16; b++)
            if (be[b]) mem[waddr][8*b +: 8] <= wdata[8*b +: 8];
    end
`else
    altsyncram #(
        .operation_mode                     ("DUAL_PORT"),
        .width_a                            (128),
        .widthad_a                          (AWW),
        .numwords_a                         (1 << AWW),
        .width_b                            (128),
        .widthad_b                          (AWW),
        .numwords_b                         (1 << AWW),
        .width_byteena_a                    (16),
        .byte_size                          (8),
        .address_reg_b                      ("CLOCK0"),
        .outdata_reg_b                      ("UNREGISTERED"),
        .outdata_aclr_b                     ("NONE"),
        .clock_enable_input_a               ("BYPASS"),
        .clock_enable_input_b               ("BYPASS"),
        .clock_enable_output_b              ("BYPASS"),
        .read_during_write_mode_mixed_ports ("DONT_CARE"),
        .power_up_uninitialized             ("FALSE"),
        .intended_device_family             ("Cyclone IV E"),
        .lpm_type                           ("altsyncram")
    ) u_ram (
        .clock0         (clk),
        .address_a      (waddr),
        .wren_a         (|be),
        .byteena_a      (be),
        .data_a         (wdata),
        .address_b      (raddr),
        .q_b            (q),
        .aclr0          (1'b0),
        .aclr1          (1'b0),
        .addressstall_a (1'b0),
        .addressstall_b (1'b0),
        .byteena_b      (1'b1),
        .clock1         (1'b1),
        .clocken0       (1'b1),
        .clocken1       (1'b1),
        .clocken2       (1'b1),
        .clocken3       (1'b1),
        .data_b         ({128{1'b1}}),
        .eccstatus      (),
        .q_a            (),
        .rden_a         (1'b1),
        .rden_b         (1'b1),
        .wren_b         (1'b0)
    );
`endif
endmodule
