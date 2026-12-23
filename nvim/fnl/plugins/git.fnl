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
    :keys [(mt ["<leader>gs" "<cmd>Git<cr>"] :desc "Git Status")
           (mt ["<leader>gb" "<cmd>Git blame<cr>"] :desc "Git Blame")
           (mt ["<leader>gd" "<cmd>Gdiffsplit<cr>"] :desc "Diff vs Index")
           (mt ["<leader>gD" "<cmd>Gdiffsplit ~1<cr>"] :desc "Diff vs HEAD~1")]))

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