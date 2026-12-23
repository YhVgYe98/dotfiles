# Workspace 与 Git 集成设计

本文面向配置实现代理。读完后，应能完成编码、测试和远端验收。
实现以 `git-test` 分支为准，基线是 `c7272f56c742665461c49fb5460706a8373bc815`。

## 背景与目标

SDK（Software Development Kit，软件开发工具包）工作区常含多个 Git 仓库。
当前文件搜索未绑定这样的人工工作区。Git 历史也缺少统一选库入口。
本次引入 [`natecraddock/workspaces.nvim`](https://github.com/natecraddock/workspaces.nvim)，管理命名工作区。仓库列表由当前工作区动态生成。

实现需要达到以下结果。

- 本地和 `remote-ssh` 共用 `<leader>fw`。
- 使用 `<leader>W` 注册 Oil 当前浏览的目录，保留 `:WorkspacesAdd` 手动注册。
- 文件搜索和文本搜索固定到活动工作区根目录。
- 每个 tab 保存独立的工作区和 Git 上下文。
- `<leader>gr` 选择一个仓库，并打开仓库历史。
- Diffview 使用明确的仓库目录和 revision。
- gitsigns 的比较基线只作用于当前 buffer。
- 本地和远端的 MRU（Most Recently Used，最近使用）数据各自保存。

## 非目标

- 不开发 commit、提交信息或提交推送界面。
- 不引入 Neogit、Lazygit 或 Telescope。
- 不增加 LSP（Language Server Protocol，语言服务器协议）功能，也不改变现有开关。
- 不修改 Mason 配置和已有 Neovim 数据。
- 不为 Oil 增加自动激活工作区。
- 不增加远端专用键位。
- 不使用 `:WorkspacesAddDir` 批量注册 SDK 子目录。
- 不重写 Diffview 的折叠和文件面板。
- 不注册全局 gitsigns base。

## 依赖与配置

在 `nvim/fnl/plugins/workspace.fnl` 注册 `natecraddock/workspaces.nvim`。配置入口调用 `workspace.setup()`。
lazy spec 用 `commit` 固定到 `55a1eb6f5b72e07ee8333898254e113e927180ca`。
本变更不引入全仓 `lazy-lock` 策略。
不要加载插件附带的 Telescope extension。workspace picker 使用现有 Snacks。

`workspaces.setup()` 至少接收以下配置。

```lua
{
  path = vim.fn.stdpath("data") .. "/workspaces",
  cd_type = "tab",
  sort = true,
  mru_sort = true,
  auto_open = false,
  auto_dir = false,
  hooks = { open = record_tab_context },
}
```

`hooks.open(name, path)` 记录 tab 状态。所有打开动作都调用 `workspaces.open(name)`。
这样，MRU 更新和打开钩子只保留一份实现。

## Workspace 状态模型

### 注册边界

一个 workspace 包含一个人工注册的根目录。仓库列表挂在根目录下。
普通项目可以只有一个仓库。SDK 根目录可以包含多个仓库。
仓库列表不写入 workspaces.nvim 的注册文件。插件仍只保存名称和根目录。

`<leader>W` 只在 Oil buffer 中注册 `oil.get_current_dir()` 返回的目录。
workspace 名取目录的 basename。快捷键不读取 cwd、当前 buffer 文件路径或其他目录。
非 Oil buffer 或 Oil 未返回目录时，配置只显示 WARN，不注册目录。
空路径同样只提示，不回退到 cwd。

注册不会调用 `workspaces.open()`，也不会切换 cwd。
当前 tab 的 workspace 和 Git 上下文保持不变。
`auto_open=false` 和 `auto_dir=false` 继续避免自动切换。

插件原生命令 `:WorkspacesAdd` 保留，原有去重行为不变。
命令仍按插件原语义使用当前 tab 的目录。
需要手动注册 SDK 时，先进入 SDK 根目录，再执行该命令。
不要在 SDK 子仓库中执行注册，也不要运行 `:WorkspacesAddDir`。

### tab 状态

使用 `vim.t` 保存活动上下文。不要用全局 `vim.g` 保存根目录或选中仓库。

| 字段 | 含义 | 生命周期 |
| --- | --- | --- |
| `workspace_name` | `workspaces.open()` 使用的工作区名 | 当前 tab 打开工作区后设置 |
| `workspace_root` | 规范化后的绝对根目录 | 随工作区切换而替换 |
| `workspace_repos` | 动态发现的仓库根目录数组 | 扫描后缓存，切换工作区时清空 |
| `selected_repo` | 当前 review 使用的仓库根目录 | 打开历史时设置 |
| `review_origin_tab` | 打开 review 前的 tab handle | 打开 review 时设置，关闭后清除 |
| `review_source_buf` | 文件历史对应的源 buffer | 打开文件历史时设置 |
| `review_source_file` | 文件历史对应的绝对路径 | 打开文件历史时设置 |

打开工作区时，先设置名称和根目录。随后清空仓库缓存和 `selected_repo`。
普通 tab 可以先没有 `selected_repo`。review tab 必须同时继承 `workspace_root` 和 `selected_repo`。
没有活动工作区时，根目录字段为 `nil`。此时不能推断出一个新根目录。

模块可以用一次性的 `pending_review` 传递打开参数。Diffview 创建 tab 后，将参数写入新 tab。
传递结束后立即清空 `pending_review`。失败路径也要清空，避免污染下一次打开。
用户手动关闭 tab 后，Neovim 自动释放对应的 `vim.t`。

### MRU 隔离

工作区文件使用 `stdpath("data") .. "/workspaces"`。不要改成固定 home 路径。
本地默认 `NVIM_APPNAME` 使用本地数据目录。远端 `NVIM_APPNAME=nvim-remote` 使用远端自己的数据目录。
同一个配置表达式会生成两个实际路径。本地和远端不会读取对方的 MRU。

排序保持 `sort=true` 和 `mru_sort=true`。Open 操作交给 `workspaces.open()`。
测试不要读写真实的 `~/.local/share/nvim` 或 `~/.local/share/nvim-remote`。
测试使用临时 XDG 目录，并断言两个 `NVIM_APPNAME` 下的存储路径不同。

## Snacks 与搜索行为

### Workspace picker

该锁定版本的 `workspaces.list()` 只打印列表，不返回条目。
picker 每次打开时调用 `workspaces.get()`，使用返回表构造条目，不另存一份列表。
每项保存 `name`、`path`、`text`，并设置 `file=path`。确认时只传名称给 `open-workspace`。
workspace 和 repo picker 都提供目录类型的 `file` 字段，使用 Snacks 内置目录预览。
picker 关闭后再切换工作区。打开失败时保留原 tab，并显示错误。

普通确认在当前 tab 打开工作区。`<C-y>` 在新 tab 打开工作区。
新 tab 动作为先执行 `:tabnew`，再调用同一个 `workspaces.open(name)`。
`<C-t>` 继续调用 `trouble_open`。workspace 的新 tab 动作不得占用该键。

`workspaces.open()` 遇到失效注册时，可能只发出 warn 并返回。调用方不能用 `pcall` 代替结果校验。
`open-workspace` 先通过 `workspaces.get()` 重读同名注册，再用 `realpath` 检查目录。
调用后还要检查 hook 写入的 `workspace_name`、`workspace_root` 和实际 `getcwd()`。

若新 tab 打开失败，先恢复原 tab，再关闭本次新 tab，最后发出 ERROR。
注册校验失败时，不创建新 tab，直接发出 ERROR。
外部进程仍可能在重读和打开之间改写注册。实现只重验本次结果，不承诺消除这个并发窗口。

`ff`、`fg` 和 workspace picker 共用 Snacks，不新增 Telescope 依赖。
workspace picker 的 action 名称使用英文：`Open Workspace` 和 `Open Workspace in New Tab`。

### 文件搜索和 grep 边界

`<leader>ff` 有工作区时调用 `Snacks.picker.files({ cwd = workspace_root })`。
`<leader>fg` 有工作区时调用 `Snacks.picker.grep({ cwd = workspace_root })`。
没有工作区时，仍调用无参数的 `Snacks.picker.files()` 和 `Snacks.picker.grep()`。
无工作区分支不要补 `cwd=vim.fn.getcwd()`，避免改变已有 Snacks 行为。

搜索范围是整个 workspace 根目录，不是父仓库，也不是 `selected_repo`。
workspace 根目录没有 `.git` 时，grep 仍覆盖所有子目录。
workspace 根目录有 `.git` 时，也不能使用父仓库的 `git grep` 代替目录搜索。
父仓库的 tracked 文件集合可能漏掉嵌套仓库、submodule 和未跟踪文件。
Snacks 和 ripgrep 继续应用用户已有的隐藏文件及 ignore 规则。

## 仓库发现

仓库发现按需执行。首次调用 `<leader>gr` 时扫描当前工作区，结果写入 `workspace_repos`。
打开工作区时清空缓存。实现可以提供内部刷新函数，但不增加新的注册目录入口。

扫描从规范化根目录开始。使用 `vim.fs` 和 `vim.uv` 处理目录，不拼接 shell 命令。
只跟随真实目录，不递归跟随符号链接。发现 `.git` 元数据目录后，不进入其中。

发现规则如下。

1. 子目录含 `.git` 目录时，该子目录是候选 worktree。
2. 子目录含 `.git` 文件时，该子目录也是候选 worktree。
3. 对候选执行 `git -C <candidate> rev-parse --show-toplevel`。
4. 只接受 `--is-inside-work-tree` 为 `true` 的候选。bare 仓库不加入列表。
5. 对命令输出取 `realpath`，再按绝对路径去重。

检查 `.git` 文件可以识别 linked worktree 和 submodule。解析工作树仍交给 Git。
扫描不能停在第一个仓库。继续遍历其工作树中的普通子目录。
这样，嵌套独立仓库和 submodule 都会单独出现。父仓库也保留。
只跳过 `.git` 内部和符号链接目录，避免遗漏嵌套仓库或形成循环。

根仓库显示为 `.`，其余仓库显示相对路径。选中值始终是绝对仓库根目录。
根仓库排在前面，其余项按相对路径排序。路径相同的重复项只出现一次。
repo picker 为每个条目设置 `file=<repo>`，与 workspace picker 共用内置目录预览。
`ff` 和 `fg` 不依赖扫描结果。仓库扫描失败也不能影响文件搜索。

当前 buffer 的仓库另行解析。从文件所在目录运行 `git rev-parse --show-toplevel`。
无文件路径时使用当前目录。解析失败时提示用户，不回退到无关仓库。
Oil buffer 不解析 buffer 名。`gH`、`gd`、`gD` 直接用 `oil.get_current_dir(0)` 的浏览目录解析仓库。
不需要注册 workspace。Oil 未返回目录或返回空串时，回退到当前目录。

## Diffview 上下文和 revision

### 打开历史

`<leader>gr` 从当前 `workspace_repos` 选择且只选择一个仓库。
确认后保存原 tab handle，再执行 `DiffviewFileHistory` 的仓库定向形式。
命令参数包含 `-C<selected_repo>`。路径用结构化 `vim.cmd` 参数传递，避免空格转义错误。

`<leader>gH` 打开当前 buffer 所在仓库的历史。Oil 浏览时直接用浏览目录解析仓库。
`<leader>gh` 只打开当前文件历史，仓库也来自该文件。
`gh` 使用源文件绝对路径和该文件的仓库，不使用另一个 tab 的 `selected_repo`。
无活动文件或不在 Git 仓库时，`gh` 不打开历史。`gh` 仍只认真实文件，Oil 浏览目录不打开文件历史。

打开命令返回后，将上下文写入新 review tab。若 Diffview 异步建 tab，则使用其 view-opened 事件完成传递。
`workspace_root` 来自源 tab；没有工作区时保持 `nil`。`selected_repo` 来自本次解析或选择。
源 buffer 和源文件路径只对文件历史设置。仓库历史清除这两个字段。

### 关闭历史

`<leader>gq` 先关闭当前 Diffview，再检查 `review_origin_tab` 是否有效。
原 tab 有效时，用 tab handle 切回。不要保存可能变化的 tab 序号。
原 tab 已关闭时，留在 Diffview 返回的 tab，不自动创建替代 tab。
原生 close 动作也走同一恢复逻辑。关闭后清除 review 的一次性字段。

### revision 参数

所有 Diffview 辅助函数都显式传入 `-C<repo>`。不要依赖进程 cwd。

| 比较目的 | 参数 | 含义 |
| --- | --- | --- |
| 查看一个 commit 的改动 | `<hash>^!` | 显示该 commit 相对父提交的改动 |
| 比较 A 和 B 两个端点 | `A..B` | 直接比较 A 与 B |
| 比较工作区与 commit | `<hash>` | 显示工作区相对该 commit 的改动 |
| 查看工作区与索引 | 空 revision | 保持现有 `DiffviewOpen` 语义 |

`<leader>gD` 保留 `:DiffviewOpen origin/master...HEAD` 的三点形式。
该形式比较 `merge-base(origin/master, HEAD)` 与 `HEAD`。只增加当前仓库的 `-C` 参数。
不要把这个固定键位改成 `origin/master..HEAD`。通用的 A、B 端点比较仍用 `A..B`。
缺少 `origin/master` 时显示 Git 错误，不猜测其他默认分支。
单 commit 和区间比较仍使用 Diffview 原生界面，不增加 commit 选择界面。

## 文件比较基线

`<leader>gh` 打开的文件历史继续使用 Diffview 原生 commit 列表。
在文件历史 panel 中，`<leader>gb` 读取当前条目的 commit hash。
该动作对 `review_source_buf` 调用 `gitsigns.change_base(hash, false)`，desc 为 `Set file diff base`。
参数 `false` 必须显式传递。不要使用 `true`，也不要修改 `gitsigns.config.base`。

设置基线前先确认源 buffer 仍有效，且仍对应 `review_source_file`。
无效时停止操作并提示。不要对 Diffview 的虚拟 buffer 设置 base。
origin 有效时，`gb` 恢复原 tab，再切到源 buffer，最后调用 `change_base`。

origin 不存在或已失效时，`gb` 发出 ERROR 并停止。
此时保留当前 review tab 和 panel buffer，不调用 `change_base`。
成功路径恢复源 tab 和源 buffer。`<leader>hd` 再显示该 buffer 相对基线的 diff。

普通 Git buffer 中，`<leader>hB` 调用 `gitsigns.reset_base(false)`。
reset 也只影响当前 buffer。`hd` 的静态 desc 固定为 `Diff vs base`。
描述不依赖当前 hash，避免键位标签随状态变化。

## Stage、unstage 和 discard

正常模式和可视模式的 `hs` 都调用 `stage_hunk`。该操作在已暂存 hunk 上执行反向暂存。
因此描述使用 `Toggle`，不再只写 `Stage`。
新增的 `hU` 调用 `gitsigns.reset_buffer_index()`。它只重置 index，保留工作区内容。
现有 `hR` 调用 `reset_buffer()`。它会丢弃工作区修改，desc 必须包含 `Discard`。
`hu` 的描述使用 `Undo hunk staging`。`hU` 使用 `Unstage buffer`，与 discard 分开。
`<leader>gS` 调用 `:Gitsigns diff`，打开文件树和暂存面板，desc 为 `Gitsigns diff`。
这里不调用 `:Gitsigns diffthis`。

实现和测试都应区分 index 与 worktree。`reset_buffer_index()` 后，工作区改动仍需存在。
`reset_buffer()` 的实测只在临时仓库执行。测试结束前删除临时仓库。

## 最终键位和英文 desc

下表覆盖本次新增、调整及相关的保留键。desc 字符串需原样实现。

### Workspace 与搜索

| 模式或位置 | 键位 | 动作 | 英文 desc |
| --- | --- | --- | --- |
| normal | `<leader>fw` | workspace picker | `Workspaces` |
| normal | `<leader>W` | Oil 当前浏览目录注册为 workspace | `Add Oil Workspace` |
| normal | `<leader>ff` | workspace 根目录文件搜索，无 workspace 时保持原行为 | `Files` |
| normal | `<leader>fg` | workspace 根目录 grep，无 workspace 时保持原行为 | `Grep` |
| normal | `<leader>fr` | recent picker，保持原行为 | `Recent` |
| workspace picker | `<CR>` | 当前 tab 打开 | `Open Workspace` |
| workspace picker | `<C-y>` | 新 tab 打开 | `Open Workspace in New Tab` |
| Snacks 通用 picker | `<C-t>` | Trouble，保持原行为 | `trouble_open` |

不要增加 `<leader>frw`。它会与现有 `<leader>fr` 形成不需承担的前缀等待。

### Diffview

| 模式或位置 | 键位 | 动作 | 英文 desc |
| --- | --- | --- | --- |
| normal | `<leader>gr` | 选择单仓库并打开历史 | `Select Repository History` |
| normal | `<leader>gH` | 当前仓库历史 | `Current Repository History` |
| normal | `<leader>gh` | 当前文件历史 | `Current File History` |
| normal | `<leader>gd` | 工作区与索引 | `Diff Workspace vs Index` |
| normal | `<leader>gD` | `origin/master...HEAD`，merge-base 比较 | `Diff Branch vs Upstream` |
| normal | `<leader>gq` | 关闭并恢复原 tab | `Close Diff and Return` |
| file history panel | `<leader>gb` | 设置当前文件的 buffer-local base | `Set file diff base` |

### gitsigns

| 模式 | 键位 | 动作 | 英文 desc |
| --- | --- | --- | --- |
| normal | `]h` / `[h` | 下一个或上一个 hunk | `Next hunk` / `Prev hunk` |
| normal | `<leader>hp` | inline 预览 | `Preview hunk inline` |
| normal | `<leader>hP` | 浮窗预览 | `Preview hunk float` |
| normal | `<leader>hb` | 当前行 blame | `Blame line` |
| normal | `<leader>hd` | 相对 buffer base 比较 | `Diff vs base` |
| normal | `<leader>hD` | 相对 `~1` 比较 | `Diff vs ~1` |
| normal | `<leader>hB` | 重置当前 buffer base | `Reset diff base` |
| normal | `<leader>hs` | 切换 hunk 暂存状态 | `Toggle hunk staging` |
| visual | `<leader>hs` | 切换选区暂存状态 | `Toggle selection staging` |
| normal | `<leader>hr` | 丢弃 hunk | `Discard hunk` |
| visual | `<leader>hr` | 丢弃选区 | `Discard selection` |
| normal | `<leader>hu` | 撤销最近一次 hunk stage | `Undo hunk staging` |
| normal | `<leader>hS` | 暂存整个 buffer | `Stage buffer` |
| normal | `<leader>hU` | 从 index 取消暂存 buffer | `Unstage buffer` |
| normal | `<leader>hR` | 丢弃 buffer 修改 | `Discard buffer changes` |
| normal | `<leader>gS` | `:Gitsigns diff`，打开文件树和暂存面板 | `Gitsigns diff` |

### 折叠与文件面板

保留 Diffview 原生的 `za`、`zo`、`zc`、`zv`、`zx`、`zM` 和 `zR` 等折叠键。
保留 panel 的导航、选择、stage、unstage、restore 和 refresh 默认键。
不要在全局或 review tab 中覆盖这些键，也不要重设 Diffview buffer 的 fold 选项。
以 `g?` 打开当前 panel 的原生帮助。实现测试应确认默认 action 仍存在。

## 实现文件

实现落在以下代码和测试文件。设计文档本身不改动这些文件。

| 文件 | 实际职责 |
| --- | --- |
| `nvim/fnl/workspace.fnl` | 保存 tab 状态、Oil 目录注册、setup、Snacks adapter、搜索包装和仓库发现 |
| `nvim/fnl/git-review.fnl` | 保存仓库解析、Diffview 上下文、revision 构造和 gitsigns base 操作 |
| `nvim/fnl/plugins/git.fnl` | 新增。注册 gitsigns.nvim 和 diffview.nvim；接入 git-review wrapper 和 Git 键位 |
| `nvim/fnl/plugins/workspace.fnl` | 新增。注册 oil.nvim 和 workspaces.nvim；接入 workspace wrapper 和 Oil 注册键位 |
| `nvim/fnl/plugins/extras.fnl` | 保留 which-key、mini、Snacks、img-clip 和 remote 等通用插件 |
| `nvim/fnl/plugins/init.fnl` | 按 ui、core、extras、git、workspace 顺序聚合 lazy spec |
| `nvim/test/config_spec.lua` | 增加 git/workspace 模块注册与 workspaces.nvim commit 固定断言 |
| `nvim/test/workspace_spec.lua` | 覆盖状态、Oil 目录注册、MRU 隔离、picker 参数和仓库发现 |
| `nvim/test/review_spec.lua` | 覆盖真实临时 Git 仓库的 Diffview、base 和暂存行为测试 |

不要修改 `nvim/fnl/basic.fnl`。leader 仍为 `<Space>`。
不要修改 `nvim/fnl/plugins/core.fnl`。remote-ssh 的 LSP 禁用逻辑保持基线行为。
不要修改 `nvim/fnl/plugins/ui.fnl`。现有 `<C-t>=trouble_open` 配置继续生效。
新增模块使用现有 `mt`、`req-at` 和 `call-at` 风格，避免第二套插件声明方式。

## 测试计划

### Headless 隔离

所有自动化测试先建立临时 XDG 根目录。用 `cp -a` 把当前 `nvim` 配置复制到隔离 config。
data、state 和 cache 都指向临时目录。`NVIM_NO_LSP=1` 关闭本地 LSP。

完整副本包含配置和测试。lazy 写入 `lazy-lock.json` 时也只会进入隔离副本。
不要用符号链接指向源码配置，否则安装过程可能写回源码目录。

两个 spec 都必须显式加载隔离配置中的 `init.lua`。
该入口加载 Fennel、插件和真实键位。spec 还会断言 `stdpath` 位于隔离根。
不能只准备空 XDG 后运行 `luafile`，也不能跳过配置初始化。

隔离 lazy 插件副本只在临时 data 根下生成。真实 Neovim data 和真实 MRU 不得写入。
首次获取插件时，可以允许 lazy 在隔离副本中安装。已有隔离副本可用于 warm 测试。

在 `dotfiles/nvim` 下运行现有测试的命令形态如下。
测试文件由当前工作目录的 `luafile` 加载，配置则来自隔离副本。
执行前检查当前提交，结束后再次检查，确保两次运行使用同一版本。

```bash
test_revision="$(git rev-parse HEAD)"
tmp="$(mktemp -d)"
mkdir -p "$tmp/config"
cp -a "$PWD" "$tmp/config/nvim"
export XDG_CONFIG_HOME="$tmp/config"
export XDG_DATA_HOME="$tmp/data"
export XDG_STATE_HOME="$tmp/state"
export XDG_CACHE_HOME="$tmp/cache"
export NVIM_NO_LSP=1

nvim --headless -u "$tmp/config/nvim/init.lua" \
  -c 'luafile test/review_spec.lua' -c 'qa!'

nvim --headless -u "$tmp/config/nvim/init.lua" \
  -c 'luafile test/workspace_spec.lua' -c 'qa!'

test "$(git rev-parse HEAD)" = "$test_revision"
```

每条 spec 的 cold 测试使用新建隔离根。重复运行时沿用原隔离根，直接复用插件和 Fennel 副本。
warm 重跑也沿用同一份配置副本，不重新复制另一个版本的配置。
两条命令都禁止省略 `-u` 参数，也不要改用 `-u NONE` 启动主测试进程。
失败测试必须以非零状态退出。输出中列出失败项，不能只打印后继续成功退出。
需要远端配置标识时，把隔离配置副本目录名改成 `nvim-remote`，再设置 `NVIM_APPNAME=nvim-remote`。

`workspace_spec` 在用例开始和收尾时自动清理专用 MRU 文件。
清理目标只有隔离 XDG 内的 `nvim/workspaces` 和 `nvim-remote/workspaces`。
清理前还会检查目标是普通文件。真实 MRU 不会传入清理路径。

因此，相同隔离 XDG 可直接 warm 重跑 `workspace_spec`，无需用户手工清理 MRU。
不要对真实 MRU、Mason 或插件目录执行清理。复用隔离根时保留其中的插件副本。

### Workspace 自动测试

- 断言 setup 的 `cd_type=tab`、`sort=true`、`mru_sort=true` 生效。
- 注册一个含两个仓库的根目录，列表只注册根目录，不注册每个子仓库。
- 建两个 tab 打开不同工作区，检查两个 `tcd` 和 `vim.t.workspace_root` 各自独立。
- 用两个独立 `NVIM_APPNAME` 进程写入工作区，检查两个数据文件路径和内容互不混用。
- stub Snacks 的 `files` 和 `grep`，分别断言有根目录时传入 `cwd`，无根目录时无参数。
- 检查 `<leader>fw`、`<leader>W` 和 `<leader>fr`，确认没有 `<leader>fW` 和 `<leader>frw`。
- 用本地 `oil://` buffer 调用真实 Oil API，注册浏览目录并检查 basename。
- 断言 Oil 注册不打开 workspace，不改变 cwd、tab、workspace 或 Git 上下文。
- 检查非 Oil、nil 和空路径只发出 WARN，不调用注册，也不回退到 cwd。
- 检查 workspace picker 的 `<C-y>` 和通用 Snacks 的 `<C-t>` action。
- 打开真实 workspace picker，断言目录条目有 `file`，内置预览无 `Item has no file` 错误。
- 模拟 warn + return 和失效目录，断言失败时恢复原 tab、关闭新 tab 并发出 ERROR。
- 在 repo picker 条目中检查目录类型的 `file`，验证内置预览所需数据。

### 仓库发现自动测试

在临时目录构造以下 fixture：普通仓库、linked worktree、嵌套仓库和 submodule。
worktree 与 submodule 都验证 `.git` 文件路径。普通仓库验证 `.git` 目录。
加入普通目录、bare 仓库和指向上级的符号链接，检查忽略规则。
最终列表包含所有非 bare worktree，每个规范化根目录只出现一次。
每个返回值都等于该目录下 `git rev-parse --show-toplevel` 的规范化结果。

### Git 自动测试

- 多仓库 fixture 中选择第二个仓库，断言 Diffview 收到对应的 `-C` 和文件历史参数。
- 真实打开历史，断言 review tab 的 root、selected repo 和 origin tab。
- 关闭后断言恢复原 tab。再测试原 tab 已关闭的分支。
- 对 revision 构造函数断言 `<hash>^!`、`A..B`、单 `<hash>` 和空 revision。
- 单独断言 `gD` 固定使用 `origin/master...HEAD`，没有误改成两点形式。
- stub `vim.cmd`，断言 `<leader>gS` 调用 `:Gitsigns diff`，且不调用 `diffthis`。
- 实测 `gS` 的文件树和暂存面板，desc 必须是 `Gitsigns diff`。
- stub gitsigns，断言文件历史条目触发 `change_base(hash, false)`。
- 关闭 origin 后执行真实 `gb` callback，断言保留 review tab 和 panel buffer，也不调用 `change_base`。
- 断言 reset 调用 `reset_base(false)`，全局 gitsigns base 始终未变。
- 逐项核对上表键位和英文 desc，尤其是 `hd`、`hR`、`hU` 和 `hr`。
- 实测 `hs` 的可逆暂存、`hS` 的整文件暂存和 `hU` 的 index 重置。
- `hU` 后读取 worktree，确认内容仍在。`hR` 后在临时仓库确认内容已丢弃。
- 打开 Diffview 文件 panel，检查原生折叠及 stage、unstage、restore action 仍可调用。
- Oil 浏览临时仓库时，`gH` 选中浏览仓库，而不是启动 cwd 的仓库。
- Oil 浏览目录不在 Git worktree 时，`gH` 只发 ERROR，不打开 view；目录不可用时回退 cwd。
- 运行原有 hunk、preview、remote connect 和无 LSP 回归测试。

远程相关自动断言只覆盖 `NVIM_APPNAME` 下的 LSP 逻辑、`:connect` 命令和键位。
这些断言不代表真实 SSH 界面已经执行。

### 隔离自动验证结果

隔离测试已有以下结果。数字来自测试程序的实际 `TEST PASS` 输出。

- `review_spec.lua` cold start：`30 checks`。
- `review_spec.lua` warm 重复运行：`30 checks`。
- `workspace_spec.lua` cold start：`15 checks`。
- `workspace_spec.lua` warm 重复运行：`15 checks`。

测试覆盖真实键位 callback、真实 Oil 目录注册、picker 预览和 Diffview panel action。
本轮没有执行真实 remote-ssh UI 验收。

## 真实 remote-ssh 验收

本节是后续验收步骤，当前尚未执行。
自动化测试不能替代真实 `:connect`。准备一台支持密钥登录的测试主机。
将同版配置部署到远端 `~/.config/nvim-remote/`。远端进程应保持 `NVIM_APPNAME=nvim-remote`。
使用现有 `:connect ssh://host[:port]` 接入，不启动新的配置服务。

按以下顺序验收，并记录实际主机、工作区和 commit。

1. 本地执行 `<leader>fw`，打开本地工作区。远端执行同键，打开远端工作区。
2. 本地和远端各在 Oil 中执行 `<leader>W`。只注册浏览目录，名称为目录名。
   检查 cwd、tab 和 Git 上下文不变。离开 Oil 后执行同键，只提示且不注册。
3. 两端各切换两次工作区，检查 MRU 顺序独立，路径不串端。
4. 在两个 tab 打开不同工作区，执行 `ff` 和 `fg`，结果都局限于各自根目录。
5. 清除活动工作区后，确认 `ff` 和 `fg` 与基线的无参数行为一致。
6. 在 files 或 grep picker 中按 `<C-t>`，结果仍进入 Trouble。
7. 在 workspace picker 中按 `<C-y>`，工作区在新 tab 打开，原 tab 保持原根目录。
8. 对多仓库 SDK 执行 `<leader>gr`，选择嵌套仓库，历史只显示该仓库。
9. 检查 review tab 的 root 和 selected repo，再用 `<leader>gq` 返回原 tab。
10. 分别打开 `gH` 和 `gh`，确认仓库与源文件正确。
11. 在文件历史选择 commit 并设置 base，确认只改变源 buffer。再用 `hB` 重置。
12. 实测 `hs`、`hS` 和 `hU`，用 `git status --short` 交叉检查 index 和 worktree。
13. 在 Diffview 使用原生折叠和 panel 键，确认没有键位回归。
14. 检查远端没有 LSP client，且基线的 `NVIM_NO_LSP` 行为未改变。

验收使用的文件改动放在临时仓库。不要改写真实 SDK 的 index 或工作区。

## 部署与回滚

部署前记录本地和远端配置版本。使用仓库现有部署方式同步 `nvim` 配置。
让 lazy.nvim 安装固定 commit 的 workspaces.nvim，并确认本地和远端都能 `require("workspaces")`。
不要搬运另一端的 workspaces 数据文件，也不要同步 Mason 目录。

先跑两个 headless 测试，再做真实 remote-ssh 验收。
部署结果至少记录配置版本、插件可用性、测试条数、Oil 注册行为和远端验收结论。

回滚只恢复本次代码和测试文件，并删除本次新增的模块文件。
配置恢复到 `c7272f56c742665461c49fb5460706a8373bc815` 后，新增键位和 wrapper 应全部失效。
workspaces.nvim 的数据文件可以保留。旧配置不会读取它，也不需要清理。
不要删除已有 Neovim 数据或 Mason 数据。远端回滚后重新 `:connect`，复述关键冒烟测试。

若实现形成单独提交，可 revert 该提交后重新部署。回滚仍应先通过 headless 冒烟测试。
