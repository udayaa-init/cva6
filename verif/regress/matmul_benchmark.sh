# Copyright 2022 Thales DIS design services SAS
#
# Licensed under the Solderpad Hardware Licence, Version 2.0 (the "License");
# you may not use this file except in compliance with the License.
# SPDX-License-Identifier: Apache-2.0 WITH SHL-2.0
# You may obtain a copy of the License at https://solderpad.org/licenses/
#
# Original Author: Guillaume Chauvon (guillaume.chauvon@thalesgroup.com)

# where are the tools
if [ -z "$RISCV" ]; then
  echo "Error: RISCV variable undefined"
  return
fi

if [ -z "$DV_SIMULATORS" ]; then
  DV_SIMULATORS=veri-testharness,spike
fi

# install the required tools
if [[ "$DV_SIMULATORS" == *"veri-testharness"* ]]; then
  source ./verif/regress/install-verilator.sh
fi
source ./verif/regress/install-spike.sh

source ./verif/sim/setup-env.sh

if [ -z "$DV_TARGET" ]; then
  DV_TARGET=cv32a6_ima_sv32_fpga
fi

cd verif/sim/

BDIR=../tests/custom/
CVA6_FLAGS="--target $DV_TARGET --iss=$DV_SIMULATORS --iss_yaml cva6.yaml --linker ../../config/gen_from_riscv_config/linker/link.ld"

GCC_COMMON_SRC=(
        ../tests/custom/common/syscalls.c
        ../tests/custom/common/crt.S
)

GCC_CFLAGS=(
        -O3 -g
        -fno-tree-loop-distribute-patterns
        -static
        -mcmodel=medany
        -fvisibility=hidden
        -nostdlib
        -nostartfiles
        -lgcc
        -funroll-all-loops
        -ffunction-sections -fdata-sections
        -Wl,-gc-sections
        -falign-jumps=4 -falign-functions=16
        -O3 --no-inline
        -I../tests/custom/env
        -I../tests/custom/common
        -DNOPRINT
)
isa="rv32imc_zba_zbb_zbc_zbs"

GCC_OPTS="${GCC_COMMON_SRC[*]} ${GCC_CFLAGS[*]}"

python3 cva6.py $CVA6_FLAGS --c_tests $BDIR/mat_mul_3mm/3mm.c      --sv_seed 1 --gcc_opts "$GCC_OPTS -I$BDIR/mat_mul_3mm/"


make clean
make -C verif/sim clean_all

cd -

