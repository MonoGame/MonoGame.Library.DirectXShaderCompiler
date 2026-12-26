#!/usr/bin/env bash
# MonoGame - Copyright (C) MonoGame Foundation, Inc

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
PLATFORM_NAME="${1:-local}"
OS_ARCHS="${2:-}"

DXC_DIR="$ROOT_DIR/dxc"
PATCH_FILE="$ROOT_DIR/dxc-static.patch"
BUILD_DIR="$ROOT_DIR/build/$PLATFORM_NAME"
INSTALL_DIR="$ROOT_DIR/install"
LIB_OUT_DIR="$INSTALL_DIR/lib/$PLATFORM_NAME"

is_windows() { [[ "$OSTYPE" == "msys" || "$OSTYPE" == "cygwin" ]]; }
is_macos()   { [[ "$OSTYPE" == darwin* ]]; }

# Check the registry for the machines architecture.
host_is_arm64() 
{
  [[ "${RUNNER_ARCH:-}" == "ARM64" ]] && return 0
  local arch
  arch="$(MSYS_NO_PATHCONV=1 reg query "HKLM\SYSTEM\CurrentControlSet\Control\Session Manager\Environment" /v PROCESSOR_ARCHITECTURE 2>/dev/null | tr -d '\r' | awk '/PROCESSOR_ARCHITECTURE/ {print $NF}' || true)"
  [[ "$arch" == "ARM64" ]]
}

log() { printf '\n==> %s\n' "$*"; }
die() { printf '\nERROR: %s\n' "$*" >&2; exit 1; }

[[ -f "$DXC_DIR/CMakeLists.txt" ]] || die "dxc submodule is missing."

# Catch any unexpected platform names.
case "$PLATFORM_NAME" in
  local|win-x64|win-arm64|linux-x64|linux-arm64|osx-universal) ;;
  *)
  die "Unknown platform name '$PLATFORM_NAME'. Expected one of: win-x64, win-arm64, linux-x64, linux-arm64, osx-universal, local."
  ;;
esac

# Windows must be built on Windows.
if [[ "$PLATFORM_NAME" == win-* ]] && ! is_windows; then
  die "'$PLATFORM_NAME' must be built on Windows."
fi

# Linux must be built on Linux with the correct matching architecture.
if [[ "$PLATFORM_NAME" == linux-* ]]; then
  [[ "$(uname -s)" == "Linux" ]] || die "'$PLATFORM_NAME' must be built on Linux."
  case "$PLATFORM_NAME:$(uname -m)" in
    linux-x64:x86_64|linux-arm64:aarch64|linux-arm64:arm64) ;;
    *) die "'$PLATFORM_NAME' must be built on a matching Linux machine." ;;
  esac
fi

log "Platform: $PLATFORM_NAME"

# Apply the DXC source patch for building as a static library.
log "Applying dxc-static.patch"

# Helper to safely apply dxc patch on all platforms.
dxc_git_apply() {
  git -c safe.directory='*' -c core.autocrlf=false -C "$DXC_DIR" apply --ignore-whitespace "$@" "$PATCH_FILE"  
}

if dxc_git_apply --reverse --check > /dev/null 2>&1; then
  echo "Patch already applied."
elif APPLY_OUTPUT="$(dxc_git_apply --check 2>&1)"; then
  dxc_git_apply
  echo "Patch applied."
else
  printf '%s\n' "$APPLY_OUTPUT" >&2
  die "dxc-static.patch could not be applied. Upstream changes may require a modified patch."
fi

# Configure DXC
if [[ "${DXC_CLEAN:-0}" == "1" ]]; then
  rm -rf "$BUILD_DIR"
fi
mkdir -p "$BUILD_DIR"

CMAKE_ARGS=(
  -C "$DXC_DIR/cmake/caches/PredefinedParams.cmake"
  -DCMAKE_BUILD_TYPE=Release
  -DCMAKE_MSVC_DEBUG_INFORMATION_FORMAT=None
  -DDXC_BUILD_STATIC_LIB=ON
  -DDXC_DISABLE_ALLOCATOR_OVERRIDES=ON
  -DLLVM_ENABLE_ASSERTIONS=OFF
  -DLLVM_ENABLE_ZLIB=OFF
  -DLLVM_ENABLE_TERMINFO=OFF
  -DHLSL_INCLUDE_TESTS=OFF
  -DLLVM_INCLUDE_TESTS=OFF
  -DCLANG_INCLUDE_TESTS=OFF
  -DSPIRV_BUILD_TESTS=OFF
  -DSPIRV_SKIP_TESTS=ON
  -DSPIRV_SKIP_EXECUTABLES=ON
  -DHLSL_BUILD_DXILCONV=OFF
  -DENABLE_SPIRV_CODEGEN=ON
)

if is_windows; then

  # The DXC build process runs tools that match the target
  # architecture, so we can only build ARM64 on a ARM64 machine.
  VS_ARCH=x64
  if [[ "$PLATFORM_NAME" == "win-arm64" ]]; then
    VS_ARCH=ARM64
    if ! host_is_arm64; then
      die "win-arm64 must be built on an ARM64 windows machine."
    fi
  fi
  
  # Use the latest version of Visual Studio installed on the runner.
  VS_GENERATOR="${DXC_VS_GENERATOR:-}"
  if [[ -z "$VS_GENERATOR" ]]; then
    VSWHERE="$(cygpath -u "$(printenv 'ProgramFiles(x86)' || echo 'C:\Program Files (x86)')")/Microsoft Visual Studio/Installer/vswhere.exe"
    [[ -f "$VSWHERE" ]] || die "vswhere.exe not found!!"
    VS_VERSION="$("$VSWHERE" -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.CoreIde -property installationVersion | tr -d '\r')"
    case "${VS_VERSION%%.*}" in
      17) VS_GENERATOR="Visual Studio 17 2022" ;;
      18) VS_GENERATOR="Visual Studio 18 2026" ;;
      *)  die "Unsupported Visual Studio version '$VS_VERSION'." ;;
    esac
  fi
  log "VSGenerator: $VS_GENERATOR ($VS_ARCH)"

  # We force the build to use the VS2022 toolset (v143), so that the libraries
  # can be linked by VS2022 as the MonoGame runners require.
  CMAKE_ARGS+=(
    -G "$VS_GENERATOR" -A "$VS_ARCH" -T v143
    -DLLVM_USE_CRT_RELEASE=MT
    -DCMAKE_C_FLAGS="/DWIN32 /D_WINDOWS /Zc:inline"
    -DCMAKE_CXX_FLAGS="/DWIN32 /D_WINDOWS /GR /EHsc /Zc:inline"
  )
else
  if command -v ninja > /dev/null 2>&1; then
    CMAKE_ARGS+=(-G Ninja)
  else
    CMAKE_ARGS+=(-G "Unix Makefiles")
  fi
  CMAKE_ARGS+=(
    -DCMAKE_POSITION_INDEPENDENT_CODE=ON
    -DCMAKE_CXX_VISIBILITY_PRESET=hidden
    -DCMAKE_C_VISIBILITY_PRESET=hidden
    -DCMAKE_VISIBILITY_INLINES_HIDDEN=ON
  )
  if is_macos; then
    CMAKE_ARGS+=(-DCMAKE_OSX_DEPLOYMENT_TARGET="${MACOSX_DEPLOYMENT_TARGET:-11.0}")
    if [[ -n "$OS_ARCHS" ]]; then
      CMAKE_ARGS+=(-DCMAKE_OSX_ARCHITECTURES="$OS_ARCHS")
    fi
  fi
fi

log "Configuring DXC $PLATFORM_NAME"
cmake -S "$DXC_DIR" -B "$BUILD_DIR" "${CMAKE_ARGS[@]}"

# Build dxcompiler.
log "Building dxcompiler"
if [[ -n "${DXC_JOBS:-}" ]]; then
  JOBS="$DXC_JOBS"
elif command -v nproc > /dev/null 2>&1; then
  JOBS="$(nproc)"
elif is_macos; then
  JOBS="$(sysctl -n hw.ncpu)"
else
  JOBS="${NUMBER_OF_PROCESSORS:-4}"
fi
cmake --build "$BUILD_DIR" --config Release --target dxcompiler --parallel "$JOBS"

# Gather all the built static libs.
log "Gather static libraries"
LIB_LIST="$BUILD_DIR/dxcompiler-static-libs-Release.txt"
[[ -f "$LIB_LIST" ]] || die "$LIB_LIST was not generated."

LIBS=()
while IFS= read -r lib || [[ -n "$lib" ]]; do
  lib="${lib%$'\r'}"
  [[ -n "$lib" ]] || continue
  if is_windows; then
    lib="$(cygpath -u "$lib")"
  fi
  [[ -f "$lib" ]] || die "Listed library was not built: $lib"
  LIBS+=("$lib")
done < "$LIB_LIST"

printf '  %s\n' "${LIBS[@]}"
echo "${#LIBS[@]} libraries."

# Merge the libs into a single static lib.
rm -rf "$LIB_OUT_DIR"
mkdir -p "$LIB_OUT_DIR"

if is_windows; then
  OUT_LIB="$LIB_OUT_DIR/dxcompiler.lib"

  # Bundle the DIA GUIDs.
  DIA_LIB="$(grep -E '^DIASDK_GUIDS_LIBRARY:FILEPATH=' "$BUILD_DIR/CMakeCache.txt" | cut -d= -f2- || true)"
  if [[ -n "$DIA_LIB" && -f "$DIA_LIB" ]] && ! grep -qiF "diaguids.lib" "$LIB_LIST"; then
    LIBS+=("$(cygpath -u "$DIA_LIB")")
  fi

  # Find lib.exe from the toolchain CMake picked.
  LIB_EXE="$(grep -E '^CMAKE_AR:FILEPATH=' "$BUILD_DIR/CMakeCache.txt" | cut -d= -f2- || true)"
  if [[ -z "$LIB_EXE" || ! -f "$LIB_EXE" ]]; then
    LINKER="$(grep -E '^CMAKE_LINKER:FILEPATH=' "$BUILD_DIR/CMakeCache.txt" | cut -d= -f2- || true)"
    LIB_EXE="$(dirname "$LINKER")/lib.exe"
  fi
  [[ -f "$LIB_EXE" ]] || die "Could not find lib.exe (looked for CMAKE_AR / CMAKE_LINKER in CMakeCache.txt)"

  log "Merging into $(basename "$OUT_LIB") with $LIB_EXE"
  RSP_FILE="$BUILD_DIR/merge-dxcompiler.rsp"
  : > "$RSP_FILE"
  for lib in "${LIBS[@]}"; do
    printf '"%s"\n' "$(cygpath -w "$lib")" >> "$RSP_FILE"
  done
  MSYS_NO_PATHCONV=1 "$(cygpath -u "$LIB_EXE")" -NOLOGO -IGNORE:4006,4221 -OUT:"$(cygpath -w "$OUT_LIB")" @"$(cygpath -w "$RSP_FILE")"

elif is_macos; then
  OUT_LIB="$LIB_OUT_DIR/libdxcompiler.a"
  log "Merging into $(basename "$OUT_LIB") with libtool"
  xcrun libtool -static -no_warning_for_no_symbols -o "$OUT_LIB" "${LIBS[@]}"
  lipo -info "$OUT_LIB" || true

else
  OUT_LIB="$LIB_OUT_DIR/libdxcompiler.a"
  log "Merging into $(basename "$OUT_LIB") with ar"
  MRI_FILE="$BUILD_DIR/merge-dxcompiler.mri"
  {
    echo "create $OUT_LIB"
    for lib in "${LIBS[@]}"; do
      echo "addlib $lib"
    done
    echo "save"
    echo "end"
  } > "$MRI_FILE"
  "${AR:-ar}" -M < "$MRI_FILE"
  "${RANLIB:-ranlib}" "$OUT_LIB"
fi

ls -l "$OUT_LIB"

# Copy headers and licenses to install.
log "Copying headers and licenses"
rm -rf "$INSTALL_DIR/include"
mkdir -p "$INSTALL_DIR/include/dxc"
cp "$ROOT_DIR/dxcapi_static.h" "$ROOT_DIR/d3d12shader_static.h" "$INSTALL_DIR/include/dxc/"
for header in dxcapi.h WinAdapter.h dxcerrors.h; do
  cp "$DXC_DIR/include/dxc/$header" "$INSTALL_DIR/include/dxc/"
done
DX_HEADERS_DIR="$DXC_DIR/external/DirectX-Headers"
mkdir -p "$INSTALL_DIR/include/nix"
cp "$DX_HEADERS_DIR/include/directx/d3d12shader.h" "$DX_HEADERS_DIR/include/directx/d3dcommon.h" "$INSTALL_DIR/include/nix/"
cp -R "$DX_HEADERS_DIR/include/wsl/stubs/." "$INSTALL_DIR/include/nix/"
cp "$DX_HEADERS_DIR/LICENSE" "$INSTALL_DIR/DirectX-Headers-LICENSE"
cp "$DXC_DIR/LICENSE.TXT" "$INSTALL_DIR/"
if [[ -f "$DXC_DIR/ThirdPartyNotices.txt" ]]; then
  cp "$DXC_DIR/ThirdPartyNotices.txt" "$INSTALL_DIR/"
fi

log "Done: $OUT_LIB"
