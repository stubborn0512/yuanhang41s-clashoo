# yuanhang41s-clashoo

[![release](https://github.com/stubborn0512/yuanhang41s-clashoo/actions/workflows/release.yml/badge.svg)](https://github.com/stubborn0512/yuanhang41s-clashoo/actions/workflows/release.yml)
[![lint](https://github.com/stubborn0512/yuanhang41s-clashoo/actions/workflows/lint.yml/badge.svg)](https://github.com/stubborn0512/yuanhang41s-clashoo/actions/workflows/lint.yml)
[![license](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
![platform](https://img.shields.io/badge/OpenWrt-25.12.x%20%2F%20aarch64__generic-00b5e2)
![kernel](https://img.shields.io/badge/kernel-6.18.x-555)

一键在 **中兴远航 41S / 容悦 E5**（OpenWrt 25.12.x · aarch64_generic · 定制内核 6.18.x）上部署
**Mihomo 核心 + Clashoo LuCI 面板 + 订阅导入 + TProxy 全局代理 + 开机自启**。

不装任何 kmod，不动内核，不改 4G / Wi-Fi / 接口配置。

```
sh install.sh --sub 'https://你的机场/Clash订阅'
```

---

## 为什么需要这个脚本

### 1. 直接 `apk add clashoo` 会装进 ABI 不匹配的内核模块

`clashoo` 声明 14 个依赖，其中 5 个是内核模块：

```
kmod-tun  kmod-nft-tproxy  kmod-nft-socket  kmod-inet-diag  kmod-dummy
```

官方源里这 5 个**只有 6.12.94 版**，而它们依赖的 `kernel` 包版本正好等于定制固件里已安装的
`kernel-6.12.94~…`。结果：apk **毫无报错地装成功**，然后往 `/lib/modules/6.12.94/` 放一批
在 6.18.x 上永远加载不了的 `.ko`。

而这些功能其实全都内建：

| kmod | 实际 |
|---|---|
| kmod-tun | `CONFIG_TUN=y`，`/dev/net/tun` 存在 |
| kmod-nft-tproxy | `CONFIG_NFT_TPROXY=y` |
| kmod-nft-socket | `CONFIG_NFT_SOCKET=y` |
| kmod-inet-diag | `CONFIG_INET_DIAG=y` |
| kmod-dummy | `CONFIG_DUMMY=m`，但本机 `/lib/modules/$(uname -r)/dummy.ko` 就在 |

Clashoo 运行时代码里 `grep -rn 'modprobe\|kmod-'` 是 **0 处** —— 它只调 `nft`。

> 所以本脚本只铺文件、不装 kmod。

### 2. 机场按 UA 返回不同格式

同一订阅链接：

| UA | 返回 |
|---|---|
| 浏览器 / curl / mihomo | **Surge 格式**（`[General]` / `loglevel =`），Mihomo 不认 |
| `clash.meta` | **Clash YAML**（`proxies:`），可用 |

脚本固定 `sub_ua=clash.meta`，并对拿到的内容做格式检查，格式不对就明确报错。

### 3. 仪表盘默认后端写的是 127.0.0.1

metacubexd 默认连 `http://127.0.0.1:9090`，在浏览器里那指**你自己的电脑**，必然连不上。
脚本会把 `config.js` 的 `defaultBackendURL` 写成 `http://<LAN IP>:9090`，打开即连。

---

## 安装

### 方式 A：下载发布包（推荐）

```sh
wget -O /tmp/clashoo.tar.gz \
  https://github.com/stubborn0512/yuanhang41s-clashoo/releases/latest/download/yuanhang41s-clashoo.tar.gz
tar -xzf /tmp/clashoo.tar.gz -C /root
cd /root/yuanhang41s-clashoo
sh install.sh --check          # 体检，不写任何文件
sh install.sh --sub 'https://你的机场/订阅链接'
```

### 方式 B：直接 clone

```sh
git clone https://github.com/stubborn0512/yuanhang41s-clashoo.git /root/yuanhang41s-clashoo
cd /root/yuanhang41s-clashoo && sh install.sh
```

### 方式 C：离线包（机场 feed 被墙 / 作者源抖动时）

发布页另有一个 `yuanhang41s-clashoo-1.0.1-offline.tar.gz`（约 22 MB），里面自带三个
Clashoo 安装包，安装时**完全不访问 `down.dllkids.xyz`**：

```sh
wget -O /tmp/off.tgz \
  https://github.com/stubborn0512/yuanhang41s-clashoo/releases/latest/download/yuanhang41s-clashoo-1.0.1-offline.tar.gz
tar -xzf /tmp/off.tgz -C /root
cd /root/yuanhang41s-clashoo-1.0.1-offline
sh install.sh --check --offline packages        # 按内置 sha256 核对本地包
sh install.sh --offline packages --sub 'https://你的机场/订阅链接'
```

**离线包覆盖到哪一步，说清楚：**

| 环节 | 离线包能否解决 |
|---|---|
| 作者 feed（`down.dllkids.xyz`）→ 3 个 Clashoo 包 | ✅ 已内置，不再访问 |
| 公钥指纹 / 索引验签 | ✅ 跳过（不需要网络），改为**按内置 sha256 锚点**核对三个包 |
| 官方源 → 4 个用户态依赖（`yq` `unzip` `coreutils-nohup` `coreutils-timeout`，约 5 MB） | ❌ **仍需 apk 源可达** |
| 订阅下载 | ❌ 需要能连到你的机场 |

也就是说：**它解决的是"作者源不稳"**，不是"整机完全无网"。若连官方源也不可达，先在有网时执行
`apk add yq unzip coreutils-nohup coreutils-timeout`，再把 `packages/` 拷过去，用
`--offline` 跑即可（依赖检查会自动跳过已装的）。

离线包里的 `packages/SHA256SUMS` 是 CI 在打包时现算的，可以自己复核：

```sh
cd packages && sha256sum -c SHA256SUMS
```

## 信息屏 App（可选，推荐）

装完之后，还能在那块小屏上多一个 **「代理」** 页：看运行状态、切节点、换模式、测速、开关，
不用掏手机进 LuCI。它是独立的小插件（5 KB），从「信息屏应用」上传安装：

```sh
wget -O /tmp/clashoo-app.tar.gz \
  https://github.com/stubborn0512/yuanhang41s-clashoo/releases/latest/download/clashoo-infoscreen-1.0.3.tar.gz
/usr/libexec/e5-infoscreen/plugin install /tmp/clashoo-app.tar.gz
/etc/init.d/e5-infoscreen restart
```

或直接在 `http://<设备IP>/cgi-bin/luci/admin/services/e5-infoscreen` 里上传那个 tar.gz。

截图见 [`infoscreen-app/README.md`](infoscreen-app/README.md)。按键：上下换节点、左右换模式、
OK 开关、通话键测速。

> `plugin install` 打印的 `installed <名字>` 可能是别的应用 —— 固件里 `do_link()` 的变量复用 bug，
> 不是装错了。用 `plugin list | grep clashoo` 确认。

## 提速 / 「哪个快用哪个」

装完默认就按下面这套跑（对应的脚本在 [`tools/clashoo-curate.sh`](tools/clashoo-curate.sh)）：

| 项 | 值 | 为什么 |
|---|---|---|
| `unified-delay` / `tcp-concurrent` | 开 | 机场模板自带：握手并发、延迟口径统一 |
| `ipv6` | 关（`enable_ipv6=0`） | 本机 nft 只代理 IPv4，开 IPv6 客户端拿到 AAAA 会干等 |
| `store-selected` | 开 | 手动挑的节点写进 cache，重启/刷新订阅后不跳回默认 |
| `sniffer` | 开 | 按域名分流更准，少走冤枉路 |
| `BBR + fq` | 开 | 4G 链路上比默认 cubic 稳，抖动小 |
| 「自动选择」候选 | 只留各区「三网优化」 | 机场模板的自动选择里混着广告占位和 12 倍率专线，url-test 会挑中它们 |
| 测速间隔 / 容差 | 300 s / 100 ms | 只有明显更快才换，避免频繁换 IP |

`install.sh` 导订阅时会自动整理一次；机场更新订阅后想再来一遍：

```sh
sh tools/clashoo-curate.sh          # 自动备份到 /root/sub-*.yaml.bak 再改
/etc/init.d/clashoo restart
```

**「哪个快用哪个」和规则不冲突**：`rules` 只决定一条流量交给哪个**策略组**（如 `MATCH,CloudFox`），
组里用哪个**节点**是另一层。把 `CloudFox` 指向 `自动选择`（url-test）就是「候选里挑当前最快的」，
在面板/小屏点具体节点则是临时固定 —— 两层互不干扰，随时可切回。

## 订阅更新后自愈（自建组不会丢）

重新导入订阅会生成**新文件**（如 `my-sub-20261206.yaml`），Clashoo 把 `use_config` 指到它；自建组写在订阅文件里，会被冲掉。

`install.sh` 会装一个自愈脚本，cron 每分钟检查（幂等：文件没变就立刻退出，不会无故重启）：

```sh
sh /root/clashoo-groups-sync.sh     # 立刻同步一次
cat /etc/clashoo/groups.conf        # 改：删哪些节点 / 自动选择白名单 / 自建组
```

它做的事：删垃圾节点 → 各组成员对齐 → 「自动选择」按白名单收窄 → 按 `groups.conf` 重建自建组（`GROUP=名字|正则`）→ `mihomo -t` 校验 → 重启 → **恢复你原来选的那个**（不在了才回「自动选择」）。

`groups.conf` 示例见 [`tools/groups.conf.example`](tools/groups.conf.example)。

## 参数

| 参数 | 说明 |
|---|---|
| `--sub <url>` | 装完直接导入订阅 |
| `--name <名字>` | 订阅名（默认 `sub1`） |
| `--check` | 只体检：环境、公钥指纹、索引验签、包大小，**不写任何文件** |
| `--offline <目录>` | 全离线：用目录里已下载的 3 个 `.apk`（按内置 sha256 核对） |
| `--no-dashboard` | 不装 metacubexd |
| `--force` | 已装也重装程序文件（订阅与配置保留） |

## 安装脚本做的 8 件事

1. **体检** —— root、OpenWrt、`apk`/`curl`/`nft`/`fw4`/`uci`、`/dev/net/tun`、根分区 ≥200 MB、架构；发现 `/lib/modules/6.12.94` 会告警。
2. **验签** —— 下载 feed 公钥，比对内置指纹 `ea9dd08b…a8948`，不一致立即停；再用它 `apk verify` 校验包索引签名（隔离 keys 目录，**不改系统 `/etc/apk/keys`**）。
3. **核对包** —— 从已验签索引读出版本与 `file-size`，下载后核对字节数完全一致；已知版本再比一次内置 sha256。
4. **依赖** —— 只装 `yq` `unzip` `coreutils-nohup` `coreutils-timeout`（纯用户态）。
5. **铺文件** —— `apk extract` 仅用于解包读取（该 applet 对任何包都报 UNTRUSTED，属已知行为），`cp -a` 到位，不起 apk 事务。
6. **初始化** —— 跑 migrate 脚本、写默认值（`tun_mode=0`、`tcp_mode=redirect`、`udp_mode=tproxy`、`enhanced_mode=fake-ip`、`bypass_china=1`、`dnsforwader=1`、`sub_ua=clash.meta`、`auto_subscription_update=1`），刷新 rpcd/LuCI 缓存。
7. **仪表盘** —— 经 `ghfast.top` / `gh-proxy.com` 镜像装 metacubexd，改写 `config.js` 后端地址。
8. **订阅 + 启动** —— `clash.meta` UA 抓订阅、校验 YAML、登记自动更新、`enable=1`、开机自启、等 `running:true`。

## 装好之后

| 入口 | 地址 |
|---|---|
| LuCI 面板 | `http://<设备IP>/cgi-bin/luci/admin/services/clashoo` |
| 仪表盘 | `http://<设备IP>:9090/ui`（密钥留空） |

端口：`mixed 7890` · `http 8080` · `socks 1080` · `redir 7891` · `tproxy 7982` · `dns 1053`

```sh
ubus call luci.clashoo status            # 状态
/etc/init.d/clashoo restart              # 重启
/etc/init.d/clashoo stop                 # 关闭（自动还原 dnsmasq 上游）
tail -f /var/log/clashoo/core.log        # 核心日志
```

## 验证（不依赖面板）

```sh
ubus call luci.clashoo status | grep -E '"running"|health'
nft list table inet fw4 | grep -cE 'clashoo|tproxy'      # 应为 8 左右
nslookup www.baidu.com 127.0.0.1 | tail -3                # 真实 IP
nslookup www.google.com 127.0.0.1 | tail -3               # 198.18.x.x（fake-ip）
curl -s https://ipinfo.io/ip                              # LAN 内电脑上跑，应是节点出口
```

## 卸载

```sh
sh uninstall.sh            # 删程序，保留 /etc/clashoo（订阅/缓存）
sh uninstall.sh --purge    # 连订阅和缓存一起删
```

因为**从未装过 kmod**，卸载不需要回滚内核。

## 注意事项

1. **不要 `apk upgrade`** —— `kernel` 包元数据是 6.12.94、真实内核 6.18.x，全量升级风险高。
2. **不要点面板「系统」页的安装/更新按钮** —— 会走 apk 拉 6.12.94 的 kmod。该页把 `clashoo`
   显示成"未安装"是正常的：本方案是文件级安装，没有 apk 登记。
3. **升级**：重跑 `sh install.sh --force`，订阅与配置保留。
4. **停服务必须用** `/etc/init.d/clashoo stop`（会还原 dnsmasq 上游），别 `kill -9` 核心。
5. **版本锚点会过期**：作者更新 feed 后脚本会因 sha256 锚点不符而停下（故意设计）。更新
   `install.sh` 顶部的 `PIN_*` 三个变量即可。

## 实测记录

在远航 41S（`OpenWrt 25.12.5 r33051` / `6.18.54-yuanhang41s-bringup1` / `aarch64_generic`）上：

| 项目 | 结果 |
|---|---|
| 核心 | Mihomo `v1.19.34` `linux arm64` |
| 健康检查 | `pass` → `dns:ok;explicit:ok;transparent:ok` |
| nft | fw4 内 8 条（国内直连 + TCP redirect + UDP tproxy） |
| 节点 | 91 个，延迟测试正常（美国B2 195 ms） |
| 分流 | Google 302 / YouTube 200 / ChatGPT 200；百度 200 直连 |
| 全设备 | LAN 内 Windows PC 出口 IP 变为节点 IP |
| 重启自启 | 实测通过 |
| 内核 | `/lib/modules/` 仅 `6.18.54-…`，零 kmod |

## 目录结构

```
install.sh                    一键安装
uninstall.sh                  一键卸载
VERSION                       版本号
.github/workflows/release.yml 打 tag 自动构建并发布 tar.gz
.github/workflows/lint.yml    提交时 shellcheck
```

## 免责声明 / License

- 本仓库**不含**任何订阅、节点、机场凭证或第三方二进制。Clashoo 与 Mihomo 在安装时从作者
  feed 实时下载，并经"公钥指纹 + 索引签名 + 文件大小/sha256"核对。
- Clashoo（[kenzok8/openwrt-clashoo](https://github.com/kenzok8/openwrt-clashoo)）与
  Mihomo（[MetaCubeX/mihomo](https://github.com/MetaCubeX/mihomo)）均为 GPL-3.0，版权归原作者。
  本仓库只包含编排脚本。
- 请只使用你有权使用的订阅；分享他人订阅通常违反机场条款。
- 本仓库脚本以 MIT 发布，按"现状"提供，刷机/改网络有风险，自担。
