(local {
    : set-opts
    : mt
    : req-at
    : call-at}
(require :utils))


(local PKG {})

;;;;;;;;;; which-key ;;;;;;;;;;;;;;
(table.insert PKG (mt
    ["folke/which-key.nvim"]
    :lazy true
    :event "VeryLazy"
    :opts {}
    :keys [(mt ["<leader>?" #(call-at :which-key :show {:global false})]
           :desc "Buffer Local Keymaps (which-key)")]))

;;;;;;;;;;;;;; directory ;;;;;;;;;;;;;;
(set vim.g.loaded_netrw 1)
(set vim.g.loaded_netrwPlugin 1)
(table.insert PKG (mt
    ["stevearc/oil.nvim"]
    :lazy false
    :dependencies ["nvim-mini/mini.icons" "nvim-tree/nvim-web-devicons"]
    :cmd ["Oil"]
    :keys [(mt ["-" "<cmd>Oil<cr>"] :desc "Open parent directory")]
    :opts {:default_file_explorer true
           :columns ["permissions" "size" "mtime" "icon"]}))

;;;;;;;;;;;;;; git ;;;;;;;;;;;;;;
;; 键位必须建在 on_attach 里: 新版 gitsigns 不再自带默认映射
(table.insert PKG (mt
    ["lewis6991/gitsigns.nvim"]
    :lazy true
    :event "VeryLazy"
    :opts {:word_diff true
           :on_attach (lambda [buf]
             (let [gs (require :gitsigns)
                   map (lambda [mode lhs rhs desc]
                         (vim.keymap.set mode lhs rhs
                                         {:buffer buf :desc desc}))]
               (map :n "]h" #(gs.nav_hunk :next) "Next hunk")
               (map :n "[h" #(gs.nav_hunk :prev) "Prev hunk")
               (map :n "<leader>hp" #(gs.preview_hunk_inline) "Preview hunk inline")
               (map :n "<leader>hP" #(gs.preview_hunk) "Preview hunk float")
               (map :n "<leader>hb" #(gs.blame_line) "Blame line")
               (map :n "<leader>hd" #(gs.diffthis) "Diff vs index")
               (map :n "<leader>hD" #(gs.diffthis "~1") "Diff vs ~1")
               (map :n "<leader>hs" #(gs.stage_hunk) "Stage hunk")
               (map :n "<leader>hr" #(gs.reset_hunk) "Reset hunk")
               (map :n "<leader>hu" #(gs.undo_stage_hunk) "Undo stage hunk")
               (map :n "<leader>hS" #(gs.stage_buffer) "Stage buffer")
               (map :n "<leader>hR" #(gs.reset_buffer) "Reset buffer")
               (map :x "<leader>hs" #(gs.stage_hunk [(vim.fn.line ".") (vim.fn.line "v")]) "Stage selection")
               (map :x "<leader>hr" #(gs.reset_hunk [(vim.fn.line ".") (vim.fn.line "v")]) "Reset selection")))}))

;; 分支/提交级 diff: 工作区 vs 索引, 分支 vs 上游, 单文件历史
(table.insert PKG (mt
    ["sindrets/diffview.nvim"]
    :lazy true
    :cmd ["DiffviewOpen" "DiffviewClose" "DiffviewFileHistory"
          "DiffviewToggleFiles" "DiffviewFocusFiles" "DiffviewRefresh"]
    :dependencies ["nvim-lua/plenary.nvim"]
    :keys [(mt ["<leader>gd" "<cmd>DiffviewOpen<cr>"] :desc "Diff: 工作区 vs 索引")
           (mt ["<leader>gD" "<cmd>DiffviewOpen origin/master...HEAD<cr>"] :desc "Diff: 分支 vs 上游")
           (mt ["<leader>gh" "<cmd>DiffviewFileHistory %<cr>"] :desc "Diff: 当前文件历史")
           (mt ["<leader>gH" "<cmd>DiffviewFileHistory<cr>"] :desc "Diff: 全仓库历史")
           (mt ["<leader>gq" "<cmd>DiffviewClose<cr>"] :desc "Diff: 关闭")]))

;;;;;;;;;;;;;; utils ;;;;;;;;;;;;;;
(table.insert PKG (mt
    ["nvim-mini/mini.nvim"]
    :lazy true
    :event "VeryLazy"
    :config #(do
        (call-at :mini.ai :setup)
        (call-at :mini.comment :setup)
        (call-at :mini.surround :setup))))

(table.insert PKG (mt
    ["folke/which-key.nvim"]
    :optional true
    :opts [(mt ["s"] :group "Surround")]))

(table.insert PKG (mt
    ["folke/snacks.nvim"]
    :lazy false
    :priority 900
    :opts {
        :picker {:enable true} :input {:enable true}}
    :keys [
        (mt ["<leader>fb" #(call-at :snacks.picker :buffers)] :desc "Buffers")
        (mt ["<leader>ff" #(call-at :snacks.picker :files)] :desc "Files")
        (mt ["<leader>fg" #(call-at :snacks.picker :grep)] :desc "Grep")
        (mt ["<leader>fr" #(call-at :snacks.picker :recent)] :desc "Recent")
        (mt ["<leader>fk" #(call-at :snacks.picker :keymaps)] :desc "Keymaps")
        (mt ["<leader>fh" #(call-at :snacks.picker :help)] :desc "Help")]))

;;;;;;;;;;;;;; img-clip ;;;;;;;;;;;;;;
;; 从系统剪贴板粘贴图片, 自动存文件 + 插入链接模板
;; 支持 markdown / org / tex / typst / html 等 (内置默认模板, 无需逐个配置)
(table.insert PKG (mt
    ["HakonHarnes/img-clip.nvim"]
    :lazy true
    :opts {:default {:dir_path "assets"                     ; 图片保存目录 (相对当前文件)
                     :file_name "%Y-%m-%d-%H-%M-%S"         ; 时间戳文件名
                     :relative_to_current_file true         ; dir_path 相对当前文件而非 cwd
                     :prompt_for_file_name false}}          ; 不提示输入文件名, 用时间戳
    :keys [(mt ["<leader>pi" "<cmd>PasteImage<cr>"] :desc "Paste image from clipboard")]))

;;;;;;;;;;;;;; remote-nvim ;;;;;;;;;;;;;;
;; VSCode 式 SSH 远程开发: 远端装独立 nvim + 同步本地 config, 跑 headless server, 本地 TUI 连接
;; 命令: :RemoteStart / :RemoteStop / :RemoteInfo / :RemoteCleanup / :RemoteConfigDel / :RemoteLog
;; 首次连接远端会: 装 nvim release → 同步本地 config → lazy 联网装插件 → mason 联网装 LSP server
;; 默认配置即等同于 VSCode Remote-SSH 的远端 bootstrap 行为
(table.insert PKG (mt
    ["amitds1997/remote-nvim.nvim"]
    :version "*"
    :lazy true
    :cmd ["RemoteStart" "RemoteStop" "RemoteInfo"
          "RemoteCleanup" "RemoteConfigDel" "RemoteLog"]
    :dependencies ["nvim-lua/plenary.nvim"
                   "MunifTanjim/nui.nvim"
                   "nvim-telescope/telescope.nvim"]
    :keys [(mt ["<leader>rs" "<cmd>RemoteStart<cr>"]    :desc "Remote: Start")
           (mt ["<leader>rS" "<cmd>RemoteStop<cr>"]     :desc "Remote: Stop")
           (mt ["<leader>ri" "<cmd>RemoteInfo<cr>"]     :desc "Remote: Info")
           (mt ["<leader>rC" "<cmd>RemoteCleanup<cr>"]  :desc "Remote: Cleanup")
           (mt ["<leader>rl" "<cmd>RemoteLog<cr>"]      :desc "Remote: Log")]
    :opts {}))

PKG
