#!/bin/bash
# Concurrent-run scaling test for the OpenMP target (GPU) build of SFINCS.
# Runs 1..7 copies of the same model case simultaneously (one copy per run
# directory) and reports per-run wall time and the model's internal
# "Total time" from sfincs.log. See gpu_scaling_omp_target.md for the
# benchmark analysis this was used for.
#
# Usage:
#   ./run_gpu_scaling_test.sh [N ...]      # e.g. ./run_gpu_scaling_test.sh 1 2 3 4
#                                         # default: 1 2 3 4 5 6 7
#
# Environment:
#   SCALE_DIR  directory holding the run directories r1, r2, ... each with a
#              full copy of the model case input files (default: ~/scaling)
#   BIN        sfincs executable built with OpenMP target offload
#              (default: ../src/sfincs relative to this script)
#
# Notes:
# - The executable must run with a large main-thread stack (ulimit -s
#   unlimited), which this script sets; see build_amdflang_omp_gpu.md.
# - The amdflang toolchain must be on PATH for the OpenMP target runtime
#   libraries.

SCALE_DIR=${SCALE_DIR:-$HOME/scaling}
BIN=${BIN:-$(dirname "$0")/../src/sfincs}
export PATH=${AMDFLANG_BIN:-$HOME/therock-afar-24.4.0-multiarch-10.3.0-a71da8f/bin}:$PATH
ulimit -s unlimited

for N in ${@:-1 2 3 4 5 6 7}; do
   pids=()
   T0=$(date +%s.%N)
   for i in $(seq 1 $N); do
      d=$SCALE_DIR/r$i
      rm -f $d/sfincs.log $d/sfincs_map.nc $d/sfincs_his.nc $d/sfincs.toml.drn
      ( cd $d && s=$(date +%s.%N) && $BIN > run.out 2>&1 && e=$(date +%s.%N) && echo "$i $s $e" > wall.txt ) &
      pids+=($!)
   done
   fail=0
   for p in "${pids[@]}"; do wait $p || fail=1; done
   T1=$(date +%s.%N)
   echo "=== N=$N (fail=$fail) span: $(echo "$T1 - $T0" | bc)s"
   for i in $(seq 1 $N); do
      if [ -f $SCALE_DIR/r$i/wall.txt ]; then
         read idx s e < $SCALE_DIR/r$i/wall.txt
         wt=$(echo "$e - $s" | bc)
         mt=$(grep -oP 'Total time\s+:\s+\K[0-9.]+' $SCALE_DIR/r$i/sfincs.log | head -1)
         echo "  run$i: wall=${wt}s  model_total=${mt}s"
      else
         echo "  run$i: FAILED"
      fi
   done
done
