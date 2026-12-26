#!/bin/bash
# Host shader tools the gta4-native override cache needs at build time.
#   - DXC: the copy bundled in tools/XenosRecomp (1.8.2407) crashes on the
#     Bink pixel shaders, so a newer official release is used.
#   - glslangValidator: GLSL overrides (motion blur).
#   - spirv-val ships with the NDK and needs no download.
# Everything lands in out/host-tools inside the repository.
set -euo pipefail
. "$(dirname "$0")/env.sh"
DEST="$REPO/out/host-tools"
DXC_URL="https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.9.2609/dxc_2026_09_29.zip"
GLSLANG_URL="https://github.com/KhronosGroup/glslang/releases/download/16.6.0/glslang-16.6.0-windows-x86_64-release.zip"
# The Linux DXC asset is named after its build date; resolve it from the release.
DXC_LINUX_URL="$(curl -fsSL ${GITHUB_TOKEN:+-H "Authorization: Bearer $GITHUB_TOKEN"} \
  https://api.github.com/repos/microsoft/DirectXShaderCompiler/releases/tags/v1.9.2609 \
  | python3 -c 'import json,sys,re; print(next(a["browser_download_url"] for a in json.load(sys.stdin)["assets"] if re.search(r"^linux.*\.tar\.gz$", a["name"])))' 2>/dev/null || true)"
# The asset's name when this was written (its date differs from the tag's): the fallback.
[ -n "$DXC_LINUX_URL" ] || DXC_LINUX_URL="https://github.com/microsoft/DirectXShaderCompiler/releases/download/v1.9.2609/linux_dxc_2026_09_28.x86_x64.tar.gz"
GLSLANG_LINUX_URL="https://github.com/KhronosGroup/glslang/releases/download/16.6.0/glslang-16.6.0-linux-x86_64-release.zip"
mkdir -p "$DEST"
cd "$DEST"

if [ "$NDK_HOST" = "linux-x86_64" ]; then
  if [ ! -x dxc/bin/dxc ]; then
    [ -n "$DXC_LINUX_URL" ] || { echo "!! could not resolve the Linux DXC release asset"; exit 1; }
    echo "DXC: $DXC_LINUX_URL"
    curl -fsSL -o dxc.tar.gz "$DXC_LINUX_URL"
    mkdir -p dxc && tar -xzf dxc.tar.gz -C dxc
    chmod +x dxc/bin/dxc
  fi
  if [ ! -x glslang/bin/glslangValidator ]; then
    curl -fsSL -o glslang.zip "$GLSLANG_LINUX_URL"
    unzip -q -o glslang.zip -d glslang
    [ -e glslang/bin/glslangValidator ] || cp glslang/bin/glslang glslang/bin/glslangValidator
    chmod +x glslang/bin/*
  fi
  LD_LIBRARY_PATH="$DEST/dxc/lib" dxc/bin/dxc --version
  glslang/bin/glslangValidator --version | head -1
  exit 0
fi

if [ ! -x dxc/bin/x64/dxc.exe ]; then
  curl -fsSL -o dxc.zip "$DXC_URL"
  # The archive uses backslash separators, which unzip mangles.
  powershell -NoProfile -Command "Expand-Archive -Force dxc.zip dxc"
fi
if [ ! -x glslang/bin/glslangValidator.exe ]; then
  curl -fsSL -o glslang.zip "$GLSLANG_URL"
  unzip -q -o glslang.zip -d glslang
  cp glslang/bin/glslang.exe glslang/bin/glslangValidator.exe
fi
dxc/bin/x64/dxc.exe --version
glslang/bin/glslangValidator.exe --version | head -1
