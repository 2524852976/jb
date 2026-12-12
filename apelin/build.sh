#!/bin/sh
# Builds the Coconut package. Run by apelin_project_build, which sets every
# APELIN_* variable below; run it by hand and it stops.
set -eu
: "${APELIN_PACKAGE_DIR:?run this through apelin_project_build}"
: "${APELIN_PROJECT_ROOT:?}" "${APELIN_BOOTSTRAP:?}" "${APELIN_ARCHITECTURE:?}"
: "${APELIN_BUILD_ID:?}" "${TMPDIR:?}"
: "${APELIN_PREFIX?}" # set, and empty on roothide

NAME=Coconut
PACKAGE_ID=local.apelin.coconut
VERSION=0.0.5

stage="$(mktemp -d "${TMPDIR:?}stage.XXXXXX")"
trap 'rm -rf -- "${stage:?}"' EXIT

case "$APELIN_BOOTSTRAP" in
    roothide) ARCHS="arm64e"; DEFS="-DAPELIN_BOOTSTRAP_ROOTHIDE=1" ;;
    *)        ARCHS="arm64 arm64e"; DEFS="-DAPELIN_BOOTSTRAP_ROOTLESS=1" ;;
esac

# 1. Compile one slice per architecture.
mkdir -p "${stage:?}/slices"
slices=""
for arch in $ARCHS; do
    out="${stage:?}/slices/${NAME}-${arch}.dylib"
    clang -arch "$arch" -dynamiclib -fobjc-arc -fvisibility=hidden \
        -Wno-unused-parameter \
        -DAPELIN_BUILD_ID="\"${APELIN_BUILD_ID:?}\"" \
        -DAPELIN_PACKAGE_ID="\"${PACKAGE_ID}\"" \
        $DEFS \
        -framework Foundation -framework UIKit -framework QuartzCore \
        "Sources/Tweak.m" -o "$out"
    ldid -S "$out"
    slices="$slices $out"
done

dylib="${stage:?}/${NAME}.dylib"
if [ "$(echo $ARCHS | wc -w)" -gt 1 ]; then
    lipo -create $slices -output "$dylib"
    ldid -S "$dylib"
else
    cp "$(echo $slices | cut -d' ' -f1)" "$dylib"
fi

# 2. Lay the package out.
libdir="${stage:?}${APELIN_PREFIX}/Library/MobileSubstrate/DynamicLibraries"
mkdir -p "$libdir" "${stage:?}/DEBIAN"
cp "$dylib" "${libdir}/${NAME}.dylib"
cp "Resources/${NAME}.plist" "${libdir}/${NAME}.plist"
if [ "$APELIN_BOOTSTRAP" = "roothide" ]; then
    ln -sf /usr/lib/DynamicPatches/AutoPatches.dylib "${libdir}/${NAME}.dylib.roothidepatch"
fi

cat > "${stage:?}/DEBIAN/control" <<EOF
Package: ${PACKAGE_ID}
Version: ${VERSION}
Architecture: ${APELIN_ARCHITECTURE}
Name: ${NAME}
Description: Lets apps render at 120Hz on ProMotion displays by answering CADisableMinimumFrameDurationOnPhone for the main bundle.
Maintainer: Apelin
Author: Apelin
Section: Tweaks
Depends: firmware (>= 16.0), ellekit
EOF

# 3. One package.
dpkg-deb -b --root-owner-group "${stage:?}" "${APELIN_PACKAGE_DIR:?}/"
