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
;; Buffer-local maps require the current gitsigns on_attach API.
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
               (map :n "<leader>hd" #(gs.diffthis) "Diff vs base")
               (map :n "<leader>hD" #(gs.diffthis "~1") "Diff vs ~1")
               (map :n "<leader>hB" #(gs.reset_base false) "Reset diff base")
               (map :n "<leader>hs" #(gs.stage_hunk) "Toggle hunk staging")
               (map :n "<leader>hr" #(gs.reset_hunk) "Discard hunk")
               (map :n "<leader>hu" #(gs.undo_stage_hunk) "Undo hunk staging")
               (map :n "<leader>hS" #(gs.stage_buffer) "Stage buffer")
               (map :n "<leader>hU" #(gs.reset_buffer_index) "Unstage buffer")
               (map :n "<leader>hR" #(gs.reset_buffer) "Discard buffer changes")
               (map :n "<leader>gS" "<cmd>Gitsigns diff<cr>" "Gitsigns diff")
               (map :x "<leader>hs" #(gs.stage_hunk [(vim.fn.line ".") (vim.fn.line "v")]) "Toggle selection staging")
               (map :x "<leader>hr" #(gs.reset_hunk [(vim.fn.line ".") (vim.fn.line "v")]) "Discard selection")))}))

;; Repository-aware history and diff commands keep their context per tab.
(table.insert PKG (mt
    ["sindrets/diffview.nvim"]
    :lazy true
    :cmd ["DiffviewOpen" "DiffviewClose" "DiffviewFileHistory"
          "DiffviewToggleFiles" "DiffviewFocusFiles" "DiffviewRefresh"]
    :dependencies ["nvim-lua/plenary.nvim"]
    :config #(call-at :git-review :setup)
    :keys [(mt ["<leader>gr" #(call-at :git-review :select-repository)] :desc "Select Repository History")
           (mt ["<leader>gd" #(call-at :git-review :diff)] :desc "Diff Workspace vs Index")
           (mt ["<leader>gD" #(call-at :git-review :diff-upstream)] :desc "Diff Branch vs Upstream")
           (mt ["<leader>gh" #(call-at :git-review :current-file-history)] :desc "Current File History")
           (mt ["<leader>gH" #(call-at :git-review :current-repository-history)] :desc "Current Repository History")
           (mt ["<leader>gq" #(call-at :git-review :close)] :desc "Close Diff and Return")]))

;;;;;;;;;;;;;; workspaces ;;;;;;;;;;;;;;
(table.insert PKG (mt
    ["natecraddock/workspaces.nvim"]
    :commit "55a1eb6f5b72e07ee8333898254e113e927180ca"
    :lazy true
    :event "VeryLazy"
    :cmd ["WorkspacesAdd" "WorkspacesRemove" "WorkspacesRename"
          "WorkspacesList" "WorkspacesOpen"]
    :config #(call-at :workspace :setup)
    :keys [(mt ["<leader>fw" #(call-at :workspace :pick-workspaces)] :desc "Workspaces")
           (mt ["<leader>fW" "<cmd>WorkspacesAdd<cr>"] :desc "Add Workspace")]))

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
    :opts {:spec [(mt ["s"] :group "Surround")]}))

(table.insert PKG (mt
    ["folke/snacks.nvim"]
    :lazy false
    :priority 900
    :opts {
        :picker {:enable true} :input {:enable true}}
    :keys [
        (mt ["<leader>fb" #(call-at :snacks.picker :buffers)] :desc "Buffers")
        (mt ["<leader>ff" #(call-at :workspace :files)] :desc "Files")
        (mt ["<leader>fg" #(call-at :workspace :grep)] :desc "Grep")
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

;;;;;;;;;;;;;; remote ;;;;;;;;;;;;;;
;; 用 0.13 内置的 :connect 取代 remote-nvim.nvim (省掉 telescope 依赖)
;; :connect            菜单里选已发现的 nvim server (含 ssh 会话)
;; :connect ssh://host 远端有 nvim 且版本够就用, 否则自动装; 配置拷到 ~/.config/nvim-remote/
;; 断线后远端继续跑, 再 :connect ssh://host 接回; :detach! 让 UI 断开时远端不退出
;; 要求: 密钥登录 (ssh 走 BatchMode=yes, 不会提示输入密码)
(vim.keymap.set :n "<leader>rc" "<cmd>connect<cr>" {:desc "Remote: connect (menu)"})
(vim.keymap.set :n "<leader>rs"
  #(vim.ui.input {:prompt "ssh://host[:port] "}
     (lambda [input]
       (when (and input (~= input ""))
         (vim.cmd (.. "connect ssh://" input)))))
  {:desc "Remote: connect via ssh"})

PKG
