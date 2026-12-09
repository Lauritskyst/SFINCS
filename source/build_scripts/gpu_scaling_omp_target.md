# SFINCS concurrent-run scaling on an AMD Radeon Pro V710 (gfx1101)

Test: run up to 7 copies of the SFINCS OpenMP-target GPU build
simultaneously and measure how performance scales with the number of
concurrent runs. The test script is `run_gpu_scaling_test.sh` (same
directory); the measurements below were taken on the Azure VM where the
port was developed (run directories under `~/scaling`, one full copy of
the model case inputs each).

Date: 2026-12-09 (baseline, see "Redo" below for the memory-bandwidth
comparison after the GPU VF is rescaled).

## Setup

- Machine: Azure VM, AMD EPYC 9V64 32-core, 15 GB RAM
- GPU: AMD Radeon Pro V710 MxGPU, SR-IOV VF, **gfx1101**, ROCm 7.2 userspace
- GPU memory (this VF fraction): **4.66 GB VRAM** total
- Compiler: AMD flang 24.0.0git (AFAR drop #24.4.0, therock-afar-24.4.0
  multiarch), `-fopenmp -fopenmp-targets=amdgcn-amd-amdhsa --offload-arch=gfx1101`
- Binary: `/home/azureuser/SFINCS/source/src/sfincs`
  (branch `openmp-gpu-amd`, OpenMP target offload version)
- Case: `vejle_v2_27_2_no_subgrid_low_weir_0_6_small` — quadtree grid,
  1.53 M active z points, 3.12 M uv points, ~58k time steps, ~16 s of model
  time in a single run
- Each run directory `~/scaling/r1`..`r4` holds a full copy of the case inputs

## Method

`run_gpu_scaling_test.sh` runs the matrix: for N = 1..4 it launches N
copies of sfincs (one per run directory), waits for all of them, and reports
per-run wall time plus the model's internal "Total time" from `sfincs.log`.

Notes:
- No NVIDIA-MPS-equivalent setup is needed or exists on AMD: ROCm has no MPS
  or compute-mode service; the HSA runtime time-slices the GPU between
  processes by default.
- The executable must run with `ulimit -s unlimited` (the script sets it).
- The flang drop must be on PATH (`~/therock-afar-24.4.0-multiarch-.../bin`;
  it is added to `~/.bashrc`).
- GPU offload is mandatory in this build: a run aborts immediately if a
  target region cannot offload, so a completed run is proof of GPU execution.

## Results (baseline, 4.66 GB VF)

| Concurrent runs | Wall time per run (s) | Model time per run (s) | Slowdown vs 1 run | Throughput (runs/s) | Throughput (runs/h) |
|---|---|---|---|---|---|
| 1 | 18.9 | 16.3 | 1.00x | 0.053 | 3.2 |
| 2 | 27.3  | 24.9  | 1.45x | 0.073 | 4.4 |
| 3 | ~35.7 | ~32.1 | 1.90x | 0.084 | 6.0 |
| 4 | ~46.1 | ~43.3 | 2.44x | 0.087 | 6.2 |

Per-run details:

- N=2: 27.2 / 27.4 s wall, 24.6 / 25.1 s model
- N=3: 37.4 / 31.1 / 35.6 s wall, 35.0 / 28.4 / 32.8 s model
- N=4: 48.8 / 48.0 / 44.9 / 42.9 s wall, 46.2 / 45.1 / 42.2 / 39.8 s model

## Interpretation

- Throughput **does** increase with the number of concurrent runs, but with
  rapidly diminishing returns: +38% for the 2nd copy, +14% for the 3rd, +4%
  for the 4th. Aggregate gain saturates at ~1.6x around 3 concurrent runs.
- A single SFINCS run already fills the GPU well. With time-sliced process
  sharing (no MPS-style spatial partitioning on AMD), extra processes do not
  add FLOPs; the ~1.6x gain comes from filling gaps — small kernels, launch
  gaps, and the CPU phases of one run overlapping GPU phases of another.
- Per-run latency degrades steadily (18.9 -> 46 s). For ensembles/batch work
  the sweet spot on this VF is ~3 concurrent runs; a 4th adds almost nothing
  and would also approach the VRAM limit (~0.8 GB per run, 4.66 GB total).
- The 4.66 GB VF held 4 concurrent runs with no errors.

## Measurement definitions and A100 comparison

Three time metrics are used in this file; all are wall-clock seconds:

- **wall**: `date +%s.%N` around the whole `sfincs` process (includes process
  start, runtime init, input, simulation, output closing).
- **Total time (sfincs.log)**: internal timer, `input` + `simulation`
  accumulated via `omp_get_wtime()`. Excludes ~0.5-1 s of process/runtime
  overhead.
- **total_runtime (sfincs_map.nc)**: `timer_elapsed('simulation')` - the
  simulation loop only, input reading excluded.

Same-case comparison with an NVIDIA A100 (OpenACC build), exact same setup:

| Metric | A100 | Full V710 |
|---|---|---|
| total_runtime (simulation only) | 0.518 s | 1.598 s |
| Total time (input + simulation) | 1.123 s | 2.034 s |
| implied input time | ~0.605 s | 0.436 s |

The A100 (80 GB SXM, 2039 GB/s HBM2e) is ~3.1x faster than the full V710
(256-bit GDDR6, 448 GB/s paper bandwidth) on the simulation loop. Pure
bandwidth scaling predicts 4.55x (2.36 s), so the V710's measured 1.598 s is
**~32% faster than bandwidth alone predicts**: the measured ratio
corresponds to an effective bandwidth of ~660 GB/s-equivalent, ~1.5x the
paper GDDR number. Most plausible cause: the RDNA3 Infinity Cache - the
stencil re-reads each z point up to 4x per uv sweep, so a large fraction of
reads hit cache instead of GDDR. Conclusion: the OpenMP-target port on the
full V710 delivers ~32% of A100-SXM speed with 22% of its memory bandwidth;
the port extracts more from the hardware than raw bandwidth suggests and
costs nothing relative to the GPU's capability. SFINCS is
memory-bandwidth-bound on both GPUs.

## Results part 4 (full V710: 26.96 GB VRAM, 24 vCPUs, 2026-12-09)

The VM was restarted with the full physical V710 (26.96 GB VRAM) and 24
vCPUs. Driver loaded at boot.

### The multi-process limit is gone

N = 5, 6 and 7 concurrent runs all complete reliably (two full matrix passes
plus two confirmation batches). The hang at 5 processes was therefore an
SR-IOV **VF** limitation, not an SFINCS or ROCm-general one.

### Scaling results (warm GPU, two passes + confirmation batches)

| N | Span (s) | Model time per run (s) | Throughput (runs/s) | Throughput (runs/h) |
|---|---|---|---|---|
| 1 | 3.0  | 2.0        | 0.34 | 1210 |
| 2 | 3.5  | 2.5        | 0.57 | 2040 |
| 3 | 4.4  | 3.2-3.4    | 0.68 | 2460 |
| 4 | 5.3  | 4.1        | **0.76** | **2730** |
| 5 | 8.5-9.3 | 4.8-8.0 | 0.57 | 2040 |
| 6 | 10.2 | 4.4-8.5    | 0.59 | 2110 |
| 7 | 14.8 | 8.5-13.3   | 0.47 | 1700 |

- Throughput rises monotonically to **N=4, then drops**: N=5 is worse than
  N=4 in both per-run time (4.1 s -> 4.8-8.0 s) and aggregate throughput
  (0.76 -> 0.57 runs/s). N=4 is also extremely repeatable (4.09-4.13 s
  per run across three batches), while N>=5 shows a bimodal spread of fast
  and slow runs - the scheduler handles more than 4 concurrent processes
  measurably worse.
- Single-run model time: 2.0 s (vs 6.4 s on the best VF and 16.3 s on the
  smallest one).

### Single-run scaling across the four GPU configurations

| Configuration | VRAM (GB) | Single-run model time (s) | Speedup vs smallest |
|---|---|---|---|
| VF fraction 1 (4.66 GB) | 4.66 | 16.3 | 1.0x |
| VF fraction 2 (9.13 GB) | 9.13 | 6.4  | 2.6x |
| VF fraction 3 (13.59 GB) | 13.59 | 6.4 (fast window) | 2.6x |
| Full V710 | 26.96 | 2.0  | 8.2x |

The full GPU is disproportionately faster than the largest VF: VRAM grows
~2x over fraction 3 but the run is 3.2x faster. VF fractions appear to
receive a sub-proportional share of compute/bandwidth (and/or their fixed
scheduler quota limits it), while the full card removes both the process
limit and the bandwidth sharing.

### Thermal test: no throttling under sustained load

30 consecutive N=4 batches (120 model runs back-to-back, ~3 min continuous
load) with live sensor sampling (sensors are visible on the full card, unlike
the VFs):

- Edge temperature: 30 C at start -> steady climb -> plateau at 63-64 C
- Package power: 118-135 W throughout (board power cap)
- Per-run model time: flat 3.9-4.2 s from the first to the last batch, no
  upward trend

So the full V710 shows **no warm-up / thermal-throttling effect** under
sustained SFINCS load. This also re-frames the part-3 observation (the
13.59 GB VF slowing down 2-3x during the session while its sensors read
N/A): with the full card stable at 64 C under load, our own heat is an
unlikely cause - neighbour-VM contention on the shared physical die remains
the most plausible explanation there. Caveat: this soak was ~3 min; a
multi-hour run could heat further, but the observed plateau suggests
equilibrium.

### Recommended operating point on a full V710

**4 concurrent SFINCS runs**: each takes ~4.1 s model time, aggregate
throughput ~2730 runs/h = 2.2x a single run. More processes only add
scheduler overhead.

## Results part 3 (after 2nd rescale: VF with 13.59 GB VRAM, 2026-12-09)

GPU VF rescaled again (9.13 GB -> 13.59 GB VRAM). Driver loaded at boot this
time. `run_gpu_scaling_test.sh 1 2 3 4` was run twice; an isolated 5-run probe was run
once.

### 5 concurrent processes: limit persists

The 5-run probe on this VF size also produced zero progress (all five
processes blocked with empty logs; killed at 90 s, two even needed SIGKILL).
The concurrent-process limit is therefore **not** a function of VF size
(also reproduced at 9.13 GB): **maximum 4 concurrent GPU processes per VF**.

### Offload verified; high CPU usage is spin-waiting

During the slowness investigation a run was observed at ~500% CPU. Verified
that this is not host fallback:

- VRAM in use during a single run: ~2.0 GB (sampled live)
- the build aborts when a target region cannot offload ("offloading is
  mandatory"), so a completed run is proof of GPU execution
- model time of 6-8 s is far below what 4 vCPUs could achieve (minutes)

The CPU load is the clang OpenMP runtime spin-waiting on its host threads
between kernel launches plus the CPU-side phases of the model (measured:
~80 s CPU time in an 8 s wall run on 4 vCPUs).
`OMP_WAIT_POLICY=passive` reduces CPU time by ~30% with no measurable
model-time penalty, at the cost of slightly higher launch latency.

### Results, and a performance-drift observation

First matrix, immediately after boot ("fast window"):

| N | Model time per run (s) | Throughput (runs/s) |
|---|---|---|
| 1 | 6.4  | 0.13 |
| 2 | 4.9-7.1  | ~0.24-0.33 |
| 3 | 7.0-8.9  | ~0.30 |
| 4 | 10.3-11.6 | ~0.31 |

All subsequent measurements (including after 3-5 min idle) are 2-3x slower
at N>=2 and ~25% slower at N=1, stably and reproducibly:

| N | Model time per run (s) |
|---|---|
| 1 | 6.8-8.2 |
| 2 | 15.1-16.8 |
| 3 | 22.6-25.1 |
| 4 | 31.1-35.2 |

The single-run time barely drifts while concurrent runs slow down
disproportionally. Clocks, temperature and power are not visible from
inside the VF (all N/A in rocm-smi), so the cause cannot be measured
directly. Most plausible explanations:

1. **Physical-GPU contention**: the MxGPU VF shares the physical V710 die
   and its memory bandwidth with other VMs. The post-boot window was likely
   a quiet period on the physical GPU; afterwards neighbour load reduces
   the share available per process - hitting concurrent runs hardest.
2. Sustained power/thermal capping on the physical die (a few minutes of
   idle were not enough to recover, if this is the cause).

Practical consequences for benchmarking on this VM class:

- Expect run-to-run variability at the factor-2 level; measure all
  comparison points in one session (and ideally right after boot).
- Report the fast window and the steady state separately.
- The concurrency limit (4) and the saturation behaviour hold regardless;
  with the steady-state numbers, concurrency beyond N=2 is again
  questionable on this VF.

## Results part 2 (after rescale: VF with 9.13 GB VRAM, 2026-12-09)

The GPU VF was rescaled to a larger fraction of the V710 (VRAM 4.66 GB ->
9.13 GB). `amdgpu` did not load at boot and needed `sudo modprobe amdgpu`.

Matrix re-run on the clean GPU state:

| Concurrent runs | Wall time per run (s) | Model time per run (s) | Throughput (runs/s) | Throughput (runs/h) |
|---|---|---|---|---|
| 1 | 7.6  | 6.4  | 0.132 | 474 |
| 2 | 10.1 | 8.7  | 0.198 | 714 |
| 3 | 13.4-14.2 | 11.8-12.9 | 0.222 | 793 |
| 4 | 18.8-19.0 | 16.8-17.2 | 0.211 | 758 |
| 5 | **hangs / segfaults — see below** | | | |

### Hard limit at 5 concurrent processes

**5 concurrent GPU processes hang or segfault, 100% reproducibly** (three
independent tests). Symptoms: all 5 processes stop with zero progress and
empty `sfincs.log` (they hang at GPU initialisation), blocked in
`kfd_wait_on_events` with no CPU activity — or, in one attempt, all 5
segfaulted within seconds. Killing them restores the GPU to a working state
(single and N<=4 runs complete normally afterwards).

This is **not** a resource limit:
- VRAM: only ~2.6 GB of 9.13 GB allocated when the 5 runs hang (~0.5 GB/run)
- host RAM, CPU: nowhere near exhausted
- it is exactly at 5 processes, while 1-4 always work

Likely cause: a fixed number of concurrent KFD/queue slots on the SR-IOV
virtual function (scheduler/firmware limitation of the MxGPU VF). Practical
consequence: **run at most 4 concurrent SFINCS jobs per VF** (and with the
observed throughput, 3 is the optimum anyway).

### Interpretation after rescale

- Single run: 6.4 s model time vs 16.3 s on the small VF = **2.55x faster**,
  while VRAM grew 1.96x. The per-run speedup therefore exceeds the VRAM
  ratio - the larger VF fraction grants more than proportionally of the
  other resources (compute/memory bandwidth).
- Throughput still increases with concurrency but saturates earlier: the
  optimum moved from N=3 (old VF) to N=2-3 (new VF, 0.222 runs/s at N=3);
  at N=4 throughput already drops slightly (0.211). The faster the single
  run fills the GPU, the less room is left for concurrency - as predicted
  for a bandwidth-bound kernel regime.
- Aggregate throughput at the optimum: 0.084 runs/s (old VF) -> 0.222 runs/s
  (new VF) = **2.64x**.

## Redo after rescaling the GPU (memory-bandwidth comparison)

(kept for reference; part 2 above is the result of this redo)

After the VM is restarted with a larger fraction of the V710 (larger VRAM
and more compute/memory bandwidth per the VF profile):

```bash
cd ~/scaling
./run_gpu_scaling_test.sh          # run dirs r1..r4 already contain the inputs
```

Record the new table next to the baseline above and compare:

- If the case is bandwidth-bound (large map sweeps over the 3 M-point arrays
  at ~O(100 GB/s)), the single-run time should drop roughly in proportion to
  the bandwidth of the new VF fraction; if it is compute-bound, it scales
  with the number of RDNA3 CUs granted.
- The concurrency saturation point may shift: with more GPU capacity the
  first run leaves less of the device unused, so the *relative* benefit of
  concurrent runs will likely be smaller, not larger.
- The `run_gpu_scaling_test.sh` script overwrites the `sfincs.log` / output files in
  each run directory; the baseline numbers are preserved in this file.
