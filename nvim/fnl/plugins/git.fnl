(local {: mt : call-at} (require :utils))

(local PKG {})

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

PKG
