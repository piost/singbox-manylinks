#!/usr/bin/env bash
# sing-box 海量链接脚本 v3（自有仓库版：多协议 x 多用户，一台机器批量出链接）
# v3.1 升级：五协议齐全（Reality/HY2/TUIC/AnyTLS/Vmess-WS），真 VPS 默认全开；生成 base64 订阅文件 sub.txt、
# Vmess-WS 无域名时是明文握手（8080/TCP），只作备用/套 CDN 用，日常主用 Reality；VMESS_PORT=0 可关
# 可选 INSTALL_SERVICE=1 装 systemd 开机自启；只从 sing-box 官方下载二进制，不拉任何第三方脚本/二进制
# 链接数 = 协议数 x 用户数：默认 5 个用户，VPS 模式 3 协议 = 15 条，面板模式 2 协议 = 10 条
# 用户数改 USERS_COUNT 即可（1-20），每个用户独立密码/UUID：分给不同设备或人、某条泄露了删那一行重启即可，不影响其他链接
# 注意：同一台机器出的链接共用同一个 IP 和带宽，条数多不等于速度快；真要又多又稳，靠多注册几台不同 IP 的机器，每台跑一份本脚本
# 一个进程出多条链接，存 links.txt，整段复制进 v2rayN 批量导入：
# 1. Hysteria2（UDP，快，看视频首选）
# 2. VLESS + Reality（TCP，UDP 被封时兜底）
# 3. TUIC v5（UDP，抗丢包）——有第 2 个 UDP 端口时才开
#
# 它怎么自己判断环境（不用改代码）：
# 检测到面板给的 SERVER_PORT：
# Hysteria2 用 SERVER_PORT(UDP)，Reality 共用同一端口号走 TCP —— 单端口也有 2 条链接
# 面板还多给了端口，就把多余端口填进 ports.conf 的 TUIC_PORT，重启多出第 3 条
# 没有 SERVER_PORT（自己注册的真 VPS）：
# 默认 Hysteria2 UDP 443 + Reality TCP 443（共用443）+ TUIC UDP 8443 —— 开箱 3 条链接
# 端口想改就改 ports.conf / 环境变量，不改也能跑
#
# 地址怎么定（不用改代码）：
# 优先用环境变量 SERVER_ADDR（填域名或IP）；没填就自动查本机公网 IP；
# 自动查到的 IP 在 NAT 面板后可能不准，那种情况在 ports.conf 里加一行 SERVER_ADDR=面板给你的地址 即可
#
# 凭据首次随机生成，存 credentials.conf（600权限），重启不变、链接不变
# 二进制来自 sing-box 官方 SagerNet/sing-box，版本锁定 v1.14.8，下载后做 ELF 校验，压缩包删掉不占磁盘

set -e
cd "$(dirname "$0")"

SB_VERSION="1.14.8"
SNI_HY2="www.bing.com"
SNI_REALITY="www.apple.com"
CERT_FILE="cert.pem"
KEY_FILE="key.pem"
CRED_FILE="credentials.conf"
PORTS_FILE="ports.conf"
LINKS_FILE="links.txt"

export GOMEMLIMIT=96MiB
export GOGC=50
USERS_FILE="users.list"
USERS_COUNT="${USERS_COUNT:-5}"

# ---------------- 端口与地址 ----------------
[ -f "$PORTS_FILE" ] && . "./$PORTS_FILE" || true

if [ -n "${SERVER_PORT:-}" ] && [ -z "${HY2_PORT:-}" ]; then
MODE="面板模式（单主端口）"
HY2_PORT="$SERVER_PORT"
REALITY_PORT="${REALITY_PORT:-$HY2_PORT}"
# TUIC_PORT 保持为空或 ports.conf 里填的，不填就不开
else
MODE="普通VPS模式"
HY2_PORT="${HY2_PORT:-443}"
REALITY_PORT="${REALITY_PORT:-$HY2_PORT}"
TUIC_PORT="${TUIC_PORT:-8443}"
ANYTLS_PORT="${ANYTLS_PORT:-8444}"
VMESS_PORT="${VMESS_PORT:-8080}"
fi
TUIC_PORT="${TUIC_PORT:-}"
ANYTLS_PORT="${ANYTLS_PORT:-}"
[ "$ANYTLS_PORT" = "0" ] && ANYTLS_PORT=""
VMESS_PORT="${VMESS_PORT:-}"
[ "$VMESS_PORT" = "0" ] && VMESS_PORT=""
SERVER_ADDR="${SERVER_ADDR:-}"

# UDP 协议之间不能共用端口（TUIC vs Hysteria2）
if [ -n "$TUIC_PORT" ] && [ "$TUIC_PORT" = "$HY2_PORT" ]; then
echo "⚠️ TUIC 端口和 Hysteria2 相同（都是 UDP 会冲突），本次跳过 TUIC"
TUIC_PORT=""
fi

echo "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"
echo "sing-box 通用多链接部署"
echo "模式：$MODE"
echo "HY2-UDP:$HY2_PORT Reality-TCP:$REALITY_PORT TUIC-UDP:${TUIC_PORT:-未启用} AnyTLS-TCP:${ANYTLS_PORT:-未启用} VmessWS-TCP:${VMESS_PORT:-未启用}"
echo "📌 云厂商安全组需放行：$HY2_PORT(TCP+UDP)${TUIC_PORT:+ $TUIC_PORT(UDP)}${ANYTLS_PORT:+ $ANYTLS_PORT(TCP)}${VMESS_PORT:+ $VMESS_PORT(TCP)}"
echo "~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~~"

# ---------------- 架构与下载 ----------------
arch_name() {
local m
m=$(uname -m | tr '[:upper:]' '[:lower:]')
if [[ "$m" == *"arm64"* ]] || [[ "$m" == *"aarch64"* ]]; then
        echo "arm64"
    elif [[ "$m" == *"x86_64"* ]] || [[ "$m" == *"amd64"* ]]; then
        echo "amd64"
    else
        echo ""
    fi
}
ARCH=$(arch_name)
[ -z "$ARCH" ] && { echo "❌ 无法识别 CPU 架构: $(uname -m)"; exit 1;}

BIN="./sing-box"
download_binary() {
if [ -x "$BIN" ]; then echo "✅ sing-box 已存在，跳过下载"; return; fi
local tarball="sing-box-${SB_VERSION}-linux-${ARCH}.tar.gz"
local url="https://github.com/SagerNet/sing-box/releases/download/v${SB_VERSION}/${tarball}"
echo "⏳ 下载 sing-box v${SB_VERSION}: $url"
curl -L -f --retry 3 --connect-timeout 30 -o "$tarball" "$url"
tar --no-same-owner -xzf "$tarball"
mv "sing-box-${SB_VERSION}-linux-${ARCH}/sing-box" "$BIN"
rm -rf "sing-box-${SB_VERSION}-linux-${ARCH}" "$tarball"
if ! head -c 4 "$BIN" | grep -q $'\x7fELF'; then
echo "❌ 下载的文件不是 ELF 可执行文件，已删除"
rm -f "$BIN"; exit 1
fi
chmod +x "$BIN"
echo "✅ sing-box 下载完成"
}

# ---------------- 凭据（多用户） ----------------
gen_credentials() {
    # Reality 密钥是服务器级的，一台机器一份，所有用户共用
    if [ -f "$CRED_FILE" ]; then
        . "./$CRED_FILE"
        echo "✅ 复用已有 Reality 密钥"
    else
        echo "🔑 生成 Reality 密钥..."
        KEYS="$("$BIN" generate reality-keypair)"
        REALITY_PRIV="$(echo "$KEYS" | grep -i 'PrivateKey' | awk '{print $2}')"
        REALITY_PUB="$(echo "$KEYS" | grep -i 'PublicKey' | awk '{print $2}')"
        REALITY_SID="$(openssl rand -hex 8)"
        umask 077
        cat > "$CRED_FILE" <<EOF
REALITY_PRIV="$REALITY_PRIV"
REALITY_PUB="$REALITY_PUB"
REALITY_SID="$REALITY_SID"
EOF
        chmod 600 "$CRED_FILE" 2>/dev/null || true
    fi

    # 用户表：一行一个用户，格式 name uuid hy2pass tuicpass
    if [ -f "$USERS_FILE" ]; then
        echo "✅ 复用已有用户表（$(wc -l < "$USERS_FILE") 个用户，链接不变）"
        return
    fi
    case "$USERS_COUNT" in
        ''|*[!0-9]*) echo "❌ USERS_COUNT 必须是数字"; exit 1 ;;
    esac
    if [ "$USERS_COUNT" -lt 1 ] || [ "$USERS_COUNT" -gt 20 ]; then
        echo "❌ USERS_COUNT 要在 1-20 之间"; exit 1
    fi
    echo "🔑 生成 $USERS_COUNT 个用户（各自独立密码/UUID）..."
    umask 077
    : > "$USERS_FILE"
    i=1
    while [ "$i" -le "$USERS_COUNT" ]; do
        u_uuid="$("$BIN" generate uuid)"
        u_hy2="$(openssl rand -hex 16)"
        u_tuic="$(openssl rand -hex 16)"
        printf 'user%02d %s %s %s\n' "$i" "$u_uuid" "$u_hy2" "$u_tuic" >> "$USERS_FILE"
        i=$((i + 1))
    done
    chmod 600 "$USERS_FILE" 2>/dev/null || true
    echo "✅ 用户表已保存到 $USERS_FILE（删掉某一行并重启，就能单独作废那个用户的全部链接）"
}

# ---------------- 证书 ----------------
ensure_cert() {
if [ -f "$CERT_FILE" ] && [ -f "$KEY_FILE" ]; then echo "✅ 证书已存在"; return; fi
echo "🔑 生成自签证书..."
openssl req -x509 -nodes -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 \
-days 3650 -keyout "$KEY_FILE" -out "$CERT_FILE" -subj "/CN=${SNI_HY2}" >/dev/null 2>&1
chmod 600 "$KEY_FILE" 2>/dev/null || true
echo "✅ 证书生成完成"
}

# ---------------- 配置 ----------------
build_users_json() {
    # $1 = hy2|vless|tuic，从用户表拼出该协议的 users 数组内容
    local kind="$1"
    local out=""
    local name uuid hy2pass tuicpass frag
    while read -r name uuid hy2pass tuicpass; do
        case "$kind" in
            hy2)   frag="{ \"password\": \"${hy2pass}\" }" ;;
            vless) frag="{ \"uuid\": \"${uuid}\", \"flow\": \"xtls-rprx-vision\" }" ;;
            tuic)  frag="{ \"uuid\": \"${uuid}\", \"password\": \"${tuicpass}\" }" ;;
            anytls) frag="{ \"name\": \"${name}\", \"password\": \"${tuicpass}\" }" ;;
            vmess) frag="{ \"name\": \"${name}\", \"uuid\": \"${uuid}\", \"alterId\": 0 }" ;;
        esac
        if [ -z "$out" ]; then
            out="$frag"
        else
            out="${out}, ${frag}"
        fi
    done < "$USERS_FILE"
    echo "$out"
}

write_config() {
    local hy2_users vless_users tuic_users anytls_users vmess_users inbounds
    hy2_users="$(build_users_json hy2)"
    vless_users="$(build_users_json vless)"

    inbounds=$(cat <<EOF
    {
      "type": "hysteria2",
      "tag": "hy2-in",
      "listen": "::",
      "listen_port": ${HY2_PORT},
      "users": [${hy2_users}],
      "tls": {
        "enabled": true,
        "server_name": "${SNI_HY2}",
        "alpn": ["h3"],
        "certificate_path": "${CERT_FILE}",
        "key_path": "${KEY_FILE}"
      }
    },
    {
      "type": "vless",
      "tag": "vless-in",
      "listen": "::",
      "listen_port": ${REALITY_PORT},
      "users": [${vless_users}],
      "tls": {
        "enabled": true,
        "server_name": "${SNI_REALITY}",
        "reality": {
          "enabled": true,
          "handshake": { "server": "${SNI_REALITY}", "server_port": 443 },
          "private_key": "${REALITY_PRIV}",
          "short_id": ["${REALITY_SID}"]
        }
      }
    }
EOF
)

    if [ -n "$TUIC_PORT" ]; then
        tuic_users="$(build_users_json tuic)"
        inbounds="${inbounds},
    {
      \"type\": \"tuic\",
      \"tag\": \"tuic-in\",
      \"listen\": \"::\",
      \"listen_port\": ${TUIC_PORT},
      \"users\": [${tuic_users}],
      \"congestion_control\": \"bbr\",
      \"tls\": {
        \"enabled\": true,
        \"server_name\": \"${SNI_HY2}\",
        \"alpn\": [\"h3\"],
        \"certificate_path\": \"${CERT_FILE}\",
        \"key_path\": \"${KEY_FILE}\"
      }
    }"
    fi

    if [ -n "$ANYTLS_PORT" ]; then
        anytls_users="$(build_users_json anytls)"
        inbounds="${inbounds},
    {
      \"type\": \"anytls\",
      \"tag\": \"anytls-in\",
      \"listen\": \"::\",
      \"listen_port\": ${ANYTLS_PORT},
      \"users\": [${anytls_users}],
      \"tls\": {
        \"enabled\": true,
        \"server_name\": \"${SNI_HY2}\",
        \"certificate_path\": \"${CERT_FILE}\",
        \"key_path\": \"${KEY_FILE}\"
      }
    }"
    fi

    if [ -n "$VMESS_PORT" ]; then
        vmess_users="$(build_users_json vmess)"
        inbounds="${inbounds},
    {
      \"type\": \"vmess\",
      \"tag\": \"vmess-in\",
      \"listen\": \"::\",
      \"listen_port\": ${VMESS_PORT},
      \"users\": [${vmess_users}],
      \"transport\": { \"type\": \"ws\", \"path\": \"/vmess\" }
    }"
    fi

    cat > config.json <<EOF
{
  "log": { "level": "info", "timestamp": true },
  "inbounds": [
${inbounds}
  ],
  "outbounds": [{ "type": "direct", "tag": "direct" }]
}
EOF
    echo "✅ 配置已生成，正在校验..."
    "$BIN" check -c config.json
    echo "✅ 配置校验通过"
}

# ---------------- 地址与链接 ----------------
resolve_addr() {
if [ -n "$SERVER_ADDR" ]; then echo "$SERVER_ADDR"; return; fi
local ip
ip=$(curl -s --max-time 10 https://api.ipify.org || true)
echo "${ip:-YOUR_SERVER_IP_OR_DOMAIN}"
}

print_links() {
    local addr="$1"
    local name uuid hy2pass tuicpass count vmess_json
    : > "$LINKS_FILE"
    while read -r name uuid hy2pass tuicpass; do
        echo "hysteria2://${hy2pass}@${addr}:${HY2_PORT}?sni=${SNI_HY2}&alpn=h3&insecure=1#HY2-${name}" >> "$LINKS_FILE"
        echo "vless://${uuid}@${addr}:${REALITY_PORT}?encryption=none&security=reality&sni=${SNI_REALITY}&fp=chrome&pbk=${REALITY_PUB}&sid=${REALITY_SID}&type=tcp&flow=xtls-rprx-vision#Reality-${name}" >> "$LINKS_FILE"
        if [ -n "$VMESS_PORT" ]; then
            vmess_json="{\"v\":\"2\",\"ps\":\"VmessWS-${name}\",\"add\":\"${addr}\",\"port\":\"${VMESS_PORT}\",\"id\":\"${uuid}\",\"aid\":\"0\",\"scy\":\"auto\",\"net\":\"ws\",\"type\":\"none\",\"host\":\"\",\"path\":\"/vmess\",\"tls\":\"\",\"sni\":\"\",\"alpn\":\"\"}"
            echo "vmess://$(printf '%s' "$vmess_json" | base64 -w 0 2>/dev/null || printf '%s' "$vmess_json" | base64 | tr -d '\n')" >> "$LINKS_FILE"
        fi
        if [ -n "$ANYTLS_PORT" ]; then
            echo "anytls://${tuicpass}@${addr}:${ANYTLS_PORT}?sni=${SNI_HY2}&insecure=1#AnyTLS-${name}" >> "$LINKS_FILE"
        fi
        if [ -n "$TUIC_PORT" ]; then
            echo "tuic://${uuid}:${tuicpass}@${addr}:${TUIC_PORT}?congestion_control=bbr&alpn=h3&sni=${SNI_HY2}&allowInsecure=1#TUIC-${name}" >> "$LINKS_FILE"
        fi
    done < "$USERS_FILE"
    chmod 600 "$LINKS_FILE" 2>/dev/null || true
    base64 -w 0 "$LINKS_FILE" > sub.txt 2>/dev/null || base64 "$LINKS_FILE" | tr -d '\n' > sub.txt
    chmod 600 sub.txt 2>/dev/null || true
    count=$(wc -l < "$LINKS_FILE")
    echo ""
    echo "🎉 部署成功！一共 $count 条链接，全部复制 -> v2rayN -> 服务器 -> 从剪贴板导入批量URL："
    echo "================== 节点链接（等于钥匙，不要整份外传） =================="
    cat "$LINKS_FILE"
    echo "==================================================================="
    if [ "$addr" = "YOUR_SERVER_IP_OR_DOMAIN" ]; then
        echo "⚠️ 没自动查到公网地址，链接里的 YOUR_SERVER_IP_OR_DOMAIN 要换成你这台机器的IP或域名"
        echo "   或者在 $PORTS_FILE 里加一行 SERVER_ADDR=你的IP或域名 后重启"
    fi
    echo "📄 链接存在 $LINKS_FILE 里，base64 订阅在 sub.txt；给某人发链接，只发带他名字（userXX）的那几行就行"
}

install_service() {
    # INSTALL_SERVICE=1 时装 systemd 开机自启（需 root + systemd），装完由 systemd 拉起，本进程退出避免双跑
    [ "${INSTALL_SERVICE:-}" = "1" ] || return 1
    if [ "$(id -u)" != "0" ] || ! command -v systemctl >/dev/null 2>&1; then
        echo "⚠️ INSTALL_SERVICE 需要 root 且系统有 systemd，本次改为前台运行"
        return 1
    fi
    local dir; dir="$(pwd)"
    cat > /etc/systemd/system/singbox-manylinks.service <<EOF
[Unit]
Description=sing-box manylinks
After=network-online.target
Wants=network-online.target
[Service]
Type=simple
WorkingDirectory=${dir}
ExecStart=/bin/bash ${dir}/singbox-manylinks.sh
Restart=always
RestartSec=5
[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable singbox-manylinks >/dev/null 2>&1 || true
    systemctl restart singbox-manylinks
    echo "✅ 已装 systemd 服务 singbox-manylinks（开机自启），查看日志：journalctl -u singbox-manylinks -f"
    return 0
}

main() {
download_binary
gen_credentials
ensure_cert
write_config
ADDR=$(resolve_addr)
print_links "$ADDR"
if install_service; then exit 0; fi
echo "🚀 启动 sing-box..."
exec "$BIN" run -c config.json
}

main
