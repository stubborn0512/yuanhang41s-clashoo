#!/bin/sh
# 整理 Clashoo 订阅配置（机场更新订阅后可重跑一遍）
#   1) 删掉广告占位节点和 12 倍率专线（贵且不一定是快）
#   2) 每个策略组的成员同步剔除，避免引用不存在的节点导致核心起不来
#   3) 「自动选择」只留各地区「三网优化」节点，300s 测一次、100ms 容差
#   4) 保留 CloudFox 里的「自动选择 / 故障转移」两个子组入口
# 用法： sh /root/clashoo-curate.sh [配置文件路径]
set -eu

SUB=${1:-/usr/share/clashoo/config/sub/sub1.yaml}
[ -f "$SUB" ] || { echo "找不到 $SUB" >&2; exit 1; }
command -v yq >/dev/null 2>&1 || { echo "需要 yq" >&2; exit 1; }

BAK="/root/sub-$(date +%Y%m%d-%H%M%S).yaml.bak"
cp -f "$SUB" "$BAK"
echo "[*] 备份：$BAK"

echo "[*] 1/4 删除广告占位 + 12 倍率专线"
yq -i '.proxies |= map(select((.name | test("若无法使用|请更新|中转节点卡顿|顶级专线")) | not))' "$SUB"

echo "[*] 2/4 同步清理各组成员（保留子组/内置目标）"
yq -i '(.proxies | map(.name)) as $n |
  ."proxy-groups" |= map(.proxies = ((.proxies // []) | map(
    select(. as $x |
      ($n | contains([$x])) or (["DIRECT","REJECT","PASS","自动选择","故障转移","直连"] | contains([$x]))
    ))))' "$SUB"

echo "[*] 3/4 修空组 + 自动选择只留三网优化"
yq -i '."proxy-groups" |= map(if .name == "直连" and ((.proxies // []) | length == 0) then .proxies = ["DIRECT"] else . end)' "$SUB"
yq -i '."proxy-groups" |= map(if .name == "自动选择" then
    (.proxies |= map(select(test("三网优化"))) | .interval = 300 | .tolerance = 100 | .lazy = true)
  else . end)' "$SUB"

echo "[*] 4/4 CloudFox 首选项放回「自动选择 / 故障转移」"
yq -i '."proxy-groups" |= map(if .name == "CloudFox" then
    .proxies = (["自动选择","故障转移"] + ([.proxies[] | select(. != "自动选择" and . != "故障转移")]))
  else . end)' "$SUB"

echo "[*] 结果："
yq -r '."proxy-groups"[] | "  \(.name)\t\(.type)\t成员 \(.proxies | length)"' "$SUB"
echo "  节点总数 $(yq '.proxies | length' "$SUB")"
yq -r '."proxy-groups"[] | select(.name == "自动选择") | .proxies[] | "    · " + .' "$SUB"
echo "[+] 完成。让改动生效：/etc/init.d/clashoo restart"
