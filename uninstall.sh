#!/bin/sh
# ============================================================================
#  Clashoo + Mihomo 卸载脚本
#
#  用法
#    sh uninstall.sh               # 卸载程序，保留 /etc/clashoo（订阅、缓存）
#    sh uninstall.sh --purge       # 连 /etc/clashoo 一起删（订阅也删）
#    sh uninstall.sh --keep-config # 连 /etc/config/clashoo 也保留
# ============================================================================

set -eu

PURGE=0
KEEP_CFG=0
for a in "$@"; do
	case "$a" in
		--purge)       PURGE=1 ;;
		--keep-config) KEEP_CFG=1 ;;
		-h|--help)     sed -n '2,12p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*)             echo "未知参数：$a" >&2; exit 1 ;;
	esac
done

[ "$(id -u)" = "0" ] || { echo "需要 root" >&2; exit 1; }

say() { printf '%s\n' "$1"; }

say "==> 停止服务"
/etc/init.d/clashoo stop >/dev/null 2>&1 || true
/etc/init.d/clashoo disable >/dev/null 2>&1 || true
sleep 2

say "==> 还原 dnsmasq 上游"
srv="$(uci -q get dhcp.@dnsmasq[0].server 2>/dev/null || true)"
case "$srv" in
	*127.0.0.1#1053*)
		uci -q set dhcp.@dnsmasq[0].server='119.29.29.29 223.5.5.5'
		uci -q set dhcp.@dnsmasq[0].noresolv='0'
		uci -q commit dhcp
		/etc/init.d/dnsmasq restart >/dev/null 2>&1 || true
		say "    已改回 119.29.29.29 223.5.5.5"
		;;
	*)  say "    dnsmasq 未指向 Clashoo，跳过" ;;
esac

say "==> 删除程序文件"
rm -rf  /usr/share/clashoo \
        /usr/libexec/clashoo \
        /usr/share/rpcd/ucode/luci.clashoo \
        /www/luci-static/resources/view/clashoo \
        /www/luci-static/resources/tools/clashoo.js \
        /www/luci-static/clashoo
rm -f   /etc/init.d/clashoo \
        /usr/bin/mihomo /usr/bin/clash-meta \
        /usr/share/rpcd/acl.d/luci-app-clashoo.json \
        /usr/share/luci/menu.d/luci-app-clashoo.json \
        /usr/lib/lua/luci/i18n/clashoo.*.lmo \
        /lib/apk/packages/clashoo.list /lib/apk/packages/clashoo.conffiles* \
        /lib/apk/packages/luci-app-clashoo.list \
        /lib/apk/packages/luci-i18n-clashoo-zh-cn.list

if [ "$KEEP_CFG" = "0" ]; then
	rm -f /etc/config/clashoo
	say "    已删除 /etc/config/clashoo"
fi

if [ "$PURGE" = "1" ]; then
	rm -rf /etc/clashoo
	say "    已删除 /etc/clashoo（订阅与缓存）"
else
	say "    保留 /etc/clashoo（订阅与缓存）；要一起删用 --purge"
fi

say "==> 刷新 LuCI / rpcd"
rm -rf /tmp/luci-indexcache /tmp/luci-modulecache 2>/dev/null || true
/etc/init.d/rpcd restart >/dev/null 2>&1 || true
/etc/init.d/uhttpd restart >/dev/null 2>&1 || true

say ""
say "[+] 卸载完成。以下纯用户态依赖保留（不影响系统，可自行 apk del）："
for p in yq unzip coreutils-nohup coreutils-timeout; do
	apk info -e "$p" >/dev/null 2>&1 && say "    $p"
done
say ""
say "注意：本方案从未安装任何 kmod，因此无需回滚内核。"
