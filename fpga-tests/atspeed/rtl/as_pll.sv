// as_pll.sv: clk = inclk * MUL / DIV (Cyclone IV altpll), passthrough in simulation
//
// locked_sync is the PLL lock, synchronised to clk; hold the design in reset
// while it is low.

module as_pll #(
    parameter int MUL = 1,
    parameter int DIV = 1
) (
    input  logic inclk,                 // 50 MHz
    output logic clk,
    output logic locked_sync
);
`ifdef SIM
    assign clk = inclk;
    logic [2:0] s = '0;
    always_ff @(posedge clk) s <= {s[1:0], 1'b1};
    assign locked_sync = s[2];
`else
    wire [4:0] clks;
    wire       locked;
    altpll #(
        .bandwidth_type          ("AUTO"),
        .clk0_divide_by          (DIV),
        .clk0_duty_cycle         (50),
        .clk0_multiply_by        (MUL),
        .clk0_phase_shift        ("0"),
        .compensate_clock        ("CLK0"),
        .inclk0_input_frequency  (20000),
        .intended_device_family  ("Cyclone IV E"),
        .lpm_type                ("altpll"),
        .operation_mode          ("NORMAL"),
        .pll_type                ("AUTO"),
        .port_activeclock        ("PORT_UNUSED"),
        .port_areset             ("PORT_UNUSED"),
        .port_clkbad0            ("PORT_UNUSED"),
        .port_clkbad1            ("PORT_UNUSED"),
        .port_clkloss            ("PORT_UNUSED"),
        .port_clkswitch          ("PORT_UNUSED"),
        .port_configupdate       ("PORT_UNUSED"),
        .port_fbin               ("PORT_UNUSED"),
        .port_inclk0             ("PORT_USED"),
        .port_inclk1             ("PORT_UNUSED"),
        .port_locked             ("PORT_USED"),
        .port_pfdena             ("PORT_UNUSED"),
        .port_phasecounterselect ("PORT_UNUSED"),
        .port_phasedone          ("PORT_UNUSED"),
        .port_phasestep          ("PORT_UNUSED"),
        .port_phaseupdown        ("PORT_UNUSED"),
        .port_pllena             ("PORT_UNUSED"),
        .port_scanaclr           ("PORT_UNUSED"),
        .port_scanclk            ("PORT_UNUSED"),
        .port_scanclkena         ("PORT_UNUSED"),
        .port_scandata           ("PORT_UNUSED"),
        .port_scandataout        ("PORT_UNUSED"),
        .port_scandone           ("PORT_UNUSED"),
        .port_scanread           ("PORT_UNUSED"),
        .port_scanwrite          ("PORT_UNUSED"),
        .port_clk0               ("PORT_USED"),
        .port_clk1               ("PORT_UNUSED"),
        .port_clk2               ("PORT_UNUSED"),
        .port_clk3               ("PORT_UNUSED"),
        .port_clk4               ("PORT_UNUSED"),
        .port_clkena0            ("PORT_UNUSED"),
        .port_clkena1            ("PORT_UNUSED"),
        .port_clkena2            ("PORT_UNUSED"),
        .port_clkena3            ("PORT_UNUSED"),
        .port_clkena4            ("PORT_UNUSED"),
        .self_reset_on_loss_lock ("OFF"),
        .width_clock             (5)
    ) u_pll (
        .inclk  ({1'b0, inclk}),
        .clk    (clks),
        .locked (locked)
    );
    assign clk = clks[0];
    logic [2:0] s = '0;
    always_ff @(posedge clk or negedge locked)
        if (!locked) s <= '0;
        else         s <= {s[1:0], 1'b1};
    assign locked_sync = s[2];
`endif
endmodule
