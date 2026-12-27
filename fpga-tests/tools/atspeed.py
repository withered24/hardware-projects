"""atspeed.py: the SoC designs running free at a real clock on the DE2-115.

    python tools/atspeed.py gen   [design ...]     generate builds/as_<design>/
    python tools/atspeed.py build [design ...]     compile with Quartus, report fit, timing, fmax
    python tools/atspeed.py sim   design [job ...] run jobs on the harness in Icarus (no board)
    python tools/atspeed.py hw    design [job ...] run jobs on the board over JTAG
    python tools/atspeed.py all   [design ...]     hw: every design (built ones) and job, then the report
    python tools/atspeed.py report                 results/atspeed.html from the results so far

Unlike the replay suites (one DUT edge per 8 base cycles, inputs from a trace),
here the design runs on its own: the host loads memories over JTAG with the
design held in reset, starts it, and reads back the results when it says it is
done. The clock is a PLL output (MHZ below, chosen from the timing report).
The cycle count in STAT is exact, so the hardware's cycle counts must equal the
simulation's.

A job is an op list (see atspeed/tb/as_tb.sv) run by atspeed.tcl on the board,
or by as_tb.sv in simulation, and a check of what comes back with the same
golden models the repos' own tests use.
"""
import json
import os
import shutil
import subprocess
import sys
import time
import zlib
from fractions import Fraction
from pathlib import Path

TOOLS = Path(__file__).resolve().parent
FT = TOOLS.parent
ROOT = FT.parent
AS = FT / "atspeed"
sys.path.insert(0, str(TOOLS))
from qcompat import convert  # noqa: E402
import build as qbuild  # noqa: E402
from gen import DEVICE, PINS  # noqa: E402

QBIN = Path(os.environ.get("QUARTUS_BIN", r"C:\altera_lite\25.1std\quartus\bin64"))
OSS = Path(os.environ.get("OSS_CAD", str(Path.home() / "tools" / "oss-cad-suite")))
RVGCC = Path(os.environ.get("RISCV_GCC_BIN", str(Path.home() / "tools" / "xpack-riscv-none-elf-gcc-15.2.0-1" / "bin")))
CABLE = os.environ.setdefault("REPLAY_CABLE", "USB-Blaster [USB-0]")
BUF_WORDS = 4096

SA = ROOT / "systolic-accel"
CORE = [SA / "riscv-core" / "rtl" / f"{f}.sv" for f in
        ("rv32i_pkg", "alu", "branch_unit", "csr", "decoder", "immgen", "regfile", "core")]
ACCEL = [SA / "rtl" / f for f in ("accel_pkg.sv", "pe.sv", "systolic_array.sv", "dpram64.sv",
                                  "accel_core.sv", "accel_axil.sv")]

EW1 = ROOT / "ew-decoder"
EW2 = FT / "v2" / "ew-decoder"
EW_CPU = [f"rtl/cpu/{f}.sv" for f in ("rv32i_pkg", "alu", "branch_unit", "decoder", "immgen", "regfile",
                                      "csr", "core")]
EW_RTL = [f"rtl/{f}.sv" for f in ("ew_pkg", "bf16_mul", "fp32_add", "ew_lane", "sync_fifo", "axi_rd_stream",
                                  "axi_wr_stream", "weight_decoder", "gemv_core", "ew_ctrl", "ew_top")]


def ew_sources(repo, v2):
    rtl = EW_RTL[:4] + ["rtl/sram_2p.sv"] + EW_RTL[4:] if v2 else EW_RTL
    return [repo / f for f in EW_CPU + rtl] + [AS / "rtl" / "as_dram.sv"]


QC = [FT / "fpga" / "rtl" / "qcompat_pkg.sv"]


def gpu_sources(name):
    from suites import sources_for
    return [FT / "fpga" / "rtl" / "dclk_gate.sv"] + sources_for(name, patched=True)


# The GPU's clock is the PLL base clock gated to one edge in 8 (as_gpu.sv).
# Clocks: the PLL output (base) and the gated GPU clock (dclk), as in the
# replay builds (tools/gen.py gen_sdc, PH = 8).
GPU_SDC = """
set base [get_clocks {*pll1|clk[0]}]
create_generated_clock -name dclk -source [get_pins -compatibility_mode {*pll1|clk[0]}] \\
    [get_pins -compatibility_mode {u_gate|u_ctrl|outclk}]
# GPU and controller registers: one GPU edge per 8 base cycles (E7)
set_multicycle_path -setup -end -from [get_clocks dclk] -to [get_clocks dclk] 8
set_multicycle_path -hold  -end -from [get_clocks dclk] -to [get_clocks dclk] 7
# gpu_mem's holding registers (E5 at the latest) into GPU registers (E7)
set_multicycle_path -setup -end -from $base -to [get_clocks dclk] 2
set_multicycle_path -hold  -end -from $base -to [get_clocks dclk] 1
# GPU registers (E7) into gpu_mem's base-clock RAM ports (E4 at the earliest)
set_multicycle_path -setup -end -from [get_clocks dclk] -to $base 5
set_multicycle_path -hold  -end -from [get_clocks dclk] -to $base 4
# the PLL lock into the GPU clock domain goes through a synchronizer
set_false_path -to [get_registers {*lk_s[0]}]
"""

# MHZ: the PLL clock the bitstream is built for (set from the fmax report).
# clk_div: the design's clock is the PLL clock / clk_div (the GPU's, 8).
# defines: `define for both Quartus and Icarus (Quartus also gets SYNTHESIS);
# sim_defines: Icarus only.
# GPU "random" (gpu_kernels("random"), ~25 random kernels) is left out of the board jobs: its op list is
# ~1,100 small JTAG writes at ~2 s each (45-100 min per design). It passes in simulation; run it with
# `atspeed.py sim gpu_v1 random`. Batch its writes before putting it back on the board.
DESIGNS = {
    "systolic": dict(mhz=37.5, top=AS / "rtl" / "as_systolic.sv",
                     sources=CORE + ACCEL + [AS / "patches" / "systolic" / "soc_top.sv"],
                     jobs=["test_gemm", "mnist"]),
    "ew_v1": dict(mhz=25, top=AS / "rtl" / "as_ew.sv", sources=ew_sources(EW1, False),
                  jobs=["layer", "random", "real"], repo=EW1),
    "ew_v2": dict(mhz=25, top=AS / "rtl" / "as_ew.sv", sources=ew_sources(EW2, True), defines=["EW_V2"],
                  jobs=["layer", "random", "real"], repo=EW2),
    "gpu_v1": dict(mhz=50, clk_div=8, top=AS / "rtl" / "as_gpu.sv", sources=gpu_sources("gpu_v1"), pre=QC,
                   sim_defines=["SYNTHESIS"], sdc=GPU_SDC, jobs=["tests", "bench"],
                   repo=ROOT / "simt-gpu"),
    "gpu_v2": dict(mhz=50, clk_div=8, top=AS / "rtl" / "as_gpu.sv", sources=gpu_sources("gpu_v2"), pre=QC,
                   sim_defines=["SYNTHESIS"], sdc=GPU_SDC, jobs=["tests", "bench"],
                   repo=FT / "v2" / "simt-gpu"),
}
COMMON = [FT / "fpga" / "rtl" / "rt_ram.sv", AS / "rtl" / "as_ctl.sv", AS / "rtl" / "as_pll.sv",
          AS / "rtl" / "as_tdp_ram.sv"]


def bdir(d):
    return FT / "builds" / f"as_{d}"


def fresh_dir(p):
    """Make p an empty directory.

    A synced folder (e.g. OneDrive) can keep a handle on a just-emptied folder so that removing
    the folder itself fails with "Access is denied" for many seconds (seen 2026-11-18). Deleting the
    files inside works, so empty the folder and keep it instead of removing and recreating it."""
    p.mkdir(parents=True, exist_ok=True)
    for c in p.iterdir():
        if c.is_dir() and not c.is_symlink():
            fresh_dir(c)
            try:
                c.rmdir()
            except PermissionError:
                pass            # an empty leftover folder is harmless
        else:
            c.unlink()


def design_id(d):
    return zlib.crc32(f"atspeed:{d}:{DESIGNS[d]['mhz']}".encode()) & 0xFFFFFFFF


def pll(mhz):
    f = (Fraction(str(mhz)) / 50).limit_denominator(32)
    return f.numerator, f.denominator


def env_tools():
    env = dict(os.environ)
    env["PATH"] = os.pathsep.join([str(OSS / "bin"), str(OSS / "lib"), env.get("PATH", ""), str(RVGCC)])
    return env


# ---------------------------------------------------------------- generate / build
def scope_imports(text):
    """Move file-level `import pkg::*;` lines into each module's header.

    Quartus puts file-level imports into one compilation-unit scope shared by
    every file, so the CPU's rv32i_pkg and the ew engine's ew_pkg (both define
    OP_CUSTOM0) collide. `module m import pkg::*; #(...)` scopes them to the
    module, which is how the repos' simulators already treat them. Line
    numbers stay the same."""
    import re
    lines = text.split("\n")
    pk = []
    for i, line in enumerate(lines):
        mt = re.fullmatch(r"\s*import\s+(\w+)::\*;\s*(//.*)?", line)
        if mt and not any(re.match(r"\s*module\b", x) for x in lines[:i]):
            pk.append(mt.group(1))
            lines[i] = ""
    if pk:
        imp = "import " + ", ".join(f"{x}::*" for x in pk) + ";"
        lines = [re.sub(r"^(\s*module\s+\w+)", lambda mm: f"{mm.group(1)} {imp}", ln) for ln in lines]
    return "\n".join(lines)


def generate(d):
    m = DESIGNS[d]
    bd = bdir(d)
    src = bd / "src"
    fresh_dir(src)
    files = []
    for f in m.get("pre", []) + m["sources"] + [m["top"]]:
        out = src / f.name
        out.write_text(scope_imports(convert(f.read_text(encoding="utf-8"))), newline="\n", encoding="utf-8")
        files.append(out)
    mul, div = pll(m["mhz"])
    base_khz = 50000 * mul // div
    khz = base_khz // m.get("clk_div", 1)
    qsf = [f'set_global_assignment -name FAMILY "Cyclone IV E"',
           f"set_global_assignment -name DEVICE {DEVICE}",
           "set_global_assignment -name TOP_LEVEL_ENTITY as_top",
           "set_global_assignment -name PROJECT_OUTPUT_DIRECTORY output",
           'set_global_assignment -name VERILOG_MACRO "SYNTHESIS=1"',
           "set_global_assignment -name SDC_FILE as.sdc",
           'set_global_assignment -name RESERVE_ALL_UNUSED_PINS_WEAK_PULLUP "AS INPUT TRI-STATED"',
           'set_global_assignment -name OPTIMIZATION_MODE "HIGH PERFORMANCE EFFORT"',
           "set_global_assignment -name TIMING_ANALYZER_MULTICORNER_ANALYSIS ON",
           "set_global_assignment -name NUM_PARALLEL_PROCESSORS 4",
           *[f'set_global_assignment -name VERILOG_MACRO "{x}=1"' for x in m.get("defines", [])],
           f"set_parameter -name ID {design_id(d)}",
           f"set_parameter -name MUL {mul}", f"set_parameter -name DIV {div}",
           f"set_parameter -name FREQ_KHZ {khz}"]
    for f in COMMON + files:
        qsf.append(f'set_global_assignment -name SYSTEMVERILOG_FILE "{f.as_posix()}"')
    for pin, loc in PINS.items():
        qsf.append(f"set_location_assignment {loc} -to {pin}")
        qsf.append(f'set_instance_assignment -name IO_STANDARD "3.3-V LVTTL" -to {pin}')
    (bd / "as.qpf").write_text('PROJECT_REVISION = "as"\n')
    (bd / "as.qsf").write_text("\n".join(qsf) + "\n")
    (bd / "as.sdc").write_text(
        "create_clock -name clock_50 -period 20.000 [get_ports CLOCK_50]\n"
        "derive_pll_clocks\nderive_clock_uncertainty\n"
        + m.get("sdc", ""))
    meta = dict(design=d, mhz=m["mhz"], khz=khz, base_khz=base_khz, mul=mul, div=div, id=design_id(d),
                defines=m.get("defines", []), sim_defines=m.get("sim_defines", []),
                sim_sources=[str(p) for p in COMMON + m.get("pre", []) + m["sources"] + [m["top"]]])
    (bd / "meta.json").write_text(json.dumps(meta, indent=1))
    print(f"[atspeed] gen {d}: {khz / 1000:g} MHz (50 x {mul}/{div}"
          + (f" / {m['clk_div']}" if m.get("clk_div", 1) > 1 else "") + f"), id {meta['id']:08X} -> {bd}")
    return meta


def fmax(out):
    """Fmax per clock and corner from as.sta.rpt."""
    f = out / "as.sta.rpt"
    res = {}
    if not f.exists():
        return res
    corner = None
    lines = f.read_text(errors="replace").splitlines()
    for i, line in enumerate(lines):
        if "Fmax Summary" in line:
            corner = line.split(";")[1].strip() if ";" in line else line.strip()
            for l2 in lines[i + 1:i + 20]:
                parts = [p.strip() for p in l2.split(";") if p.strip()]
                if len(parts) >= 3 and "MHz" in parts[0]:
                    res[f"{corner} | {parts[2]}"] = parts[0]
    return res


def build(d):
    meta = generate(d)
    bd = bdir(d)
    t = time.time()
    with open(bd / "compile.log", "w") as log:
        try:
            rc = subprocess.run([str(QBIN / "quartus_sh"), "--flow", "compile", "as"], cwd=bd,
                                stdout=log, stderr=subprocess.STDOUT, timeout=qbuild.TIMEOUT_S).returncode
        except subprocess.TimeoutExpired:
            rc = "timeout"
    out = bd / "output"
    fit, sta = qbuild.fit_summary(out, "as"), qbuild.sta_summary(out, "as")
    fm = fmax(out)
    ok = rc == 0 and (out / "as.sof").exists() and bool(sta) and all(v >= 0 for v in sta.values())
    r = dict(design=d, mhz=meta["khz"] / 1000, ok=ok, rc=str(rc), fit=fit, slack=sta, fmax=fm,
             compile_s=round(time.time() - t))
    (bd / "build.json").write_text(json.dumps(r, indent=1))
    print(f"[atspeed] build {d} at {meta['khz'] / 1000:g} MHz: {'OK' if ok else 'NOT READY'} "
          f"({r['compile_s']} s); LEs {fit.get('Total logic elements', '?')}, "
          f"memory {fit.get('Total memory bits', '?')}")
    for k, v in sorted(sta.items()):
        print(f"    {k:60s} {v:9.3f} ns" + ("   <-- NEGATIVE" if v < 0 else ""))
    for k, v in fm.items():
        print(f"    fmax {k}: {v}")
    if rc != 0:
        errs = [l for l in (bd / "compile.log").read_text(errors="replace").splitlines() if l.startswith("Error")]
        print("\n".join(errs[:15]))
    return r


# ---------------------------------------------------------------- ops
class Ops:
    """An op list for as_tb.sv / atspeed.tcl, with its data files in `wd`."""

    def __init__(self, wd: Path):
        self.wd = wd
        self.lines = []
        self.n = 0
        self.reads = []                   # (name, out files)

    def _f(self, tag):
        self.n += 1
        return (self.wd / f"{self.n:03d}_{tag}.hex").as_posix()

    def write(self, sel, addr, words):
        for o in range(0, len(words), BUF_WORDS):
            part = words[o:o + BUF_WORDS]
            fn = self._f("w")
            Path(fn).write_text("".join(f"{w & 0xFFFFFFFF:08x}\n" for w in part))
            self.lines.append(f"W {sel:x} {addr + o:x} {len(part):x} {fn}")

    def read(self, name, sel, addr, count):
        files = []
        for o in range(0, count, BUF_WORDS):
            n = min(BUF_WORDS, count - o)
            fn = self._f("r")
            files.append((fn, n))
            self.lines.append(f"R {sel:x} {addr + o:x} {n:x} {fn}")
        self.reads.append((name, files))

    def args(self, a):
        a = list(a) + [0] * (4 - len(a))
        self.lines.append("ARGS " + " ".join(f"{x & 0xFFFFFFFF:x}" for x in a))

    def run(self, max_cycles):
        self.lines.append(f"RUN {max_cycles:x}")

    def rst(self):
        self.lines.append("RST")

    def stat(self, name):
        fn = self._f("stat")
        self.reads.append((name, [(fn, 16)]))
        self.lines.append(f"STAT {fn}")

    def save(self):
        p = self.wd / "ops.txt"
        p.write_text("\n".join(self.lines) + "\n", newline="\n")
        return p

    def results(self):
        out = {}
        for name, files in self.reads:
            words = []
            for fn, n in files:
                ws = [l.strip() for l in Path(fn).read_text().splitlines()
                      if l.strip() and not l.startswith("//")]
                if len(ws) < n:
                    raise RuntimeError(f"{fn}: {len(ws)} words, want {n}")
                words += [int(w, 16) if "x" not in w.lower() else 0 for w in ws[:n]]
            out.setdefault(name, []).extend(words)
        return out


def hexwords(path):
    return [int(l, 16) for l in Path(path).read_text().split()]


def stat_dict(s):
    return dict(token=s[0], running=s[1] & 1, done=(s[1] >> 1) & 1, magic=s[2], id=s[3], khz=s[4],
                cycles=s[5] | (s[6] << 32), runs=s[7], res=s[8:16])


# ---------------------------------------------------------------- jobs: systolic SoC
def sw_build_systolic(prog):
    r = subprocess.run([sys.executable, str(SA / "sw" / "build.py"), prog], capture_output=True, text=True,
                       env=env_tools())
    if r.returncode:
        sys.exit(f"sw build {prog} failed:\n{r.stdout}\n{r.stderr}")
    return SA / "sw" / "build" / f"{prog}.hex"


def job_systolic(prog, wd):
    words = hexwords(sw_build_systolic(prog))
    o = Ops(wd)
    o.rst()
    o.write(0, 0, words)
    o.read("image", 0, 0, len(words))
    o.run({"test_gemm": 20_000_000, "mnist": 40_000_000}.get(prog, 40_000_000))
    o.stat("stat")
    o.rst()
    o.read("console", 1, 0, 2048)
    o.stat("stat_after")

    def check(r):
        st = stat_dict(r["stat"])
        n_cons = st["res"][1]
        text = bytes(w & 0xFF for w in r["console"][:min(n_cons, 2048)]).decode("latin-1")
        problems = []
        if r["image"] != words:
            bad = sum(a != b for a, b in zip(r["image"], words))
            problems.append(f"program readback: {bad} of {len(words)} words differ")
        if not st["done"]:
            problems.append("no TOHOST write (timeout)")
        if st["res"][0] != 0:
            problems.append(f"exit code {st['res'][0]}")
        if st["res"][2] != 1:
            problems.append(f"{st['res'][2]} TOHOST writes")
        if not text.rstrip().endswith("PASS"):
            problems.append("console doesn't end with PASS")
        return dict(cycles=st["cycles"], console=text, problems=problems,
                    compare=dict(cycles=st["cycles"], console=text))
    return o, check



# ---------------------------------------------------------------- jobs: ew-decoder SoC
# The repo's tb/test_cpu.py, on the board: the same jobs (same seeds, same
# weights and x), the same driver binary, the same checks. The difference is
# memory: the jobs' DRAM image doesn't fit the 256 KB on-chip DRAM, so they
# run in batches, one driver run per batch, each batch with its own image.
EW_JOBS, EW_RES, EW_DONE = 0x8000, 0xC000, 0xFFFC
DRAM_BYTES = 256 * 1024
IMG_BASE = 0x1000


def ew_import(d):
    sw = str(DESIGNS[d]["repo"] / "sw")
    if sw not in sys.path:
        sys.path.insert(0, sw)


def ew_driver(d):
    r = subprocess.run([sys.executable, "-c", "import sys; sys.path.insert(0, sys.argv[1]); "
                        "from build import build; print(build())", str(DESIGNS[d]["repo"] / "sw" / "driver")],
                       capture_output=True, text=True, env=env_tools())
    if r.returncode:
        sys.exit(f"driver build failed:\n{r.stdout}\n{r.stderr}")
    b = Path(r.stdout.strip().splitlines()[-1]).read_bytes()
    b += b"\0" * (-len(b) % 4)
    return [int.from_bytes(b[i:i + 4], "little") for i in range(0, len(b), 4)]


# The "real" job: every linear matrix of one Qwen2.5-0.5B decoder layer
# (tb/test_real.py's model), each cut to the first rows whose raw BF16 fits
# one on-chip DRAM image, decoded and then on the raw-BF16 bypass. Each image
# runs twice: at a DRAM budget of 8 B/cycle (bandwidth-bound, the repo's
# RESULTS.md operating point: decoded should beat raw by ~1.42x) and with no
# budget (16 B/cycle beats: compute-bound, decoded ~= raw).
REAL_LAYER = int(os.environ.get("EW_LAYER", "21"))
REAL_PROJ = ["self_attn.q_proj", "self_attn.k_proj", "self_attn.v_proj", "self_attn.o_proj",
             "mlp.gate_proj", "mlp.up_proj", "mlp.down_proj"]
REAL_RAW_BYTES = 236_000            # raw BF16 slice budget per image (DRAM 256 KB, image at 4 KB)
REAL_BWS = (8, 0)


def real_slices(n=REAL_LAYER):
    """{proj: uint16 rows x cols}, cached in builds/ so the 1 GB model is read once."""
    import numpy as np
    cache = FT / "builds" / f"real_l{n}.npz"
    if cache.exists():
        z = np.load(cache)
        return {k: z[k] for k in z.files}
    sys.path.insert(0, str(EW1 / "analysis"))
    from measure import bf16_tensors
    # the model is not in git: look in this checkout, then the working ew-decoder next to the repo
    cands = [Path(os.environ["EW_WEIGHTS"])] if "EW_WEIGHTS" in os.environ else []
    cands += [EW1 / "analysis" / "weights", ROOT.parent / "ew-decoder" / "analysis" / "weights"]
    files = next((sorted(c.glob("*.safetensors")) for c in cands if list(c.glob("*.safetensors"))), [])
    if not files:
        sys.exit("no Qwen2.5-0.5B model in " + ", ".join(map(str, cands))
                 + " (ew-decoder: python analysis/measure.py downloads it; or set EW_WEIGHTS)")
    want = {f"model.layers.{n}.{p}.weight": p.split(".")[-1] for p in REAL_PROJ}
    got = {}
    for f in files:
        for name, w in bf16_tensors(f):
            if name in want:
                rows = min(w.shape[0], REAL_RAW_BYTES // (2 * w.shape[1]) // 8 * 8)
                got[want[name]] = np.ascontiguousarray(w[:rows])
    out = {p.split(".")[-1]: got[p.split(".")[-1]] for p in REAL_PROJ}
    cache.parent.mkdir(parents=True, exist_ok=True)
    np.savez(cache, **out)
    return out


def ew_specs(test):
    """(name, w, x, bypass) in the order tb/test_cpu.py draws them."""
    import numpy as np
    from ewformat import synthetic_bf16
    out = []
    if test == "layer":
        rng = np.random.default_rng(7)
        d, kv, ffn = 128, 32, 384
        shapes = {"q": (d, d), "k": (kv, d), "v": (kv, d), "o": (d, d),
                  "gate": (ffn, d), "up": (ffn, d), "down": (d, ffn)}
        ws = {n: synthetic_bf16(r, c, rng) for n, (r, c) in shapes.items()}
        for n, w in ws.items():
            out.append((n, w, synthetic_bf16(1, w.shape[1], rng, std=1.0)[0], False))
        out.append(("up (raw)", ws["up"], out[5][2], True))
    elif test == "random":
        rng = np.random.default_rng(11)
        for k in range(24):
            rows = int(rng.integers(1, 9)) * 8
            cols = int(rng.integers(1, 5)) * 64
            w = synthetic_bf16(rows, cols, rng, std=float(rng.choice([0.002, 0.02, 0.3])),
                               outlier_frac=float(rng.choice([0, 0.01, 0.2])))
            x = synthetic_bf16(1, cols, rng, std=1.0)[0]
            out.append((f"r{k}", w, x, bool(rng.random() < 0.25)))
    elif test == "real":
        rng = np.random.default_rng(REAL_LAYER)
        for name, w in real_slices().items():
            x = synthetic_bf16(1, w.shape[1], rng, std=1.0)[0]
            out.append((name, w, x, False))
            out.append((f"{name} (raw)", w, x, True))
    elif test == "smoke":                # a quick harness check, not a test of its own
        return ew_specs("random")[:3]
    else:
        sys.exit(f"unknown ew job {test} (layer, random, real, smoke)")
    return out


def ew_batches(specs):
    """Group the jobs, in order, into images that fit the on-chip DRAM."""
    from image import Image
    groups, cur, used = [], [], 0
    for sp in specs:
        probe = Image(IMG_BASE)
        probe.add_job(sp[1], sp[2], bypass=sp[3])
        size = probe.next - IMG_BASE
        if cur and IMG_BASE + used + size > DRAM_BYTES:
            groups.append(cur)
            cur, used = [], 0
        cur.append(sp)
        used += size
    groups.append(cur)
    out = []
    for g in groups:
        img = Image(IMG_BASE)
        jobs = [img.add_job(w, x, bypass=bp) for _, w, x, bp in g]
        assert img.next <= DRAM_BYTES, img.next
        out.append(([sp[0] for sp in g], img, jobs))
    return out


def real_speedups(per_job, batches):
    """Decoded vs raw cycles per matrix and budget, plus the totals."""
    by = {(p["job"], p["bw"]): p for p in per_job}
    bits = {n: j.enc.bits_per_weight() for names, img, jobs in batches
            for n, j in zip(names, jobs) if not j.bypass}
    rows = []
    for bw in REAL_BWS:
        td = tr = 0
        for n in bits:
            dj, rj = by.get((n, bw)), by.get((f"{n} (raw)", bw))
            if not (dj and rj and dj["cycles"] and rj["cycles"]):
                continue
            td, tr = td + dj["cycles"], tr + rj["cycles"]
            rows.append(dict(mat=n, bw=bw, rows=dj["rows"], cols=dj["cols"], bits=round(bits[n], 4),
                             decoded=dj["cycles"], raw=rj["cycles"],
                             speedup=round(rj["cycles"] / dj["cycles"], 4), ceiling=round(16 / bits[n], 4)))
        if td:
            rows.append(dict(mat="all", bw=bw, decoded=td, raw=tr, speedup=round(tr / td, 4)))
    return rows


def job_ew(d, test, wd):
    import numpy as np
    ew_import(d)
    import golden
    prog = ew_driver(d)

    def tag(bi, bw):
        return f"{bi}" + (f"_bw{bw}" if len(bws) > 1 else "")
    batches = ew_batches(ew_specs(test))
    bws = REAL_BWS if test == "real" else (0,)
    o = Ops(wd)
    for bi, (names, img, jobs) in enumerate(batches):
        buf = bytes(img.buf) + b"\0" * (img.next - len(img.buf))
        dram = np.frombuffer(buf[IMG_BASE:img.next], "<u4").tolist()
        table = [len(jobs)]
        for j in jobs:
            table += [j.rows, j.cols, int(j.bypass), j.base, j.n_esc, j.code_addr, j.smr_addr,
                      j.esc_addr, j.tbase_addr, j.x_addr, j.y_addr]
        o.rst()
        o.write(0, 0, prog)
        o.write(0, EW_JOBS >> 2, table)
        o.write(1, IMG_BASE >> 2, dram)
        if bi == 0:
            o.read("prog", 0, 0, len(prog))
        for bw in bws:                   # the image is read-only but for y, which every run rewrites
            t = tag(bi, bw)
            o.rst()
            o.write(0, EW_DONE >> 2, [0])
            o.args([bw])                 # CTRL[8] persists on the board: always set it
            o.run(4_000_000)
            o.stat(f"stat{t}")
            o.rst()
            o.read(f"res{t}", 0, EW_RES >> 2, 4 * len(jobs))
            for k, j in enumerate(jobs):
                o.read(f"y{t}_{k}", 1, j.y_addr >> 2, j.rows)

    def check(r):
        problems, per_job, cmp = [], [], dict(batch_cycles=[], res=[], y_crc=[])
        if r["prog"] != prog:
            problems.append("driver readback differs")
        total = 0
        for bi, bw, (names, img, jobs) in ((bi, bw, b) for bi, b in enumerate(batches) for bw in bws):
            t = tag(bi, bw)
            st = stat_dict(r[f"stat{t}"])
            total += st["cycles"]
            cmp["batch_cycles"].append(st["cycles"])
            if not st["done"]:
                problems.append(f"batch {t}: no DONE write (timeout)")
            if st["res"][0] != 1 or st["res"][1] != 1:
                problems.append(f"batch {t}: DONE value {st['res'][0]}, {st['res'][1]} DONE writes")
            if st["res"][2]:
                problems.append(f"batch {t}: {st['res'][2]} instructions retired illegal or trapped")
            res = r[f"res{t}"]
            cmp["res"] += res
            for k, (name, j) in enumerate(zip(names, jobs)):
                cyc, esc, st_esc, st_data = res[4 * k: 4 * k + 4]
                yw = r[f"y{t}_{k}"]
                cmp["y_crc"].append(zlib.crc32(np.asarray(yw, "<u4").tobytes()))
                y = np.asarray(yw, np.uint32).view(np.float32)
                want = golden.gemv(j.w, j.x, 8)
                ok = golden.same(y, want)
                if not ok.all():
                    i = int(np.argmin(ok))
                    problems.append(f"{name} @{bw}: y[{i}] got {golden.f32_bits(y[i]):08x} want "
                                    f"{golden.f32_bits(want[i]):08x} ({int((~ok).sum())} of {j.rows} rows wrong)")
                if cyc == 0:
                    problems.append(f"{name}: GEMV.WAIT returned 0 cycles")
                if not j.bypass and esc != j.n_esc:
                    problems.append(f"{name}: EW.STAT escapes {esc}, encoder wrote {j.n_esc}")
                per_job.append(dict(job=name, batch=bi, bw=bw, rows=j.rows, cols=j.cols, bypass=j.bypass,
                                    cycles=cyc, escapes=esc, esc_stalls=st_esc, data_stalls=st_data,
                                    y_ok=bool(ok.all())))
        out = dict(cycles=total, batches=len(batches), jobs=per_job, problems=problems, compare=cmp)
        if test == "real":
            out["speedup"] = real_speedups(per_job, batches)
        return out
    return o, check



# ---------------------------------------------------------------- jobs: SIMT GPU
# The repo's tb/test_gpu.py and tb/test_bench.py, on the board: the same
# kernels, inputs and seeds, and the same checks. Every kernel also runs on the
# golden model (gpu.run_model, thread by thread on the ISS) from the same
# memory image; the GPU's final 64 KiB must equal the model's word for word,
# its thread-instruction count must equal the model's, and each test's own
# Python check must hold. Between kernels only the words that change are
# written (the GPU should hold the model's final memory of the last kernel).
GPU_WORDS = 16384


def gpu_import(d):
    tb = str(DESIGNS[d]["repo"] / "tb")
    if tb not in sys.path:
        sys.path.insert(0, tb)


def s32(x):
    x &= 0xFFFFFFFF
    return x - (1 << 32) if x >> 31 else x


def gpu_kernels(test):
    """[(name, source, image, grid, block, args, check(mem, st) -> [problems])]"""
    import random
    import kernels as K
    from gpu import LANES, THREADS
    out = []

    def words_eq(img, addr, want, signed=True):
        def chk(mem, st):
            got = img.read_words(mem, addr, len(want), signed=signed)
            bad = [i for i in range(len(want)) if got[i] != want[i]]
            return [f"result[{bad[0]}] = {got[bad[0]]}, want {want[bad[0]]} ({len(bad)} wrong)"] if bad else []
        return chk

    def collatz(n):
        s = 0
        while n != 1:
            n = n // 2 if n % 2 == 0 else 3 * n + 1
            s += 1
        return s

    if test in ("tests", "smoke"):
        # test_vecadd
        n, rng = 1000, random.Random(1)
        a = [rng.randrange(-2**31, 2**31) for _ in range(n)]
        b = [rng.randrange(-2**31, 2**31) for _ in range(n)]
        img = K.Image()
        pa, pb, pc = img.words(a), img.words(b), img.words([0] * n)
        args = img.words([pa, pb, pc, n])
        out.append(("vecadd", K.VECADD, img, (n + THREADS - 1) // THREADS, THREADS, args,
                    words_eq(img, pc, [s32(x + y) for x, y in zip(a, b)])))
    if test == "tests":
        # test_saxpy
        n, alpha, rng = 640, -7, random.Random(2)
        x = [rng.randrange(-1000, 1000) for _ in range(n)]
        y = [rng.randrange(-1000, 1000) for _ in range(n)]
        img = K.Image()
        px, py = img.words(x), img.words(y)
        args = img.words([px, py, alpha, n])
        out.append(("saxpy", K.SAXPY, img, n // THREADS, THREADS, args,
                    words_eq(img, py, [alpha * xi + yi for xi, yi in zip(x, y)])))
        # test_matmul
        M, Kd, N, rng = 16, 12, THREADS, random.Random(3)
        A = [[rng.randrange(-128, 128) for _ in range(Kd)] for _ in range(M)]
        B = [[rng.randrange(-128, 128) for _ in range(N)] for _ in range(Kd)]
        img = K.Image()
        pA = img.words([v for row in A for v in row])
        pB = img.words([v for row in B for v in row])
        pC = img.words([0] * (M * N))
        args = img.words([pA, pB, pC, Kd, N])
        out.append(("matmul", K.MATMUL, img, M, N, args,
                    words_eq(img, pC, [sum(A[i][k] * B[k][j] for k in range(Kd))
                                       for i in range(M) for j in range(N)])))
        # test_collatz_divergence
        n, rng = 256, random.Random(4)
        start = [rng.randrange(1, 1000) for _ in range(n)]
        img = K.Image()
        ps, pout = img.words(start), img.words([0] * n)
        args = img.words([ps, pout, n])
        c0 = words_eq(img, pout, [collatz(v) for v in start])
        out.append(("collatz", K.COLLATZ, img, n // THREADS, THREADS, args,
                    lambda mem, st, c0=c0: c0(mem, st) + (
                        [] if st["thread_instrs"] < 0.9 * st["warp_instrs"] * LANES
                        else ["Collatz should diverge (SIMD efficiency >= 90%)"])))
        # test_coalescing
        n = 256
        for stride in (1, 2, 4, 8):
            img = K.Image()
            src = list(range(1000, 1000 + n * stride))
            pin, pout = img.words(src), img.words([0] * n)
            args = img.words([pin, pout, stride, n])
            c0 = words_eq(img, pout, src[::stride])
            want = n // LANES * (4 + stride + 1)
            out.append((f"coalescing s{stride}", K.STRIDED, img, n // THREADS, THREADS, args,
                        lambda mem, st, c0=c0, want=want: c0(mem, st) + (
                            [] if st["mem_lines"] == want else [f"{st['mem_lines']} memory lines, want {want}"])))
        # test_bytes_and_halfwords
        n, rng = 96, random.Random(5)
        b8 = bytes(rng.randrange(256) for _ in range(n))
        h16 = [rng.randrange(65536) for _ in range(n)]
        img = K.Image()
        pb = img.raw(b8)
        ph_ = img.raw(b"".join(v.to_bytes(2, "little") for v in h16))
        pout = img.words([0] * (4 * n))
        args = img.words([pb, ph_, pout, n])

        def c_bytes(mem, st, img=img, pb=pb, ph_=ph_, pout=pout, b8=b8, h16=h16, n=n):
            o = img.read_words(mem, pout, 4 * n)
            for i in range(n):
                sb, sh = b8[i] - 256 * (b8[i] >> 7), h16[i] - 65536 * (h16[i] >> 15)
                if o[4 * i:4 * i + 4] != [sb, b8[i], sh, h16[i]]:
                    return [f"thread {i}: loads {o[4 * i:4 * i + 4]}"]
                if mem[pb + i] != (b8[i] + 1) & 0xFF or \
                        int.from_bytes(mem[ph_ + 2 * i:ph_ + 2 * i + 2], "little") != (h16[i] + 3) & 0xFFFF:
                    return [f"thread {i}: byte/halfword store"]
            return []
        out.append(("bytes", K.BYTES, img, n // THREADS, THREADS, args, c_bytes))
        # test_subroutine_calls
        n, limit, rng = 160, 500, random.Random(6)
        x = [rng.randrange(-1000, 1000) for _ in range(n)]
        img = K.Image()
        px, py = img.words(x), img.words([0] * n)
        args = img.words([px, py, limit, n])
        out.append(("calls", K.CALLS, img, n // THREADS, THREADS, args,
                    words_eq(img, py, [min(abs(v), limit) for v in x])))
        # test_odd_block_sizes
        for block in (1, 5, 13, 24):
            n = 3 * block
            a, b = list(range(n)), list(range(100, 100 + n))
            img = K.Image()
            pa, pb, pc = img.words(a), img.words(b), img.words([0] * n)
            args = img.words([pa, pb, pc, n])
            out.append((f"odd block {block}", K.VECADD, img, 3, block, args,
                        words_eq(img, pc, [x + y for x, y in zip(a, b)])))
        # test_warps_hide_latency (the cycle comparison is in job_gpu's check)
        n = 512
        for block in (LANES, THREADS):
            img = K.Image()
            pa, pb, pc = img.words(range(n)), img.words(range(n)), img.words([0] * n)
            args = img.words([pa, pb, pc, n])
            out.append((f"warps {block // LANES}", K.VECADD, img, n // block, block, args,
                        words_eq(img, pc, [2 * i for i in range(n)])))
    elif test == "random":
        # test_random_kernels: seeds 1..25
        from randkernel import OUT_BYTES, TABLE_WORDS, Gen
        for seed in range(1, 26):
            rng = random.Random(seed)
            grid, block = rng.randrange(1, 7), rng.randrange(1, THREADS + 1)
            img = K.Image()
            table = img.words(rng.randrange(2**32) for _ in range(TABLE_WORDS))
            outp = img.alloc(grid * block * OUT_BYTES)
            args = img.words([table, outp])
            out.append((f"random {seed}", Gen(seed).kernel(), img, grid, block, args, lambda mem, st: []))
    elif test == "bench":
        # test_bench.py's GPU side (MEM_LATENCY 8): cycles must equal docs/bench.json
        rng = random.Random(42)
        a = [rng.randrange(-2**31, 2**31) for _ in range(1024)]
        b = [rng.randrange(-2**31, 2**31) for _ in range(1024)]
        start = [rng.randrange(1, 1000) for _ in range(256)]
        img = K.Image()
        pa, pb, pc = img.words(a), img.words(b), img.words([0] * 1024)
        args = img.words([pa, pb, pc, 1024])
        out.append(("bench vecadd", K.VECADD, img, 1024 // THREADS, THREADS, args,
                    words_eq(img, pc, [(x + y) & 0xFFFFFFFF for x, y in zip(a, b)], signed=False)))
        img = K.Image()
        ps, pout = img.words(start), img.words([0] * 256)
        args = img.words([ps, pout, 256])
        out.append(("bench collatz", K.COLLATZ, img, 256 // THREADS, THREADS, args,
                    words_eq(img, pout, [collatz(v) for v in start])))
    elif test != "smoke":
        sys.exit(f"unknown gpu job {test} (tests, random, bench, smoke)")
    return out


def runs_of(new, old, gap=8):
    """Contiguous (start, words) runs covering every index where new != old."""
    diff = [i for i in range(len(new)) if new[i] != old[i]]
    out = []
    for i in diff:
        if out and i - (out[-1][0] + out[-1][1]) <= gap:
            s, _ = out[-1]
            out[-1] = (s, i - s + 1)
        else:
            out.append((i, 1))
    return [(s, new[s:s + n]) for s, n in out]


def job_gpu(d, test, wd):
    import struct
    gpu_import(d)
    from gpu import LANES, THREADS, assemble, run_model
    ks = gpu_kernels(test)
    o = Ops(wd)
    plan = []
    prev = None                               # what the GPU's memory should hold
    for i, (name, src, img, grid, block, args, chk) in enumerate(ks):
        code = assemble(src)
        expect = bytearray(img.mem)
        instrs = run_model(code, expect, 0, grid, block, args)
        new = list(struct.unpack(f"<{GPU_WORDS}I", bytes(img.mem)))
        o.rst()
        o.write(0, 0, code)
        if prev is None:
            o.write(1, 0, new)                # the board's memory is unknown: all of it
        else:
            for s, ws in runs_of(new, prev):
                o.write(1, s, ws)
        o.args([0, grid, block, args])
        o.run(4_000_000)
        o.stat(f"stat{i}")
        o.rst()
        o.read(f"mem{i}", 1, 0, GPU_WORDS)
        prev = list(struct.unpack(f"<{GPU_WORDS}I", bytes(expect)))
        plan.append((name, grid, block, prev, instrs, chk))

    bench = {}
    bj = DESIGNS[d]["repo"] / "docs" / "bench.json"
    if test == "bench" and bj.exists():
        bench = json.loads(bj.read_text())

    def check(r):
        problems, per, cmp = [], [], dict(cycles=[], counters=[], mem_crc=[])
        total = 0
        for i, (name, grid, block, want, instrs, chk) in enumerate(plan):
            st = stat_dict(r[f"stat{i}"])
            cyc, wi, ti, ml, err = st["res"][:5]
            s = dict(cycles=cyc, warp_instrs=wi, thread_instrs=ti, mem_lines=ml)
            total += cyc
            got = r[f"mem{i}"]
            mem = struct.pack(f"<{GPU_WORDS}I", *got)
            cmp["cycles"].append(cyc)
            cmp["counters"].append([wi, ti, ml])
            cmp["mem_crc"].append(zlib.crc32(mem))
            pr = []
            if not st["done"]:
                pr.append("no done (timeout)")
            if err:
                pr.append("a thread hit an illegal instruction / EBREAK / MRET")
            if st["cycles"] != cyc:
                pr.append(f"controller counted {st['cycles']} cycles, GPU {cyc}")
            bad = [k for k in range(GPU_WORDS) if got[k] != want[k]]
            if bad:
                pr.append(f"{len(bad)} words differ from the model, first at {4 * bad[0]:#06x}: "
                          f"gpu {got[bad[0]]:#010x}, model {want[bad[0]]:#010x}")
            if ti != instrs:
                pr.append(f"GPU executed {ti} thread instructions, model {instrs}")
            pr += chk(bytearray(mem), s)
            key = {"bench vecadd": "gpu8_vecadd", "bench collatz": "gpu8_collatz"}.get(name)
            if key in bench:
                for f in ("cycles", "warp_instrs", "thread_instrs", "mem_lines"):
                    if bench[key][f] != s[f]:
                        pr.append(f"{f} {s[f]}, the repo's simulation (docs/bench.json) {bench[key][f]}")
            problems += [f"{name}: {p}" for p in pr]
            per.append(dict(kernel=name, grid=grid, block=block, **s,
                            simd_efficiency=round(ti / max(1, wi * LANES), 3), ok=not pr))
        if test == "tests":
            c = {p["kernel"]: p["cycles"] for p in per}
            w1, w4 = c.get(f"warps 1"), c.get(f"warps {THREADS // LANES}")
            if w1 and w4 and not w1 > 1.5 * w4:
                problems.append(f"warps: one warp per block {w1} cycles, not > 1.5 x four warps ({w4})")
        return dict(cycles=total, kernels=per, problems=problems, compare=cmp)
    return o, check


JOBS = {"systolic": job_systolic,
        "ew_v1": lambda job, wd: job_ew("ew_v1", job, wd),
        "ew_v2": lambda job, wd: job_ew("ew_v2", job, wd),
        "gpu_v1": lambda job, wd: job_gpu("gpu_v1", job, wd),
        "gpu_v2": lambda job, wd: job_gpu("gpu_v2", job, wd)}



# ---------------------------------------------------------------- run (sim / hw)
def sim_exe(d, job="as_tb"):
    meta = json.loads((bdir(d) / "meta.json").read_text()) if (bdir(d) / "meta.json").exists() else generate(d)
    exe = bdir(d) / "sim" / f"{job}.vvp"          # one per job: jobs may run in parallel
    exe.parent.mkdir(exist_ok=True)
    cmd = [str(OSS / "bin" / "iverilog"), "-g2012", "-DSIM", "-s", "as_tb", "-o", str(exe)] + \
        [f"-D{x}" for x in meta.get("defines", []) + meta.get("sim_defines", [])] + meta["sim_sources"] + [str(AS / "tb" / "as_tb.sv")]
    r = subprocess.run(cmd, capture_output=True, text=True, env=env_tools())
    if r.returncode:
        sys.exit(f"iverilog failed:\n{r.stdout}\n{r.stderr}")
    return exe, meta


def program(d):
    sof = bdir(d) / "output" / "as.sof"
    if not sof.exists():
        sys.exit(f"{sof} missing: run python tools/atspeed.py build {d}")
    r = subprocess.run([str(QBIN / "quartus_pgm"), "-c", CABLE, "-m", "JTAG", "-o", f"p;{sof.as_posix()}"],
                       capture_output=True, text=True)
    if r.returncode:
        sys.exit("quartus_pgm failed:\n" + r.stdout[-3000:] + r.stderr[-2000:])


def run_job(d, job, mode):
    wd = FT / "results" / "atspeed" / d / mode / job
    fresh_dir(wd)
    ops, check = JOBS[d](job, wd)
    opf = ops.save()
    t = time.time()
    if mode == "sim":
        exe, meta = sim_exe(d, job)
        p = subprocess.run([str(OSS / "bin" / "vvp"), "-n", str(exe), f"+OPS={opf.as_posix()}"],
                           capture_output=True, text=True, env=env_tools())
        log = p.stdout + p.stderr
        ok_run = "AS-OK" in p.stdout
    else:
        meta = json.loads((bdir(d) / "meta.json").read_text())
        program(d)
        p = subprocess.run([str(QBIN / "quartus_stp"), "-t", str(TOOLS / "atspeed.tcl"), opf.as_posix(),
                            f"{meta['id']:08X}"], capture_output=True, text=True)
        log = p.stdout + p.stderr
        ok_run = "AS-OK" in p.stdout
    (wd / "run.log").write_text(log)
    secs = time.time() - t
    res = dict(design=d, job=job, mode=mode, seconds=round(secs, 1), mhz=meta["khz"] / 1000)
    if not ok_run:
        res.update(ok=False, problems=["the op list did not complete: " + log.strip()[-600:]])
    else:
        try:
            res.update(check(ops.results()))
        except Exception as e:  # noqa: BLE001
            res.update(problems=[f"check failed: {e!r}"])
        res["ok"] = not res["problems"]
        # the cycle counts are exact: hardware must match simulation
        other = FT / "results" / "atspeed" / d / ("sim" if mode == "hw" else "hw") / job / "result.json"
        if mode == "hw" and other.exists() and "compare" in res:
            sim = json.loads(other.read_text())
            if sim.get("ok") and sim.get("compare") != res["compare"]:
                diff = [k for k in res["compare"] if sim["compare"].get(k) != res["compare"][k]]
                res["problems"].append(f"differs from simulation in: {', '.join(diff)}")
                res["ok"] = False
            res["matches_sim"] = sim.get("compare") == res["compare"]
    (wd / "result.json").write_text(json.dumps(res, indent=1))
    cyc = res.get("cycles")
    print(f"[atspeed] {mode} {d}/{job}: {'PASS' if res['ok'] else 'FAIL'}"
          + (f", {cyc:,} cycles = {cyc / (meta['khz'] * 1000) * 1e3:.2f} ms at {meta['khz'] / 1000:g} MHz"
             if cyc else "") + f" ({secs:.0f} s wall)")
    for pr in res.get("problems", []):
        print("    " + pr)
    return res


def load_result(d, mode, job):
    f = FT / "results" / "atspeed" / d / mode / job / "result.json"
    return json.loads(f.read_text()) if f.exists() else None


def write_report():
    import html
    esc = html.escape
    rows = []
    for d, m in DESIGNS.items():
        bj = bdir(d) / "build.json"
        b = json.loads(bj.read_text()) if bj.exists() else None
        clk = m["mhz"] / m.get("clk_div", 1)
        if b:
            worst = min(b["slack"].values()) if b["slack"] else None
            bcell = (f"<span class={'ok' if b['ok'] else 'bad'}>{'timing met' if b['ok'] else 'NOT READY'}</span>"
                     + (f"<br>worst slack {worst:.2f} ns" if worst is not None else "")
                     + f"<br>{esc(str(b['fit'].get('Total logic elements', '?')))} LEs")
        else:
            bcell = "<span class=mut>not built</span>"
        for j in m["jobs"]:
            cells = []
            for mode in ("sim", "hw"):
                r = load_result(d, mode, j)
                if r is None:
                    cells.append("<td class=mut>not run</td>")
                    continue
                txt = f"<span class={'ok' if r['ok'] else 'bad'}>{'PASS' if r['ok'] else 'FAIL'}</span>"
                if r.get("cycles"):
                    txt += f"<br>{r['cycles']:,} cycles"
                    if mode == "hw":
                        txt += f" = {r['cycles'] / (r['mhz'] * 1e3):.2f} ms"
                for sp in r.get("speedup", []):
                    if sp["mat"] == "all":
                        txt += (f"<br>decoded vs raw BF16 at {sp['bw'] or 'no'} B/cycle budget: "
                                f"<b>{sp['speedup']:.3f}x</b>")
                if mode == "hw" and "matches_sim" in r:
                    txt += "<br>" + ("cycle-exact with sim" if r["matches_sim"] else "<b>differs from sim</b>")
                txt += f"<br><span class=mut>{r['seconds']} s wall</span>"
                if r.get("problems"):
                    txt += "".join(f"<pre>{esc(x)}</pre>" for x in r["problems"][:8])
                cells.append(f"<td>{txt}</td>")
            rows.append(f"<tr><td><b>{d}</b><br><span class=mut>{clk:g} MHz</span></td><td>{bcell}</td>"
                        f"<td>{j}</td>{''.join(cells)}</tr>")
    page = f"""<!doctype html><meta charset="utf-8"><meta name=viewport content="width=device-width,initial-scale=1">
<title>DE2-115 at-speed results</title>
<style>
:root{{--bg:#fff;--fg:#1d1d1f;--mut:#6e6e73;--line:#d2d2d7;--ok:#1a7f37;--bad:#c62828}}
@media (prefers-color-scheme:dark){{:root{{--bg:#111;--fg:#eee;--mut:#999;--line:#333;--ok:#4ac26b;--bad:#ff6b6b}}}}
body{{background:var(--bg);color:var(--fg);font:15px/1.5 system-ui,sans-serif;max-width:1100px;margin:24px auto;padding:0 16px}}
table{{border-collapse:collapse;width:100%}}td,th{{border-bottom:1px solid var(--line);padding:8px;text-align:left;vertical-align:top}}
.ok{{color:var(--ok);font-weight:600}}.bad{{color:var(--bad);font-weight:600}}.mut{{color:var(--mut)}}
pre{{white-space:pre-wrap;color:var(--mut);font-size:13px;margin:4px 0}}.wrap{{overflow-x:auto}}
</style>
<h1>DE2-115 at-speed results</h1>
<p>Each SoC runs on its own at the clock shown: the host loads its memories over JTAG with the design
held in reset, starts it, and reads the results back when it signals done. Results are checked with the
same golden models as the repos' own tests, and the board's cycle counts must equal the simulation of
the same bitstream's RTL (column <i>sim</i>, Icarus, no board).</p>
<p class=mut>The ew-decoder's DRAM is 256 KB of on-chip block RAM (one 128-bit beat per cycle, no
DRAM latency), so its cycle counts are not the repo's DRAM-model numbers. The GPU runs at the base clock / 8
because its global memory is time-multiplexed over 8 block-RAM phases per GPU cycle (the replay builds'
adaptation); its cycle counts equal the repo's RTL simulation. Generated {time.strftime('%Y-%m-%d %H:%M')}.</p>
<div class=wrap><table><tr><th>Design</th><th>Build</th><th>Job</th><th>Sim</th><th>Board</th></tr>{''.join(rows)}</table></div>"""
    out = FT / "results" / "atspeed.html"
    out.write_text(page, encoding="utf-8")
    print(f"[atspeed] report -> {out}")


def main():
    a = sys.argv[1:]
    if not a:
        sys.exit(__doc__)
    mode, rest = a[0], a[1:]
    if mode in ("gen", "build"):
        rs = [(generate if mode == "gen" else build)(d) for d in (rest or list(DESIGNS))]
        if mode == "build":
            sys.exit(0 if all(r["ok"] for r in rs) else 1)
        return
    if mode in ("sim", "hw"):
        d = rest[0]
        jobs = rest[1:] or DESIGNS[d]["jobs"]
        rs = [run_job(d, j, mode) for j in jobs]
        write_report()
        sys.exit(0 if all(r["ok"] for r in rs) else 1)
    if mode == "all":
        rs = []
        for d in rest or list(DESIGNS):
            if not (bdir(d) / "output" / "as.sof").exists():
                print(f"[atspeed] {d}: no bitstream, skipped (python tools/atspeed.py build {d})")
                continue
            rs += [run_job(d, j, "hw") for j in DESIGNS[d]["jobs"]]
        write_report()
        print(f"[atspeed] {sum(r['ok'] for r in rs)}/{len(rs)} jobs pass")
        sys.exit(0 if rs and all(r["ok"] for r in rs) else 1)
    if mode == "report":
        write_report()
        return
    sys.exit(__doc__)


if __name__ == "__main__":
    main()
