#!/bin/sh

# Build SFINCS with AMD flang (amdflang, AFAR drop 24.x from
# https://repo.radeon.com/rocm/misc/flang) with OpenMP target offload to an
# AMD GPU. The OpenMP directives in the source carry the GPU work (target
# teams distribute parallel do, target enter/exit data, target update); no
# OpenACC is used on this build.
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
#   ./build_scripts/build_amdflang_omp_gpu.sh /opt/rocm/lib/llvm/bin gfx1101
#
# Notes:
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

mkdir -p build_amdflang
cd build_amdflang

FC=amdflang CC=amdclang \
   OPENACC_CFLAGS=" " \
   FCFLAGS="-O2 -fopenmp -fopenmp-targets=amdgcn-amd-amdhsa --offload-arch=$GFX_ARCH" \
   ../configure --disable-shared

make
