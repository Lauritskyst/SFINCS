# do concurrent GPU build of SFINCS (experimental branch)

This branch converts the GPU compute loops of the OpenMP-target port from
`!$omp target teams distribute parallel do` constructs to plain standard-Fortran
`do concurrent` loops, compiled with AMD flang's `-fdo-concurrent=device`.

## How it works

- Compute loops are written as standard Fortran 2018 `do concurrent` with
  locality specifiers: `local(...)` (from the old private lists, minus the loop
  variable, plus nested loop indices) and `reduce(op : var)` (from reduction
  clauses). No OpenMP directive is attached to the loop.
- `-fdo-concurrent=device` makes flang lower each do concurrent loop to an
  OpenMP device loop. The data-related OpenMP directives stay: the
  `!$omp target enter data map(to:)` / `target exit data` in
  `sfincs_openacc.f90` and all `!$omp target update from/to(...)` directives.
  The implicitly generated device regions behave as present for the
  enter-data-mapped arrays: no per-loop copying (verified with a 100 MB,
  100-iteration loop test).
- The build therefore needs the extra flag:

```
FCFLAGS="-O2 -fdo-concurrent=device -fopenmp -fopenmp-targets=amdgcn-amd-amdhsa --offload-arch=gfx1101"
```

## What stayed OpenMP

- All data-transfer directives (enter data, exit data, update), as intended.
- Four compute regions contain `!$omp atomic update` on array elements
  (accumulations in sfincs_discharges, sfincs_src_structures and two in
  sfincs_urban_drainage): OpenMP directives are not allowed inside a
  do concurrent construct, so these regions keep
  `!$omp target teams distribute parallel do`.
- The CPU boundary loop in sfincs_boundaries keeps its host
  `!$omp parallel` (see the flang bug below).
- `!$omp declare target` on evaluate_rule (called from a device loop; the
  function is pure and has intent attributes on all dummy arguments).

## flang-24 (AFAR drop 24.4.0) findings

- `!$omp atomic` in a do concurrent is rejected: "The OpenMP directive 'ATOMIC'
  is not allowed in a DO CONCURRENT construct".
- Procedures called inside a do concurrent must be pure
  ("Impure procedure may not be referenced in DO CONCURRENT").
- Array-element reductions (`reduce(+: arr(1))`) are not parsed; whole-array
  reduce parses but is still "not yet implemented ... on the GPU" for
  dynamically-shaped arrays (same limitation as with OpenMP reductions).
- **Compiler crash**: with `-fdo-concurrent=device`, flang crashes when the
  same variable is privatized both in a do concurrent `local()` list and in a
  host `!$omp parallel private()` list within one routine
  ("failed to lookup privatizer op"). Workaround applied: the CPU kcs=2
  boundary loop was moved from update_boundary_conditions into its own
  routine (update_kcs2_boundary_points).

## Verification (vejle_test case, Radeon Pro V710)

- Compiles and runs to completion; GPU offload confirmed (mandatory offload
  would abort otherwise; VRAM allocated during the run).
- Final zs / h / zb / manning fields and his time series match the reference
  outputs exactly (0.0 difference over 2.09 M cells).
- Performance is within ~1.5% of the OpenMP-construct build
  (simulation time 1.94 s vs 1.91 s), measured while another job shared
  the GPU.
