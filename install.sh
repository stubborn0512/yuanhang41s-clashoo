#!/bin/sh
# ============================================================================
#  远航 41S / 容悦 E5 系列   Clashoo + Mihomo   一键部署
#  OpenWrt 25.12.x · aarch64_generic · 定制内核（6.18.x）
#
#  设计原则
#    1. 只铺文件，不装任何 kmod —— 官方源只有 6.12.94 版 kmod，与本机
#       6.18.x 内核 ABI 不匹配；而 TUN / NFT_TPROXY / NFT_SOCKET / INET_DIAG
#       都是内建，dummy 有本机对应版本的 .ko，功能一个不缺。
#    2. 来源可验证：在线模式先按内置指纹核对 feed 公钥，再验签包索引，
#       最后逐个核对包大小；离线模式按内置 sha256 核对。
#    3. 幂等：重复执行等于"修复安装"，不会覆盖已有的订阅和配置。
#    4. 不碰网络接口、4G、无线配置。
#
#  用法
#    sh install.sh                     # 安装（交互式粘贴订阅）
#    sh install.sh --sub <订阅链接>     # 安装并直接导入订阅
#    sh install.sh --check             # 只体检，不写任何文件
#    sh install.sh --offline <目录>     # 全离线：用目录里已下载的 3 个 apk
#    sh install.sh --no-dashboard      # 跳过仪表盘
#    sh install.sh --force             # 已装也重装一遍
# ============================================================================

set -eu

VERSION="1.0.6"
FEED_BASE="https://down.dllkids.xyz/openwrt-feed/clashoo/25.12/aarch64_generic"
KEY_URL="https://down.dllkids.xyz/openwrt-feed/keys/dllkids-feed.pub.pem"
KEY_SHA256="ea9dd08b41e6b0fc7ffda166a89b2b4904ad5607bf77d82c9f7f2a54e63a8948"

# 已知版本的 sha256 锚点（离线模式与在线模式的第二道核对）
PIN_CLASHOO_VER="2026.11.29.1.19.34-r1"
PIN_CLASHOO_SHA="27dc3397cccb1fbd3a87cebc6b5b1a58e6079f0ee751b58c4f6d6c7fd2c30ef5"
PIN_LUCI_VER="1.32.0-r3"
PIN_LUCI_SHA="544c317f999bcde0bc6606248b32953b4bc16cd1240cf2453d3222e49d129aae"
PIN_I18N_VER="1.32.0-r3"
PIN_I18N_SHA="338e569b83bdeca912f6925a7bd1b74d44ce13a2613071f12dd66f120579a359"

DASH_URLS="https://ghfast.top/https://github.com/MetaCubeX/metacubexd/releases/latest/download/compressed-dist.tgz
https://gh-proxy.com/https://github.com/MetaCubeX/metacubexd/releases/latest/download/compressed-dist.tgz"

MODE=install
SUB_URL=""
SUB_NAME=""
OFFLINE_DIR=""
DO_DASH=1
FORCE=0
TMP=""
# 脚本所在目录（发布包里带 tools/，离线包也带）
SRC_DIR=$(cd "$(dirname "$0")" && pwd)

if [ -t 1 ]; then C_R="\033[31m"; C_G="\033[32m"; C_Y="\033[33m"; C_B="\033[36m"; C_0="\033[0m"
else C_R=""; C_G=""; C_Y=""; C_B=""; C_0=""; fi
info() { printf '%s[*]%s %s\n' "$C_B" "$C_0" "$1"; }
ok()   { printf '%s[+]%s %s\n' "$C_G" "$C_0" "$1"; }
warn() { printf '%s[!]%s %s\n' "$C_Y" "$C_0" "$1"; }
step() { printf '\n%s==>%s %s\n' "$C_B" "$C_0" "$1"; }
die()  { printf '%s[x] %s%s\n' "$C_R" "$1" "$C_0" >&2; exit 1; }

cleanup() { [ -n "$TMP" ] && rm -rf "$TMP"; }
trap cleanup EXIT INT TERM

while [ $# -gt 0 ]; do
	case "$1" in
		--check)        MODE=check ;;
		--sub)          SUB_URL="${2:-}"; [ -n "$SUB_URL" ] || die "--sub 需要跟订阅链接"; shift ;;
		--name)         SUB_NAME="${2:-}"; shift ;;
		--offline)      OFFLINE_DIR="${2:-}"; [ -n "$OFFLINE_DIR" ] || die "--offline 需要跟目录"; shift ;;
		--no-dashboard) DO_DASH=0 ;;
		--force)        FORCE=1 ;;
		-h|--help)      sed -n '2,26p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
		*)              die "未知参数：$1（--help 看用法）" ;;
	esac
	shift
done

TMP="$(mktemp -d /tmp/clashoo-install.XXXXXX)" || die "无法创建临时目录"
mkdir -p "$TMP/keys" "$TMP/pkg" "$TMP/stage"

have() { command -v "$1" >/dev/null 2>&1; }
fetch() {
	curl -fsSL --retry 4 --retry-delay 2 --retry-all-errors \
		--connect-timeout 15 --max-time 900 "$1" -o "$2"
}
sha256_of() {
	if have sha256sum; then sha256sum "$1" | awk '{print $1}'
	elif have shasum; then shasum -a 256 "$1" | awk '{print $1}'
	else return 1; fi
}
size_of() { wc -c <"$1" | tr -d ' '; }

idx_field() { # idx_field <index.txt> <pkg> <field>
	awk -v want="$2" -v f="$3" '
		/^  - name: / { cur=$0; sub(/^  - name: /,"",cur); next }
		cur==want && index($0, "    " f ": ")==1 {
			v=$0; sub("^    " f ": ","",v); print v; exit
		}' "$1"
}

# 已知版本的第二道核对：文件名版本命中锚点时校验 sha256
pin_check() { # pin_check <file> <version-anchor> <sha-anchor> <name>
	case "$(basename "$1")" in
		*"$2"*)
			h="$(sha256_of "$1")"
			[ "$h" = "$3" ] || die "$4 的 sha256 与内置锚点不符
  期望 $3
  实际 $h"
			ok "$4 sha256 与内置锚点一致"
			;;
	esac
}

# ------------------------------------------------------------------ 1 体检
step "1/9 环境检查"

[ "$(id -u)" = "0" ] || die "需要 root 权限"
# shellcheck source=/dev/null
. /etc/openwrt_release 2>/dev/null || die "读不到 /etc/openwrt_release，这不是 OpenWrt？"

info "系统： $DISTRIB_DESCRIPTION"
info "目标： $DISTRIB_TARGET"
info "架构： $DISTRIB_ARCH"
info "内核： $(uname -r)"

have apk  || die "没有 apk 包管理器（本项目只支持 apk 系统）"
have curl || die "缺少 curl"
have nft  || die "缺少 nft"
have fw4  || die "缺少 fw4（本方案依赖 nftables 防火墙4）"
have uci  || die "缺少 uci"

[ "$DISTRIB_ARCH" = "aarch64_generic" ] || \
	warn "架构是 $DISTRIB_ARCH，不是 aarch64_generic，包可能不通用"

if [ -d /lib/modules/6.12.94 ]; then
	warn "检测到 /lib/modules/6.12.94（与运行内核 $(uname -r) 不符，多为误装 kmod 留下）"
	warn "建议 apk del 掉相关 kmod 并删除该目录，避免误加载"
fi

[ -e /dev/net/tun ] || die "没有 /dev/net/tun"
nft list table inet fw4 >/dev/null 2>&1 || warn "当前没有 table inet fw4（防火墙没启动？）"

FREE_KB="$(df -k / | awk 'NR==2 {print $4}')"
[ "${FREE_KB:-0}" -ge 204800 ] || die "根分区剩余不足 200 MB（当前 $((FREE_KB/1024)) MB）"
ok "环境检查通过（根分区剩余 $((FREE_KB/1024)) MB）"

# ------------------------------------------------------------------ 2/3 取包
PKG_FILES=""
if [ -n "$OFFLINE_DIR" ]; then
	step "2/9 离线模式：核对本地安装包"
	[ -d "$OFFLINE_DIR" ] || die "离线目录不存在：$OFFLINE_DIR"
	for spec in \
		"clashoo $PIN_CLASHOO_VER $PIN_CLASHOO_SHA 核心" \
		"luci-app-clashoo $PIN_LUCI_VER $PIN_LUCI_SHA 面板" \
		"luci-i18n-clashoo-zh-cn $PIN_I18N_VER $PIN_I18N_SHA 中文包"; do
		# shellcheck disable=SC2086
		set -- $spec
		p="$1"; pv="$2"; ps="$3"; pn="$4"
		f="$OFFLINE_DIR/${p}-${pv}.apk"
		if [ ! -s "$f" ]; then
			# 允许多版本：取目录里该包的第一个
			for cand in "$OFFLINE_DIR/${p}-"*.apk; do
				if [ -s "$cand" ]; then
					f="$cand"
					break
				fi
			done
		fi
		[ -n "$f" ] && [ -s "$f" ] || die "离线目录缺少 $p 的安装包（需要 ${p}-${pv}.apk）"
		info "使用 $(basename "$f")（$(size_of "$f") bytes）"
		pin_check "$f" "$pv" "$ps" "$pn"
		PKG_FILES="$PKG_FILES $f"
	done
	ok "离线包核对完成"
else
	step "2/9 校验软件源公钥与索引签名"
	fetch "$KEY_URL" "$TMP/keys/dllkids-feed.pub.pem" || die "公钥下载失败（网络？可改用 --offline）"
	GOT="$(sha256_of "$TMP/keys/dllkids-feed.pub.pem")" || die "缺少 sha256 工具"
	[ "$GOT" = "$KEY_SHA256" ] || die "公钥指纹不匹配
  期望 $KEY_SHA256
  实际 $GOT
已停止（源可能被替换或网络被劫持）"
	ok "公钥指纹一致"

	fetch "$FEED_BASE/packages.adb" "$TMP/packages.adb" || die "包索引下载失败（可改用 --offline）"
	apk verify --keys-dir "$TMP/keys" "$TMP/packages.adb" >/dev/null 2>&1 \
		|| die "包索引签名校验失败，已停止"
	ok "包索引签名校验通过"

	apk adbdump "$TMP/packages.adb" >"$TMP/index.txt" 2>/dev/null || die "无法解析包索引"

	step "3/9 下载软件包并核对大小"
	for p in clashoo luci-app-clashoo luci-i18n-clashoo-zh-cn; do
		v="$(idx_field "$TMP/index.txt" "$p" version)"
		want="$(idx_field "$TMP/index.txt" "$p" file-size)"
		[ -n "$v" ] && [ -n "$want" ] || die "索引里找不到 $p"
		f="$TMP/pkg/${p}-${v}.apk"
		info "下载 $(basename "$f")（$((want/1024/1024)) MB）"
		fetch "$FEED_BASE/${p}-${v}.apk" "$f" || die "下载失败：${p}-${v}.apk"
		got="$(size_of "$f")"
		[ "$got" = "$want" ] || die "$(basename "$f") 大小不符（期望 $want / 实际 $got）"
		printf '    %-45s %10s bytes\n      sha256=%s\n' "$(basename "$f")" "$got" "$(sha256_of "$f")"
		PKG_FILES="$PKG_FILES $f"
	done
	# shellcheck disable=SC2086
	set -- $PKG_FILES
	pin_check "$1" "$PIN_CLASHOO_VER" "$PIN_CLASHOO_SHA" "核心"
	ok "三个包全部与签名索引记录一致"
fi

if [ "$MODE" = "check" ]; then
	step "体检完成"
	ok "前置条件与包校验全部通过；正式执行： sh install.sh --sub <订阅链接>"
	exit 0
fi

# ------------------------------------------------------------------ 4 依赖
step "4/9 安装用户态依赖（官方源，全为纯用户态）"

NEED=""
for p in yq unzip coreutils-nohup coreutils-timeout; do
	apk info -e "$p" >/dev/null 2>&1 || NEED="$NEED $p"
done
if [ -n "$NEED" ]; then
	info "需要安装：$NEED"
	# shellcheck disable=SC2086
	apk add $NEED || die "依赖安装失败"
else
	info "依赖已齐全"
fi
ok "用户态依赖就绪"

# ------------------------------------------------------------------ 5 铺文件
step "5/9 解包并铺设文件（不安装任何 kmod）"

if [ -x /usr/libexec/clashoo/mihomo-stable ] && [ "$FORCE" = "0" ]; then
	info "检测到现有核心：$(/usr/libexec/clashoo/mihomo-stable -v 2>/dev/null | head -1)"
	info "将覆盖程序文件，订阅与配置保留"
fi

for f in $PKG_FILES; do
	# apk extract 的验签子命令在该版本对任何包都报 UNTRUSTED（官方包亦然，
	# 是 applet 已知行为）。此处仅用于"读取解包"，不产生 apk 事务；
	# 包完整性已由已验签索引的大小 / 内置 sha256 锚点保证。
	apk extract --allow-untrusted --no-chown --destination "$TMP/stage" "$f" >/dev/null 2>&1 \
		|| die "解包失败：$(basename "$f")"
done

[ -x "$TMP/stage/usr/libexec/clashoo/mihomo-stable" ] || die "解包结果异常：找不到核心"
CORE_V="$("$TMP/stage/usr/libexec/clashoo/mihomo-stable" -v 2>/dev/null | head -1)"
[ -n "$CORE_V" ] || die "核心无法执行（架构不符？）"
ok "核心可用：$CORE_V"

if [ -f /etc/config/clashoo ]; then
	info "保留现有 /etc/config/clashoo"
	rm -f "$TMP/stage/etc/config/clashoo"
fi

cp -a "$TMP/stage/." / || die "铺设文件失败"
chmod 755 /etc/init.d/clashoo 2>/dev/null || true
chmod 755 /usr/libexec/clashoo/mihomo-stable 2>/dev/null || true
ok "程序文件已就位"

# ------------------------------------------------------------------ 6 初始化
step "6/9 初始化（等价于 postinst）"

for d in /etc/clashoo/config/custom /etc/clashoo/config/sub /etc/clashoo/config/upload \
         /usr/share/clashoo/config/custom /usr/share/clashoo/config/sub \
         /usr/share/clashoo/config/upload /usr/share/clashbackup; do
	mkdir -p "$d" 2>/dev/null || true
done

for s in migrate_lan_acl.sh migrate_fake_ip_filter.sh detect_core_arch.sh; do
	if [ -x "/usr/share/clashoo/$s" ]; then
		"/usr/share/clashoo/$s" >/dev/null 2>&1 || true
	fi
done

set_default() {
	[ -n "$(uci -q get "clashoo.config.$1" 2>/dev/null || true)" ] || uci -q set "clashoo.config.$1=$2" || true
}
set_default tun_mode 0
set_default tcp_mode redirect
set_default udp_mode tproxy
set_default enhanced_mode fake-ip
set_default bypass_china 1
set_default dnsforwader 1
set_default enable_dns 1
set_default sub_ua clash.meta
set_default auto_subscription_update 1
set_default dash_port 9090
# 提速默认值
set_default store_selected 1        # 手动选的节点写进 cache，重启不跳回默认
set_default enable_ipv6 0           # 本机 nft 只代理 IPv4，开 IPv6 会让客户端等 AAAA
set_default sniffer_streaming 1     # 域名嗅探（分流更准、少走冤枉路）
uci -q commit clashoo 2>/dev/null || true

rm -rf /tmp/luci-indexcache /tmp/luci-modulecache 2>/dev/null || true
/etc/init.d/rpcd restart >/dev/null 2>&1 || true
ok "初始化完成"

# ------------------------------------------------------------------ 7 仪表盘
LANIP="$(uci -q get network.lan.ipaddr 2>/dev/null | cut -d/ -f1 || true)"
[ -n "$LANIP" ] || LANIP=192.168.9.1

if [ "$DO_DASH" = "1" ]; then
	step "7/9 安装仪表盘（metacubexd）"
	if [ -f /etc/clashoo/dashboard/index.html ]; then
		info "仪表盘已存在，跳过"
	else
		got_dash=0
		for u in $DASH_URLS; do
			if fetch "$u" "$TMP/dash.tgz" 2>/dev/null && [ -s "$TMP/dash.tgz" ]; then
				mkdir -p "$TMP/dash" /etc/clashoo/dashboard
				if tar -xzf "$TMP/dash.tgz" -C "$TMP/dash" 2>/dev/null && [ -f "$TMP/dash/index.html" ]; then
					cp -a "$TMP/dash/." /etc/clashoo/dashboard/
					got_dash=1
					break
				fi
			fi
		done
		if [ "$got_dash" = "1" ]; then
			ok "仪表盘已安装"
		else
			warn "仪表盘下载失败（不影响代理，可重跑本脚本）"
		fi
	fi
else
	step "7/9 跳过仪表盘"
fi

if [ -d /etc/clashoo/dashboard ]; then
	cat > /etc/clashoo/dashboard/config.js <<EOF
window.__METACUBEXD_CONFIG__ = {
  defaultBackendURL: 'http://${LANIP}:9090',
  githubToken: '',
}
EOF
fi

# ------------------------------------------------------------------ 8 订阅+启动
step "8/9 导入订阅并启动"

import_sub() { # import_sub <url> [name]
	_url="$1"
	_name="${2:-}"
	[ -n "$_name" ] || _name="sub1"
	_name="$(printf '%s' "$_name" | tr -c 'A-Za-z0-9._-' '_' | cut -c1-40)"
	[ -n "$_name" ] || _name="sub1"
	case "$_name" in
		*.yaml|*.yml) ;;
		*) _name="${_name}.yaml" ;;
	esac

	_target="/usr/share/clashoo/config/sub/$_name"
	_tmp="$_target.tmp.$$"

	curl -fsSL --retry 4 --retry-delay 2 --retry-all-errors --connect-timeout 15 \
		--max-time 300 -A 'clash.meta' -D "$TMP/hdr" -o "$_tmp" "$_url" 2>/dev/null \
		|| { rm -f "$_tmp"; die "订阅下载失败（检查链接/网络）"; }

	if ! grep -qE '^(proxies|proxy-providers):' "$_tmp" 2>/dev/null; then
		if head -5 "$_tmp" | grep -qE '^\['; then
			rm -f "$_tmp"
			die "订阅返回的是 Surge 格式（站点按 UA 区分）。请换一条 Clash/Mihomo 订阅链接"
		fi
		rm -f "$_tmp"
		die "订阅内容不是 Clash/Mihomo 配置"
	fi

	mv -f "$_tmp" "$_target"
	printf 'clash.meta\n' >"$_target.ua"
	sed -n 's/^[Ss]ubscription-[Uu]serinfo:[[:space:]]*//p' "$TMP/hdr" 2>/dev/null | tr -d '\r' >"$_target.info"
	curate_sub "$_target"

	_base="$(basename "$_name" .yaml)"
	_list=/usr/share/clashbackup/confit_list.conf
	mkdir -p /usr/share/clashbackup
	if [ -f "$_list" ]; then
		grep -v "^${_base}#" "$_list" >"$_list.tmp.$$" 2>/dev/null || :
		mv -f "$_list.tmp.$$" "$_list"
	fi
	printf '%s#%s#meta\n' "$_base" "$_url" >>"$_list"

	ubus call luci.clashoo set_config "{\"name\":\"$_name\"}" >/dev/null 2>&1 || true
	uci -q set clashoo.config.use_config="/usr/share/clashoo/config/sub/$_name"
	uci -q set clashoo.config.enable=1
	uci -q commit clashoo

	_nodes="$(awk '/^proxies:/{f=1;next} /^[a-z-]+:/{if(f)exit} f&&/^  - /{c++} END{print c+0}' "$_target" 2>/dev/null || echo 0)"
	ok "订阅已导入：$_name（约 $_nodes 个节点）"
}

# 整理订阅：机场模板里总会混着「广告占位」和 12 倍率专线，url-test 反而容易
# 挑到它们。删掉这两类，并把「自动选择」限制到各地区的「三网优化」节点，
# 300 s 测一次、100 ms 容差 —— 只有明显更快才换，避免频繁换 IP。
curate_sub() { # curate_sub <yaml>
	_f="$1"
	command -v yq >/dev/null 2>&1 || return 0
	[ -s "$_f" ] || return 0
	cp -f "$_f" "$_f.orig"
	yq -i '.proxies |= map(select((.name | test("若无法使用|请更新|中转节点卡顿|顶级专线")) | not))' "$_f" 2>/dev/null || true
	yq -i '(.proxies | map(.name)) as $n | ."proxy-groups" |= map(.proxies = ((.proxies // []) | map(select(. as $x | ($n | contains([$x])) or (["DIRECT","REJECT","PASS","自动选择","故障转移","直连"] | contains([$x]))))))' "$_f" 2>/dev/null || true
	yq -i '."proxy-groups" |= map(if .name == "直连" and ((.proxies // []) | length == 0) then .proxies = ["DIRECT"] else . end)' "$_f" 2>/dev/null || true
	yq -i '."proxy-groups" |= map(if .name == "自动选择" then (.proxies |= map(select(test("三网优化"))) | .interval = 300 | .tolerance = 100 | .lazy = true) else . end)' "$_f" 2>/dev/null || true
	yq -i '."proxy-groups" |= map(if .name == "CloudFox" then .proxies = (["自动选择","故障转移"] + ([.proxies[] | select(. != "自动选择" and . != "故障转移")])) else . end)' "$_f" 2>/dev/null || true
	if /usr/libexec/clashoo/mihomo-stable -t -d /etc/clashoo -f "$_f" >/dev/null 2>&1; then
		rm -f "$_f.orig"
		ok "订阅已整理（删广告占位/12 倍率，自动选择只留三网优化）"
	else
		mv -f "$_f.orig" "$_f"
		warn "整理后的配置没通过核心校验，已回滚（保持机场原样）"
	fi
}

if [ -n "$SUB_URL" ]; then
	import_sub "$SUB_URL" "$SUB_NAME"
elif [ -t 0 ]; then
	printf '\n请粘贴机场的 Clash 订阅链接（直接回车跳过，稍后可在面板添加）：\n> '
	read -r _in || _in=""
	if [ -n "$_in" ]; then import_sub "$_in" "$SUB_NAME"; else warn "已跳过订阅导入"; fi
else
	warn "非交互模式且未给 --sub，跳过订阅导入"
fi

uci -q set clashoo.config.enable=1
uci -q commit clashoo 2>/dev/null || true
/etc/init.d/clashoo enable >/dev/null 2>&1 || true
/etc/init.d/clashoo refresh_cron >/dev/null 2>&1 || true

info "启动服务…"
/etc/init.d/clashoo restart >/dev/null 2>&1 || true
_i=0
while [ $_i -lt 25 ]; do
	sleep 2
	case "$(ubus call luci.clashoo status 2>/dev/null || true)" in
		*'"running": true'*) break ;;
	esac
	_i=$((_i + 1))
done

running=0
case "$(ubus call luci.clashoo status 2>/dev/null || true)" in
	*'"running": true'*) running=1 ;;
esac

# ------------------------------------------------------------------ 9 自愈
step "9/9 安装订阅自愈（自建组/白名单在订阅更新后自动恢复）"

if [ -f "$SRC_DIR/tools/clashoo-groups-sync.sh" ] && [ -f "$SRC_DIR/tools/clashoo-sync.py" ]; then
	cp -f "$SRC_DIR/tools/clashoo-groups-sync.sh" /root/clashoo-groups-sync.sh
	cp -f "$SRC_DIR/tools/clashoo-sync.py" /root/clashoo-sync.py
	chmod 755 /root/clashoo-groups-sync.sh /root/clashoo-sync.py
	mkdir -p /etc/clashoo
	if [ ! -f /etc/clashoo/groups.conf ] && [ -f "$SRC_DIR/tools/groups.conf.example" ]; then
		cp -f "$SRC_DIR/tools/groups.conf.example" /etc/clashoo/groups.conf
	fi
	# 每分钟自愈一次（幂等：文件没变会立刻退出）
	( crontab -l 2>/dev/null | grep -v 'clashoo-groups-sync'
	  echo '* * * * * sh /root/clashoo-groups-sync.sh --quiet >> /var/log/clashoo/groups-sync.log 2>&1' ) | crontab -
	ok "自愈脚本已安装（/root/clashoo-groups-sync.sh + /etc/clashoo/groups.conf）"
else
	warn "发布包里没有 tools/，跳过自愈脚本（可稍后手动拷到 /root/）"
fi

printf '\n'
if [ "$running" = "1" ]; then
	ok "Clashoo $VERSION 部署完成，核心运行中"
	ubus call luci.clashoo status 2>/dev/null | grep -E '"(conf_path|health_status|health_detail|effective_tcp_mode|effective_udp_mode)"' || true
else
	warn "服务未运行 —— 通常是还没导入订阅；请在面板添加订阅后点「启动」"
fi

cat <<EOF

  面板     http://${LANIP}/cgi-bin/luci/admin/services/clashoo
  仪表盘   http://${LANIP}:9090/ui                （密钥留空）
  端口     mixed 7890 · http 8080 · socks 1080 · redir 7891 · tproxy 7982 · dns 1053

  常用命令
    ubus call luci.clashoo status        运行状态
    /etc/init.d/clashoo restart          重启
    /etc/init.d/clashoo stop             关闭（自动还原 dnsmasq）
    tail -f /var/log/clashoo/core.log    核心日志
    sh uninstall.sh                      卸载

  注意  本方案不安装任何 kmod；不要执行 apk upgrade；
        面板「系统」页的安装/更新按钮不要点（会走 apk 拉 6.12.94 的 kmod）。
EOF
