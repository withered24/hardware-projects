# FPGA regression replay (DE2-115)

The goal is to run every design's full simulation regression on a Terasic DE2-115 (Cyclone IV E EP4CE115F29C7) and show that the FPGA matches the simulator on every output, every cycle.

There are two halves, both implemented:

1. **Record** (any PC, no board). Each repo's own cocotb regression runs unchanged under Icarus. `tools/fpga_rec.py` logs the DUT's ports at every rising clock edge into `traces/<suite>/<build>.trc`.
2. **Replay** (the board). A generated Quartus top feeds the recorded inputs to the DUT one clock edge at a time and captures its outputs. A host script moves the data over JTAG and compares every output with the trace.

A pass means the design in FPGA fabric produced exactly the outputs the simulator did, for every recorded cycle where the simulator had no X.

## Results (2026-11-16, two DE2-115 boards)

All 8 suites pass: 1,470,979 DUT clock cycles replayed on the FPGA, 0 mismatching cycles. Details are in `results/summary.html`, with one report per trace in `results/<suite>/hw/`.

| suite | traces | cycles | mismatches | board | time |
|---|---|---|---|---|---|
| `systolic_array` | 1 | 201 | 0 | 1 | 40 s |
| `accel_axil` | 1 | 21,001 | 0 | 1 | 56 s |
| `riscv_rvtests` | 2 | 37,210 | 0 | 1 | 3 min |
| `gpu_v1` | 2 | 204,528 | 0 | 1 | 26 min |
| `gpu_v2` | 2 | 230,407 | 0 | 1 | 31 min |
| `ew_v1` | 1 | 65,655 | 0 | 1 | 25 min |
| `ew_v2` | 1 | 65,746 | 0 | 1 | 43 min |
| `riscv` | 5 | 846,231 | 0 | 2 | 57 min |

What this does and doesn't show: every design, as synthesised by Quartus for Cyclone IV and run in real fabric, is cycle-for-cycle identical to the RTL simulation on its full regression. The DUT runs one clock edge per 8 base cycles (6.25 MHz) under the replay sequencer, so this is a functional check, not an at-speed one. The GPU memories and the v1 register files run through the FPGA-only adaptations described below.

Wall time is almost all JTAG transfer, so it follows trace length times port width, not design size. Per DUT cycle: about 3.4 ms for the CPU, 7 ms for the GPU, and 20 ms (ew_v1) to 40 ms (ew_v2) for the decoder, whose ports are a few dozen 32-bit words wide.

## Run it (board plugged in)

From `hardware-projects/`, with Quartus Prime Lite 25.1 at `C:\altera_lite\25.1std` (or `QUARTUS_BIN` set), the traces recorded and the bitstreams built:

```bash
python fpga-tests/tools/run_all.py --quick     # first 2 chunks of every trace, a few minutes
python fpga-tests/tools/run_all.py             # everything
```

`run_all.py` checks the JTAG chain (`jtagconfig`), runs a selftest, then replays each suite (`replay.py hw`). It writes `results/summary.html` and `results/summary.json`, plus per-trace reports in `results/<suite>/hw/`. A suite fails on the first cycle where any checked output bit differs. The report names that cycle, the ports, and both values.

With two boards (each on its own USB-Blaster: `USB-0`, `USB-1` in `jtagconfig`), give the second one some suites:

```bash
python fpga-tests/tools/run_all.py                                                  # board 1, USB-0 (the default)
python fpga-tests/tools/run_all.py --cable "USB-Blaster [USB-1]" --out board2 riscv  # board 2
```

The second command writes `results/<suite>/hw/CLAIMED` for its suites, so the first run skips them (they show as FAIL in its summary, with "claimed by another board"). Delete the `CLAIMED` files afterwards. `replay.py` and `replay.tcl` pick the cable from `REPLAY_CABLE` (default `USB-Blaster [USB-0]`). Plug the second board in only while no suite is starting on the first, because a suite programs its board at the start of each trace. Quartus lists the EP4CE115 as `10CL120(Y|Z)/EP3C120/..` (they share JTAG id `020F70DD`); the scripts match on the id.

If the board isn't found: use the USB-Blaster USB port (not the USB device port), power the board on, and check that Device Manager lists the Altera USB-Blaster driver.

Single steps:

```bash
python fpga-tests/tools/replay.py selftest [suite]        # JTAG path + bitstream identity, no DUT edges
python fpga-tests/tools/replay.py hw gpu_v1 [--trace gpu_top] [--chunks N]
python fpga-tests/tools/replay.py sim gpu_v1              # same harness in Icarus, no board
```

## Prepare (no board)

```bash
source fpga-tests/../../fpga-tests/tools/env.sh   # or put OSS CAD Suite bin+lib, then Quartus, on PATH
bash fpga-tests/tools/record_all.sh               # record every suite (riscv with RAND_PROGRAMS=1000)
python fpga-tests/tools/gen.py                    # generate every harness (builds/<suite>/)
python fpga-tests/tools/replay.py sim <suite>     # prove the harness in simulation
python fpga-tests/tools/build.py                  # compile every bitstream, report fit and timing
```

`build.py` refuses to call a bitstream ready unless timing closes at every corner.

## Suites

Suites are listed in `tools/suites.py`. Each suite is one bitstream: a DUT top, its parameters, and the simulator builds that use exactly that configuration.

| suite | DUT | regressions | cycles (2026-11-09) |
|---|---|---|---|
| `riscv` | `core` (pipelined RV32I) | test_core, test_pipeline, test_random (1000 programs); plain memory and random wait states | 846,231 |
| `riscv_rvtests` | `core`, `RESET_PC = 0x8000_0000` | official riscv-tests, both memory models | 37,210 |
| `systolic_array` | `systolic_array`, N = 8 | test_array | 201 |
| `accel_axil` | `accel_axil` (array + AXI4-Lite) | test_accel | 21,001 |
| `gpu_v1` / `gpu_v2` | `gpu_top` | test_gpu (all kernels + 25 random kernels), test_bench at `MEM_LATENCY = 8` | 204,528 / 230,407 |
| `ew_v1` | `ew_top`, L = 8, 3-bit codes | test_top_default | 65,655 |
| `ew_v2` | `ew_top`, L = 8, 3-bit codes, `SRAM = 1` | test_top_sram | 65,746 |

`v1` is the RTL in this repo's design folders. `v2/` holds the unreleased v2 RTL and its testbenches. Builds define `` `SYNTHESIS `` so v2's `sram_2p` is a plain synchronous-read RAM (M9K). `SKY130_SRAM` (the ASIC macros) is never defined.

## How it works

### Record

`traces/<suite>/ports.json` lists the DUT ports (Yosys-slang, after parameters). Each line of a `.trc` file is one rising edge of the DUT clock:

```
<inputs hex> <outputs hex> <output X-mask hex>
```

The input vector is every input port except `clk`, in `ports.json` order with the first port in the most significant bits. Sideband bits follow, at the least significant end. Inputs that were X or Z in simulation are logged as 0. All values are as they stood just before the edge, which is what the flops sample. The outputs are compared only where the mask bit is 0.

When a test starts the clock, it writes its inputs (reset, memories) in the same instant as the clock's first rising edge. Outputs that depend combinationally on those inputs are then read before they settle, so the recorder masks all outputs at that one edge. The DUT's state after the edge is still well defined, and every later edge is checked.

On Windows, put OSS CAD Suite's `bin` and `lib` ahead of the RISC-V GCC on PATH. The other way round, Yosys loads the GCC's DLLs and fails with no message.

### Sideband bits: testbench backdoors

The FPGA can only see ports, so testbench writes into the DUT's internals are handled like this:

- **riscv:** `cosim.load_and_reset` zeroes the register file through the hierarchy. This is logged as sideband bit `rf_clear`, and the FPGA copy of `regfile.sv` clears all registers at that edge (`patches/riscv/`).
- **gpu:** the tests' backdoor loads and readbacks are rerouted through the GPU's own host ports. Code goes in through `imem_we` and data through `dmem_we`, before each launch. After each kernel, every word that changed is read back through `dmem_addr`/`dmem_rdata`, so the results appear at ports the FPGA checks.

### Replay harness (`tools/gen.py`, `fpga/rtl/`)

- `replay_top.sv` (generated) has `CLOCK_50` as the base clock, the sequencer, the trace RAMs, the gated DUT clock and the DUT. On the LEDs: LEDG0 is a heartbeat, LEDG1 means busy, LEDG3 means idle.
- **Trace RAMs** (`rt_ram.sv`) are 32-bit M9K RAMs with `ENABLE_RUNTIME_MOD`, named `S00..` (stimulus), `R00..` (responses), `CTRL` and `STAT`. They are reached by name through the In-System Memory Content Editor. Each chunk is 2^aw entries (`suites.py`).
- **Sequencer** (`replay_seq.sv`) runs 8 base cycles per DUT edge. The phases go as follows:
  - Phase 0 addresses entry *i*.
  - At the end of phase 1, the stimulus goes onto the DUT inputs.
  - Phase 7 gates exactly one clock edge through a `cycloneive_clkctrl` (`dclk_gate.sv`).
  - At that same base edge, the DUT outputs from just before its edge go into response entry *i*.

  Between chunks the DUT gets no edges and its inputs hold, so state carries over exactly.
- **Host protocol** (`replay.tcl`, under `quartus_stp`):
  1. Write the stimulus.
  2. Write `CTRL[1]` = count, then a new token to `CTRL[0]`.
  3. Wait for `STAT[0]` to echo the token.
  4. Check that `STAT[1]` (the DUT edge counter) advanced by exactly the count.
  5. Read the responses.

  Before any of that, it reads `STAT[2]` (magic `5EB1A701`) and `STAT[3]` (the suite id, a CRC of the port layout), so a stale or wrong bitstream is refused. It also calibrates the memory editor's word order once at start.
- **Timing** (`replay.sdc`, generated) has multicycle constraints for DUT to DUT (8 base cycles) and for the paths between the DUT and the base-clock logic. `build.py` checks for zero negative slack at every corner.
- **Simulation** of the same harness (`replay.py sim`) loads the chunk files straight into the RAM arrays and runs the whole flow in Icarus. It's the check that the harness, the patches and the trace agree, before the board is involved.

### FPGA-only adaptations (`patches/`)

Each is a full copy of the original file plus a `.diff`. All keep the ports cycle-identical.

- **riscv `regfile.sv` / `core.sv`:** the `rf_clear` sideband input (see above).
- **GPU `gpu_mem.sv` (v1, v2):** the 64 KiB global memory is read combinationally twice per cycle and written twice per edge, which no block RAM supports, and as flops it doesn't fit. On the FPGA it is 32 byte-wide true-dual-port M9K RAMs on the harness base clock. The original's writes (core line, host word) are captured at the DUT edge and performed at phases 0 and 1. Both reads happen at phase 4 and are held from phase 5, well before the next DUT edge. Every read sees every write of earlier edges, as in the original.
- **GPU `gpu_top.sv` (v1, v2):** one instruction-memory copy per core (block RAMs have one read port), with read-old-data, as before. It also threads `fpga_fclk`/`fpga_ph` through.
- **v1 `simt_core.sv`:** each lane's register file (128 × 32) becomes a true-dual-port M9K on the same phase scheme. X's write goes on port A, the LSU's on port B, and rs1/rs2 are read at phase 4. v2 already has its register files in `sram_2p`.
- **Quartus syntax gaps** (`tools/qcompat.py`, applied to every source on the way into `builds/<suite>/src/`): it wraps bare generate constructs, moves `for (genvar ...)` declarations out of the loop, and maps `$countones` to `qcompat_pkg::qc_popcount`. It keeps line numbers.

## At speed (`atspeed/`, `tools/atspeed.py`)

Replay shows the fabric matches the simulator one edge at a time. The at-speed builds run the SoCs on their own, free-running at a PLL clock. The host loads memories over JTAG with the design held in reset, starts it, and reads the results back once it signals done. Each job is checked with the same golden models the repo's own tests use. The board's cycle count must also equal the Icarus simulation of the same RTL, harness included (`sim` mode), cycle for cycle.

| design | top | clock | jobs (same seeds and checks as the repo test) |
|---|---|---|---|
| `systolic` | `as_systolic.sv`: `soc/soc_top.sv` (CPU + accelerator) | 37.5 MHz (fmax 38.2 at slow 85 °C; the accelerator's accumulator-to-requantize path) | `test_gemm` (5 GEMMs vs the CPU), `mnist` (`tb/test_soc.py`) |
| `ew_v1`, `ew_v2` | `as_ew.sv`: `tb/tb_soc.sv` as hardware (CPU + `ew_top` + 256 KB on-chip DRAM) | 25 MHz (fmax 30.1 / 30.2 MHz at slow 85 °C) | `layer` (7 projections + raw `up`), `random` (24 jobs) (`tb/test_cpu.py`); `real` (below) |
| `gpu_v1`, `gpu_v2` | `as_gpu.sv`: `gpu_top` with an on-chip host | 50 MHz / 8 = 6.25 MHz | `tests` (every kernel in `tb/test_gpu.py`), `random` (25 random kernels), `bench` (`tb/test_bench.py`, cycles must equal `docs/bench.json`) |

### At-speed results (2026-11-18, one DE2-115)

Every board job below passed its golden checks, and its cycle count equals the Icarus run of the same RTL exactly. Per-job reports are in `results/atspeed/<design>/{hw,sim}/<job>/result.json`.

| design | clock | job | board result | cycles (board = sim) |
|---|---|---|---|---|
| `systolic` | 37.5 MHz | `test_gemm` | PASS: 5 GEMMs, 0 mismatches vs the CPU | 2,510,484 (66.95 ms) |
| `systolic` | 37.5 MHz | `mnist` | PASS: 31/32 correct, 0 differences from the Python int8 model; 6,748 accelerator cycles per image, 188× the CPU-only run | 1,500,183 (40.00 ms) |
| `gpu_v1` | 6.25 MHz | `tests` | PASS: 16 kernels | 36,770 |
| `gpu_v1` | 6.25 MHz | `bench` | PASS: vecadd 2,290 + collatz 19,287, equal to `docs/bench.json` | 21,577 |
| `gpu_v2` | 6.25 MHz | `tests` | PASS: 16 kernels | 40,061 |
| `gpu_v2` | 6.25 MHz | `bench` | PASS: vecadd 2,562 + collatz 21,398 | 23,960 |
| `ew_v2` | 25 MHz | `layer` | PASS: 8 jobs, every y bit-exact | 31,843 |
| `ew_v2` | 25 MHz | `random` | PASS: 24 jobs, every y bit-exact | 20,431 |

Not done on the board:

- **`ew_v2` `real` (real-weights layer):** passes in simulation only (decoded 1.410× faster than raw BF16 over the layer at 8 B/cycle). The board run was not completed: it needs about 24 minutes of JTAG traffic and was stopped by a 6-minute harness timeout, not by a design failure.
- **`ew_v1`:** passes every job in simulation. Its first board pass hit a host readback bug (a counter kept running after DONE), fixed in `as_ew.sv` afterwards; the board jobs were not rerun.
- **GPU `random`:** passes in simulation; left off the board list because its ~1,100 small JTAG writes take about 2 s each.

The host side, `atspeed/rtl/as_ctl.sv`, is three JTAG-visible RAMs (CTRL, STAT, BUF) and a command engine: WRITE and READ a target memory, RUN, RESET. STAT holds a magic number, the bitstream ID and clock, the cycle count, and the design's results. `tools/atspeed.tcl` drives it from `quartus_stp`. `atspeed/tb/as_tb.sv` runs the same op lists in Icarus.

Things to know when reading the numbers:

- **ew-decoder:** the DRAM is on-chip block RAM (`as_dram.sv`): five read ports round-robin, one 128-bit beat per cycle, no DRAM latency. Cycle counts are therefore not the repo's `axi_mem` numbers (LAT = 20, 16 B/cycle). The jobs' DRAM images total more than 256 KB, so they run in batches, one driver run per batch. The host can also set a bandwidth budget for a run (`run_arg[5:0]` bytes per cycle, 0 = none). It is a token bucket like `axi_mem`'s `BW_NUM`, shared by every read and write port.
- **ew-decoder `real` job (decoded vs no decoder):** this job uses real Qwen2.5-0.5B layer 21 weights (`tb/test_real.py`'s model, `EW_LAYER` to change it). Every linear matrix is cut to its first rows whose raw BF16 fits one DRAM image: 128 rows, or 24 for `down_proj`. Each matrix runs decoded and on the raw-BF16 bypass at an 8 B/cycle budget (memory-bound, RESULTS.md's operating point) and with no budget (compute-bound). Every y must match `golden.py` bit for bit. In simulation (v1 and v2 alike), decoded beats raw by 1.410× over the layer at 8 B/cycle. Each matrix is within 0.6% of its 16 / bits-per-weight ceiling, except `down_proj` at 1.403× of 1.429×. With no budget the gain is 1.048×. The budget stands in for DRAM bandwidth: it is not the board's SDRAM. The weights come from the repo's `analysis/weights`, or from `EW_WEIGHTS`. The slices are cached in `builds/real_l<N>.npz`.
- **GPU:** its global memory is the replay adaptation (`patches/gpu_v*/`), 8 block-RAM phases per GPU cycle. The GPU clock is therefore the PLL clock / 8. The adaptation is cycle-exact, so GPU cycle counts equal the repo's RTL simulation.
- **Quartus scoping:** `atspeed.py` moves file-level `import pkg::*;` into each module header on the way into `builds/as_<design>/src/`. Otherwise the CPU's and the engine's packages collide in Quartus's shared compilation unit.

Run it (board plugged in, bitstreams built):

```bash
python fpga-tests/tools/atspeed.py all                 # every built design and job, then results/atspeed.html
python fpga-tests/tools/atspeed.py hw gpu_v1 bench     # one design / job
```

Prepare (no board):

```bash
python fpga-tests/tools/atspeed.py sim <design> [job]  # Icarus, same op lists; results/atspeed/<design>/sim/
python fpga-tests/tools/atspeed.py build [design ...]  # Quartus: fit, slack per corner, fmax
python fpga-tests/tools/atspeed.py report              # results/atspeed.html from whatever has run
```
