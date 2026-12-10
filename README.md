# singbox-manylinks

一台机器批量出 VPN 链接：链接数 = 协议数 × 用户数，每个用户独立 UUID/密码，
某条泄露了删掉 users.list 里那一行重启即可单独作废，不影响其他人。

## 协议（v3.1，五协议）
- VLESS + Reality（TCP，日常主用，借用 www.apple.com）
- Hysteria2（UDP，提速）
- TUIC v5（UDP，需第二个 UDP 端口）
- AnyTLS（TCP，真 VPS 默认开 8444；ANYTLS_PORT=0 可关）
- Vmess-WS（TCP 8080，VMESS_PORT=0 可关；无域名时明文握手，只作备用/套 CDN，日常主用 Reality）

默认 5 用户：真 VPS 5 协议 = 25 条；单端口面板机（检测到 SERVER_PORT）= Reality+HY2 共用端口号，2 协议 = 10 条。

## 用法
真 VPS 先在云厂商安全组放行 443(TCP+UDP)、8443(UDP)、8444(TCP)、8080(TCP)，然后：

    bash singbox-manylinks.sh                # 默认 5 用户，前台运行
    USERS_COUNT=10 bash singbox-manylinks.sh # 10 用户 = 50 条
    INSTALL_SERVICE=1 bash singbox-manylinks.sh  # 装 systemd 开机自启（需 root）

链接生成在 links.txt（整段复制进 v2rayN 批量导入），base64 订阅在 sub.txt。
不要从控制台画面抄 Reality 长链接（折行会断公钥），下载 links.txt 原文或扫二维码。

## 安全说明
- sing-box 二进制只从官方 SagerNet/sing-box 下载，版本锁定 1.14.8
- 不拉任何第三方脚本、不下载不可审计的预编译二进制、无统计上报
- 凭据首次在本机随机生成（credentials.conf / users.list，600 权限），重启复用、链接不变
- links.txt 等于钥匙，不要整份外传；给某人只发带他 userXX 的几行
- HY2/TUIC 走 UDP，长期大流量容易被封，日常主用 Reality
