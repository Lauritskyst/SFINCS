# Building SFINCS with AMD flang (amdflang-24) + OpenMP target offload to an AMD GPU (Ubuntu 24.04)

Guide for a fresh Ubuntu 24.04 (noble) machine with an AMD GPU visible on PCI.
Tested on an Azure VM with an **AMD Radeon Pro V710 MxGPU (gfx1101, SR-IOV VF)**.

This is the OpenMP-target version of SFINCS: all OpenACC directives in the source
have been replaced by OpenMP target offload directives, so no OpenACC compiler is
needed and the model runs on AMD GPUs via AMD flang.

Build script: `build_amdflang_omp_gpu.sh` (same directory). It builds in-tree,
resulting binary `source/src/sfincs`.

## 0. Identify the GPU and its ISA

```bash
lspci | grep -i amd          # e.g. "AMD/ATI Device 7461" = V710
```

After the driver is up (step 1), `rocminfo` reports the exact ISA, e.g. `gfx1101`.
The ISA decides the `--offload-arch=` target (see step 3).

## 1. Kernel driver (amdgpu + KFD)

The Ubuntu/Azure kernel already ships `amdgpu.ko` with `CONFIG_HSA_AMD=y` —
no DKMS build needed. It only fails if firmware is missing, so:

```bash
sudo apt-get update
sudo apt-get install -y linux-firmware
sudo modprobe amdgpu
ls /dev/kfd                  # must exist
ls /sys/class/kfd/kfd/topology/nodes/   # node 1+ with gpu_id != 0 = GPU present
```

If `modprobe amdgpu` logs "Direct firmware load ... failed", the firmware package
is missing/wrong. Add the user to the `render` group (needed for `/dev/kfd`):

```bash
sudo usermod -aG render $USER    # then re-login (or use `sg render -c ...`)
```

## 2. ROCm userspace runtime (HSA) from AMD's repo

```bash
wget -qO - https://repo.radeon.com/rocm/rocm.gpg.key | gpg --dearmor | \
  sudo tee /etc/apt/trusted.gpg.d/rocm.gpg > /dev/null
echo 'deb [arch=amd64 signed-by=/etc/apt/trusted.gpg.d/rocm.gpg] https://repo.radeon.com/rocm/apt/7.2 noble main' | \
  sudo tee /etc/apt/sources.list.d/rocm.list
sudo apt-get update
sudo apt-get install -y rocm-core hsa-rocr rocm-smi-lib rocminfo=1.0.0.70200-*
# NOTE: use the *unversioned* rocm-core/hsa-rocr packages; the versioned
# (rocm-core7.2.0 etc.) variants clash with them on file ownership.
```

**Gotcha:** ROCm 7.x does not register `/opt/rocm/lib` with ldconfig by itself.
Without this, the OpenMP target runtime (`libomptarget`) cannot find
`libhsa-runtime64.so.1`:

```bash
echo '/opt/rocm/lib' | sudo tee /etc/ld.so.conf.d/rocm.conf && sudo ldconfig
```

Verify: `rocminfo | grep -E 'gfx|Marketing'` (run as a `render`-group member).

The kernel driver + HSA runtime above are all that amdflang's device runtime needs:
the OpenMP offload images and their runtime (`libomptarget`, `libLLVM` etc.) ship
inside the flang drop (step 3) and are found via rpath/LD_LIBRARY_PATH.

## 3. AMD flang (amdflang-24) compiler — download only, no build

"amdflang-24" is AMD's flang 24.x, published as a prebuilt TheRock/AFAR drop on
`repo.radeon.com` — nothing is compiled from source. From
`https://repo.radeon.com/rocm/misc/flang/` take the newest 24.x multiarch drop,
e.g.:

```bash
wget https://repo.radeon.com/rocm/misc/flang/therock-afar-24.4.0-multiarch-10.3.0-a71da8f.tar.bz2
# md5: 619aea5400b3a1d26995d492c5e9ede5
sudo apt-get install -y lbzip2        # parallel decompression, worth it at ~12 GB
lbzip2 -dc therock-afar-24.4.0-multiarch-10.3.0-a71da8f.tar.bz2 | tar -x
export PATH=$PWD/therock-afar-24.4.0-multiarch-10.3.0-a71da8f/bin:$PATH
amdflang --version    # "AMD flang version 24.0.0git ... Distribution: AMD AFAR drop #24.4.0"
```

The multiarch drop covers all gfx targets (hence its size). Compiler flags for the
GPU build:

```
-fopenmp -fopenmp-targets=amdgcn-amd-amdhsa --offload-arch=gfx1101
```

Notes:
- Use `--offload-arch=gfx1101` (exact ISA from `rocminfo`); `-Xopenmp-target` is
  *not* accepted by this flang version.
- The same flags are needed at link time (device images are linked in).
- `amdclang` (same drop) is used as `CC`.

## 4. Build dependencies

```bash
sudo apt-get install -y libnetcdf-dev build-essential autoconf automake \
    libtool pkg-config dos2unix lbzip2 tzdata
```

(NetCDF C lib via pkg-config; netcdf-fortran 4.6.1 is built in-tree under
`third_party_open/netcdf/`.)

## 5. Source changes for the OpenMP-target port

The port replaces the OpenACC directives 1:1 by OpenMP target equivalents:

- `sfincs_openacc.f90`: `acc enter data copyin(...)` / `acc exit data delete(...)`
  become `omp target enter data map(to:)` / `omp target exit data map(delete:)`.
- Compute regions: `acc parallel present(...)` + `acc loop [gang vector]` become a
  single `!$omp target teams distribute parallel do`. The stacked CPU OpenMP
  directives (`!$omp parallel` / `!$omp do`, including the `schedule(dynamic,256)`
  clauses meant for CPU scheduling) are removed from those regions; host-only
  loops keep their CPU OpenMP.
- `acc update host/device(x)` becomes `omp target update from/to(x)`.
- `map(tofrom:)` is used instead of `present(...)`: amdflang-24 *fatally rejects*
  `map(present:)` on unallocated arrays (arrays of inactive processes are
  legitimately unallocated), while `map(tofrom:)` on an already-mapped array
  behaves as present without copying per region, and tolerates unallocated
  arrays.
- `sfincs_rule_expression.f90`: the single `!$acc routine seq` (on
  `evaluate_rule`) becomes `!$omp declare target`, so gate-rule evaluation keeps
  running inside the target region.

Two flang-24 limitations required restructurings (both verified with small
reproducer programs):

1. **`sfincs_momentum.f90` — no `move_alloc` array rotation.** The OpenACC version
   rotated `q`/`q0` and `uv`/`uv0` with `move_alloc` every time step (the OpenMP
   device data mapping tracks the allocation, not the descriptor: after a
   rotation, `omp target update` copies the wrong buffer). Replaced by a
   device-side copy `q0 = q`, `uv0 = uv` in a small target region before the
   momentum loop. Semantically equivalent: every point is written in the momentum
   loop (computed points are overwritten, all others get `q0`/`uv0`).
2. **`sfincs_urban_drainage.f90` — no array reductions on the GPU.** flang-24
   reports "not yet implemented: Reduction of dynamically-shaped arrays on the
   GPU" for `reduction(+:urban_drainage_q_total)`. Replaced by an `!$omp atomic
   update` on the per-zone accumulator inside the loop (the array is first zeroed
   on the device by a small scalar `!$omp target` region, as before).

CPU builds are unaffected: gfortran 13 parses and accepts all these OpenMP
constructs (`target teams distribute parallel do`, `target enter data`,
`target update`, `map(tofrom:)`), executing them on the host when no offload
device is present.

## 6. Build

```bash
cd SFINCS/source
./build_scripts/build_amdflang_omp_gpu.sh <path-to-amdflang-bin-dir> <gfx-arch>
# e.g. ./build_scripts/build_amdflang_omp_gpu.sh ~/therock-afar-24.4.0-multiarch-10.3.0-a71da8f/bin gfx1101
```

What the build does / needs, and why:

- **In-tree build** (configure and make in `source/`, like the other scripts in
  `build_scripts/`): the `sfincs.f90: sfincs_lib.mod` rule in `src/Makefile.am`
  does not work reliably in out-of-tree builds (make fails to resolve
  `sfincs.f90` from the build directory). The script also removes stale
  `config.status`/`Makefile` and leftover `*.mod` files before configuring.
- **Static-only** (`--disable-shared`): libtool passes raw linker flags
  (`--whole-archive`, `-soname`) that amdflang does not accept when creating
  shared libraries; static linking works. The netcdf-fortran subdir build gets
  `--disable-shared` passed down for the same reason.
- **Serial `make`**: the Fortran `.mod` dependencies are not tracked by automake,
  so `-j` breaks the build.
- `OPENACC_CFLAGS=" "` keeps the `AX_OPENACC` configure probe from injecting an
  OpenACC flag (none is needed or wanted anymore).
- netcdf-fortran 4.6.1 is configured with the same `FC=amdflang`/`CC=amdclang`
  and built in-tree, so the `netcdf.mod` files match the compiler.

Equivalent manual steps:

```bash
./autogen.sh
rm -f config.status Makefile src/Makefile && find src -name '*.mod' -delete
PATH=<amdflang-bin>:$PATH FC=amdflang CC=amdclang OPENACC_CFLAGS=" " \
  FCFLAGS="-O2 -fopenmp -fopenmp-targets=amdgcn-amd-amdhsa --offload-arch=gfx1101" \
  ./configure --disable-shared
make
```

Result: `source/src/sfincs`.

## 7. Run and verify GPU usage

Run as a `render`-group member, with the flang drop's `bin` on `PATH` (the
executable finds `libomp`/`libomptarget`/`libLLVM` from the drop), and with a
large main-thread stack:

```bash
export PATH=~/therock-afar-24.4.0-multiarch-10.3.0-a71da8f/bin:$PATH
cd <model directory>
ulimit -s unlimited
/path/to/SFINCS/source/src/sfincs
```

- **`ulimit -s unlimited` is required**: some input routines use large local
  arrays (amdflang places them on the stack); with the default 8 MB stack the
  program segfaults during input reading.
- If a `target` construct cannot offload, the run aborts immediately
  ("failure of target construct while offloading is mandatory") — a silent
  host fallback like with some other runtimes does not happen here.
- `rocm-smi` shows `N/A`/`Unsupported` utilization on MxGPU VFs; the practical
  proof of offload is GPU memory allocation during the run
  (`rocm-smi --showmemuse`), plus the mandatory-offload behaviour above.

Verified on this VM (vejle_v2_27_2_no_subgrid_low_weir_0_6_small case, ~58k time
steps, 3.1 M uv points, tstop 1 hour): completes in ~15 s wall with zero
runtime errors, GPU memory allocated during the run, and the final `zs`, `h`,
`zb` and `manning` fields in `sfincs_map.nc` match the reference output of the
established build exactly (0.0 difference over 2.09 M cells); his-file time
series match as well. Timers: momentum ~59%, boundaries ~23%, continuity ~12%
of simulation time.

## 8. Notes on the declare-target routine

`evaluate_rule` (gate control rules) only runs when a structures TOML with
rules is present. It is compiled for the device via `!$omp declare target` and
called inside the structure target region; models without rules never execute
it.
