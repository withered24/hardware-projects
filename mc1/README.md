# mc1 — hardwired-weights LLM inference chip (preview)

MC-1 is a two-die LLM inference chip on the ASAP7 7 nm predictive PDK. The model's weights are built into the
chip as **mask ROM** (each bit is a via, either present or absent) instead of being loaded from DRAM. Each die
streams its ROM through lane engines, sums the partial results in a fixed-order FP32 tree, and exchanges them with
the other die over a short chip-to-chip link. Only the attention KV cache sits in external GDDR7.

This folder holds the blocks that are finished so far and an excerpt of the RTL. Everything is **pre-silicon**:
nothing has been fabricated. Full-chip signoff is still in progress. The folder contains no model weights and no
ROM contents.

```
                         one die
 ┌──────────────────────────────────────────────────────────────┐
 │ mask-ROM macros ──► ROM read strip ──► lane engines           │
 │  (via-programmed)    (decode, sense,        │                 │
 │                       latch)                ▼                 │
 │                                    fixed-order FP32 tree      │
 │                                             │                 │
 │ attention engine ◄──── return bus ◄─────────┘                 │
 │  (dot units) ◄──► GDDR7 front end (KV cache)                  │
 │                        │                                      │
 │ reset sequencer ··► sequencer / dispatcher                    │
 └────────────────────────┼─────────────────────────────────────┘
                          ▼
              chip-to-chip link (CRC + replay) ◄──► second die
```

## Layout

```
openroad/rom_macro_template/   ROM macro, with the via layer that holds the data removed: GDS + render
openroad/rom_read_strip/       ROM read strip: GDS + render
openroad/attn_dot_unit/        attention dot-product unit: GDS + render
openroad/repeater_tile_fr64/   64-bit repeater tile: GDS + render
openroad/SHA256_uncompressed.txt   hashes of the original GDS files
openroad/ASAP7_LICENSE.txt     licence of the ASAP7 standard cells inside the GDS (BSD-3-Clause)
rtl/link/                      chip-to-chip link: host-side link logic, link layer, PHY wrapper, CRC
rtl/reduce/                    fixed-order FP32 reduction tree + testbench
rtl/bus/                       return bus from the lane slots to the hub, with its own checker
rtl/reset/                     reset sequencer and reset tree (power-on, lost lock, cross-die reset)
rtl/common/                    packages and helper modules the files above need
```

The RTL is copied unchanged from the die RTL as of 27 Dec 2026, and adds up to 20 files and about 4,600 lines of
SystemVerilog. It is an excerpt, not a standalone build: the top-level integration, the sequencer and the
ROM-facing blocks are not included.

## Physical design (ASAP7)

The blocks were taken from RTL to GDS with OpenROAD (ORFS) on the ASAP7 7 nm predictive PDK. DRC and LVS were run
with KLayout against the kit's rule decks, and timing with OpenSTA at the SS, TT and FF corners. The GDS files are
gzip-compressed, and `die.png` in each folder is a render of the whole block.

| block | size (µm) | DRC / LVS | timing | status |
|---|---|---|---|---|
| Attention dot unit | 77.1 × 77.1 (3,595 µm², 64 % utilization) | pass / pass | SS setup +110.6 ps (requirement +81); hold SS / TT / FF +63.9 / +32.2 / +4.5 ps | signed off 17 Dec; re-check on the newer rule deck open |
| 64-bit repeater tile | 10.75 × 2.88 | pass / pass | pass at SS / TT / FF | signed off 26 Dec |
| ROM read strip | 48.8 × 50.2 | 0 / 812 of 812 pins | pass at SS / TT / FF (FF min slack +0.62 ps) | signed off 20 Dec, **reopened** 21 Dec: IR drop 39 mV against a 15 mV budget; new power grid in progress |
| ROM macro (template) | 49.5 × 15.6 (top cell) | DRC pass; extracted vs. schematic: 0 differences in 73,260 transistors | – | **candidate, not released**: final compare, supply solve and real contents still open |

| ROM read strip | ROM macro (template) |
|---|---|
| ![ROM read strip](openroad/rom_read_strip/die.png) | ![ROM macro template](openroad/rom_macro_template/die.png) |
| **Attention dot unit** | **Repeater tile** |
| ![attention dot unit](openroad/attn_dot_unit/die.png) | ![repeater tile](openroad/repeater_tile_fr64/die.png) |

## Verification

- Each LVS check is proven on planted faults before it counts: short, open, wrong supply, pin swap, swapped
  schematic net and swapped cell must each give MISMATCH.
- DRC is proven on a mixed 3 × 4 array of tiles that passes, and the same array with one tile moved by 0.108 µm
  must fail.
- ROM macro: all four macro forms read back correctly, and a function check found 0 of 513 decoder outputs and
  0 of 8,192 drivers wrong.
- Repeater tile: the routed netlist matches its reference over 4,000 random cycles, and a planted netlist fault
  is caught.
- A pass line is written before each run and never changed afterwards. A miss is recorded as a miss.

## Not done

- The full ROM tile (strip + macros) is not assembled or signed off.
- The die top, full-chip DRC/LVS, extracted full-chip timing and IR analysis are not done.
- Nothing has been fabricated, so there are no silicon measurements.
