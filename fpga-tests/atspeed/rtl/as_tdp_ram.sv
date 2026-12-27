// as_tdp_ram.sv: 32-bit true-dual-port RAM, read address registered on both ports
//
// Port A: word read/write (instruction fetch, host access). Port B: byte-enable
// writes, and an address stall that keeps the last read word (q_b holds while
// stall_b is high and nothing is written). In Quartus this is an altsyncram
// (M9K); in simulation a plain array, `mem`.

module as_tdp_ram #(
    parameter int AW = 16
) (
    input  logic          clk,
    input  logic [AW-1:0] addr_a,
    input  logic          we_a,
    input  logic [31:0]   wdata_a,
    output logic [31:0]   q_a,
    input  logic [AW-1:0] addr_b,
    input  logic          stall_b,
    input  logic [3:0]    be_b,
    input  logic [31:0]   wdata_b,
    output logic [31:0]   q_b
);
`ifdef SIM
    logic [31:0] mem [0:(1<<AW)-1];
    initial for (int i = 0; i < (1 << AW); i++) mem[i] = 32'd0;
    always_ff @(posedge clk) begin
        q_a <= mem[addr_a];
        if (we_a) mem[addr_a] <= wdata_a;
        if (!stall_b) q_b <= mem[addr_b];
        for (int b = 0; b < 4; b++)
            if (be_b[b]) mem[addr_b][8*b +: 8] <= wdata_b[8*b +: 8];
    end
`else
    altsyncram #(
        .operation_mode                     ("BIDIR_DUAL_PORT"),
        .width_a                            (32),
        .widthad_a                          (AW),
        .numwords_a                         (1 << AW),
        .width_b                            (32),
        .widthad_b                          (AW),
        .numwords_b                         (1 << AW),
        .width_byteena_a                    (1),
        .width_byteena_b                    (4),
        .byte_size                          (8),
        .address_reg_b                      ("CLOCK0"),
        .indata_reg_b                       ("CLOCK0"),
        .wrcontrol_wraddress_reg_b          ("CLOCK0"),
        .byteena_reg_b                      ("CLOCK0"),
        .outdata_reg_a                      ("UNREGISTERED"),
        .outdata_reg_b                      ("UNREGISTERED"),
        .outdata_aclr_a                     ("NONE"),
        .outdata_aclr_b                     ("NONE"),
        .clock_enable_input_a               ("BYPASS"),
        .clock_enable_input_b               ("BYPASS"),
        .clock_enable_output_a              ("BYPASS"),
        .clock_enable_output_b              ("BYPASS"),
        .read_during_write_mode_mixed_ports ("DONT_CARE"),
        .read_during_write_mode_port_a      ("NEW_DATA_NO_NBE_READ"),
        .read_during_write_mode_port_b      ("NEW_DATA_NO_NBE_READ"),
        .power_up_uninitialized             ("FALSE"),
        .intended_device_family             ("Cyclone IV E"),
        .lpm_type                           ("altsyncram")
    ) u_ram (
        .clock0         (clk),
        .address_a      (addr_a),
        .wren_a         (we_a),
        .data_a         (wdata_a),
        .q_a            (q_a),
        .address_b      (addr_b),
        .addressstall_b (stall_b),
        .wren_b         (|be_b),
        .byteena_b      (be_b),
        .data_b         (wdata_b),
        .q_b            (q_b),
        .aclr0          (1'b0),
        .aclr1          (1'b0),
        .addressstall_a (1'b0),
        .byteena_a      (1'b1),
        .clock1         (1'b1),
        .clocken0       (1'b1),
        .clocken1       (1'b1),
        .clocken2       (1'b1),
        .clocken3       (1'b1),
        .eccstatus      (),
        .rden_a         (1'b1),
        .rden_b         (1'b1)
    );
`endif
endmodule
