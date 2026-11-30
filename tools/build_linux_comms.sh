#!/usr/bin/env bash
# 构建 OIP 通信 GDExtension 的 Linux 版本（oip_comms）
#
# 背景：上游 Open-Industry-Project-Godot 只发布 Windows 预编译库，
#       addons/oip_comms/bin/linux/ 为空，导致 Linux 下 OIPComms 单例缺失、
#       132 处脚本解析失败（详见 docs/OIP产品构建基线-v1.0.md §S3）。
#
# 用法：
#   ./tools/build_linux_comms.sh [oip-comms 源码路径] [目标工程路径]
# 默认：
#   OIP_COMMS_SRC=../oip-comms
#   OIP_PROJECT=..
#
# 依赖：gcc/g++、cmake、make、python3 + scons（pip install scons）
# 产物：<目标工程>/addons/oip_comms/bin/linux/libOIP-COMMS.linux.template_debug.x86_64.so
set -euo pipefail

OIP_COMMS_SRC="${1:-../oip-comms}"
OIP_PROJECT="${2:-..}"
WORK="${WORK:-/tmp/oip-linux-deps}"
OPEN62541_TAG="${OPEN62541_TAG:-v1.4.10}"

echo "==> oip-comms 源码: $OIP_COMMS_SRC"
echo "==> 目标 Godot 工程: $OIP_PROJECT"
echo "==> 依赖工作目录: $WORK"

if [ ! -f "$OIP_COMMS_SRC/SConstruct" ]; then
  echo "错误：$OIP_COMMS_SRC 不是 oip-comms 源码目录" >&2
  exit 1
fi

mkdir -p "$WORK"

# 0) 子模块（godot-cpp / ads / paho）
echo "==> [0/4] 初始化 submodule"
( cd "$OIP_COMMS_SRC" && git submodule update --init --recursive )

# 1) open62541 静态库（与 oip-comms/src/open62541.h 的 1.4.10 对齐）
if [ ! -f "$WORK/libopen62541.a" ]; then
  echo "==> [1/4] 编译 open62541 $OPEN62541_TAG"
  if [ ! -d "$WORK/open62541" ]; then
    git clone --depth 1 -b "$OPEN62541_TAG" https://github.com/open62541/open62541.git "$WORK/open62541"
  fi
  cmake -S "$WORK/open62541" -B "$WORK/open62541/build" \
    -DUA_ENABLE_AMALGAMATION=ON -DBUILD_SHARED_LIBS=OFF \
    -DUA_BUILD_EXAMPLES=OFF -DUA_BUILD_UNIT_TESTS=OFF -DCMAKE_BUILD_TYPE=Release
  make -C "$WORK/open62541/build" -j"$(nproc)"
  cp "$WORK/open62541/build/bin/libopen62541.a" "$WORK/libopen62541.a"
else
  echo "==> [1/4] 复用已有 libopen62541.a"
fi

# 2) libplctag 静态库（Modbus / EtherNet-IP 后端）
if [ ! -f "$WORK/libplctag.a" ]; then
  echo "==> [2/4] 编译 libplctag"
  if [ ! -d "$WORK/libplctag" ]; then
    git clone --depth 1 https://github.com/libplctag/libplctag.git "$WORK/libplctag"
  fi
  cmake -S "$WORK/libplctag" -B "$WORK/libplctag/build" -DBUILD_SHARED_LIBS=OFF -DCMAKE_BUILD_TYPE=Release
  make -C "$WORK/libplctag/build" -j"$(nproc)"
  cp "$WORK/libplctag/build/bin_dist/libplctag_static.a" "$WORK/libplctag.a"
else
  echo "==> [2/4] 复用已有 libplctag.a"
fi

# 3) 放入 oip-comms 的 LIBPATH（SConstruct: LIBPATH=["lib/"]）
echo "==> [3/4] 安装静态库到 $OIP_COMMS_SRC/lib/"
cp "$WORK/libopen62541.a" "$OIP_COMMS_SRC/lib/libopen62541.a"
cp "$WORK/libplctag.a" "$OIP_COMMS_SRC/lib/libplctag.a"

# 4) 编译扩展
echo "==> [4/4] scons 编译 Linux 扩展"
( cd "$OIP_COMMS_SRC" && python3 -m SCons platform=linux target=template_debug -j"$(nproc)" )

SO=$(find "$OIP_COMMS_SRC" -name "libOIP-COMMS.linux.template_debug.x86_64.so" | head -1)
if [ -z "$SO" ]; then
  echo "错误：未找到产物 libOIP-COMMS.linux.template_debug.x86_64.so" >&2
  exit 1
fi

DEST="$OIP_PROJECT/addons/oip_comms/bin/linux"
mkdir -p "$DEST"
cp "$SO" "$DEST/"
echo "==> 完成：$DEST/$(basename "$SO")"
ls -lh "$DEST"
