# Building SFINCS with do concurrent GPU offload (amdflang-24, experimental branch `do-concurrent`)

This branch is an experimental variant of the OpenMP-target port (branch
`openmp-gpu-amd`). It replaces most GPU compute directives with plain
standard-Fortran `do concurrent` loops and lets AMD flang lower them to GPU
code via `-fdo-concurrent=device`, instead of writing the OpenMP target
constructs by hand.

Everything about the machine setup (kernel driver, ROCm userspace runtime,
amdflang-24 download, build dependencies, running requirements) is identical
to the OpenMP-target build — see **`build_amdflang_omp_gpu.md`** in this
directory, sections 0–4 and 7. This document only covers what is different:
the source changes and the build/compile considerations for this branch.

A condensed version of the flang findings lives in `do_concurrent_gpu_notes.md`;
the code itself carries per-file `!` comment notes above the converted loops
(central notes in `sfincs_openacc.f90`).

## 1. What was changed relative to `openmp-gpu-amd`

- **31 compute regions** converted from
  `!$omp target teams distribute parallel do map(...) private(...) reduction(...)`
  to plain Fortran 2018
  `do concurrent ( i = lo : hi ) local(...) reduce(op : var)` loops:
  - `local(...)` = the old `private(...)` list minus the loop variable, plus
    the indices of nested loops inside the region.
  - `reduce(op : var)` = the old `reduction(op:var)` clause (whole scalars
    only, see limitations below).
  - The `map(...)` clauses are **dropped**: the arrays are already resident on
    the device from the `!$omp target enter data` in `sfincs_openacc.f90`, and
    the implicit device region flang generates for a do concurrent loop
    behaves as *present* for those arrays — no per-loop copying occurs
    (verified with a 100 MB, 100-iteration loop test).
- **Files converted**: sfincs_advection_diffusion, sfincs_boundaries,
  sfincs_continuity, sfincs_infiltration, sfincs_meteo, sfincs_momentum,
  sfincs_structures, sfincs_timestep_analysis, sfincs_urban_drainage,
  sfincs_wavemaker.
- **Data-movement directives are unchanged**: `!$omp target enter data
  map(to:)` / `target exit data` in `sfincs_openacc.f90` and every
  `!$omp target update from/to(...)` stay OpenMP — flang has no standard-
  Fortran equivalent for these, so the port remains hybrid.

## 2. What deliberately stayed OpenMP (consider before compiling)

- **Four regions with `!$omp atomic update`** (sfincs_discharges,
  sfincs_src_structures, two in sfincs_urban_drainage): flang-24 rejects any
  OpenMP directive inside a `do concurrent` construct, and standard Fortran
  has no atomic mechanism for `do concurrent` (an open J3 proposal,
  j3-fortran/fortran_proposals#270). These keep
  `!$omp target teams distribute parallel do`.
- **The CPU kcs=2 boundary loop** in sfincs_boundaries keeps its host
  `!$omp parallel`; see the flang crash workaround below.
- **`!$omp declare target` on `evaluate_rule`** stays (required so the
  function is compiled for the device; the function is `pure`).
- The urban_drainage per-zone accumulator zeroing was rewritten as a
  `do concurrent` loop over zones (was an OpenMP target region).

## 3. flang-24 (AFAR drop 24.4.0) limitations to consider

These are compiler facts, not choices; if you change the code, keep them in
mind:

- **`!$omp atomic` inside a `do concurrent` is rejected** ("The OpenMP
  directive 'ATOMIC' is not allowed in a DO CONCURRENT construct"). This is
  why the four atomic regions above kept their OpenMP target constructs.
- **Procedures called inside a `do concurrent` must be `pure`** ("Impure
  procedure may not be referenced in DO CONCURRENT").
- **Array-element reductions are not parsed** (`reduce(+: arr(1))` fails), and
  whole-array reduce on dynamically-shaped arrays is "not yet implemented
  ... on the GPU" — the same limitation the OpenMP port worked around with
  `!$omp atomic update`.
- **Compiler crash — "failed to lookup privatizer op"**: flang-24 crashes when
  the same variable appears both in a `do concurrent local(...)` list and in a
  host `!$omp parallel private(...)` list within one routine. Workaround in
  this branch: the CPU kcs=2 boundary loop was extracted from
  `update_boundary_conditions` into a new contained subroutine
  `update_kcs2_boundary_points(t, has_bzi)` in sfincs_boundaries.f90.
  **If you convert further regions, check for this pattern first.**

## 4. Build

The only difference from the OpenMP-target build (build_amdflang_omp_gpu.md
section 6) is one extra flag: `-fdo-concurrent=device`. A full driver-stack
and compiler-install description is in `build_amdflang_omp_gpu.md`.

```bash
cd SFINCS/source
./autogen.sh
rm -f config.status Makefile src/Makefile && find src -name '*.mod' -delete
export PATH=<path-to-amdflang-bin>:$PATH
FC=amdflang CC=amdclang OPENACC_CFLAGS=" " \
  FCFLAGS="-O2 -fdo-concurrent=device -fopenmp -fopenmp-targets=amdgcn-amd-amdhsa --offload-arch=gfx1101" \
  ./configure --disable-shared
make            # serial! parallel make breaks on the .mod dependencies
```

Result: `source/src/sfincs`.

Considerations (all inherited from the OpenMP build, still apply here):

- `--offload-arch=` must match the GPU ISA from `rocminfo` (gfx1101 for the
  V710; `-Xopenmp-target` is not accepted by this flang).
- The same flags are needed at link time (device images are linked in).
- `--disable-shared` and serial `make` are required (amdflang + libtool /
  automake `.mod` dependency limitations; see build_amdflang_omp_gpu.md).
- `-fopenmp` is still required: the data directives and the four atomic
  regions remain OpenMP, and it makes flang accept the `reduce()` clause.
- Running needs `ulimit -s unlimited` (large local arrays on the stack during
  input reading) and the flang drop's `bin` on `PATH` for the device runtime
  libraries.
- CPU builds are unaffected: gfortran parses and accepts `do concurrent` with
  `local()`/`reduce()` and simply runs it (serially or with its own OpenMP),
  and the remaining OpenMP data directives execute on the host.

## 5. Verification (vejle_test case, Radeon Pro V710)

- Compiles and runs to completion; GPU offload confirmed (this runtime aborts
  if a target construct cannot offload — no silent host fallback).
- Final `zs` / `h` / `zb` / `manning` fields and `sfincs_his.nc` time series
  match the reference outputs of the `openmp-gpu-amd` build exactly
  (0.0 difference over 2.09 M cells).
- Performance within ~1.5% of the OpenMP-construct build (simulation time
  1.94 s vs 1.91 s on the vejle_test case, measured while another job shared
  the GPU).
