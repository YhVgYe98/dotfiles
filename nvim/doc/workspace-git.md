# Workspace 与 Git 集成

本文供维护 Neovim 配置的工程师使用。配置运行于本地和 `remote-ssh`，工作区与 Git 操作共用同一套键位。

## 组件与分工

- `natecraddock/workspaces.nvim` 管理命名工作区和 MRU（最近使用），固定到 `55a1eb6f5b72e07ee8333898254e113e927180ca`。
- `stevearc/oil.nvim` 浏览目录，并提供 `<leader>W` 的目录来源。
- `tpope/vim-fugitive` 负责 Git status、暂存、差异、blame 和提交对象。其命令按当前 buffer 定位仓库。
- `rbong/vim-flog` 依赖 fugitive，负责提交 graph 与文件历史。
- `airblade/vim-gitgutter` 只在 sign 列显示增加、修改和删除标志。`g:gitgutter_map_keys=0` 关闭全部默认操作键。
- Snacks 提供 workspace 和 repo picker，以及文件搜索和 grep。

Git 的 lazy spec 在 `nvim/fnl/plugins/git.fnl`，Oil 和 workspaces 的 spec 在 `nvim/fnl/plugins/workspace.fnl`。`nvim/fnl/plugins/extras.fnl` 保留 Snacks 等通用插件。`nvim/fnl/plugins/init.fnl` 按 ui、core、extras、git、workspace 的顺序聚合。配置不引入全仓 `lazy-lock.json`；workspaces 的固定 commit 由 spec 管理。

本配置不增加 Neogit、Lazygit、Telescope 或远端专用键位。Git 命令会修改工作区和 index，使用真实仓库前先核对当前文件。远端 LSP 仍由现有开关控制。

## Workspace 注册与状态

一个 workspace 是人工注册的根目录。SDK 根目录可以包含多个 Git 仓库，插件只保存 workspace 名称和根目录。不要在 SDK 子仓库中重复注册。

`<leader>W` 只在 Oil buffer 中注册 `oil.get_current_dir(0)` 返回的目录，名称为目录 basename。非 Oil buffer、空路径或不可用路径只显示 WARN，不回退到 cwd，也不切换 workspace。原生 `:WorkspacesAdd` 仍可手动注册当前目录；它不读取 Oil 当前目录。不要使用 `:WorkspacesAddDir` 批量注册 SDK 子目录。

`workspaces.setup()` 使用 `stdpath('data') .. '/workspaces'` 保存记录，设置 `cd_type='tab'`、`sort=true`、`mru_sort=true`、`auto_open=false` 和 `auto_dir=false`。`hooks.open(name, path)` 把 `workspace_name`、`workspace_root` 写入当前 `vim.t`，并清空 `workspace_repos` 与 `selected_repo`。本地和 `NVIM_APPNAME=nvim-remote` 各自使用独立的数据目录。测试不可读写真实 MRU。

workspace picker 每次调用 `workspaces.get()` 构造条目，确认时调用 `workspaces.open(name)`。`<C-y>` 先建 tab，再调用同一函数。打开前重读注册项并检查真实目录；打开后核对 hook 状态与 cwd。失败时恢复原 tab，关闭本次新 tab，发出 ERROR。picker 的 `file` 字段指向目录，供 Snacks 原生预览。

`<leader>ff` 和 `<leader>fg` 在有活动 workspace 时，以 `workspace_root` 为 Snacks 的 `cwd`；没有活动 workspace 时继续不带参数调用原 picker。搜索范围是整个根目录，不按单个仓库过滤。`<C-t>` 仍打开 Trouble。

## 仓库解析与 graph

`workspace.repos()` 首次使用时扫描 workspace 根目录。它识别 `.git` 目录和 `.git` 文件（包括 linked worktree、submodule），执行 `git rev-parse --show-toplevel --is-inside-work-tree` 验证，排除 bare 仓库。扫描继续深入父仓库，发现嵌套仓库；不进入 `.git`，也不跟随目录符号链接。路径经 `realpath` 去重后缓存于当前 tab 的 `workspace_repos`，切换 workspace 时清空。根仓库显示为 `.`，其他仓库显示相对路径；repo picker 仍为目录条目设置 `file=repo`，提供原生预览。

普通文件以 buffer 文件所在目录查找仓库。无文件名时查找 cwd。Oil buffer 名为 `oil:///.../`，不可按普通文件解析；`<leader>gl` 使用 `oil.get_current_dir(0)` 的浏览目录，Oil 未返回可用目录时才回退 cwd。找不到工作树就只提示，不打开 graph。

Flog 经 `FugitiveGitDir()` 读取当前 buffer 的仓库。包装函数先以 `git -C <repo> rev-parse --absolute-git-dir` 取得 Git 元数据目录，在新 tab 的空 buffer 设置 `b:git_dir`，然后执行 `:Flog -open-cmd=edit`。此方式不改变源 tab 的 cwd 或源 Oil buffer。Flog 在已建立的 tab 中打开 graph；`<leader>gq` 关闭 graph tab 并返回源 tab。若 tab 已只有一个，关闭 graph buffer。`:Flog` 打开失败时，包装函数关闭新 tab 并报错。

`<leader>gr` 使用 `workspace.repo-items()` 的条目打开 Snacks 选库器，确认后复用相同的 graph 入口。选库完全基于当前活动 workspace；没有仓库时提示错误。`<leader>gL` 只接受真实文件 buffer，执行 `:Flogsplit -path=%`，在当前 tab 的 split 显示该文件历史；Oil 或无文件 buffer 不打开文件历史。裸 `:Flog`、`:Flogsplit` 和 visual 行范围 `:Flog` 保持插件原生行为。

Flog 默认显示提交图与提交摘要。查看多行 message 可用 `:Flog -format=%s%n%b`；graph buffer 中 `g?` 显示帮助，`<CR>` 查看提交，`<C-N>`、`<C-P>` 跳转，`a` 切换全分支，`gx` 切图，`dd` 打开 diff，`gq` 退出。配置关闭 `g:flog_write_commit_graph`，避免首次查看历史改写临时或用户仓库的 commit-graph 文件；仓库已有的 commit-graph 仍由 Git 自行使用。

## Git 操作键位

| 模式 | 键位 | 动作 | 英文 desc |
| --- | --- | --- | --- |
| normal | `<leader>gs` | `:Git`，打开仓库 status | `Git Status` |
| normal | `<leader>gl` | 打开当前 buffer/Oil 所在仓库 graph | `Git Graph` |
| normal | `<leader>gL` | `:Flogsplit -path=%`，当前文件历史 | `File History Graph` |
| normal | `<leader>gb` | `:Git blame`，分屏显示逐行来源 | `Git Blame` |
| normal | `<leader>gd` | `:Gdiffsplit`，工作文件与 index 比较 | `Diff vs Index` |
| normal | `<leader>gD` | `:Gdiffsplit ~1`，工作文件与 HEAD 前一提交比较 | `Diff vs HEAD~1` |
| normal | `<leader>gr` | 从活动 workspace 选择仓库并打开 graph | `Select Repository Graph` |
| normal | `<leader>gq` | 关闭当前 graph split/tab 并返回 | `Close Git View` |

上表都是 normal 全局键。`<leader>h*` 和原 `]h`、`[h` 的 gitsigns 映射已释放；gitgutter 不设置操作键。fugitive、flog 的 buffer-local 原生映射不占这些全局键。

### Status 与暂存

在目标仓库文件中按 `<leader>gs`。`:Git` 的 status buffer 列出 staged、unstaged 和 untracked 文件。移到文件行按 `s` 暂存，按 `u` 取消暂存；`-` 切换暂存状态，`X` 丢弃工作区修改。按 `=` 展开 inline diff，`dd` 打开差异视图，`cc` 提交，`<CR>` 打开条目，`g?` 查看帮助。visual 选中差异行后按 `s` 可部分暂存。

取消暂存只改 index，工作文件内容保留。`X` 会丢弃工作区修改，执行前先确认路径和差异。`:Gdiffsplit` 使用 Vim diff，`do`/`dp` 可在 diff 窗口编辑和暂存；`:Gdiffsplit!` 支持三方合并。`:Git blame` 打开与源文件滚动绑定的垂直分屏。其他命令如 `:Gedit`、`:Gclog`、`:Gcd`、`:Glcd` 由 fugitive 提供。

gitgutter 只显示 `+`、`~`、`_` 等标志，不提供预览、hunk 暂存、重置或选择任意 commit 为比较基线。`signcolumn=yes` 与 `updatetime=250` 已在基础配置启用。需要暂存或浏览差异时使用 fugitive；需要历史时使用 flog。

## 自动测试与隔离

在 `dotfiles/nvim` 下运行。复制完整配置及已有 lazy 插件到受控临时 XDG 根；提前把 vim-fugitive、vim-flog、vim-gitgutter 克隆进隔离 lazy 目录。也复制 `fennel-1.6.1.lua` 和 site parser，避免启动时下载或构建影响 cold 结果。不要把配置改为指向源码的符号链接。使用独立 state/cache、`NVIM_NO_LSP=1`、`unset NVIM_APPNAME`，显式 `-u` 加载副本 `init.lua`。

```bash
cd /home/yang-work/dotfiles/nvim
tmp=$(mktemp -d /tmp/nvim-workspace-git-XXXXXX)
mkdir -p "$tmp/config" "$tmp/data/nvim/lazy"
cp -a . "$tmp/config/nvim"
for dir in /home/yang-work/.local/share/nvim/lazy/*/; do
  cp -a "$dir" "$tmp/data/nvim/lazy/$(basename "$dir")"
done
cp -a /home/yang-work/.local/share/nvim/site "$tmp/data/nvim/site"
cp -a /home/yang-work/.local/share/nvim/fennel-1.6.1.lua "$tmp/data/nvim/"
git clone https://github.com/tpope/vim-fugitive "$tmp/data/nvim/lazy/vim-fugitive"
git clone https://github.com/rbong/vim-flog "$tmp/data/nvim/lazy/vim-flog"
git clone https://github.com/airblade/vim-gitgutter "$tmp/data/nvim/lazy/vim-gitgutter"
export XDG_CONFIG_HOME="$tmp/config" XDG_DATA_HOME="$tmp/data"
export XDG_STATE_HOME="$tmp/state" XDG_CACHE_HOME="$tmp/cache" NVIM_NO_LSP=1
unset NVIM_APPNAME
for round in cold warm; do
  for spec in review config workspace; do
    nvim --headless -u "$tmp/config/nvim/init.lua" \
      -c "luafile test/${spec}_spec.lua" -c 'qa!'
  done
done
# 确认每条 TEST PASS 与退出码，然后清理受控临时根。
```

`review_spec.lua` 使用临时 Git 仓库，验证 fugitive 原生 s/u、diff、blame，flog graph/文件历史、多行 message，Oil 和 workspace 选库，以及 gitgutter signs 与禁用操作键。`config_spec.lua` 断言三个新 Git spec 注册、旧 spec 未注册、workspaces commit 不变。`workspace_spec.lua` 保留 Oil 注册、MRU 隔离、picker 与仓库发现回归。每条测试都检查 `TEST PASS` 和 RC；不得只凭进程退出码判断成功。

隔离副本的首次 cold 与同根 warm 回归：review 各 `TEST PASS: 24 checks`，config 各 `TEST PASS: 10 checks`，workspace 各 `TEST PASS: 15 checks`，六次 RC 均为 0。`git diff --check` RC 为 0。测试不写真实 MRU、插件目录或源码 `lazy-lock.json`。

## 真实 remote-ssh 验收

以下为后续人工验收步骤，尚未执行。远端部署同版配置，进程保持 `NVIM_APPNAME=nvim-remote`；以现有 `:connect ssh://host[:port]` 接入，勿启动替代服务。

1. 本地和远端各在 Oil 中用 `<leader>W` 注册浏览目录，再用 `<leader>fw` 打开 workspace；检查 MRU 和 tab cwd 不串端。
2. 在两个 tab 中测试 `<leader>ff`、`<leader>fg` 的 workspace 搜索边界，以及无 workspace 时的原始行为。
3. 在多仓库工作区按 `<leader>gr` 选嵌套仓库；在 Oil 浏览另一个仓库时按 `<leader>gl`。两次 graph 都应显示目标仓库的提交。
4. 在临时仓库文件中实测 `<leader>gs` 的 `s`/`u`、`<leader>gd`/`gD`、`<leader>gb` 和 `<leader>gL`；交叉核对 `git status --short`。
5. 修改已跟踪文件，确认 sign 列标志出现，且 gitgutter 不接管操作键。关闭 graph 后确认回到源 tab。
6. 检查远端 LSP 保持关闭，`<C-t>` 的 Trouble 动作与 workspace picker 的 `<C-y>` 均未变化。

这些操作只在临时仓库执行，不要改真实 SDK 的 index。自动化的 `NVIM_APPNAME` 与 `:connect` 断言不代表真实 SSH UI 已验收。部署前记录配置版本，确认远端也安装了三个新插件及固定 commit 的 workspaces.nvim。回滚时只恢复本次配置、测试和文档的变更；保留已有 workspaces MRU 与 Neovim 数据。