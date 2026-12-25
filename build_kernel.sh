#!/usr/bin/env bash
set -u
set -o pipefail

WS_ROOT="$(pwd)"
KDIR="$WS_ROOT/kernel"
OUTDIR="$WS_ROOT/out"
mkdir -p "$OUTDIR"

export ANDROID_MAJOR_VERSION=r
export CROSS_COMPILE_ARM32=arm-linux-gnueabi-
export PLATFORM_VERSION=11.0.0
export KBUILD_BUILD_USER="sovr-ci"
export KBUILD_BUILD_HOST="a50-slsi-mon"

echo "[1/5] Cloning SOVR kernel at pinned commit..."
git clone --filter=blob:none --no-checkout https://github.com/SOVR-Technologies/SOVR-Kernel-A50.git "$KDIR"
cd "$KDIR" || exit 1
git checkout 614e541417998908de8dc37bd40b9a4c94bb4624 > "$OUTDIR/checkout.log" 2>&1 || {
  echo "PATCH_FAIL checkout" > "$OUTDIR/STATUS.txt"
  exit 0
}

echo "[2/5] Applying SLSI monitor patch..."
curl -fSL -A "Mozilla/5.0" --retry 3 "https://files.catbox.moe/rf0zx5.gz" -o /tmp/slsi-monitor.patch.gz || {
  echo "PATCH_DOWNLOAD_FAIL" > "$OUTDIR/STATUS.txt"
  exit 0
}
echo "bd95b5e03344f7766598907ad8a9488388184d8fc6117da821be43b0a85a9868  /tmp/slsi-monitor.patch.gz" | sha256sum -c - || {
  echo "PATCH_SHA_FAIL" > "$OUTDIR/STATUS.txt"
  exit 0
}
gunzip -c /tmp/slsi-monitor.patch.gz > /tmp/slsi-monitor.patch
if ! git apply --check --verbose /tmp/slsi-monitor.patch > /tmp/apply.log 2>&1; then
  echo "PATCH_CHECK_FAIL" > "$OUTDIR/STATUS.txt"
  cp /tmp/apply.log "$OUTDIR/apply.log"
  exit 0
fi
git apply /tmp/slsi-monitor.patch

echo "[3/5] Downloading AOSP Clang r450784d toolchain..."
curl -fSL --retry 3 "https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/android13-release/clang-r450784d.tar.gz" -o /tmp/clang.tar.gz || {
  echo "TOOLCHAIN_DOWNLOAD_FAIL" > "$OUTDIR/STATUS.txt"
  exit 0
}
mkdir -p /tmp/clang
tar -xf /tmp/clang.tar.gz -C /tmp/clang
export PATH="/tmp/clang/bin:$PATH"
export LD_LIBRARY_PATH="/tmp/clang/lib:${LD_LIBRARY_PATH:-}"
ls -la /tmp/clang/bin/clang* /tmp/clang/bin/ld.lld || true
clang --version || true

echo "[4/5] Preparing config..."
DEF="tmp_exynos9610-a50_oneui_defconfig"
CFG="arch/arm64/configs/$DEF"
cp arch/arm64/configs/exynos9610-a50_core_defconfig "$CFG"
cat kernel/configs/mint_partial-deknox-11.config >> "$CFG"
cat kernel/configs/mint_mali-11.config >> "$CFG"
cat kernel/configs/mint_variant_oneui.config >> "$CFG"
{
  echo "# CONFIG_KSU is not set"
  echo "# CONFIG_KSU_MANUAL_HOOK is not set"
  echo "# CONFIG_KSU_KPROBES_HOOK is not set"
  echo "# CONFIG_KSU_SUSFS is not set"
} >> "$CFG"
cat kernel/configs/mint_selinux-enforcing.config >> "$CFG"
cat kernel/configs/mint_non-root.config >> "$CFG"
echo "CONFIG_MINT_PLATFORM_VERSION=11" >> "$CFG"

MAKE_COMMON=(ARCH=arm64 CC=clang HOSTCC=clang HOSTCXX=clang++ LD=ld.lld AR=llvm-ar NM=llvm-nm OBJCOPY=llvm-objcopy OBJDUMP=llvm-objdump STRIP=llvm-strip CLANG_TRIPLE=aarch64-linux-gnu- CROSS_COMPILE=aarch64-linux-gnu- CROSS_COMPILE_ARM32=arm-linux-gnueabi- ANDROID_MAJOR_VERSION=r LOCALVERSION=-slsi-mon)

make "${MAKE_COMMON[@]}" "$DEF" > /tmp/config.log 2>&1 || {
  echo "CONFIG_FAIL" > "$OUTDIR/STATUS.txt"
  tail -n 200 /tmp/config.log > "$OUTDIR/config-fail.txt"
  exit 0
}

echo "[5/5] Building kernel Image..."
make "${MAKE_COMMON[@]}" -j"$(nproc)" Image 2>&1 | tee /tmp/build.log
RC=${PIPESTATUS[0]}

if [ "$RC" -eq 0 ] && [ -f arch/arm64/boot/Image ]; then
  echo "SUCCESS" > "$OUTDIR/STATUS.txt"
  gzip -9 -c arch/arm64/boot/Image > "$OUTDIR/Image.gz"
  gzip -9 -c .config > "$OUTDIR/config.gz"
else
  echo "BUILD_FAIL rc=$RC" > "$OUTDIR/STATUS.txt"
fi

tail -n 200 /tmp/build.log > "$OUTDIR/build-tail.txt"
gzip -9 -c /tmp/build.log > "$OUTDIR/build.log.gz"
exit 0
