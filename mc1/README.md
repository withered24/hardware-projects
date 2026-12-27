# MC-1: hardwired-weights LLM inference chip (preview)

> **Pre-silicon.** Nothing here has been fabricated. Every result below comes from open-source tools on the ASAP7 7 nm
> predictive PDK: OpenROAD/ORFS for place and route, KLayout for DRC and LVS, and OpenSTA for timing.
> These are block-level results. Full-chip signoff is still in progress.

MC-1 is a two-die inference card. The model's weights are not loaded from DRAM. They are built into the chip as **mask ROM**,
each bit being a via that is either present or absent. Each die streams the ROM through thousands of small lane engines, adds
the partial sums up in a fixed tree, and trades results with the other die over a short chip-to-chip link. Only the attention
KV cache sits in external GDDR7.

This folder holds a few finished blocks and an excerpt of the RTL. It does not hold any model weights, any ROM contents or
the full die.

## Block diagram (one die)

```mermaid
flowchart LR
  subgraph DIE[one die]
    ROM[(mask-ROM macros<br/>via-programmed)] --> STRIP[ROM read strip<br/>decode + sense + latch]
    STRIP --> LANES[lane engines]
    LANES --> TREE[fixed-order FP32<br/>reduction tree]
    TREE --> RBUS[return bus<br/>hub + slots]
    RBUS --> CTRL[sequencer / dispatcher]
    CTRL --> STRIP
    ATTN[attention engine<br/>dot units] <--> GD[GDDR7 front end<br/>KV cache]
    RBUS <--> ATTN
    RST[reset sequencer] -.-> CTRL
  end
  CTRL <--> LINK[chip-to-chip link<br/>CRC + replay]
  LINK <--> OTHER[second die]
```

## Layouts (`gds/`, gzip-compressed GDSII)

| Block | File | Size (µm) | Status |
|---|---|---|---|
| ROM macro, **template** | `rom_macro_template.gds.gz` (3.1 MB; 15.6 MB raw) | 49.5 × 15.6 (top cell) | Candidate, **not released**. Kit DRC passes. Extracted netlist vs. schematic: 0 differences in 73,260 transistors, and all four macro forms read back correctly. Function check: 0 of 513 decoder outputs and 0 of 8,192 drivers wrong. Still open: the final compare, the supply solve and real contents. **The via layer that holds the data has been removed from this file.** |
| ROM read strip | `rom_read_strip.gds.gz` (2.9 MB; 19.6 MB raw) | 48.8 × 50.2 | Signed off on 20 Dec: DRC 0 on both rule decks, LVS + pins 812/812, STA passes at SS/TT/FF (FF min slack +0.62 ps). **Reopened on 21 Dec:** IR drop is 39 mV against a 15 mV budget, so a new power grid and reroute are in progress. |
| Attention dot unit | `attn_dot_unit.gds.gz` (4.3 MB; 32.8 MB raw) | 77.1 × 77.1 | Routed and signed off on 17 Dec: 0 router violations, DRC pass, LVS pass (planted faults gave MISMATCH as they should), SS setup +110.6 ps (requirement +81), hold SS/TT/FF +63.9/+32.2/+4.5 ps, 3,595 µm² at 64 % utilisation. Still open: a re-check on the newer rule deck. |
| 64-bit repeater tile | `repeater_tile_fr64.gds.gz` (22 KB) | 10.75 × 2.88 | Passed on 26 Dec: DRC (alone and in a mixed 3 × 4 array, where a tile shifted by 0.108 µm correctly fails), LVS against planted faults, routed-netlist simulation over 4,000 random cycles, and STA/hold at SS/TT/FF. |

`gds/SHA256_uncompressed.txt` lists the hashes of the original files. These layouts contain ASAP7 standard cells
(BSD-3-Clause, see `gds/ASAP7_LICENSE.txt`).

### Pictures (`img/`)

| ROM read strip | ROM macro (template) |
|---|---|
| ![ROM read strip](img/rom_read_strip.png) | ![ROM macro template](img/rom_macro_template.png) |
| **Attention dot unit** | **Repeater tile** |
| ![attention dot unit](img/attn_dot_unit.png) | ![repeater tile](img/repeater_tile_fr64.png) |

## RTL excerpt (`rtl/`, SystemVerilog, 20 files, about 4,600 lines)

| Folder | What it is |
|---|---|
| `link/` | Chip-to-chip link: the host-side link logic, the link layer, a PHY wrapper and CRC |
| `reduce/` | The fixed-order FP32 reduction tree, with its testbench |
| `bus/` | The return bus that carries results from the lane slots to the hub, with its own checker |
| `reset/` | The reset sequencer and reset tree (power-on, lost lock, cross-die reset) |
| `common/` | The packages and helper modules the files above need |

These files are copied unchanged from the die RTL as of 27 Dec 2026. The folder is an excerpt, not a standalone build: the
top-level integration, the sequencer and the ROM-facing blocks are not included.

## Method

- A pass line is written before every run and is never changed afterwards. A miss is recorded as a miss.
- Every new check is first proven on a planted fault (open, short, pin swap, cell swap, moved tile) before it is trusted.
- Laptop and desktop runs go through a shared memory/thread gate. Long runs are reviewed before launch.

## Not done yet

- The full ROM tile (strip + macros) is not assembled or signed off.
- The die top, full-chip DRC/LVS, extracted full-chip timing and IR analysis are not done.
- No fabrication and no silicon measurements.
