#!/usr/bin/env bash
# ResiFive 面板证书续期脚本(M15 备注)
# acme.sh standalone 模式:临时占 80 端口完成 HTTP-01 验证,不常驻。
# 必须显式加 --server letsencrypt:acme.sh 默认 CA 已变成 ZeroSSL,
# 不加会签成 ZeroSSL 的证书。
# 由 panel/install-panel.sh 装到 /usr/local/bin/resifive-cert-renew.sh,
# 每天 03:30 由 cron 跑;卸载时由 uninstall.sh(H14)按同一路径删掉。
#
# 用法: PANEL_DOMAIN=panel.example.com bash cert-renew.sh
#       (cron 里已带 PANEL_DOMAIN,直接跑也行)
# 只有证书 30 天内到期才重签,没到时间直接退出,不会每天重签
# (Let's Encrypt 有签发频率限制)。
# 续期成功后 reload nginx + sing-box(重载失败则重启 sing-box),
# 让新证书立即生效。
set -euo pipefail

DOMAIN="${PANEL_DOMAIN:-${1:-}}"
if [ -z "$DOMAIN" ]; then
    echo "须指定域名: PANEL_DOMAIN=你的域名 bash cert-renew.sh" >&2
    exit 1
fi
# 域名格式校验(与 install-panel.sh 同款,防 cron/环境变量注入)
if ! printf '%s' "$DOMAIN" | grep -Eq '^[A-Za-z0-9.-]+$'; then
    echo "域名不合法: $DOMAIN" >&2
    exit 1
fi
# B-F5③:域名总长 ≤253(RFC 1035),再长证书也签不下来,早拒早停
if [ "${#DOMAIN}" -gt 253 ]; then
    echo "域名过长(>${#DOMAIN} 字符,上限 253): $DOMAIN" >&2
    exit 1
fi
case "$DOMAIN" in
    *.*) ;;
    *) echo "域名须含点: $DOMAIN" >&2; exit 1 ;;
esac

CERT_DIR="/var/lib/aimilivpn-acme/${DOMAIN}_ecc"
CERT_FILE="${CERT_DIR}/fullchain.cer"
KEY_FILE="${CERT_DIR}/${DOMAIN}.key"
ACME_SH="${HOME}/.acme.sh/acme.sh"
if [ ! -x "$ACME_SH" ]; then
    echo "找不到 acme.sh: $ACME_SH" >&2
    exit 1
fi

# 30 天内到期才续;证书还久直接退出(避免无谓重签)。
if [ -f "$CERT_FILE" ] && openssl x509 -in "$CERT_FILE" -checkend 2592000 -noout 2>/dev/null; then
    echo "证书还有效 30 天以上,无需续期: $CERT_FILE"
    exit 0
fi

# H2:防火墙默认 DROP 时,续期期间临时放行 80/tcp(HTTP-01 验证用),
# 续完立刻收回;trap 保证任何一步失败也会收回。INPUT 不是 DROP 时
# 不碰规则(没防火墙的机器不需要这条)。
HTTP_OPENED=0
HTTP_RULE_MODE=""  # comment | plain:记录本次 80 放行用的删除方式
# N-B3:80 放行规则带注释,删除时按注释精确匹配,只删自己插的那条,
# 绝不用无注释的 -D(会删第一条匹配规则,可能误删用户自有规则)。
CERT_RULE_COMMENT="resifive-cert-renew-80"
open_http_for_renewal() {
    if iptables -S INPUT 2>/dev/null | grep -q "^-P INPUT DROP"; then
        if iptables -I INPUT -p tcp --dport 80 -m comment \
                --comment "$CERT_RULE_COMMENT" -j ACCEPT 2>/dev/null; then
            HTTP_OPENED=1
            HTTP_RULE_MODE=comment
        elif iptables -I INPUT -p tcp --dport 80 -j ACCEPT 2>/dev/null; then
            # comment 模块不可用时的退路:无注释插入(总在链首),
            # 删除时只删链首那一条,且先核对链首内容确实是自己插的。
            HTTP_OPENED=1
            HTTP_RULE_MODE=plain
        fi
        # 两次插入都失败(HTTP_OPENED 仍为 0)时不报错:续期验证会
        # 因 80 不通而失败,trap 会收回 nginx,失败是响亮的,不会
        # 静默放行或误删规则。
    fi
}
close_http_after_renewal() {
    if [ "$HTTP_OPENED" = 1 ]; then
        if [ "$HTTP_RULE_MODE" = comment ]; then
            iptables -D INPUT -p tcp --dport 80 -m comment \
                --comment "$CERT_RULE_COMMENT" -j ACCEPT 2>/dev/null || true
        else
            # plain 退路:无注释规则插在链首(-I 默认位置 1),删前先
            # 核对链首第一条 -A 规则确实是自己插的那条才删;
            # 对不上就留着并告警(宁可多留一条放行,不删用户规则)。
            _top="$(iptables -S INPUT 2>/dev/null | grep '^-A INPUT' | head -n 1)"
            case "$_top" in
                "-A INPUT -p tcp -m tcp --dport 80 -j ACCEPT")
                    iptables -D INPUT 1 2>/dev/null || true ;;
                *) echo "警告: 链首规则不是续期插入的 80 放行,未删,请手工检查 iptables -S INPUT" >&2 ;;
            esac
        fi
        HTTP_OPENED=0
        HTTP_RULE_MODE=""
    fi
}

# standalone 要占 80 端口,nginx 正占着 80,先停 nginx,续完再起;
# trap 保证任何一步失败 nginx 都会被起回来(否则面板一直断),
# 且 H2 的临时 80 放行也会被收回。
NGINX_WAS_RUNNING=0
if systemctl is-active --quiet nginx 2>/dev/null; then
    NGINX_WAS_RUNNING=1
fi
restore_nginx() {
    close_http_after_renewal
    if [ "$NGINX_WAS_RUNNING" = 1 ]; then
        systemctl start nginx 2>/dev/null || true
    fi
}
trap restore_nginx EXIT
if [ "$NGINX_WAS_RUNNING" = 1 ]; then
    systemctl stop nginx
fi
open_http_for_renewal

# --issue --force:只在上面 checkend 判定快到期时才走到这里。
# --keylength ec-256 生成 _ecc 目录,与现有证书路径一致。
"$ACME_SH" --issue --standalone -d "$DOMAIN" --server letsencrypt --keylength ec-256 --force
"$ACME_SH" --install-cert -d "$DOMAIN" --ecc \
    --fullchain-file "$CERT_FILE" \
    --key-file "$KEY_FILE"

trap - EXIT
close_http_after_renewal
# B-F5④:trap 撤掉后这一步再失败就没人兜底了。以前是裸 `systemctl start
# nginx`(set -e 下失败直接退出、无提示),面板悄悄断着,用户只能猜。
# 现在失败要报错 + 留可恢复状态:证书文件本身已在 CERT_FILE(可恢复
# 的状态),打印出恢复命令再退出,不静默断面板、不继续往下 reload。
if [ "$NGINX_WAS_RUNNING" = 1 ]; then
    if ! systemctl start nginx; then
        echo "严重: 证书已续好,但 nginx 启动失败,面板仍断着!" >&2
        echo "先不要动 sing-box,请先手工检查:" >&2
        echo "  systemctl status nginx; tail -50 /var/log/nginx/error.log" >&2
        echo "恢复: nginx 正常启动后跑下面两句使新证书生效:" >&2
        echo "  systemctl reload nginx && systemctl reload sing-box" >&2
        echo "新证书在: $CERT_FILE" >&2
        exit 1
    fi
fi
# N-B4:reload 失败要报错退出非 0,不要静默吞掉——否则面板继续用旧证书,
# 用户还以为续期已生效。注意 trap 已撤掉(上面 trap - EXIT),这里退出
# 不会再触发 restore_nginx(nginx 已正常启动,无需回滚),只报错。
# nginx 本来就没跑时不用 reload(无旧证书在用)。
if [ "$NGINX_WAS_RUNNING" = 1 ]; then
    if ! systemctl reload nginx; then
        echo "严重: 证书已续期但 nginx reload 失败,新证书尚未生效!" >&2
        echo "请手工执行: systemctl reload nginx" >&2
        echo "新证书在: $CERT_FILE" >&2
        exit 1
    fi
fi
# sing-box 的 TLS 入站引用这份证书,须重载才生效;reload 不支持则重启。
if systemctl reload sing-box 2>/dev/null; then
    echo "sing-box 已重载"
else
    systemctl restart sing-box
    echo "sing-box reload 不支持,已重启"
fi
echo "证书续期完成: $CERT_FILE"
