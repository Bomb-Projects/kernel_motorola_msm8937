#!/usr/bin/env bash

set -euo pipefail

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$ROOT_DIR"

DEVICE="aljeter"
DEVICE_NAME="Moto G5s Plus Aljeter"
DEFCONFIG="vendor/aljeter_defconfig"
DTB_NAME="msm8937-jeter-p0.dtb"
PROFILE="normal"

OUT_DIR="$ROOT_DIR/out"
BOOT_DIR="$OUT_DIR/arch/arm64/boot"
DTB_DIR="$BOOT_DIR/dts/motorola-msm8937"
KERNEL_IMG="$BOOT_DIR/Image.gz"
QCDT_IMG="$OUT_DIR/dt.img"

TC_REPO="${TC_REPO:-https://gitlab.com/crdroidandroid/android_prebuilts_clang_host_linux-x86_clang-r596125}"
TC_REF="${TC_REF:-16.0}"
TC_DIR="${TC_DIR:-$ROOT_DIR/tc/clang-r596125}"

DTBTOOL_REPO="${DTBTOOL_REPO:-https://github.com/LineageOS/android_system_tools_dtbtool.git}"
DTBTOOL_REF="${DTBTOOL_REF:-lineage-18.1}"
DTBTOOL_DIR="${DTBTOOL_DIR:-$ROOT_DIR/tools/dtbtool}"
DTBTOOL_BIN="${DTBTOOL_BIN:-}"

HOSTCC="${HOSTCC:-cc}"
JOBS="${JOBS:-$(command -v nproc >/dev/null && nproc --all || printf '1')}"
CLEAN=0
DTC_BIN="${DTC_BIN:-}"
DTC_PATH=""

die() {
    printf '[!] %s\n' "$*" >&2
    exit 1
}

usage() {
    cat <<EOF
Usage: ./build.sh [options]

  --clean           Remove out/ before building
  --recovery        Build with aljeter_recovery-defconfig into out-recovery/
  --jobs=N          Use N parallel jobs
  -h, --help        Show this help

Outputs:
  $KERNEL_IMG
  $QCDT_IMG

Useful variables: TC_DIR, DTBTOOL_DIR, DTBTOOL_BIN, DTC_BIN,
DTBTOOL_REF, HOSTCC and JOBS.
EOF
}

parse_args() {
    local arg

    for arg in "$@"; do
        case "$arg" in
            --clean|-c) CLEAN=1 ;;
            --recovery) PROFILE="recovery" ;;
            --jobs=*) JOBS="${arg#*=}" ;;
            --help|-h) usage; exit 0 ;;
            *) die "Unknown option: $arg" ;;
        esac
    done

    [[ "$JOBS" =~ ^[1-9][0-9]*$ ]] || die "JOBS must be a positive integer"
}

select_profile() {
    if [[ "$PROFILE" == recovery ]]; then
        DEFCONFIG="vendor/aljeter_recovery-defconfig"
        OUT_DIR="$ROOT_DIR/out-recovery"
    else
        DEFCONFIG="vendor/aljeter_defconfig"
        OUT_DIR="$ROOT_DIR/out"
    fi

    BOOT_DIR="$OUT_DIR/arch/arm64/boot"
    DTB_DIR="$BOOT_DIR/dts/motorola-msm8937"
    KERNEL_IMG="$BOOT_DIR/Image.gz"
    QCDT_IMG="$OUT_DIR/dt.img"
    [[ -n "$DTBTOOL_BIN" ]] || DTBTOOL_BIN="$OUT_DIR/host/dtbToolLineage"
}

setup_toolchain() {
    if [[ ! -x "$TC_DIR/bin/clang" ]]; then
        [[ ! -e "$TC_DIR" ]] || die "Invalid toolchain directory: $TC_DIR"
        printf '[*] Cloning LLVM %s\n' "$TC_REF"
        mkdir -p "$(dirname "$TC_DIR")"
        git clone --depth=1 --single-branch --branch "$TC_REF" \
            "$TC_REPO" "$TC_DIR"
    fi

    [[ -x "$TC_DIR/bin/clang" ]] || die "clang not found in $TC_DIR/bin"
    export PATH="$TC_DIR/bin:$PATH"
}

setup_dtbtool() {
    if [[ ! -f "$DTBTOOL_DIR/dtbtool.c" && ! -x "$DTBTOOL_BIN" ]]; then
        [[ ! -e "$DTBTOOL_DIR" ]] || die "Invalid dtbtool directory: $DTBTOOL_DIR"
        printf '[*] Cloning dtbToolLineage (%s)\n' "$DTBTOOL_REF"
        mkdir -p "$(dirname "$DTBTOOL_DIR")"
        git clone --depth=1 --single-branch --branch "$DTBTOOL_REF" \
            "$DTBTOOL_REPO" "$DTBTOOL_DIR"
    fi

    if [[ ! -x "$DTBTOOL_BIN" ]]; then
        [[ -f "$DTBTOOL_DIR/dtbtool.c" ]] ||
            die "dtbtool.c not found in $DTBTOOL_DIR"
        mkdir -p "$(dirname "$DTBTOOL_BIN")"
        if [[ ! -e "$DTBTOOL_BIN" || "$DTBTOOL_DIR/dtbtool.c" -nt "$DTBTOOL_BIN" ]]; then
            printf '[*] Building dtbToolLineage\n'
            "$HOSTCC" -O2 -Wall -Wextra -o "$DTBTOOL_BIN" \
                "$DTBTOOL_DIR/dtbtool.c"
        fi
    fi

    [[ -x "$DTBTOOL_BIN" ]] || die "dtbToolLineage was not generated"
}

setup_dtc() {
    if [[ -z "$DTC_BIN" ]]; then
        DTC_BIN="$(command -v dtc || true)"
    fi
    if [[ -z "$DTC_BIN" && -x "$OUT_DIR/scripts/dtc/dtc" ]]; then
        DTC_BIN="$OUT_DIR/scripts/dtc/dtc"
    fi

    [[ -x "$DTC_BIN" ]] ||
        die "dtc not found; install device-tree-compiler, set DTC_BIN, or build dtbs first"
    DTC_PATH="$(dirname "$DTC_BIN")/"
}

setup_asm_headers() {
    local asm_make="$ROOT_DIR/scripts/Makefile.asm-generic"

    printf '[*] Generating architecture headers\n'
    make -C "$OUT_DIR" -I "$ROOT_DIR" \
        -f "$asm_make" \
        srctree="$ROOT_DIR" SRCARCH=arm64 ARCH=arm64 \
        src=uapi/asm obj=arch/arm64/include/generated/uapi/asm
    make -C "$OUT_DIR" -I "$ROOT_DIR" \
        -f "$asm_make" \
        srctree="$ROOT_DIR" SRCARCH=arm64 ARCH=arm64 \
        src=asm obj=arch/arm64/include/generated/asm
}

kernel_make() {
    make -I "$ROOT_DIR" srctree="$ROOT_DIR" O="$OUT_DIR" ARCH=arm64 \
        CC=clang LD=ld.lld LLVM=1 LLVM_IAS=1 "$@"
}

configure_kernel() {
    printf '[*] Configuring %s\n' "$DEFCONFIG"
    if [[ "$PROFILE" == recovery ]]; then
        cp "$ROOT_DIR/arch/arm64/configs/vendor/aljeter_recovery-defconfig" \
            "$OUT_DIR/.config"
    else
        kernel_make "$DEFCONFIG"
    fi
    kernel_make olddefconfig
    kernel_make syncconfig
}

build_kernel() {
    local make_args=(
        -I"$ROOT_DIR"
        srctree="$ROOT_DIR"
        O="$OUT_DIR"
        ARCH=arm64
        CC=clang
        LD=ld.lld
        AS=llvm-as
        AR=llvm-ar
        NM=llvm-nm
        OBJCOPY=llvm-objcopy
        OBJDUMP=llvm-objdump
        STRIP=llvm-strip
        HOSTCFLAGS_extract-cert.o=-DOPENSSL_IS_BORINGSSL
        HOSTCC="$HOSTCC"
        CROSS_COMPILE=aarch64-linux-gnu-
        CROSS_COMPILE_ARM32=arm-linux-gnueabi-
        LLVM=1
        LLVM_IAS=1
    )

    printf '[*] Building Image.gz and DTBs with %s parallel jobs\n' "$JOBS"
    make -j"$JOBS" "${make_args[@]}" Image.gz dtbs
    [[ -s "$KERNEL_IMG" ]] || die "Image.gz was not generated"
    [[ -s "$DTB_DIR/$DTB_NAME" ]] || die "Missing DTB: $DTB_DIR/$DTB_NAME"
}

build_qcdt() {
    local stage="$OUT_DIR/aljeter-dtbs"

    setup_dtc
    rm -rf "$stage"
    mkdir -p "$stage"
    cp "$DTB_DIR/$DTB_NAME" "$stage/"

    printf '[*] Generating dt.img from %s\n' "$DTB_NAME"
    "$DTBTOOL_BIN" --force-v2 --page-size 2048 \
        --dtc-path "$DTC_PATH" \
        --output-file "$QCDT_IMG" \
        "$stage/"
    [[ "$(head -c 4 "$QCDT_IMG")" == QCDT ]] || die "Invalid dt.img"
}

parse_args "$@"
select_profile

if [[ "$CLEAN" == 1 ]]; then
    rm -rf "$OUT_DIR"
fi

SECONDS=0
printf '[*] Building %s (%s)\n' "$DEVICE_NAME" "$DEVICE"
setup_toolchain
mkdir -p "$OUT_DIR"
setup_dtbtool
configure_kernel
setup_asm_headers
build_kernel
build_qcdt

printf '[+] Kernel: %s\n' "$KERNEL_IMG"
printf '[+] DT image: %s\n' "$QCDT_IMG"
printf '[+] Completed in %dm %ds\n' "$((SECONDS / 60))" "$((SECONDS % 60))"
