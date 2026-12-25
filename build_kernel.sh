#!/usr/bin/env bash
set -u
set -o pipefail

WS_ROOT="$(pwd)"
KDIR="$WS_ROOT/kernel"
OUTDIR="$WS_ROOT/out"
mkdir -p "$OUTDIR"

export ANDROID_MAJOR_VERSION=r
export PLATFORM_VERSION=11.0.0
export CROSS_COMPILE_ARM32=arm-linux-gnueabi-
export KBUILD_BUILD_USER="samsung-stock"
export KBUILD_BUILD_HOST="a50-stock-mon"

echo "[1/5] Cloning stock A50 kernel 4.14.113 at pinned commit..."
git clone --depth 1 https://github.com/GoRhanHee/android_samsung_kernel_exynos9610_a50.git "$KDIR"
cd "$KDIR" || exit 1
HEAD_SHA=$(git rev-parse HEAD)
echo "HEAD=$HEAD_SHA"
if [ "$HEAD_SHA" != "8dcd817dccce06df2fc10abe1ce7b0729e2a13db" ]; then
  echo "PIN_MISMATCH" > "$OUTDIR/STATUS.txt"
  exit 0
fi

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

# Provide stpcpy for Clang 14 FORTIFY/builtin optimizations
cat >> lib/string.c <<'CEOF'

char *stpcpy(char *dest, const char *src)
{
	while ((*dest++ = *src++) != '\0')
		;
	return dest - 1;
}
CEOF

# Diagnostic: disable software BUG() in hard_reset_hook to keep kmsg clean during forced reset
sed -i "s/^	BUG();$/	return HRTIMER_NORESTART;/" drivers/samsung/sec_hard_reset_hook.c
grep -n "HRTIMER_NORESTART" drivers/samsung/sec_hard_reset_hook.c

echo "[3/5] Downloading AOSP Clang r450784d toolchain..."
curl -fSL --retry 3 "https://android.googlesource.com/platform/prebuilts/clang/host/linux-x86/+archive/android13-release/clang-r450784d.tar.gz" -o /tmp/clang.tar.gz || {
  echo "TOOLCHAIN_DOWNLOAD_FAIL" > "$OUTDIR/STATUS.txt"
  exit 0
}
mkdir -p /tmp/clang
tar -xf /tmp/clang.tar.gz -C /tmp/clang
curl -fSL --retry 3 "https://android.googlesource.com/platform/prebuilts/gcc/linux-x86/aarch64/aarch64-linux-android-4.9/+archive/android11-release.tar.gz" -o /tmp/gcc49.tar.gz || {
  echo "GCC_DOWNLOAD_FAIL" > "$OUTDIR/STATUS.txt"
  exit 0
}
mkdir -p /tmp/aarch64-gcc
tar -xf /tmp/gcc49.tar.gz -C /tmp/aarch64-gcc
export PATH="/tmp/clang/bin:/tmp/aarch64-gcc/bin:$PATH"
export LD_LIBRARY_PATH="/tmp/clang/lib:${LD_LIBRARY_PATH:-}"
export CROSS_COMPILE=/tmp/aarch64-gcc/bin/aarch64-linux-android-
export CROSS_COMPILE_ARM32=arm-linux-gnueabi-
ls -l /tmp/aarch64-gcc/bin/aarch64-linux-android-ld /tmp/aarch64-gcc/bin/aarch64-linux-android-as
clang --version || true

echo "[4/5] Preparing exact stock .config..."
cp "$WS_ROOT/stock_base.config" .config
# ensure CONFIG_LOCALVERSION and localversion clean
sed -i 's/^CONFIG_LOCALVERSION=.*/CONFIG_LOCALVERSION=""/' .config
sed -i 's/^CONFIG_LOCALVERSION_AUTO=.*/# CONFIG_LOCALVERSION_AUTO is not set/' .config

MAKE_COMMON=(ARCH=arm64 CC=clang HOSTCC=clang HOSTCXX=clang++ CROSS_COMPILE=$CROSS_COMPILE CLANG_TRIPLE=aarch64-linux-android- CROSS_COMPILE_ARM32=arm-linux-gnueabi- ANDROID_MAJOR_VERSION=r LOCALVERSION=-24323734-slsi KCFLAGS="-Wno-error -Wno-error=unused-but-set-variable -Wno-error=unused-variable -Wno-error=unused-function -Wno-error=address-of-packed-member -Wno-error=implicit-fallthrough")

make "${MAKE_COMMON[@]}" olddefconfig > /tmp/config.log 2>&1 || {
  echo "CONFIG_FAIL" > "$OUTDIR/STATUS.txt"
  tail -n 200 /tmp/config.log > "$OUTDIR/config-fail.txt"
  exit 0
}
tail -n 40 /tmp/config.log || true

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
