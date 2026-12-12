#!/bin/bash
# 为本机创建并导入长期有效的自签名代码签名证书（仅需执行一次）。
# 使用固定证书签名后，重新编译安装 F5Relay.app 不再重置 macOS 辅助功能 / 麦克风权限。
set -euo pipefail

CERT_NAME="${F5RELAY_SIGN_IDENTITY:-F5Relay Local Signer}"
KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

if security find-identity -p codesigning "$KEYCHAIN" 2>/dev/null | grep -F "\"${CERT_NAME}\"" >/dev/null 2>&1; then
    echo "✅ 钥匙串中已存在代码签名证书: ${CERT_NAME}"
    security find-identity -p codesigning "$KEYCHAIN" | grep -F "\"${CERT_NAME}\""
    exit 0
fi

OPENSSL_BIN="$(command -v openssl)"
if [ -x /opt/homebrew/opt/openssl@3/bin/openssl ]; then
    OPENSSL_BIN="/opt/homebrew/opt/openssl@3/bin/openssl"
fi

TMP_DIR="$(mktemp -d /tmp/f5relay-cert.XXXXXX)"
chmod 700 "$TMP_DIR"
trap 'rm -rf "$TMP_DIR"' EXIT

cat > "${TMP_DIR}/openssl.cnf" <<EOF
[req]
distinguished_name = dn
x509_extensions = v3_codesign
prompt = no

[dn]
CN = ${CERT_NAME}

[v3_codesign]
basicConstraints = critical, CA:false
keyUsage = critical, digitalSignature
extendedKeyUsage = critical, codeSigning
EOF

PASS="$("$OPENSSL_BIN" rand -hex 24)"

"$OPENSSL_BIN" req -x509 -newkey rsa:2048 -nodes -days 7300 \
    -config "${TMP_DIR}/openssl.cnf" \
    -keyout "${TMP_DIR}/key.pem" \
    -out "${TMP_DIR}/cert.pem" 2>/dev/null

PKCS12_EXTRA_ARGS=()
if "$OPENSSL_BIN" pkcs12 -help 2>&1 | grep -q -- "-legacy"; then
    PKCS12_EXTRA_ARGS+=(-legacy)
fi

"$OPENSSL_BIN" pkcs12 -export "${PKCS12_EXTRA_ARGS[@]}" \
    -inkey "${TMP_DIR}/key.pem" \
    -in "${TMP_DIR}/cert.pem" \
    -name "${CERT_NAME}" \
    -passout "pass:${PASS}" \
    -out "${TMP_DIR}/signer.p12"

security import "${TMP_DIR}/signer.p12" \
    -k "$KEYCHAIN" \
    -P "$PASS" \
    -T /usr/bin/codesign \
    -T /usr/bin/security >/dev/null

echo "✅ 已生成并导入本机代码签名证书至登录钥匙串: ${CERT_NAME}"
security find-identity -p codesigning "$KEYCHAIN" | grep -F "\"${CERT_NAME}\"" || true
echo "提示: 若 codesign 校验提示不受信任，可在「钥匙串访问」中将 \"${CERT_NAME}\" 的「代码签名」设为「始终信任」。"
