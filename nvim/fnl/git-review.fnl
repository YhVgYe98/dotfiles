(local {: call-at} (require :utils))

(local M {})

(lambda notify [message]
  (vim.notify message vim.log.levels.ERROR))

(lambda repo-at [dir]
  (let [process (vim.system ["git" "-C" dir "rev-parse" "--show-toplevel"
                             "--is-inside-work-tree"] {:text true})
        result (process:wait)
        lines (vim.split (or result.stdout "") "\n" {:trimempty true})]
    (when (and (= result.code 0) (= (. lines 2) "true"))
      (vim.uv.fs_realpath (. lines 1)))))

(lambda current-repo []
  (let [name (vim.api.nvim_buf_get_name 0)
        dir (if (= vim.bo.filetype "oil")
                (let [oil-dir (call-at :oil :get_current_dir 0)]
                  (if (and oil-dir (not= oil-dir ""))
                      oil-dir
                      (vim.fn.getcwd)))
                (if (= name "") (vim.fn.getcwd) (vim.fs.dirname (vim.fn.fnamemodify name ":p"))))
        repo (repo-at dir)]
    (when (not repo) (notify "Current buffer is not in a Git worktree"))
    repo))

(lambda git-dir-at [repo]
  (let [process (vim.system ["git" "-C" repo "rev-parse" "--absolute-git-dir"] {:text true})
        result (process:wait)]
    (when (= result.code 0)
      (vim.trim (or result.stdout "")))))

;; Fugitive detects Oil buffers by cwd, not by the browsed directory.
;; Set b:git_dir on a fresh tab so :Flog graphs the resolved repository.
(lambda open-repository [repo]
  (let [git-dir (git-dir-at repo)]
    (if (or (not git-dir) (= git-dir ""))
        (notify "Failed to resolve the Git directory")
        (let [origin (vim.api.nvim_get_current_tabpage)]
          (vim.cmd.tabnew)
          (tset vim.b :git_dir git-dir)
          (let [(ok err) (pcall #(vim.cmd "Flog -open-cmd=edit"))]
            (when (not ok)
              (vim.cmd.tabclose)
              (when (vim.api.nvim_tabpage_is_valid origin)
                (vim.api.nvim_set_current_tabpage origin))
              (notify (.. "Failed to open Git graph: " err))))))))

(lambda open-graph []
  (let [repo (current-repo)]
    (when repo (open-repository repo))))

(lambda open-file-graph []
  (let [name (vim.api.nvim_buf_get_name 0)]
    (if (or (= name "") (not= vim.bo.buftype "") (name:match "^%a+://"))
        (notify "Current buffer has no file history")
        (if (repo-at (vim.fs.dirname (vim.fn.fnamemodify name ":p")))
            (let [(ok err) (pcall #(vim.cmd "Flogsplit -path=%"))]
              (when (not ok)
                (notify (.. "Failed to open file history: " err))))
            (notify "Current file is not in a Git worktree")))))

(lambda select-repository []
  (let [items (call-at :workspace :repo-items)]
    (if (= (length items) 0)
        (notify "No Git worktrees found in the active workspace")
        (call-at :snacks.picker :pick
          {:title "Repository Graph"
           :items items
           :format (lambda [item] [[item.text]])
           :confirm {:desc "Open Repository Graph"
                     :action (lambda [picker item]
                               (picker:close)
                               (when item
                                 (vim.schedule #(open-repository item.repo))))}}))))

(lambda close []
  (if (not= vim.bo.filetype "floggraph")
      (notify "Current buffer is not a Git graph")
      (if (> (length (vim.api.nvim_tabpage_list_wins (vim.api.nvim_get_current_tabpage))) 1)
          (vim.cmd.close)
          (> (length (vim.api.nvim_list_tabpages)) 1)
          (vim.cmd.tabclose)
          (vim.cmd.bdelete))))

(set M.open-graph open-graph)
(set M.open-file-graph open-file-graph)
(set M.select-repository select-repository)
(set M.close close)

M