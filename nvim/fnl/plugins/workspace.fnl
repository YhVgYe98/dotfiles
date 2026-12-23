(local {: mt : call-at} (require :utils))

(local PKG {})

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

;;;;;;;;;;;;;; workspaces ;;;;;;;;;;;;;;
(table.insert PKG (mt
    ["natecraddock/workspaces.nvim"]
    :commit "55a1eb6f5b72e07ee8333898254e113e927180ca"
    :lazy true
    :init #(when (= vim.g.workspace_remote_hosts nil)
             (set vim.g.workspace_remote_hosts ["server"]))
    :event "VeryLazy"
    :cmd ["WorkspacesAdd" "WorkspacesRemove" "WorkspacesRename"
          "WorkspacesList" "WorkspacesOpen"]
    :config #(call-at :workspace :setup)
    :keys [(mt ["<leader>fw" #(call-at :workspace :pick-workspaces)] :desc "Workspaces")
           (mt ["<leader>W" #(call-at :workspace :add-oil-dir)] :desc "Add Oil Workspace")]))

PKG
