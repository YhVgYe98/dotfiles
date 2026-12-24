(local {: mt : call-at} (require :utils))

(local PKG {})

;; Diff review layout for vimdiff and Gitsigns' internal diff.
(set vim.opt.diffopt "internal,filler,closeoff,indent-heuristic,algorithm:histogram,inline:char,linematch:60,context:8")

;; ]] / [[ jump between changes in diff code windows: native ]c/[c for vimdiff and
;; Fugitive panes, Gitsigns' hunk navigation for its unified view; elsewhere keep
;; Vim's built-in section motions.
(local change-motion
  (fn [next? fallback]
    (let [direction (if next? "next" "prev")
          native (if next? "]c" "[c")]
      (fn []
        (if vim.wo.diff
            native
            (let [unified (. package.loaded :gitsigns.unified)]
              (if (and unified unified.get_view (unified.get_view))
                  (.. "<Cmd>Gitsigns nav_hunk " direction " wrap=false<CR>")
                  fallback)))))))
(vim.keymap.set :n "]]" (change-motion true "]]") {:expr true :desc "Next change or section"})
(vim.keymap.set :n "[[" (change-motion false "[[") {:expr true :desc "Previous change or section"})

;;;;;;;;;;;;;; git actions ;;;;;;;;;;;;;;
(lambda notify [message]
  (vim.notify message vim.log.levels.ERROR))

(lambda git-run [dir args]
  (let [process (vim.system (vim.list_extend ["git" "-C" dir] args) {:text true})]
    (process:wait)))

(lambda resolve-full-rev [repo rev]
  (let [result (git-run repo ["rev-parse" "--verify" (.. rev "^{commit}")])
        value (vim.trim (or result.stdout ""))]
    (when (and (= result.code 0) (not= value "")) value)))

(lambda repo-at [dir]
  (let [process (vim.system ["git" "-C" dir "rev-parse" "--show-toplevel"
                             "--is-inside-work-tree"] {:text true})
        result (process:wait)
        lines (vim.split (or result.stdout "") "\n" {:trimempty true})]
    (when (and (= result.code 0) (= (. lines 2) "true"))
      (vim.uv.fs_realpath (. lines 1)))))

;;;;;;;;;;;;;; repository discovery ;;;;;;;;;;;;;;
(lambda discover-repos [root]
  (let [repos {}
        seen {}]
    (var scan nil)
    (set scan (lambda [dir]
      (let [git-path (vim.fs.joinpath dir ".git")
            git-stat (vim.uv.fs_lstat git-path)]
        (when (and git-stat (or (= git-stat.type "directory") (= git-stat.type "file")))
          (let [repo (repo-at dir)]
            (when (and repo (not (. seen repo)))
              (tset seen repo true)
              (table.insert repos repo)))))
      (each [name kind (vim.fs.dir dir)]
        (when (and (= kind "directory") (not= name ".git"))
          (scan (vim.fs.joinpath dir name))))))
    (scan root)
    (table.sort repos (lambda [a b]
      (if (= a root) true
          (= b root) false
          (< a b))))
    repos))

(lambda repos []
  (when vim.t.workspace_root
    (when (not vim.t.workspace_repos)
      (tset vim.t :workspace_repos (discover-repos vim.t.workspace_root)))
    vim.t.workspace_repos))

(lambda repo-items []
  (let [root vim.t.workspace_root]
    (icollect [_ repo (ipairs (or (repos) {}))]
      (let [label (if (= repo root) "." (or (vim.fs.relpath root repo) repo))]
        {:text label :repo repo :file repo}))))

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

(lambda real-file? []
  (let [name (vim.api.nvim_buf_get_name 0)]
    (and (not= vim.bo.filetype "oil")
         (not= name "")
         (= vim.bo.buftype "")
         (not (name:match "^%a+://")))))

(lambda require-file-buffer [message]
  (if (real-file?)
      true
      (do (notify message) false)))

(lambda git-dir-at [repo]
  (let [process (vim.system ["git" "-C" repo "rev-parse" "--absolute-git-dir"] {:text true})
        result (process:wait)]
    (when (= result.code 0)
      (vim.trim (or result.stdout "")))))

;; Fugitive detects Oil buffers by cwd, not by the browsed directory.
;; Set b:git_dir on a fresh tab so commands target the resolved repository.
(lambda run-in-repo-tab [repo command fail-prefix]
  (let [git-dir (git-dir-at repo)]
    (if (or (not git-dir) (= git-dir ""))
        (notify "Failed to resolve the Git directory")
        (let [origin (vim.api.nvim_get_current_tabpage)]
          (vim.cmd.tabnew)
          (let [blank (vim.api.nvim_get_current_win)]
            (tset vim.b :git_dir git-dir)
            (let [(ok err) (pcall #(vim.cmd command))]
              (if (not ok)
                  (do
                    (vim.cmd.tabclose)
                    (when (vim.api.nvim_tabpage_is_valid origin)
                      (vim.api.nvim_set_current_tabpage origin))
                    (notify (.. fail-prefix err)))
                  (when (and (vim.api.nvim_win_is_valid blank)
                             (not= (vim.api.nvim_get_current_win) blank))
                    (vim.api.nvim_win_close blank true)))))))))

(lambda open-repository [repo]
  (run-in-repo-tab repo "Flog -open-cmd=edit -all" "Failed to open Git graph: "))

(lambda open-graph []
  (let [repo (current-repo)]
    (when repo (open-repository repo))))

(lambda open-git-status []
  (let [(ok err) (pcall #(vim.cmd "Git"))]
    (when (not ok)
      (notify (.. "Failed to open Git status: " err)))))

(lambda open-status []
  (if (and vim.b.git_dir (not= vim.b.git_dir ""))
      (open-git-status)
      (let [repo (current-repo)]
        (when repo
          (if (= vim.bo.filetype "oil")
              (run-in-repo-tab repo "Git" "Failed to open Git status: ")
              (open-git-status))))))

(lambda open-blame []
  (when (require-file-buffer "Blame needs a file buffer; open a file first")
    (when (current-repo)
      (let [(ok err) (pcall #(vim.cmd "Git blame --date=relative"))]
        (when (not ok)
          (notify (.. "Failed to open blame: " err)))))))

(lambda open-diff [command missing-message]
  (when (require-file-buffer missing-message)
    (when (current-repo)
      (let [(ok err) (pcall #(vim.cmd command))]
        (when (not ok)
          (notify (.. "Failed to open diff: " err)))))))

(lambda open-diff-index []
  (open-diff "Gdiffsplit" "Diff vs index needs a file buffer; open a file first"))

(lambda open-diff-ancestor []
  (open-diff "Gvdiffsplit !~1" "Diff vs HEAD~1 needs a file buffer; open a file first"))

(lambda open-file-graph []
  (if (= vim.bo.filetype "oil")
      (notify "File history needs a file buffer; open a file first, or use gl for the repository graph")
      (if (not (real-file?))
          (notify "Current buffer has no file history")
          (when (current-repo)
            (let [(ok err) (pcall #(vim.cmd "Flogsplit -path=%"))]
              (when (not ok)
                (notify (.. "Failed to open file history: " err))))))))

(lambda select-repository []
  (let [items (repo-items)]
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

;;;;;;;;;;;;;; review ;;;;;;;;;;;;;;

;; The floggraph buffer's cwd is the repository root; do not rely on b:git_dir.
;; flog#Format('%H') returns the abbreviated hash under the cursor; an empty hash means there is no commit to review.
(lambda reviewed-commit []
  (let [short ((. vim.fn "flog#Format") "%H")]
    (if (or (not short) (= short ""))
        (do (notify "Graph has no commits") nil)
        (let [repo (vim.fn.getcwd)
              selected (resolve-full-rev repo short)]
          (if (not selected)
              (do (notify "Unable to resolve the selected commit") nil)
              selected)))))

(lambda ancestor? [repo selected head]
  (let [result (git-run repo ["merge-base" "--is-ancestor" selected head])]
    (if (= result.code 0)
        true
        (if (= result.code 1)
            false
            nil))))

(lambda open-commit []
  (let [selected (reviewed-commit)]
    (when selected
      (let [repo (vim.fn.getcwd)
            base (resolve-full-rev repo (.. selected "^1"))
            (ok err) (pcall #(call-at :commit-review :open
                                      {:repo repo
                                       :target selected
                                       :base base
                                       :is_range false}))]
        (when (not ok)
          (notify (.. "Failed to open commit review: " (tostring err))))))))

(lambda open-range []
  (let [selected (reviewed-commit)]
    (when selected
      (let [repo (vim.fn.getcwd)
            head (resolve-full-rev repo "HEAD")]
        (if (not head)
            (notify "Unable to resolve HEAD")
            (let [related (ancestor? repo selected head)]
              (if (= related false)
                  (notify "Selected commit is not an ancestor of HEAD")
                  (= related nil)
                  (notify "Unable to check whether the selected commit is an ancestor of HEAD")
                  (let [parent (resolve-full-rev repo (.. selected "^1"))]
                    (if (and (not parent) (not= selected head))
                        (notify "Range review from the root commit requires it to be HEAD")
                        (let [(ok err) (pcall #(call-at :commit-review :open
                                                       {:repo repo
                                                        :target head
                                                        :base parent
                                                        :is_range true}))]
                          (when (not ok)
                            (notify (.. "Failed to open commit review: " (tostring err))))))))))))))

(lambda close []
  (if (not= vim.bo.filetype "floggraph")
      (notify "Current buffer is not a Git graph")
      (if (> (length (vim.api.nvim_tabpage_list_wins (vim.api.nvim_get_current_tabpage))) 1)
          (vim.cmd.close)
          (> (length (vim.api.nvim_list_tabpages)) 1)
          (vim.cmd.tabclose)
          (vim.cmd.bdelete))))

;;;;;;;;;;;;;; git ;;;;;;;;;;;;;;
(table.insert PKG (mt
    ["tpope/vim-fugitive"]
    :lazy true
    :event ["BufReadPost" "BufNewFile"]
    :cmd ["Git" "G" "Gedit" "Gsplit" "Gvsplit" "Gtabedit"
          "Gdiffsplit" "Gvdiffsplit" "Ghdiffsplit" "Gclog" "Glog"
          "Gcd" "Glcd" "Gwrite" "Gread" "Gremove" "Gmove"
          "Gbrowse" "GBrowse"]
    :keys [(mt ["<leader>gs" open-status] :desc "Git Status")
           (mt ["<leader>gb" open-blame] :desc "Git Blame")
           (mt ["<leader>gd" open-diff-index] :desc "Diff vs Index")
           (mt ["<leader>gD" open-diff-ancestor] :desc "Diff vs HEAD~1")]))

;; Flog renders commit bodies as multiline rows; add <CR>/R review keys and keep native =, dd, a and gq.
(lambda setup-flog []
  (set vim.g.flog_write_commit_graph 0)
  ;; Upstream dynamic branch highlighting crashes when expanding a multiline commit on nvim 0.13.
  (set vim.g.flog_enable_dynamic_branch_hl 0)
  (set vim.g.flog_default_opts {:format "%ad [%h] {%an}%d %s%+b"
                                :default_collapsed true})
  (vim.api.nvim_create_autocmd "FileType"
    {:pattern "floggraph"
     :callback #(do
                  (vim.keymap.set :n "<CR>" open-commit
                                  {:buffer true :desc "Review Commit"})
                  (vim.keymap.set :n "R" open-range
                                  {:buffer true :desc "Review Range to HEAD"}))}))

(table.insert PKG (mt
    ["rbong/vim-flog"]
    :lazy true
    :cmd ["Flog" "Flogsplit" "Floggit"]
    :dependencies ["tpope/vim-fugitive"]
    :init setup-flog
    :keys [(mt ["<leader>gl" open-graph] :desc "Git Graph")
           (mt ["<leader>gL" open-file-graph] :desc "File History Graph")
           (mt ["<leader>gr" select-repository] :desc "Select Repository Graph")
           (mt ["<leader>gq" close] :desc "Close Git View")]))

(table.insert PKG (mt
    ["lewis6991/gitsigns.nvim"]
    :lazy true
    :event ["BufReadPre" "BufNewFile"]
    :cmd ["Gitsigns"]
    :opts {:signcolumn true
           :numhl false
           :linehl false
           :culhl false
           :current_line_blame true
           :word_diff false}))

PKG
