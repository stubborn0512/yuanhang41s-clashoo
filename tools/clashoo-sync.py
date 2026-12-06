#!/usr/bin/python3
"""整理 Clash/Nikki 订阅（JSON 形态），可重复执行。

用法：clashoo-sync.py <in.json> <out.json> [groups.conf]

groups.conf（可选，缺省只做“删垃圾节点 + 自动选择白名单”）：
    JUNK=若无法使用|请更新|中转节点卡顿|顶级专线      # 要删掉的节点名正则
    AUTO=三网优化                                    # 「自动选择」保留哪些节点
    GROUP=极速|台湾B2|台湾B3|香港B2|香港B3            # 自建组：名字|正则（可多行）

做的事：
  1) 删掉 JUNK 匹配的节点（机场模板里的广告占位、高倍率专线）
  2) 每个策略组的成员只保留仍存在的节点 + 内置目标
  3) 「自动选择」只留 AUTO 匹配的节点，300s 测一次、100ms 容差
  4) 按 GROUP 重建自建组（url-test；没有匹配就删掉同名组）
  5) CloudFox 成员顺序：自动选择 / 故障转移 / 自建组 打头
"""
import json
import re
import sys

DEFAULT_JUNK = r"若无法使用|请更新|中转节点卡顿|顶级专线"
DEFAULT_AUTO = r"三网优化"
SPECIAL = {"DIRECT", "REJECT", "PASS", "自动选择", "故障转移", "直连"}
URL = "http://www.gstatic.com/generate_204"


def read_conf(path):
    junk, auto, groups = DEFAULT_JUNK, DEFAULT_AUTO, []
    if not path:
        return junk, auto, groups
    try:
        with open(path, encoding="utf-8") as f:
            for raw in f:
                line = raw.strip()
                if not line or line.startswith("#") or "=" not in line:
                    continue
                key, val = line.split("=", 1)
                key, val = key.strip().upper(), val.strip()
                if not val:
                    continue
                if key == "JUNK":
                    junk = val
                elif key == "AUTO":
                    auto = val
                elif key == "GROUP" and "|" in val:
                    name, pat = val.split("|", 1)
                    if name.strip() and pat.strip():
                        groups.append((name.strip(), pat.strip()))
    except OSError:
        pass
    return junk, auto, groups


def main():
    if len(sys.argv) < 3:
        print(__doc__, file=sys.stderr)
        return 2
    src, dst = sys.argv[1], sys.argv[2]
    conf = sys.argv[3] if len(sys.argv) > 3 else ""
    junk_re, auto_re, group_specs = read_conf(conf)

    with open(src, encoding="utf-8") as f:
        doc = json.load(f)

    junk = re.compile(junk_re)
    proxies = [p for p in doc.get("proxies") or [] if not junk.search(p.get("name", ""))]
    order = [p["name"] for p in proxies]
    names = set(order)
    special = set(SPECIAL) | {g[0] for g in group_specs}

    # 组去重（同名保留最后一个）
    groups, index = [], {}
    for g in doc.get("proxy-groups") or []:
        n = g.get("name")
        if n in index:
            groups[index[n]] = g
        else:
            index[n] = len(groups)
            groups.append(g)

    for g in groups:
        g["proxies"] = [n for n in (g.get("proxies") or []) if n in names or n in special]

    for g in groups:
        if g["name"] == "直连" and not g["proxies"]:
            g["proxies"] = ["DIRECT"]

    auto_nodes = [n for n in order if re.search(auto_re, n)]
    for g in groups:
        if g["name"] == "自动选择":
            g["proxies"] = auto_nodes
            g["interval"] = 300
            g["tolerance"] = 100
            g["lazy"] = True

    built = {}
    for name, pat in group_specs:
        sel = [n for n in order if re.search(pat, n)]
        groups = [g for g in groups if g["name"] != name]
        if sel:
            groups.append({
                "name": name, "type": "url-test", "proxies": sel,
                "url": URL, "interval": 300, "tolerance": 100, "lazy": True,
            })
        built[name] = len(sel)

    head = ["自动选择", "故障转移"] + [g[0] for g in group_specs]
    for g in groups:
        if g["name"] == "CloudFox":
            rest = [n for n in (g.get("proxies") or []) if n not in head]
            g["proxies"] = [h for h in head if h in index or h in {x[0] for x in group_specs}] + rest

    doc["proxies"] = proxies
    doc["proxy-groups"] = groups
    with open(dst, "w", encoding="utf-8") as f:
        json.dump(doc, f, ensure_ascii=False)

    extra = " ".join(f"{k}={v}" for k, v in built.items())
    print(f"[py] 节点 {len(proxies)} | 自动选择 {len(auto_nodes)} | {extra} | 组 {len(groups)}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
