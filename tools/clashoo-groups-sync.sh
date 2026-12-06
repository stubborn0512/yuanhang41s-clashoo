#!/bin/sh
# 订阅更新后，把「自建组 + 自动选择白名单」装回去（幂等，可挂 cron 自愈）
#
#   sh /root/clashoo-groups-sync.sh                # 跟随 Clashoo 当前在用的订阅文件
#   sh /root/clashoo-groups-sync.sh --quiet        # cron 用：没变化时完全静默
#   sh /root/clashoo-groups-sync.sh --file x.yaml  # 只处理指定文件，不重启（测试用）
#
# 配置：/etc/clashoo/groups.conf（JUNK= / AUTO= / GROUP=名字|正则）
# 流程：删垃圾节点 -> 组成员对齐 -> 自动选择白名单 -> 重建自建组 -> 核心校验 -> 重启 -> 恢复选择
set -eu

# 防止 cron 与手动同时跑（两个核心抢重启）
[ -f /var/lock/clashoo-sync.lock ] || : > /var/lock/clashoo-sync.lock
exec 9>/var/lock/clashoo-sync.lock
flock -n 9 || exit 0

QUIET=0
FILE_SET=0
SUB=""
while [ "$#" -gt 0 ]; do
	case "$1" in
		--quiet) QUIET=1 ;;
		--file)  SUB="$2"; FILE_SET=1; shift ;;
		*) echo "未知参数 $1" >&2; exit 2 ;;
	esac
	shift
done
say() { [ "$QUIET" = 1 ] || echo "$@"; }

G=http://127.0.0.1:9090
STATE=/etc/clashoo/.groups-sync.hash
CONF=/etc/clashoo/groups.conf
LIVE=0

if [ "$FILE_SET" = 0 ]; then
	LIVE=1
	SUB=$(uci -q get clashoo.config.use_config 2>/dev/null || true)
	if [ -z "$SUB" ] || [ ! -f "$SUB" ]; then
		SUB=$(ls -t /usr/share/clashoo/config/sub/*.yaml 2>/dev/null | head -1)
	fi
fi
[ -n "$SUB" ] && [ -f "$SUB" ] || { echo "找不到订阅文件" >&2; exit 1; }
command -v yq >/dev/null 2>&1 || { echo "需要 yq" >&2; exit 1; }
[ -f /root/clashoo-sync.py ] || { echo "缺 /root/clashoo-sync.py" >&2; exit 1; }

BEFORE=$(md5sum "$SUB" | awk '{print $1}')

# 上次已同步过、文件也没变 -> 立刻退出（cron 每分钟跑也几乎不耗资源）
if [ "$LIVE" = 1 ] && [ -f "$STATE" ] && [ "$(cat "$STATE" 2>/dev/null)" = "$BEFORE" ]; then
	exit 0
fi

SEL=""
[ "$LIVE" = 1 ] && SEL=$(curl -s -m 5 "$G/proxies/CloudFox" 2>/dev/null | sed -n 's/.*"now":"\([^"]*\)".*/\1/p' || true)

cp -f "$SUB" "$SUB.syncbak"
yq -o=json '.' "$SUB" > /tmp/sub-in.json || { echo "YAML 解析失败" >&2; exit 1; }
python3 /root/clashoo-sync.py /tmp/sub-in.json /tmp/sub-out.json "$CONF"

# 语义没变化就不动文件、不重启（只比字节会把排版差异当成变化）
SAME=$(python3 - <<'PY'
import json
a=json.load(open('/tmp/sub-in.json'))
b=json.load(open('/tmp/sub-out.json'))
print("1" if a==b else "0")
PY
)
if [ "$SAME" = "1" ]; then
	rm -f "$SUB.syncbak"
	[ "$LIVE" = 1 ] && printf '%s\n' "$BEFORE" > "$STATE" 2>/dev/null || true
	say "[=] 没有变化"
	[ "$LIVE" = 1 ] && say "CloudFox = $(curl -s -m 5 "$G/proxies/CloudFox" | sed -n 's/.*"now":"\([^"]*\)".*/\1/p')"
	exit 0
fi

yq -p=json -o=yaml '.' /tmp/sub-out.json > /tmp/sub-new.yaml
cp -f /tmp/sub-new.yaml "$SUB"

# 核心校验，不通过就回滚
if ! OUT=$(/usr/libexec/clashoo/mihomo-stable -t -d /etc/clashoo -f "$SUB" 2>&1); then
	cp -f "$SUB.syncbak" "$SUB"
	echo "[x] 核心校验失败，已回滚：" >&2
	echo "$OUT" | tail -3 >&2
	exit 1
fi

if [ "$LIVE" = 0 ]; then
	rm -f "$SUB.syncbak"
	say "[+] 已写入 $SUB（校验通过，未重启）"
	exit 0
fi

say "[*] 重启生效（重启前选的：${SEL:-无}）"
rm -f "$SUB.syncbak"
/etc/init.d/clashoo restart >/dev/null 2>&1 || true
i=0; while [ $i -lt 45 ]; do
	sleep 2
	case "$(ubus call luci.clashoo status 2>/dev/null)" in *'"running": true'*) break;; esac
	i=$((i+1))
done
sleep 4

# 恢复原来的选择（还在就恢复，丢了回自动选择）
curl -s -m 10 "$G/proxies" > /tmp/px.json
if [ -n "$SEL" ]; then
	ok=$(python3 - "$SEL" <<'PY'
import json, sys
try:
    d = json.load(open('/tmp/px.json'))
except Exception:
    sys.exit(1)
name = sys.argv[1] if len(sys.argv) > 1 else ''
all_ = ((d.get('proxies', {}).get('CloudFox', {}) or {}).get('all') or [])
print("1" if name in all_ else "0")
PY
)
	if [ "${ok:-0}" = "1" ]; then
		printf '{"name":"%s"}' "$SEL" > /tmp/pk.json
		curl -s -m 10 -X PUT -H 'Content-Type: application/json' --data-binary @/tmp/pk.json "$G/proxies/CloudFox" >/dev/null
		grep -v '^CloudFox#' /usr/share/clashbackup/history > /tmp/h.json 2>/dev/null || true
		printf 'CloudFox#*#%s\n' "$SEL" >> /tmp/h.json
		mv -f /tmp/h.json /usr/share/clashbackup/history
		say "[+] 已恢复选择：$SEL"
	else
		printf '{"name":"自动选择"}' > /tmp/pk.json
		curl -s -m 10 -X PUT -H 'Content-Type: application/json' --data-binary @/tmp/pk.json "$G/proxies/CloudFox" >/dev/null
		say "[!] 原来的「$SEL」不在了，回到自动选择"
	fi
fi
rm -f /tmp/pk.json /tmp/px.json

printf '%s\n' "$(md5sum "$SUB" | awk '{print $1}')" > "$STATE" 2>/dev/null || true
say "[+] 完成：CloudFox = $(curl -s -m 5 "$G/proxies/CloudFox" | sed -n 's/.*"now":"\([^"]*\)".*/\1/p')"
