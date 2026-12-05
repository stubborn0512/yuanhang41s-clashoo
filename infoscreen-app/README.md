# 信息屏 App：代理（clashoo）

设备那块小屏上的控制面板 —— 它不是 LuCI，也不是替代 Clashoo，而是给「信息屏应用」框架写的一个插件，
装好后屏幕上多一个 **「代理」** 页，用来**看状态、切节点、换模式、测速、开关**。

Clashoo 本体仍要用 `install.sh` 装（插件有 20 MB 上限，塞不进 57 MB 的核心）。

## 安装

两种方式，效果一样：

**A. 网页上传（推荐）**

1. 下载 release 里的 `clashoo-infoscreen-1.0.0.tar.gz`
2. 打开 `http://<设备IP>/cgi-bin/luci/admin/services/e5-infoscreen`
3. 「上传安装」选那个 tar.gz → 装完屏幕上的「应用」里就有「代理」了

**B. 命令行**

```sh
/usr/libexec/e5-infoscreen/plugin install /tmp/clashoo-infoscreen-1.0.0.tar.gz
/etc/init.d/e5-infoscreen restart
/usr/libexec/e5-infoscreen/plugin list | grep clashoo
```

> 注意：装完 `plugin install` 打印的 `installed <名字> <版本>` **可能是别的应用**。这是固件里
> `do_link()` 用同名变量 `id` 遍历所有插件导致的显示 bug（本仓库的包没问题）。用
> `plugin list | grep clashoo` 确认即可。

## 屏幕上能做什么

| 区域 | 内容 |
|---|---|
| 头部卡片 | 运行中/已停止（绿/红点）、健康检查状态、当前模式 |
| 节点卡片 | 当前节点名、延迟、节点总数、所属策略组 |
| 按钮 | 启动/停止、测速、规则/全局/直连、上一个/下一个节点 |

**按键**（不用触摸也能全操作）：

| 键 | 作用 |
|---|---|
| 上 / 下 | 上一个 / 下一个节点（立即生效） |
| 左 / 右 | 切换模式（规则 → 全局 → 直连） |
| OK | 启动 / 停止 |
| 通话键 | 测当前节点延迟 |

## 它是怎么实现的

- `manifest.json` —— 声明 `id: clashoo`、`api_version: 2`、`order: 42`、页面入口
- `index.html` —— 页面本身，用框架的 `/sdk/e5.js`：`e5.api('/status')` 打后端、`e5.onKey()` 接按键、`e5.t({zh,en})` 双语
- `backend.uc` —— 后端（**以 root 运行**），把 Clashoo 的状态和 mihomo 的 RESTful API 包成 5 个路由：

| 路由 | 作用 |
|---|---|
| `GET /status` | 服务状态（`ubus call luci.clashoo status`）+ 模式、策略组、当前节点、节点列表、该节点最近延迟（`GET /proxies`） |
| `POST /toggle` | `{"on":true\|false}` → `/etc/init.d/clashoo start\|stop`（停止会自动还原 dnsmasq） |
| `POST /mode` | `{"mode":"rule"\|"global"\|"direct"}` → `PATCH /configs` |
| `POST /node` | `{"name":"..."}` → `PUT /proxies/<组>` |
| `POST /delay` | 测当前节点 → `GET /proxies/<节点>/delay` |

策略组是后端自动选的（第一个非 `GLOBAL`、非隐藏的 `Selector`），所以换机场、改组名都不用改代码。
非 ASCII 节点名按 UTF-8 逐字节百分号编码后才进 URL 路径。

## 已知边界

- 只在你**已经装好 Clashoo 并且服务在跑**时才有内容；没装时页面会显示「已停止」，点启动无效（init 脚本不存在）。
- 延迟数字来自 mihomo 记录的最近一次测速；点「测速」才会现测（超时 5 s）。
- 节点列表包含订阅里的全部条目（含「自动选择」「故障转移」这类子组），选到子组等于切到自动模式。
- 这个 App 不写任何配置，只用 Clashoo 已有的 uci 与 mihomo API，所以卸载它不会影响代理。
