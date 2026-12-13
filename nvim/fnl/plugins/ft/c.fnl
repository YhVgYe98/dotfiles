(local {
    : set-opts
    : mt
    : req-at
    : call-at}
(require :utils))

(local PKG {})

;;;;;;;;;; treesitter ;;;;;;;;;;;;;;
(table.insert PKG (mt
    ["romus204/tree-sitter-manager.nvim"]
    :optional true
    :opts {:ensure_installed ["c" "cpp"]}))

;;;;;;;;;; lsp ;;;;;;;;;;;;;;
(table.insert PKG (mt
    ["williamboman/mason-lspconfig.nvim"]
    :optional true
    :opts {:ensure_installed ["clangd"]}))

;;;;;;;;;; dap ;;;;;;;;;;;;;;
(table.insert PKG (mt
    ["jay-babu/mason-nvim-dap.nvim"]
    :optional true
    :opts {
        :ensure_installed ["codelldb"]
        :handlers {
            :c #(call-at :mason-nvim-dap :default_setup $)
            :cpp #(call-at :mason-nvim-dap :default_setup $)}}))

;;;;;;;;;;;;;; formatter ;;;;;;;;;;;;;;
(table.insert PKG (mt
    ["stevearc/conform.nvim"]
    :optional true
    :opts {
        :formatters_by_ft {
            :c ["clang-format"]
            :cpp ["clang-format"]}}))

;;;;;;;;;;;;;; linter ;;;;;;;;;;;;;;
;; NVIM_NO_LINT=1 时关掉 (公共服务器上 kernel fork 没有 compile_commands.json, clang-tidy 只会误报)
(local lint-on (not (= vim.env.NVIM_NO_LINT "1")))

(table.insert PKG (mt
       ["mfussenegger/nvim-lint"]
       :optional true
       :opts {
           :linters_by_ft {
               :c (if lint-on ["clangtidy"] [])
               :cpp (if lint-on ["clangtidy"] [])
           }}))

;;;;;;;;;; tags / 无 LSP 的符号跳转 ;;;;;;;;;;;;;;
;; kernel: make tags 生成顶层 tags, make cscope 生成 cscope.out
;; 'tags' 用 ";" 向上查找; 没有 LSP 时 gd 退回 tags
(fn setup-c-buffer []
  (set vim.bo.tags "tags,./tags;")
  (pcall vim.cmd "silent! cs add cscope.out")
  (vim.keymap.set :n "gd"
    #(if (> (length (vim.lsp.get_clients {:bufnr 0})) 0)
         (vim.lsp.buf.definition)
         (let [word (vim.fn.expand :<cword>)]
           (when (not (pcall vim.cmd.tj word))
             (vim.notify (.. "找不到 tag: " word) vim.log.levels.WARN))))
    {:buffer 0 :desc "Goto definition (LSP / tags)"}))

(vim.api.nvim_create_autocmd "FileType" {
    :group (vim.api.nvim_create_augroup "UserCTags" {:clear true})
    :pattern ["c" "cpp"]
    :callback setup-c-buffer
    :desc "C: tags + gd 兜底"})

;; LSP attach 时会重绑 gd, 这里在其后覆盖回带兜底的版本
(vim.api.nvim_create_autocmd "LspAttach" {
    :group (vim.api.nvim_create_augroup "UserCTagsLsp" {:clear true})
    :callback #(when (vim.tbl_contains ["c" "cpp"] vim.bo.filetype)
                 (setup-c-buffer))
    :desc "C: LSP attach 后修正 gd"})
PKG
