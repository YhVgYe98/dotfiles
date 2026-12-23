(local {: req-at : call-at} (require :utils))

(local M {})
(var pending-review nil)

(lambda notify [message]
  (vim.notify message vim.log.levels.ERROR))

(lambda absolute [path]
  (or (vim.uv.fs_realpath path) (vim.fn.fnamemodify path ":p")))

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

(lambda transfer-context [view]
  (when pending-review
    (let [context pending-review
          state (. vim.t view.tabpage)]
      (tset state :workspace_name context.workspace_name)
      (tset state :workspace_root context.workspace_root)
      (tset state :workspace_repos context.workspace_repos)
      (tset state :selected_repo context.selected_repo)
      (tset state :review_origin_tab context.review_origin_tab)
      (tset state :review_source_buf context.review_source_buf)
      (tset state :review_source_file context.review_source_file)
      (set pending-review nil))))

(lambda open-review [command args repo ...]
  (let [source (select 1 ...)
        origin (vim.api.nvim_get_current_tabpage)]
    (set pending-review {:workspace_name vim.t.workspace_name
                         :workspace_root vim.t.workspace_root
                         :workspace_repos vim.t.workspace_repos
                         :selected_repo repo
                         :review_origin_tab origin
                         :review_source_buf (and source source.buf)
                         :review_source_file (and source source.file)})
    (let [(ok err) (pcall #(vim.cmd {:cmd command :args args}))]
      (if ok
          (vim.schedule (lambda []
            (when pending-review
              (let [view ((req-at :diffview.lib :get_current_view))]
                (when (and view (not= view.tabpage origin))
                  (transfer-context view))
                (set pending-review nil)))))
          (do
            (set pending-review nil)
            (notify (.. "Failed to open Diffview: " err)))))))

(lambda history-args [repo ...]
  (let [file (select 1 ...)
        args [(.. "-C" repo)]]
    (when file (table.insert args file))
    args))

(lambda open-history [repo ...]
  (let [file (select 1 ...)]
    (open-review :DiffviewFileHistory (history-args repo file) repo
      (when file {:buf (vim.api.nvim_get_current_buf) :file file}))))

(lambda select-repository []
  (let [items (call-at :workspace :repo-items)]
    (if (= (length items) 0)
        (notify "No Git worktrees found in the active workspace")
        (call-at :snacks.picker :pick
          {:title "Repository History"
           :items items
           :format (lambda [item] [[item.text]])
           :confirm {:desc "Open Repository History"
                     :action (lambda [picker item]
                               (picker:close)
                               (when item
                                 (vim.schedule #(open-history item.repo))))}}))))

(lambda current-repository-history []
  (let [repo (current-repo)]
    (when repo (open-history repo))))

(lambda current-file-history []
  (let [name (vim.api.nvim_buf_get_name 0)]
    (if (or (= name "") (not= vim.bo.buftype ""))
        (notify "Current buffer has no file history")
        (let [file (absolute name)
              repo (repo-at (vim.fs.dirname file))]
          (if repo (open-history repo file)
              (notify "Current file is not in a Git worktree"))))))

(lambda diff [...]
  (let [revision (select 1 ...)
        repo (current-repo)]
    (when repo
      (let [args [(.. "-C" repo)]]
        (when (and revision (not= revision ""))
          (table.insert args revision))
        (open-review :DiffviewOpen args repo nil)))))

(lambda diff-upstream []
  (diff "origin/master...HEAD"))

(lambda close []
  (let [review-tab (vim.api.nvim_get_current_tabpage)
        state (. vim.t review-tab)
        origin state.review_origin_tab]
    (tset state :review_origin_tab nil)
    (tset state :review_source_buf nil)
    (tset state :review_source_file nil)
    (vim.cmd "DiffviewClose")
    (when (and origin (vim.api.nvim_tabpage_is_valid origin))
      (vim.api.nvim_set_current_tabpage origin))))

(lambda set-file-base []
  (let [view ((req-at :diffview.lib :get_current_view))
        entry (and view view.panel (view.panel:get_item_at_cursor))
        hash (and entry entry.commit entry.commit.hash)
        origin vim.t.review_origin_tab
        buf vim.t.review_source_buf
        file vim.t.review_source_file]
    (if (not hash)
        (notify "No commit selected in the file history panel")
        (if (or (not origin) (not (vim.api.nvim_tabpage_is_valid origin)))
            (notify "The original review tab is no longer valid")
            (if (or (not buf) (not file) (not (vim.api.nvim_buf_is_valid buf))
                    (not= (absolute (vim.api.nvim_buf_get_name buf)) file))
                (notify "The original file buffer is no longer valid")
                (do
                  (vim.api.nvim_set_current_tabpage origin)
                  (vim.api.nvim_set_current_buf buf)
                  (call-at :gitsigns :change_base hash false)))))))

(lambda close-map []
  ["n" "q" close {:desc "Close Diff and Return"}])

(lambda setup []
  (call-at :diffview :setup
    {:hooks {:view_opened transfer-context}
     :keymaps {:view [(close-map)]
               :file_panel [(close-map)]
               :file_history_panel [(close-map)
                                    ["n" "<leader>gb" set-file-base {:desc "Set file diff base"}]]}}))

(set M.setup setup)
(set M.select-repository select-repository)
(set M.current-repository-history current-repository-history)
(set M.current-file-history current-file-history)
(set M.diff diff)
(set M.diff-upstream diff-upstream)
(set M.close close)
(set M.set-file-base set-file-base)

M
