(local {: mt : call-at} (require :utils))

(local PKG {})

;;;;;;;;;;;;;; git ;;;;;;;;;;;;;;
(table.insert PKG (mt
    ["tpope/vim-fugitive"]
    :lazy true
    :event ["BufReadPost" "BufNewFile"]
    :cmd ["Git" "G" "Gedit" "Gsplit" "Gvsplit" "Gtabedit"
          "Gdiffsplit" "Gvdiffsplit" "Ghdiffsplit" "Gclog" "Glog"
          "Gcd" "Glcd" "Gwrite" "Gread" "Gremove" "Gmove"
          "Gbrowse" "GBrowse"]
    :keys [(mt ["<leader>gs" #(call-at :git-review :open-status)] :desc "Git Status")
           (mt ["<leader>gb" #(call-at :git-review :open-blame)] :desc "Git Blame")
           (mt ["<leader>gd" #(call-at :git-review :open-diff-index)] :desc "Diff vs Index")
           (mt ["<leader>gD" #(call-at :git-review :open-diff-ancestor)] :desc "Diff vs HEAD~1")]))

(table.insert PKG (mt
    ["rbong/vim-flog"]
    :lazy true
    :cmd ["Flog" "Flogsplit" "Floggit"]
    :dependencies ["tpope/vim-fugitive"]
    :init #(set vim.g.flog_write_commit_graph 0)
    :keys [(mt ["<leader>gl" #(call-at :git-review :open-graph)] :desc "Git Graph")
           (mt ["<leader>gL" #(call-at :git-review :open-file-graph)] :desc "File History Graph")
           (mt ["<leader>gr" #(call-at :git-review :select-repository)] :desc "Select Repository Graph")
           (mt ["<leader>gq" #(call-at :git-review :close)] :desc "Close Git View")]))

(table.insert PKG (mt
    ["airblade/vim-gitgutter"]
    :lazy true
    :event ["BufReadPost" "BufNewFile"]
    :init #(set vim.g.gitgutter_map_keys 0)))

PKG