(local {
    : mt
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

;; 有工作区时把 Snacks picker 限定到工作区根目录
(lambda picker-call [method]
  (if vim.t.workspace_root
      (call-at :snacks.picker method {:cwd vim.t.workspace_root})
      (call-at :snacks.picker method)))

(table.insert PKG (mt
    ["folke/snacks.nvim"]
    :lazy false
    :priority 900
    :opts {
        :picker {:enable true} :input {:enable true}}
    :keys [
        (mt ["<leader>fb" #(call-at :snacks.picker :buffers)] :desc "Buffers")
        (mt ["<leader>ff" #(picker-call :files)] :desc "Files")
        (mt ["<leader>fg" #(picker-call :grep)] :desc "Grep")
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
