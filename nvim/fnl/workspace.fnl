(local {: call-at} (require :utils))

(local M {})

(lambda normalize [path]
  (or (vim.uv.fs_realpath path) (vim.fn.fnamemodify path ":p")))

(lambda record-tab-context [name path]
  (tset vim.t :workspace_name name)
  (tset vim.t :workspace_root (normalize path))
  (tset vim.t :workspace_repos nil)
  (tset vim.t :selected_repo nil))

(lambda setup []
  (call-at :workspaces :setup
    {:path (.. (vim.fn.stdpath :data) "/workspaces")
     :cd_type "tab"
      :sort true
      :mru_sort true
      :auto_open false
     :auto_dir false
     :hooks {:open record-tab-context}}))

(lambda add-oil-dir []
  (if (not= vim.bo.filetype "oil")
      (vim.notify "Add Oil Workspace: current buffer is not Oil" vim.log.levels.WARN)
      (let [path (call-at :oil :get_current_dir 0)]
        (if (and path (not= path ""))
            (call-at :workspaces :add path)
            (vim.notify "Add Oil Workspace: Oil directory is unavailable" vim.log.levels.WARN)))))

(lambda picker-call [method]
  (if vim.t.workspace_root
      (call-at :snacks.picker method {:cwd vim.t.workspace_root})
      (call-at :snacks.picker method)))

(lambda files []
  (picker-call :files))

(lambda grep []
  (picker-call :grep))

(lambda format-workspace [item]
  [[(.. item.name "  " item.path)]])

(lambda registered-workspace [name]
  (var found nil)
  (each [_ item (ipairs (call-at :workspaces :get))]
    (when (= item.name name)
      (let [path (vim.uv.fs_realpath item.path)]
        (when path (set found {:name name :path path})))))
  found)

(lambda open-workspace [name new-tab]
  (let [origin (vim.api.nvim_get_current_tabpage)
        workspace (registered-workspace name)]
    (if (not workspace)
        (vim.notify (.. "Failed to open workspace: invalid workspace " name)
                    vim.log.levels.ERROR)
        (do
          (var new-tabpage nil)
          (when new-tab
            (vim.cmd.tabnew)
            (set new-tabpage (vim.api.nvim_get_current_tabpage)))
          (let [(ok err) (pcall #(call-at :workspaces :open name))
                opened (and ok
                            (= vim.t.workspace_name name)
                            (= vim.t.workspace_root workspace.path)
                            (= (vim.fn.getcwd) workspace.path))]
            (when (not opened)
              (when (vim.api.nvim_tabpage_is_valid origin)
                (vim.api.nvim_set_current_tabpage origin))
              (when (and new-tabpage (vim.api.nvim_tabpage_is_valid new-tabpage))
                (vim.cmd (.. "tabclose " (vim.api.nvim_tabpage_get_number new-tabpage))))
              (let [message (if ok "workspace open hook did not complete" (tostring err))]
                (vim.notify (.. "Failed to open workspace: " message)
                            vim.log.levels.ERROR))))))))

(lambda pick-workspaces []
  (let [items (icollect [_ item (ipairs (call-at :workspaces :get))]
                {:name item.name :path item.path :file item.path :text (.. item.name " " item.path)})
        open {:desc "Open Workspace"
              :action (lambda [picker item]
                        (picker:close)
                        (when item
                          (vim.schedule #(open-workspace item.name false))))}
        open-tab (lambda [picker item]
                   (picker:close)
                   (when item
                     (vim.schedule #(open-workspace item.name true))))]
    (call-at :snacks.picker :pick
      {:title "Workspaces"
       :items items
       :format format-workspace
       :confirm open
       :actions {:open_workspace_tab open-tab}
       :win {:input {:keys {"<c-y>" ["open_workspace_tab" {:mode ["n" "i"]
                                                            :desc "Open Workspace in New Tab"}]}}
             :list {:keys {"<c-y>" ["open_workspace_tab" {:desc "Open Workspace in New Tab"}]}}}})))

(lambda git-worktree [dir]
  (let [process (vim.system ["git" "-C" dir "rev-parse" "--show-toplevel"
                             "--is-inside-work-tree"] {:text true})
        result (process:wait)
        lines (vim.split (or result.stdout "") "\n" {:trimempty true})]
    (when (and (= result.code 0) (= (. lines 2) "true"))
      (vim.uv.fs_realpath (. lines 1)))))

(lambda discover-repos [root]
  (let [repos {}
        seen {}]
    (var scan nil)
    (set scan (lambda [dir]
      (let [git-path (vim.fs.joinpath dir ".git")
            git-stat (vim.uv.fs_lstat git-path)]
        (when (and git-stat (or (= git-stat.type "directory") (= git-stat.type "file")))
          (let [repo (git-worktree dir)]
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

(set M.setup setup)
(set M.add-oil-dir add-oil-dir)
(set M.files files)
(set M.grep grep)
(set M.pick-workspaces pick-workspaces)
(set M.repos repos)
(set M.repo-items repo-items)

M
