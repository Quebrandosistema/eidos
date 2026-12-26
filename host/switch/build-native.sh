#!/bin/sh
# host/switch/build-native.sh -- experimental SDL3 GPU Switch host from the 64-bit
# route's generated C (docs/consoles.md).  Runs where devkitPro's devkitA64,
# libnx and the Switch portlibs are (devkitPro's devkitpro/devkita64 image):
#
#   sh host/switch/build-native.sh <host build dir> <wabt source> <SDL3 install prefix> <out dir>
#
# <host build dir> is a 64-bit host build made with EIDOS_HOST_BOUNDS_CHECKS
# (tools/build64.py's stage two): its game_*.c, game.h and gl_imports.c are
# the existing module. SDL3 is linked directly.
set -e
SRC=$1
WABT=$2/wasm2c
SDL3_PREFIX=$3
SDL3=$SDL3_PREFIX/include
OUT=$4
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
HERE=$ROOT/host/switch
DKA=$DEVKITPRO/devkitA64/bin/aarch64-none-elf
PORT=$DEVKITPRO/portlibs/switch
JOBS=${JOBS:-8}
NXVK_ROOT=${NXVK_ROOT:-$ROOT/native-nxvk}
NVK_LIB=$NXVK_ROOT/switch/build/pkg/lib
test -s "$NVK_LIB/libnvk.a"
test -s "$NVK_LIB/libnvk_support.a"
mkdir -p $OUT/game $OUT/host

ARCH="-march=armv8-a+crc+crypto -mtune=cortex-a57 -mtp=soft -fPIE"
# The module's memory (docs/consoles.md, "Memory checks"): guard pages by
# default (host/switch/vmem.c), no check in the game's code; "bounds" keeps
# an explicit check on every access, for comparisons.
case ${EIDOS_SWITCH_MEMCHECK:-guard} in
    guard)  MEMCHECK="-DWASM_RT_MEMCHECK_GUARD_PAGES=1 -DWASM_RT_USE_MMAP=1" ;;
    bounds) MEMCHECK="-DWASM_RT_MEMCHECK_BOUNDS_CHECK=1 -DWASM_RT_USE_MMAP=0" ;;
    *) echo "EIDOS_SWITCH_MEMCHECK is guard or bounds"; exit 1 ;;
esac
COMMON="-O2 -pipe $ARCH -ffunction-sections -fdata-sections -D__SWITCH__ \
 -I$DEVKITPRO/libnx/include -I$PORT/include -fsigned-char \
 -DHOST_MEMORY_BUDGET_MB=${EIDOS_HOST_MEMORY_MB:-512} $MEMCHECK \
 -DWASM_RT_NONCONFORMING_UNCHECKED_STACK_EXHAUSTION=1 -DWASM_RT_SKIP_SIGNAL_RECOVERY=1 \
 -DWASM_RT_TRAP_HANDLER=host_trap \
 -I$HERE/include -include $HERE/include/switch_compat.h -I$SRC -I$WABT"
HOSTF="$COMMON -DEIDOS_SWITCH_NATIVE_GPU=1 -DHOST_GL_ES_FALLBACK=1 -I$ROOT/host -I$ROOT/install -I$ROOT/sdk -I$SDL3 -I$HERE"
export DKA COMMON HOSTF OUT

# 1. SDL3 is built externally with both Vulkan and Deko3D.
# The generated DKSH lookup must exist before enabling the host adapter.
test -s "$HERE/native_dksh_table.h"

# 2. the game (only what changed; all of it when the flags changed, as
#    the memory mode does)
start=$(date +%s)
if [ "$(cat $OUT/game/flags.txt 2>/dev/null)" != "$COMMON" ]; then
    rm -f $OUT/game/*.o
    printf '%s' "$COMMON" > $OUT/game/flags.txt
fi
ls $SRC/game_*.c | xargs -P $JOBS -I{} sh -c '
  o=$OUT/game/$(basename {} .c).o
  [ $o -nt {} ] || $DKA-gcc $COMMON -c {} -o $o || exit 1'
echo "game: $(( $(date +%s) - start )) s"

# 3. the runtime, the host and the layer
for f in $SRC/gl_imports.c $WABT/wasm-rt-impl.c $WABT/wasm-rt-mem-impl.c \
         $WABT/wasm-rt-exceptions-impl.c \
         $ROOT/host/main.c $ROOT/host/fiber.c $ROOT/host/par.c $ROOT/host/net.c \
         $ROOT/host/wasi.c $ROOT/host/sdl.c $ROOT/host/sdl_gpu.c $ROOT/host/speech.c $ROOT/host/pick_switch.c \
         $ROOT/install/location.c $ROOT/sdk/plat_save.c $ROOT/sdk/plat_dir.c $ROOT/sdk/crash_log.c $ROOT/sdk/discord_ipc.c \
         $HERE/vmem.c $HERE/gl_read.c; do
    $DKA-gcc $HOSTF -c $f -o $OUT/host/$(basename $f .c).o
done

# 4. Link actual SDL3, never the SDL2 compatibility layer.
export PKG_CONFIG_PATH="$SDL3_PREFIX/lib/pkgconfig:$SDL3_PREFIX/lib64/pkgconfig:$PORT/lib/pkgconfig"
LIBS=$(pkg-config --libs --static sdl3 | sed 's/-lvulkan_nouveau//g')
# The proven NXVK static driver provides the Vulkan ICD entry point.
$DKA-gcc -O2 $ARCH -ffunction-sections -fdata-sections -D__SWITCH__ -D_GNU_SOURCE -D_DEFAULT_SOURCE \
    -I$DEVKITPRO/libnx/include -I$PORT/include -c "$NXVK_ROOT/switch/smoke/nvk_compat.c" -o "$OUT/host/nvk_compat.o"
# Mesa's EGL/GL and NVK use different internal ABI versions. Rename every
# overlapping global (including weak symbols) in BOTH NVK archives so their
# intra-driver references follow the new names. Keep the original archives.
ISO=$OUT/nvk-isolated
mkdir -p "$ISO"
export LC_ALL=C
$DKA-nm -P -g --defined-only "$NVK_LIB/libnvk.a" "$NVK_LIB/libnvk_support.a" > "$ISO/nvk.nm"
: > "$ISO/mesa.nm"
for a in "$PORT/lib/libEGL.a" "$PORT/lib/libGL.a" "$PORT/lib/libglapi.a" "$PORT/lib/libGLESv1_CM.a" "$PORT/lib/libGLESv2.a"; do
    if [ -f "$a" ]; then $DKA-nm -P -g --defined-only "$a" >> "$ISO/mesa.nm"; fi
done
awk 'NF >= 2 && $2 ~ /^[A-Za-z?]$/ {print $1}' "$ISO/nvk.nm" | sort -u > "$ISO/nvk.symbols"
awk 'NF >= 2 && $2 ~ /^[A-Za-z?]$/ {print $1}' "$ISO/mesa.nm" | sort -u > "$ISO/mesa.symbols"
comm -12 "$ISO/nvk.symbols" "$ISO/mesa.symbols" | awk '$1 != "vk_icdGetInstanceProcAddr" {print $1, "eidos_nvk_" $1}' > "$ISO/rename.txt"
test -s "$ISO/rename.txt"
echo "Isolating $(wc -l < "$ISO/rename.txt") Mesa/NVK shared symbols"
for a in libnvk.a libnvk_support.a; do
    $DKA-objcopy --redefine-syms="$ISO/rename.txt" "$NVK_LIB/$a" "$ISO/$a"
    $DKA-ranlib "$ISO/$a"
done
NVK_LIB=$ISO
NVK_LIBS="-L$NVK_LIB -Wl,--whole-archive -lnvk -Wl,--no-whole-archive -lnvk_support -lz -lexpat -Wl,-u,vk_icdGetInstanceProcAddr"
$DKA-gcc -specs=$DEVKITPRO/libnx/switch.specs $ARCH -Wl,--gc-sections -Wl,-Map,$OUT/eidos.map \
    -o $OUT/eidos_native_gpu.elf $OUT/game/*.o $OUT/host/*.o \
    -L$SDL3_PREFIX/lib -L$PORT/lib -Wl,--start-group $LIBS $NVK_LIBS -Wl,--end-group -L$DEVKITPRO/libnx/lib -lnx -lstdc++ -lm 2> $OUT/link.log \
    || { cat "$OUT/link.log"; exit 1; }
$DEVKITPRO/tools/bin/nacptool --create "eidos native GPU (experimental)" "Project Holon" "${EIDOS_VERSION:-0.2.4}" $OUT/eidos.nacp
$DEVKITPRO/tools/bin/elf2nro $OUT/eidos_native_gpu.elf $OUT/eidos_native_gpu.nro --nacp=$OUT/eidos.nacp \
    --icon=$HERE/icon.jpg
ls -l $OUT/eidos_native_gpu.elf $OUT/eidos_native_gpu.nro
