# Trilium 笔记助手（terryteng.triliumnotehelper）

在 Win顺 搜索框里打开 Trilium 主界面、搜索 [TriliumNext](https://github.com/TriliumNext/Trilium) 笔记、在 Trilium 中打开、新建笔记、打开日记，以及往今日日记里追加一条记录。插件是 Windows PowerShell 常驻进程，通过 Trilium 自带的 ETAPI 工作，不需要安装别的东西。

A Win顺 (WinShun) plugin for TriliumNext: open the Trilium main window and search notes (`tn`), open them in the Trilium desktop app, create notes (`tnew`), open day notes and append to today's journal (`tday`). It talks only to the Trilium server you configure, through Trilium's ETAPI.

## 安装

- Win顺 设置 → 插件 → 插件库，搜“Trilium”安装；或
- 从 [Releases](https://github.com/TerryTeng-TTG/winshun-triliumnotehelper/releases) 下载 `terryteng.triliumnotehelper-<版本>.wsplugin`，在 Win顺 设置 → 插件 → 从压缩包安装。

装好后打开插件开关、同意权限，再在插件设置里填 ETAPI 令牌（见下面“设置”）。需要 Win顺 0.55.0 或更新版本。

## 命令

| 命令 | 例子 | 做什么 |
|---|---|---|
| `tn` / `trilium` | `tn` | 第一行“打开 Trilium 主界面”：Enter 启动 Trilium 桌面版，已经开着就切到它的窗口（Ctrl+Enter 在浏览器打开；不需要 ETAPI 令牌）。下面列出最近 7 天修改过的笔记 |
| | `tn 报关 申报` | 搜索笔记（标题 + 正文），Enter 在 Trilium 中打开；列表最后一行可以直接用这段文字新建笔记 |
| | `tn #todo` | 直接用 Trilium 的搜索语法（`#标签`、`note.title %= …` 等） |
| `tnew` / `tn+` | `tnew 会议纪要` | 在默认位置新建笔记并打开 |
| | `tnew 会议纪要 \| 今天讨论了…` | `\|`（或全角 `｜`）后面是正文，多行会变成多个段落 |
| | `tnew 会议纪要 @项目A` | `@` 后面是父笔记关键词，列出匹配的笔记，选哪个就建在哪个下面 |
| `tday` / `tjournal` | `tday` | 今天、昨天、明天的日记和本月的月记；已有的直接打开，没有的按 Trilium 日历模板创建 |
| | `tday 昨天`、`tday -3`、`tday 2026-12-01`、`tday 12-01`、`tday 本月`、`tday 2026-11` | 打开指定日期的日记或月记 |
| | `tday 买牛奶` | 不是日期的文字：Enter 追加到今日日记末尾（默认带 `HH:mm` 时间） |

搜索结果上的按键：

- **Enter**：在 Trilium 中打开
- **Ctrl+Enter**：在浏览器中打开
- **Shift+Enter**：复制笔记链接

“打开 Trilium 主界面”“打开今日日记”这类行可以右键加入 Win顺 收藏夹，之后一点就打开 Trilium 或当天的日记。

“打开 Trilium 主界面”怎么打开：“打开笔记的方式”是桌面版、并且找得到 `trilium.exe` 时启动它（Trilium 只允许开一个，已经开着就只把窗口带到前台）；选了浏览器或找不到 `trilium.exe` 时，在浏览器打开 Trilium 地址。本机的 Trilium 没开、搜索报“连不上”时，结果里也会多一行“启动 Trilium”。

## 设置

在 Win顺 → 设置 → 插件 → Trilium 笔记助手 里：

1. **Trilium 地址**：桌面版是 `http://127.0.0.1:37840`（默认值）；自建服务器填它的网址。
2. **ETAPI 令牌**（必填）：在 Trilium 里打开 选项 → ETAPI → 新建令牌，复制后粘贴进来。令牌存在 Windows 凭据管理器里，不写进配置文件和日志。
3. **打开笔记的方式**：
   - *Trilium 桌面版窗口*（默认）：让正在运行的桌面版跳到这篇笔记（用的是 Trilium 给网页剪藏扩展提供的“打开笔记”接口）。连的是服务器版时，这个接口不能用，自动改用浏览器打开。
   - *浏览器*：打开 `地址/#root/<笔记ID>`。
4. **打开后切换到 Trilium 窗口**：桌面版收到“打开笔记”后会切到那篇笔记，但窗口不一定会跑到前台；开着这项时插件会再启动一次 `trilium.exe`，Trilium 的单实例机制只会把已打开的窗口带到前台，然后退出。
5. **trilium.exe 位置**：留空就用 `%LOCALAPPDATA%\trilium\trilium.exe`（安装版的默认位置）。
6. **新笔记默认位置**：填父笔记的 ID，或直接粘贴笔记链接（如 `#root/abc/def`，取最后一段）。留空时用 Trilium 的收集箱：带 `#inbox` 标签的笔记，没有的话就是今日日记。
7. **搜索正文**：关掉后只搜标题和属性，大库里更快。
8. **最多显示结果数**、**追加日记时加时间**、**新建后打开笔记**。

## 权限

- `network`：只连你在设置里填的 Trilium 地址，不连其他任何网址。每个请求都在 `Authorization` 头里带上你的 ETAPI 令牌。用到的接口：
  - `GET /etapi/notes?search=…`：把你输入的搜索词发给 Trilium（`tn`、`tnew … @关键词`，以及 `tday` 查某天的日记是否已存在）
  - `GET /etapi/notes/<id>`：读取笔记标题（显示父笔记的名字）
  - `GET /etapi/app-info`：检查能不能连上
  - `GET /etapi/calendar/days/<日期>`、`/etapi/calendar/months/<月份>`、`/etapi/inbox/<日期>`：取日记、月记、收集箱笔记（不存在时由 Trilium 创建）
  - `POST /etapi/create-note`：新建笔记，发送你写的标题和正文
  - `GET` / `PUT /etapi/notes/<id>/content`：追加日记时读取今日日记的正文，在末尾加上你写的那一行再写回
  - `POST /api/clipper/open/<id>`：让 Trilium 桌面版跳到这篇笔记（Trilium 给网页剪藏扩展提供的接口，同样用 ETAPI 令牌验证）
- `processes`：只用来启动设置里的 `trilium.exe`（默认 `%LOCALAPPDATA%\trilium\trilium.exe`）：选“打开 Trilium 主界面”或“启动 Trilium”时启动它（已开着就只把窗口带到前台），以及打开笔记后把 Trilium 窗口带到前台。只有你按 Enter 才会启动；关掉“打开后切换到 Trilium 窗口”后，打开笔记时不会启动任何程序。

## 数据

插件自己不保存任何数据，不写 `WS_DATA_DIR`。所有读写都在你的 Trilium 里完成：

- 查询只做读操作（搜索、读取笔记标题、查日记是否存在），不会创建或修改笔记。
- 只有按 Enter 才会写入：新建笔记、追加到日记，以及打开某天的日记时让 Trilium 创建还不存在的日记笔记（和在 Trilium 日历里点那一天效果一样）。
- 插件从不删除笔记。

## 出错时

- 没填令牌、令牌无效：显示原因和“打开插件设置”。
- Trilium 没启动或地址错了：显示“连不上 Trilium”；连不上的结果会保留 5 秒，打字时不会每个键都卡一下。
- 默认父笔记不存在：`tnew` 显示错误；`tn` 最后一行的新建改放到收集箱，并写明。
- 今日日记是受保护的笔记：ETAPI 不能改受保护的笔记，追加会失败并说明原因。
- 每次请求最多等 4 秒，失败不会显示假结果；详细错误写到 `%LOCALAPPDATA%\WinShun\plugins.log`。

## 依赖

- Windows 10/11，Windows PowerShell 5.1（系统自带）
- TriliumNext（在 0.108 上测试过；ETAPI 从很早的版本就有，日历接口需要较新的版本）

## 文件

- `plugin.json`：清单
- `main.ps1`：插件脚本（带 BOM 的 UTF-8）
- `WinShun.psm1`：Win顺 的 PowerShell SDK（随 Win顺 提供，新版本可以直接覆盖）
- `.github/workflows/release.yml`：发布用的工作流（来自 [WinShun-plugins](https://github.com/LingCore/WinShun-plugins) 的模板）。推一个 `v<版本>` 标签，就会检查、打包，并把 `.wsplugin` 附到这个版本的 Release 上。

## 反馈

问题和建议请提到这个仓库的 [Issues](https://github.com/TerryTeng-TTG/winshun-triliumnotehelper/issues)。

## 许可证

MIT，见 [LICENSE](LICENSE)。
