#!/bin/bash
set -e

cd "$(dirname "$0")"

APP_NAME="F5Relay"
BUNDLE_NAME="${APP_NAME}.app"
TARGET_DIR="/Applications"
BUILD_ONLY=0
WITHOUT_XIAOMI_PLUGIN=0

for arg in "$@"; do
    case "$arg" in
        --build-only)
            BUILD_ONLY=1
            ;;
        --without-xiaomi-plugin)
            WITHOUT_XIAOMI_PLUGIN=1
            ;;
        *)
            echo "❌ 未知参数: $arg"
            echo "用法: $0 [--build-only] [--without-xiaomi-plugin]"
            exit 1
            ;;
    esac
done

echo "==> 正在编译 ${APP_NAME}..."
mkdir -p build
clang -O2 -fobjc-arc \
    -target arm64-apple-macosx13.0 \
    -c Sources/ObjCBridge.m \
    -o build/ObjCBridge.o

shopt -s nullglob
SWIFT_SOURCES=(Sources/*.swift Sources/Plugins/*.swift)
SWIFT_DEFINES=()
EXTRA_FRAMEWORKS=()

if [ "$WITHOUT_XIAOMI_PLUGIN" -eq 1 ]; then
    echo "    插件配置: 排除 XiaomiRemote 插件 (--without-xiaomi-plugin)"
    SWIFT_DEFINES+=(-D F5RELAY_WITHOUT_XIAOMI_PLUGIN)
else
    echo "    插件配置: 包含内置 XiaomiRemote 插件 (CoreBluetooth ATVV)"
    SWIFT_SOURCES+=(Sources/Plugins/XiaomiRemote/*.swift)
    EXTRA_FRAMEWORKS+=(-framework CoreBluetooth)
fi

swiftc -O \
    -target arm64-apple-macosx13.0 \
    -import-objc-header Sources/F5Relay-Bridging-Header.h \
    "${SWIFT_DEFINES[@]}" \
    -framework Cocoa \
    -framework ApplicationServices \
    -framework ServiceManagement \
    -framework Carbon \
    -framework AVFoundation \
    -framework AudioToolbox \
    -framework CoreAudio \
    -framework QuartzCore \
    -framework IOKit \
    "${EXTRA_FRAMEWORKS[@]}" \
    build/ObjCBridge.o \
    "${SWIFT_SOURCES[@]}" \
    -o "build/${APP_NAME}"

echo "==> 组装 ${BUNDLE_NAME}..."
rm -rf "build/${BUNDLE_NAME}"
mkdir -p "build/${BUNDLE_NAME}/Contents/MacOS"
mkdir -p "build/${BUNDLE_NAME}/Contents/Resources"

mv "build/${APP_NAME}" "build/${BUNDLE_NAME}/Contents/MacOS/${APP_NAME}"
cp Info.plist "build/${BUNDLE_NAME}/Contents/Info.plist"
if [ -f AppIcon.icns ]; then
    cp AppIcon.icns "build/${BUNDLE_NAME}/Contents/Resources/AppIcon.icns"
fi

DEFAULT_SIGN_NAME="F5Relay Local Signer"
SIGN_IDENTITY="${F5RELAY_SIGN_IDENTITY:-}"
SIGN_LABEL="ad-hoc"

if [ -n "$SIGN_IDENTITY" ]; then
    SIGN_LABEL="指定证书: ${SIGN_IDENTITY}"
else
    # 优先使用已受信任的本机代码签名证书，其次匹配登录钥匙串中的自签名代码签名证书（SHA-1），找不到则回退 ad-hoc
    TRUSTED_HASH="$(security find-identity -v -p codesigning 2>/dev/null | awk -v name="\"${DEFAULT_SIGN_NAME}\"" 'index($0, name) { print $2; exit }')"
    ANY_HASH="$(security find-identity -p codesigning 2>/dev/null | awk -v name="\"${DEFAULT_SIGN_NAME}\"" 'index($0, name) { print $2; exit }')"
    if [ -n "$TRUSTED_HASH" ]; then
        SIGN_IDENTITY="$TRUSTED_HASH"
        SIGN_LABEL="本机固定证书 (受信任): ${DEFAULT_SIGN_NAME}"
    elif [ -n "$ANY_HASH" ]; then
        SIGN_IDENTITY="$ANY_HASH"
        SIGN_LABEL="本机固定证书: ${DEFAULT_SIGN_NAME}"
    else
        SIGN_IDENTITY="-"
        SIGN_LABEL="ad-hoc (未找到 \"${DEFAULT_SIGN_NAME}\"，可运行 ./setup-local-cert.sh 创建以保留辅助功能权限)"
    fi
fi

echo "==> 代码签名 (${SIGN_LABEL})..."
codesign --force --deep --sign "$SIGN_IDENTITY" "build/${BUNDLE_NAME}"
codesign --verify --deep --strict "build/${BUNDLE_NAME}"

if [ "$BUILD_ONLY" -eq 1 ]; then
    echo "✅ 仅编译打包完成: build/${BUNDLE_NAME} (未覆盖 ${TARGET_DIR})"
    exit 0
fi

echo "==> 安装至 ${TARGET_DIR}..."
# 1. 严格统一退出预算 (总预算 4 秒)，osascript 放入后台并受此预算严格约束
DEADLINE=$(( $(date +%s) + 4 ))
osascript -e 'tell application id "com.lynn.F5Relay" to quit' 2>/dev/null &
OSASCRIPT_PID=$!

SENT_TERM=0
SENT_KILL=0

# 2. 轮询旧进程退出，始终沿用同一个统一 DEADLINE，不重置预算
while pgrep -f "F5Relay.app/Contents/MacOS/F5Relay" >/dev/null 2>&1; do
    NOW=$(date +%s)
    REMAINING=$(( DEADLINE - NOW ))

    if [ "$REMAINING" -le 2 ] && [ "$SENT_TERM" -eq 0 ]; then
        echo "⚠️ 优雅退出超时，发送 SIGTERM..."
        kill -9 "$OSASCRIPT_PID" 2>/dev/null || true
        pkill -f "F5Relay.app/Contents/MacOS/F5Relay" 2>/dev/null || true
        SENT_TERM=1
    elif [ "$REMAINING" -le 0 ] && [ "$SENT_KILL" -eq 0 ]; then
        echo "⚠️ SIGTERM 超时，发送 SIGKILL..."
        kill -9 "$OSASCRIPT_PID" 2>/dev/null || true
        pkill -9 -f "F5Relay.app/Contents/MacOS/F5Relay" 2>/dev/null || true
        SENT_KILL=1
        sleep 0.1
        break
    fi
    sleep 0.1
done

# 回收后台 osascript 进程
kill -9 "$OSASCRIPT_PID" 2>/dev/null || true
wait "$OSASCRIPT_PID" 2>/dev/null || true

# 3. 再次确认旧进程已完全消亡，若无法终止则中止安装以防文件损坏
sleep 0.1
if pgrep -f "F5Relay.app/Contents/MacOS/F5Relay" >/dev/null 2>&1; then
    echo "❌ 错误: 旧版本 F5Relay 进程在 4 秒预算内无法终止，中止安装。"
    exit 1
fi

rm -rf "${TARGET_DIR}/${BUNDLE_NAME}"
cp -R "build/${BUNDLE_NAME}" "${TARGET_DIR}/"

echo "==> 移除隔离属性..."
xattr -cr "${TARGET_DIR}/${BUNDLE_NAME}" 2>/dev/null || true

echo "✅ 成功安装至 ${TARGET_DIR}/${BUNDLE_NAME}"
echo "启动应用: open /Applications/${BUNDLE_NAME}"
