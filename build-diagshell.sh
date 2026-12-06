#!/bin/bash
# Builds the OpenBCM userspace diag shell (bcm.diagshell) directly, bypassing
# OpenBCM's own systems/linux/user/common/Makefile.
#
# Why: that Makefile's default target rebuilds the BDE *kernel* module as a
# side effect, using a hardcoded Broadcom-internal cross-toolchain path
# (/projects/ntsw-tools/...) and, once that's worked around, flags that don't
# match a modern host gcc (-mcmodel=kernel without -fno-pic -> "code model
# kernel does not support PIC mode"). That's the same class of problem
# ../kernel-modules/bde/Makefile was written to avoid for the kernel module
# itself. We don't need that Makefile to rebuild the kernel module here -- we
# already have our own clean path for that -- so this script links the real
# diag-shell sources (systems/linux/user/common/socdiag.c, the userspace BDE
# glue, a couple of PLI-stub symbols the prebuilt libdiag.a still references)
# straight against the .a libraries `make` (scoped via make/Make.local)
# already produced under build/unix-linux-64/.
#
# Prereqs: run plain `make` in this directory first (see ../README.md), with
# make/Make.local scoping to BCM_56850_A0, and BCM_EXTRA_CC_CFLAGS set to
# silence the GCC-13-vs-2015-vendor-code -Werror mismatches (see README).
# Also needs: libcjson-dev:i386 (ledproc.c's JSON parsing).
set -euo pipefail

SDK="$(cd "$(dirname "${BASH_SOURCE[0]}")/sdk-6.5.27" && pwd)"
OUT="${1:-$SDK/build/unix-linux-64/bcm.diagshell}"
BUILD="$(mktemp -d)"
trap 'rm -rf "$BUILD"' EXIT

FLAGS=(
  -m32 -DSYS_BE_PIO=0 -DSYS_BE_PACKET=0 -DSYS_BE_OTHER=0
  -D_REENTRANT -DUNIX
  -DVENDOR_CALHOUN -DVENDOR_GAMMA -DVENDOR_BROADCOM
  -DBCM_PLATFORM_STRING='"unix-linux-64"'
  -DUSE_SCACHE_DIRTY_BIT -DINCLUDE_BFD -DINCLUDE_CHASSIS -DINCLUDE_CINT
  -DINCLUDE_CUSTOMER -DINCLUDE_EDITLINE -DINCLUDE_I2C -DINCLUDE_L3
  -DINCLUDE_MEM_SCAN -DINCLUDE_PSTATS -DINCLUDE_PTP -DINCLUDE_RCPU
  -DINCLUDE_TCB -DINCLUDE_TEST -DNOT_DNX_ONLY_SUPPORT -DBCM_RPC_SUPPORT
  -DBCM_ESW_SUPPORT -DINCLUDE_LIB_CPUDB -DINCLUDE_LIB_CPUTRANS
  -DINCLUDE_LIB_DISCOVER -DINCLUDE_LIB_STKTASK -DDISCOVER_APP_DATA_BOARDID
  -DINCLUDE_LIB_CINT -DCINT_CONFIG_INCLUDE_SDK_SAL=1
  -DCINT_CONFIG_INCLUDE_PARSER=1 -DCINT_CONFIG_INCLUDE_CINT_LOAD=0
  -DBCM_API_VERBOSE_LOGGING=0
  -DPHYMOD_SUPPORT -DPHYMOD_TIER1_SUPPORT -DPHYMOD_INCLUDE_CUSTOM_CONFIG
  -DPHYMOD_DIAG -DBROADCOM_DEBUG -DLE_HOST=1 -DNO_FRAMER_LIB_BUILD
  -DUSE_LINUX_BDE_MMAP=1
  # Our diag shell is -m32 (see the -m32/PLI note above) but the BDE kernel
  # modules are genuinely 64-bit (built via plain kbuild against the real
  # 64-bit target kernel). lubde_ioctl_t has a bde_kernel_addr_t field
  # (systems/bde/linux/user/kernel/linux-user-bde.h) sized 4 or 8 bytes
  # depending on this exact macro; without it, userspace's struct layout
  # doesn't match the kernel's (every field after that one lands at the
  # wrong offset), which silently corrupted the DMA pool base address
  # returned by LUBDE_GET_DMA_INFO -- OpenBCM provides this macro for
  # exactly this 32-on-64 pairing.
  -DSAL_BDE_32BIT_USER_64BIT_KERNEL
  -Wall
  -Wno-error=enum-int-mismatch -Wno-error=array-parameter=
  -Wno-error=address -Wno-error=unused-value -Wno-error=unused-function
  -Wno-error=cpp -Wno-error=array-bounds -Wno-error=strict-overflow
  -Wno-error=unused-but-set-variable -Wno-error=unused-variable
  -Wno-error=maybe-uninitialized -Wno-error=aggressive-loop-optimizations
  -Wno-error=sizeof-pointer-div -Wno-error=memset-elt-size
  -Wno-error=stringop-overflow -Wno-error=stringop-overread
  -Wno-error=use-after-free -Wno-error=dangling-pointer
  -Wno-error=format-truncation -Wno-error=incompatible-pointer-types
  -g
  -I"$SDK/src/appl/cint" -I"$SDK" -I"$SDK/include"
  -I"$SDK/src/soc/phy/chip/koi/merlin_koi_src"
  -I"$SDK/libs/phymod/chip" -I"$SDK/libs/phymod/include"
  -I"$SDK/src/soc/phy/chip/orca/eagle_orca_src"
  -I"$SDK/src/soc/phy/phy8806x/include"
  -I"$SDK/systems"
  -I"$SDK/systems/bde/linux/include"
  -I"$SDK/systems/linux/kernel/modules/include"
)
# NB: deliberately no -DPLISIM -- that's the hardware co-simulation protocol
# (see ../README.md's -m32 note); it would pull system.c's pli_* command
# handlers into expecting the full PLI simulation link, which we don't want
# since we're driving real silicon via the BDE kernel module, not a simulator.

cat > "$BUILD/stub_config_defaults.c" <<'EOF'
/* OpenBCM's src/sal/appl/config.c calls this expecting a generated,
 * board-specific defaults file we don't have (and don't need for a
 * diag-shell smoke test); an empty definition is enough to satisfy it. */
void sal_config_init_defaults(void) {}
EOF

cat > "$BUILD/stub_pli_extras.c" <<EOF
/* systems/bde/pli/verinet.c (linked in only for its pli_tx_enable/
 * pli_shutdown/pli_sim_start stubs -- libdiag.a's system.c references them
 * unconditionally) calls these three. Their real implementations live in
 * dmac.c/intr.c, but pulling those in drags in the PLI DMA-emulation socket
 * protocol and collides with linux-user-bde.o's own intr_int_context -- we
 * don't run PLI simulation, so no-op stubs are correct here, not a shortcut. */
#include "verinet.h"
int dmac_init(verinet_t *v) { return 0; }
int intr_init(verinet_t *v) { return 0; }
void intr_set_vector(verinet_t *v, pli_isr_t isr, void *isr_data) { }
EOF

SOURCES=(
  "$SDK/systems/linux/user/common/socdiag.c"
  "$SDK/systems/bde/linux/user/linux-user-bde.c"
  "$SDK/systems/bde/linux/shared/mpool.c"
  "$SDK/systems/bde/pli/verinet.c"
  "$SDK/make/version.c"
  "$BUILD/stub_config_defaults.c"
  "$BUILD/stub_pli_extras.c"
)

OBJS=()
for src in "${SOURCES[@]}"; do
  obj="$BUILD/$(basename "${src%.c}").o"
  echo "Compiling $(basename "$src")..."
  gcc "${FLAGS[@]}" -I"$SDK/systems/bde/pli" -c "$src" -o "$obj"
  OBJS+=("$obj")
done

mapfile -t ALLLIBS < <(find "$SDK/build/unix-linux-64" -maxdepth 1 -name "*.a")
if [ "${#ALLLIBS[@]}" -eq 0 ]; then
  echo "error: no .a libraries found under $SDK/build/unix-linux-64 -- run make there first" >&2
  exit 1
fi

echo "Linking $OUT..."
gcc -m32 -o "$OUT" "${OBJS[@]}" \
  -Wl,--start-group "${ALLLIBS[@]}" -Wl,--end-group \
  -pthread -lm -lrt -ldl -lcjson

echo "Built $OUT"
"$OUT" -c "exit" 2>&1 | head -5
