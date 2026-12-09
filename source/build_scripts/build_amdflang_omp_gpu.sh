#!/bin/sh

# Build SFINCS with AMD flang (amdflang, AFAR drop 24.x from
# https://repo.radeon.com/rocm/misc/flang) with OpenMP target offload to an
# AMD GPU. The OpenMP directives in the source carry the GPU work (target
# teams distribute parallel do, target enter/exit data, target update); no
# OpenACC is used on this build.
#
# See build_amdflang_omp_gpu.md (same directory) for the full guide: driver
# and ROCm installation, the flang download, and how to run the executable.
#
# Requirements:
# - ROCm user-space installation matching the GPU driver (for the device
#   runtime used by libomptarget).
# - libnetcdf-dev (netCDF C) installed; netcdf-fortran is built in place.
#
# Usage:
#   ./build_scripts/build_amdflang_omp_gpu.sh <path-to-amdflang-bin-dir> <gfx-arch>
#
# Example (Radeon Pro V710, i.e. gfx1101):
#   ./build_scripts/build_amdflang_omp_gpu.sh ~/therock-afar-24.4.0-multiarch-10.3.0-a71da8f/bin gfx1101
#
# Notes:
# - In-tree build (configure and make in source/, like the other scripts in
#   build_scripts/): the sfincs.f90: sfincs_lib.mod rule in src/Makefile.am
#   does not work reliably in out-of-tree builds.
# - Static-only build (--disable-shared): libtool passes raw linker flags that
#   amdflang does not accept when creating shared libraries.
# - Parallel make does not work reliably: the module dependencies of the
#   Fortran sources are not tracked, so make runs serially.
# - Run the executable with a large or unlimited main-thread stack
#   (ulimit -s unlimited): some input routines use large local arrays.

set -e

AMDFLANG_BIN=${1:-/opt/rocm/lib/llvm/bin}
GFX_ARCH=${2:-gfx1101}
PATH=$AMDFLANG_BIN:$PATH
export PATH

./autogen.sh

# configure in-tree; remove stale files from previous builds
rm -f config.status Makefile src/Makefile
find src -name '*.mod' -delete

FC=amdflang CC=amdclang \
   OPENACC_CFLAGS=" " \
   FCFLAGS="-O2 -fopenmp -fopenmp-targets=amdgcn-amd-amdhsa --offload-arch=$GFX_ARCH" \
   ./configure --disable-shared

make

echo
echo "Executable: src/sfincs"
