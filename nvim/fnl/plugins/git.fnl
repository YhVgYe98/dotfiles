(local {: mt : call-at} (require :utils))

(local PKG {})

;; Diff review layout for vimdiff and the unified Fugitive diff tabs.
(set vim.opt.diffopt "internal,filler,closeoff,indent-heuristic,algorithm:histogram,inline:char,linematch:60,context:8,iwhite")

;; ]] / [[ jump between changes in diff code windows: native ]c/[c for vimdiff and
;; Fugitive panes; elsewhere keep Vim's built-in section motions.
(local change-motion
  (fn [next? fallback]
    (let [native (if next? "]c" "[c")]
      (fn []
        (if vim.wo.diff
            native
            fallback)))))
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

(lambda git-object-exists? [repo spec]
  (let [result (git-run repo ["cat-file" "-e" spec])]
    (= result.code 0)))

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

(lambda repo-from-git-dir []
  (let [raw vim.b.git_dir]
    (when (and raw (not= raw ""))
      (let [expanded (vim.fn.fnamemodify raw ":p")
            git-dir (expanded:match "^(.-)/*$")
            base (vim.fs.basename git-dir)
            candidate (if (= base ".git")
                        (vim.fs.dirname git-dir)
                        (let [pointer (vim.fs.joinpath git-dir "gitdir")
                              stat (vim.uv.fs_lstat pointer)]
                          (when (and stat (= stat.type "file"))
                            (let [f (io.open pointer "r")]
                              (when f
                                (let [line (f:read "*l")]
                                  (f:close)
                                  (when line
                                    (let [target (vim.trim line)]
                                      (if (= (vim.fs.basename target) ".git")
                                          (vim.fs.dirname target)
                                          target)))))))))
            repo (when candidate (repo-at candidate))
            fallback (when (not repo)
                       (let [process (vim.system ["git" (.. "--git-dir=" git-dir) "rev-parse" "--show-toplevel"]
                                                 {:text true})
                             result (process:wait)]
                         (when (= result.code 0)
                           (let [path (vim.trim (or result.stdout ""))]
                             (when (not= path "") (repo-at path))))))]
        (or repo
            fallback
            (when candidate (vim.uv.fs_realpath candidate)))))))

(lambda current-repo []
  (let [from-git-dir (repo-from-git-dir)]
    (if from-git-dir
        from-git-dir
        (let [name (vim.api.nvim_buf_get_name 0)
              dir (if (= vim.bo.filetype "oil")
                      (let [oil-dir (call-at :oil :get_current_dir 0)]
                        (if (and oil-dir (not= oil-dir ""))
                            oil-dir
                            (vim.fn.getcwd)))
                      (if (= name "") (vim.fn.getcwd) (vim.fs.dirname (vim.fn.fnamemodify name ":p"))))
              repo (repo-at dir)]
          (when (not repo) (notify "Current buffer is not in a Git worktree"))
          repo))))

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
        (let [origin (vim.api.nvim_get_current_tabpage)
              ;; Flog derives its workdir from the parent of b:git_dir. For
              ;; separate-git-dir/submodule/worktree repositories the real
              ;; gitdir is outside the worktree, so point at <repo>/.git (a
              ;; gitfile or directory); git and Flog both resolve it.
              dot-git (.. repo "/.git")
              buffer-git-dir (if (or (= (vim.fn.filereadable dot-git) 1)
                                     (= (vim.fn.isdirectory dot-git) 1))
                                  dot-git
                                  git-dir)]
          (vim.cmd.tabnew)
          (let [blank (vim.api.nvim_get_current_win)]
            (tset vim.b :git_dir buffer-git-dir)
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

(lambda call-open-diff [repo left right meta]
  (let [(ok err) (pcall #(call-at :commit-review :open_diff
                                   {:repo repo
                                    :left left
                                    :right right
                                    :origin_tab (vim.api.nvim_get_current_tabpage)
                                    :meta meta}))]
    (when (not ok)
      (notify (.. "Failed to open diff: " (tostring err))))))

(lambda repo-relative-path [repo path]
  ;; 不解析最终路径分量: tracked symlink 的 diff 对象应是 symlink 本身,而不是目标文件。
  (let [root (or (vim.uv.fs_realpath repo) repo)
        abs (vim.fn.fnamemodify path ":p")
        dir (vim.fs.dirname abs)
        base (vim.fs.basename abs)
        real-dir (or (vim.uv.fs_realpath dir) dir)
        full (vim.fs.joinpath real-dir base)
        prefix (.. root "/")]
    (if (= full root) ""
        (= (full:sub 1 (length prefix)) prefix)
        (full:sub (+ 1 (length prefix)))
        (vim.fs.relpath root full))))

(fn open-worktree-diff [base kind missing-message]
  (when (require-file-buffer missing-message)
    (let [repo (current-repo)]
      (when repo
        (let [src (vim.api.nvim_get_current_buf)
              rel (repo-relative-path repo (vim.api.nvim_buf_get_name 0))
              object-prefix (if base (.. base ":") ":")
              left (if (and rel (git-object-exists? repo (.. object-prefix rel)))
                       (if base
                           {:rev base :path rel}
                           {:index true :path rel})
                       {:empty true})
              meta {:base (or base ":0") :target "WORKTREE" :kind kind}]
          (call-open-diff repo left {:worktree src} meta))))))

(lambda open-diff-index []
  (open-worktree-diff nil "index"
                      "Diff vs index needs a file buffer; open a file first"))

(lambda open-diff-ancestor []
  (open-worktree-diff "HEAD~1" "ancestor"
                      "Diff vs HEAD~1 needs a file buffer; open a file first"))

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

(local blame-open-keys ["<CR>" "<2-LeftMouse>" "i" "o" "O" "p"])

(lambda blame-repo [state]
  (if (and state.cwd (not= state.cwd ""))
      state.cwd
      (let [git-dir vim.b.git_dir]
        (when (and git-dir (not= git-dir ""))
          (vim.fs.dirname git-dir)))))

(lambda open-blame-diff []
  (let [bufnr (vim.api.nvim_get_current_buf)
        line (vim.api.nvim_get_current_line)
        (ok state) (pcall #((. vim.fn "fugitive#Result") bufnr))
        state (if (and ok (= (type state) :table)) state {})
        repo (blame-repo state)
        path (if (and state.blame_file (not= state.blame_file "")) state.blame_file)]
    (if (or (not repo) (not path))
        (notify "Unable to resolve blamed file")
        (let [short (line:match "^%^?[?*]*([0-9a-fA-F]+)")]
          (if (or (not short) (= short "") (short:match "^0+$"))
              (vim.notify "No commit on this line" vim.log.levels.WARN)
              (let [commit (resolve-full-rev repo short)]
                (if (not commit)
                    (notify "Unable to resolve the blamed commit")
                    (let [parent (resolve-full-rev repo (.. commit "^1"))
                          left (if (and parent (git-object-exists? repo (.. parent ":" path)))
                                   {:rev parent :path path}
                                   {:empty true})]
                      (call-open-diff repo left {:rev commit :path path}
                                      {:base (or parent "")
                                       :target commit
                                       :kind "blame"})))))))))

(lambda setup-fugitive []
  (vim.api.nvim_create_autocmd "FileType"
    {:pattern "fugitiveblame"
     :callback (fn []
                 (each [_ lhs (ipairs blame-open-keys)]
                   (vim.keymap.set :n lhs open-blame-diff
                                   {:buffer true :desc "Open Blamed Commit Diff"})))}))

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
    :init setup-fugitive
    :cmd ["Git" "G" "Gedit" "Gsplit" "Gvsplit" "Gtabedit"
          "Gdiffsplit" "Gvdiffsplit" "Ghdiffsplit" "Gclog" "Glog"
          "Gcd" "Glcd" "Gwrite" "Gread" "Gremove" "Gmove"
          "Gbrowse" "GBrowse"]
    :keys [(mt ["<leader>gs" open-status] :desc "Git Status")
           (mt ["<leader>gb" open-blame] :desc "Git Blame")
           (mt ["<leader>gd" open-diff-index] :desc "Diff vs Index")
           (mt ["<leader>gD" open-diff-ancestor] :desc "Diff vs HEAD~1")]))

;; Flog graph lists only the commit subject line; review the full message in the commit overview.
;; Add <CR>/R review keys, keep non-duplicate native navigation, and disable native commit/diff
;; side-window entry points in favor of the unified review.
(local duplicate-flog-keys
  ["dd" "dv" "DD" "DV" "d!" "D!" "gs" "gu" "gU"
   "<C-N>" "<C-P>" "<Tab>" "d?"])

(lambda setup-flog []
  (set vim.g.flog_write_commit_graph 0)
  ;; Upstream dynamic branch highlighting crashes when expanding a multiline commit on nvim 0.13.
  (set vim.g.flog_enable_dynamic_branch_hl 0)
  (set vim.g.flog_default_opts {:format "%ad [%h] {%an}%d %s"})
  (vim.api.nvim_create_autocmd "FileType"
    {:pattern "floggraph"
     :callback #(do
                  (vim.keymap.set :n "<CR>" open-commit
                                  {:buffer true :desc "Review Commit"})
                  (vim.keymap.set :n "R" open-range
                                  {:buffer true :desc "Review Range to HEAD"})
                  (each [_ lhs (ipairs duplicate-flog-keys)]
                    (vim.keymap.set :n lhs "<Nop>"
                                    {:buffer true
                                     :desc "Disabled (use unified Git review)"})))}))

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
           :current_line_blame false
           :word_diff false}))

PKG
