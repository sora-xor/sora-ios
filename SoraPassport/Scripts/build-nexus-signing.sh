#!/bin/sh
# Builds VendorPackages/NexusSigning, the signing algorithms of Iroha that iOS does not have, from
# source and puts libnexus_signing.a where Xcode's linker looks. A build phase of both app targets.
#
# It needs rustup (https://rustup.rs). The compiler version is the one in rust-toolchain.toml, and
# Cargo.lock pins every crate with its checksum.
set -eu

source_root="${PROJECT_DIR}/VendorPackages/NexusSigning"
toolchain="$(/usr/bin/sed -n 's/^channel = "\(.*\)"$/\1/p' "${source_root}/rust-toolchain.toml")"
rustup=""
for candidate in "${CARGO_HOME:-${HOME}/.cargo}/bin/rustup" /opt/homebrew/bin/rustup /usr/local/bin/rustup; do
    if [ -x "${candidate}" ]; then rustup="${candidate}"; break; fi
done
if [ -z "${rustup}" ] || [ -z "${toolchain}" ]; then
    echo "error: Building the signing library needs Rust. Install rustup from https://rustup.rs." >&2
    exit 1
fi

targets=""
for arch in ${ARCHS}; do
    case "${PLATFORM_NAME}-${arch}" in
        iphoneos-arm64) targets="${targets} aarch64-apple-ios" ;;
        iphonesimulator-arm64) targets="${targets} aarch64-apple-ios-sim" ;;
        iphonesimulator-x86_64) targets="${targets} x86_64-apple-ios" ;;
        *) echo "error: The signing library is not built for ${PLATFORM_NAME} ${arch}." >&2; exit 1 ;;
    esac
done

# A build never downloads a compiler: it stops and names the command.
installed="$("${rustup}" target list --installed --toolchain "${toolchain}" 2>/dev/null || true)"
for target in ${targets}; do
    if ! printf '%s\n' "${installed}" | /usr/bin/grep -qx "${target}"; then
        echo "error: Rust ${toolchain} for ${target} is missing. Run: rustup toolchain install ${toolchain} --profile minimal --target ${target}" >&2
        exit 1
    fi
done

# Both app targets and all configurations share one build: it is always the release profile. Xcode's
# environment describes the phone, but Cargo also compiles programs for the Mac, so it gets a clean one.
build="${OBJROOT}/NexusSigning"
libraries=""
for target in ${targets}; do
    /usr/bin/env -i HOME="${HOME}" PATH="/usr/bin:/bin:/usr/sbin:/sbin" LANG=en_US.UTF-8 \
        ${CARGO_HOME:+CARGO_HOME="${CARGO_HOME}"} ${RUSTUP_HOME:+RUSTUP_HOME="${RUSTUP_HOME}"} \
        ${DEVELOPER_DIR:+DEVELOPER_DIR="${DEVELOPER_DIR}"} \
        IPHONEOS_DEPLOYMENT_TARGET="${IPHONEOS_DEPLOYMENT_TARGET}" CARGO_TARGET_DIR="${build}" \
        RUSTFLAGS="--remap-path-prefix=${source_root}=NexusSigning --remap-path-prefix=${CARGO_HOME:-${HOME}/.cargo}=cargo" \
        "${rustup}" run "${toolchain}" cargo build --locked --release --lib \
        --manifest-path "${source_root}/Cargo.toml" --target "${target}"
    libraries="${libraries} ${build}/${target}/release/libnexus_signing.a"
done

/bin/mkdir -p "${BUILT_PRODUCTS_DIR}"
# shellcheck disable=SC2086
/usr/bin/xcrun lipo -create ${libraries} -output "${BUILT_PRODUCTS_DIR}/libnexus_signing.a.new"
/bin/mv -f "${BUILT_PRODUCTS_DIR}/libnexus_signing.a.new" "${BUILT_PRODUCTS_DIR}/libnexus_signing.a"
