# Chrono — Omarchy 的每小时备份

[English](README.md) · 简体中文

参照 macOS 时间机器（Time Machine）做的备份插件：每小时自动把主目录备份到外置硬盘，
可以像时间机器那样「回到过去」浏览任意时刻的文件并恢复。

> Chrono 是独立的开源项目，与 Apple Inc. 无任何关联，也未获得 Apple 的认可或授权。详见文末[商标声明](#商标声明)。

## 功能

| 时间机器 | Chrono |
|---|---|
| 每小时自动备份 | systemd 用户定时器每 10 分钟检查一次，距上次成功备份满 1 小时就备份 |
| 保留 24 小时内每小时、一个月内每天、更早每周的备份 | 相同规则（`chrono thin --dry-run` 可预览） |
| 磁盘满了删除最旧的备份 | 相同，删除后会发通知 |
| 每次备份都是完整副本，但只占改动的空间 | rsync `--link-dest` 硬链接快照，可直接用文件管理器打开 |
| 菜单栏图标，备份时转动 | 顶栏图标，备份时逆时针转动；出错或太久没备份时变成警示色 |
| 立即备份 / 跳过此次备份 | 面板里有；右键图标也可以；跳过的备份下次会从中断处继续 |
| 插上备份盘自动开始 | 备份盘没挂载时会通过 udisks 自动挂载 |
| 进入时间机器：窗口层叠 + 右侧时间轴 | 全屏浏览界面：星空背景、层叠窗口、时间轴、上下箭头跳到「有改动的版本」 |
| 恢复时「保留两者 / 替换」 | 相同；替换时，现有文件会先移到废纸篓 |
| 快速查看（空格） | 空格预览文本和图片 |
| 本地快照 | `chrono local enable`：btrfs + snapper 每小时给 /home 做快照（需要 sudo） |
| 很久没备份时提醒 | 超过 10 天没备份会发通知 |

## 依赖

- Omarchy 4.5 或更新版本
- `rsync`、`python`（3.9+，只用标准库）和 `udisks2`，Omarchy 都自带
- 一块 ext4 或 btrfs 格式的外接磁盘
- 可选，仅本地快照需要：`btrfs-progs`、`snapper` 和 `sudo`，并且 `/home` 在 btrfs 上

## 安装

```bash
omarchy plugin add https://github.com/stphliyz-lgtm/omarchy-chrono
~/.config/omarchy/plugins/chrono/install.sh
```

第一条命令下载插件。第二条安装 `chrono` 命令（链接到 `~/.local/bin`）和 systemd 用户定时器，并把图标放到
顶栏右侧（加 `--no-bar` 则不动顶栏）。然后点顶栏的图标，选择一块备份磁盘（需要 ext4 或 btrfs 格式，和时间机器
一样，exFAT/NTFS 不行）。

`install.sh` 只替换它自己放的文件。如果别的工具或你自己已经在 `~/.local/bin` 放了 `chrono` 命令，或者已有
`chrono.service`、`chrono.timer`、`chrono-backup.service` 这几个用户单元，它不会做任何改动，并告诉你是哪个路径挡住了。

## 卸载

```bash
~/.config/omarchy/plugins/chrono/uninstall.sh
omarchy plugin remove chrono
```

第一条命令移除定时器、`chrono` 命令和顶栏图标，第二条删除插件文件夹。备份盘上已有的备份和
`~/.config/chrono` 里的设置都会保留，这些路径上不是 Chrono 放的东西也不会动。如果开过本地快照，先运行
`chrono local disable`。

## 使用

- **左键**顶栏图标：状态面板（键盘：↑↓ 移动、Enter 选择、`b` 立即备份、`o` 浏览备份、`d` 选择磁盘、`a` 开关自动备份）
- **右键**：立即备份（备份中则跳过）
- **中键**：进入浏览界面
- 浏览界面：`PgUp/PgDn` 穿梭时间，`Ctrl+↑/↓` 跳到有改动的版本，`↑↓` 选择，`Enter` 打开，`Backspace` 上一级，
  空格预览，`R` 恢复，`Ctrl+H` 显示隐藏文件，`Esc` 退出。也可以点右侧时间轴，或在空白处滚动鼠标滚轮。

如需快捷键，在 `~/.config/hypr/bindings.lua` 里绑定 `chrono browse`。

## 语言

面板、浏览界面、通知和 `chrono` 命令行都跟随 Omarchy 的“设置 > 区域 > 语言”（`~/.config/omarchy/language`）。
切换语言后，顶栏和浏览界面会立即更新，不用重启。目前支持英文和简体中文，其他语言显示英文。

添加一种语言：把 `i18n/en.json` 复制成 `i18n/<语言代码>.json`（代码见 `$OMARCHY_PATH/default/i18n/locales.json`），
翻译其中的文字，保留 `%1`、`%2` 这些占位符。界面用的键和命令行用的 `cli.*` 键在同一个文件里。
`python3 -m unittest discover -s tests` 会检查翻译文件是否缺键、占位符是否一致。

## 命令行

```bash
chrono status              # 当前状态
chrono disks               # 可用来备份的磁盘
chrono setup <UUID|/dev/sdX1|文件夹>   # 选择备份位置（也可以是 NAS 挂载目录）
chrono start / stop        # 后台立即备份 / 跳过此次备份
chrono backup              # 前台备份（可看日志）
chrono list                # 列出所有备份
chrono restore <备份> <路径> [--to 目录] [--mode keep-both|replace]
chrono exclude add ~/Videos   # 排除某个文件夹；exclude list / remove / reset
chrono auto on|off         # 自动备份开关
chrono local enable        # 本地快照（btrfs + snapper，需要 sudo）
chrono local disable       # 关闭本地快照，并询问是否同时删除已有快照（默认保留）
                           # --delete 直接删除（连同 snapper 的 home 配置），--keep 直接保留
                           # Chrono 只用自己建的 home 配置，不会接管或删除别人建的；
                           # 关闭时把 snapper 的定时器恢复成开启前的样子
chrono browse [文件夹]      # 打开浏览界面
```

默认排除 `~/.cache`、废纸篓、容器镜像、npm/cargo 下载缓存等可以重新下载的内容。

恢复文件夹需要文件系统支持不覆盖目标的原子重命名。「替换」会将确认过的项目原子移入主目录的废纸篓，
或使用目标卷上符合 freedesktop 规范的废纸篓（`.Trash/<uid>` 或 `.Trash-<uid>`）。
在共享卷上，Chrono 不跟随废纸篓路径中的符号链接；写入元数据、移动项目和回滚都使用已经打开的目录。
如果没有可安全使用的废纸篓，请使用「保留两者」，或恢复到其他位置。

如果升级后提示旧版的本地快照记录没有子卷 ID，**请先确认当前 Snapper 配置确实由 Chrono 创建**，
再运行 `chrono local adopt-legacy`。它只记录子卷 ID，不会更改配置、快照或定时器。
随后运行 `chrono local disable --keep`，可停止创建快照并恢复原有的定时器状态，同时保留已有快照。

## 磁盘上的结构

```
<备份盘>/ChronoBackups/<主机名>/
    2026-12-08-150000/home/<你>/…   每次备份都是完整的目录树
    2026-12-08-160000.inprogress    正在进行（中断后下次接着做）
    .meta/2026-12-08-150000.json    这次备份复制了多少
```

备份就是普通文件夹，不用 Chrono 也能直接拷回来。注意：没有改动的文件在各个备份之间是硬链接，
**不要直接修改备份盘里的文件**（会同时改到所有备份），需要的话先拷出来。

## 文件

- `bin/chrono` — 备份引擎（Python 标准库 + rsync）
- `BarWidget.qml` — 顶栏图标和面板；`Browser.qml` + `TimeTravel.qml` — 全屏浏览界面
- `ChronoState.qml` — 监听 `~/.local/state/chrono/status.json`（引擎写，界面读，不轮询）
- `Model.js` — 纯函数；`i18n/` — 界面和命令行的文字（英文、简体中文）
- `systemd/` — 定时器和服务，以及 `owned.sh`（`install.sh` 和 `uninstall.sh` 靠它只动 Chrono 自己放的文件）
- `tests/` — `python3 -m unittest discover -s tests`、`node --test tests/model.test.mjs`
- `tools/look-browser` — 离屏渲染浏览界面，开发时用

开发时：shell 的插件热重载偶尔会让旧实例继续响应 IPC，改完 QML 后如果面板没变化，运行 `omarchy restart shell`。

## 许可证

[MIT](LICENSE) © 2026 Chrono contributors

## 商标声明

Apple、macOS 和 Time Machine（时间机器）是 Apple Inc. 在美国及其他国家和地区注册的商标。
本文档提到它们只是为了说明 Chrono 借鉴了哪些功能。Chrono 是独立的开源项目，与 Apple Inc. 无任何关联，
也未获得 Apple 的认可、赞助或授权。

Apple, macOS and Time Machine are trademarks of Apple Inc., registered in the U.S. and other countries
and regions. They are mentioned here only to describe the features Chrono is modeled on. Chrono is an
independent open-source project and is not affiliated with, endorsed by, sponsored by or authorized by Apple Inc.
