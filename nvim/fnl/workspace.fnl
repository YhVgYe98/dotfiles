(local {: call-at} (require :utils))

(local M {})

(local remote-appname "nvim-remote")
(local request-filename ".workspace-request")
(local remote-dir "${XDG_DATA_HOME:-$HOME/.local/share}/nvim-remote")
(local remote-read-command
  (.. "sh -c 'd=\"" remote-dir "\"; if [ -f \"$d/workspaces\" ]; then cat \"$d/workspaces\"; fi'"))
(local remote-write-command
  (.. "sh -c 'd=\"" remote-dir "\"; mkdir -p \"$d\" && cat > \"$d/" request-filename "\"'"))
(local ssh-wait-ms 8000)

(lambda normalize [path]
  (or (vim.uv.fs_realpath path) (vim.fn.fnamemodify path ":p")))

(lambda record-tab-context [name path]
  (tset vim.t :workspace_name name)
  (tset vim.t :workspace_root (normalize path))
  (tset vim.t :workspace_repos nil)
  (tset vim.t :selected_repo nil))

(lambda ssh-args [host command]
  ["ssh" "-o" "BatchMode=yes" "-o" "ConnectTimeout=5" host command])

(lambda result-detail [result]
  (let [stderr (vim.trim (or result.stderr ""))]
    (if (= result.code 124) "timed out"
        (not= stderr "") stderr
        (.. "exit " (tostring result.code)))))

(lambda parse-remote-workspaces [host output]
  (icollect [_ line (ipairs (vim.split (or output "") "\n" {:trimempty true}))]
    (let [fields (vim.split line "\0")
          name (. fields 1)
          raw-path (. fields 2)
          kind (. fields 4)]
      (when (and name (not= name "") raw-path (not= raw-path "") (not= kind "directory"))
        (let [path (vim.fn.fnamemodify raw-path ":p")]
          {:name name
           :path path
           :host host
           :remote true
           :text (.. "[" host "] " name "  " path)
           :file path
           :preview {:text (.. "Remote workspace\n\nHost: " host "\nPath: " path
                               "\n\nPress <Enter> to connect and open it.")
                     :loc false}})))))

(lambda read-remote-workspaces [host]
  (let [(ok result) (pcall (lambda []
                             (let [process (vim.system (ssh-args host remote-read-command) {:text true})]
                               (process:wait ssh-wait-ms))))]
    (if (not ok)
        (do
          (vim.notify (.. "Workspaces: failed to read remote workspaces from " host ": " (tostring result))
                      vim.log.levels.WARN)
          [])
        (= result.code 0)
        (parse-remote-workspaces host (or result.stdout ""))
        (do
          (vim.notify (.. "Workspaces: failed to read remote workspaces from " host ": " (result-detail result))
                      vim.log.levels.WARN)
          []))))

(lambda remote-workspaces []
  (let [hosts vim.g.workspace_remote_hosts
        items []]
    (when (= (type hosts) :table)
      (each [_ host (ipairs hosts)]
        (when (and (= (type host) :string) (not= host ""))
          (each [_ item (ipairs (read-remote-workspaces host))]
            (table.insert items item)))))
    items))

(lambda request-path []
  (.. (vim.fn.stdpath :data) "/" request-filename))

(lambda open-remote-request [name]
  (let [(ok err) (pcall #(call-at :workspaces :open name))]
    (when (not ok)
      (vim.notify (.. "Workspaces: failed to open remote workspace " name ": " (tostring err))
                  vim.log.levels.ERROR))))

(lambda maybe-open-remote-request []
  (when (= vim.env.NVIM_APPNAME remote-appname)
    (let [path (request-path)
          stat (vim.uv.fs_stat path)]
      (when (and stat (= stat.type "file"))
        (let [(read-ok content) (pcall #(table.concat (vim.fn.readfile path) "\n"))]
          (vim.fn.delete path)
          (if (not read-ok)
              (vim.notify (.. "Workspaces: failed to read remote workspace request: " (tostring content))
                          vim.log.levels.ERROR)
              (let [(decode-ok request) (pcall vim.json.decode content)]
                (if (and decode-ok (= (type request) :table)
                         (= (type request.name) :string) (not= request.name ""))
                    (vim.schedule #(open-remote-request request.name))
                    (vim.notify "Workspaces: ignored invalid remote workspace request"
                                vim.log.levels.WARN)))))))))

(lambda setup []
  (call-at :workspaces :setup
    {:path (.. (vim.fn.stdpath :data) "/workspaces")
     :cd_type "tab"
      :sort true
      :mru_sort true
      :auto_open false
     :auto_dir false
     :hooks {:open record-tab-context}})
  (let [group (vim.api.nvim_create_augroup "workspace-remote-request" {:clear true})]
    (when (= vim.env.NVIM_APPNAME remote-appname)
      (vim.api.nvim_create_autocmd "UIEnter" {:group group :callback maybe-open-remote-request})
      (vim.schedule maybe-open-remote-request))))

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
  (if item.remote
      [[(.. "[" item.host "] " item.name "  " item.path)]]
      [[(.. item.name "  " item.path)]]))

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

(lambda write-remote-request [item]
  (let [payload (vim.json.encode {:name item.name :path item.path :host item.host})
        (ok result) (pcall (lambda []
                             (let [process (vim.system (ssh-args item.host remote-write-command)
                                                       {:stdin payload :text true})]
                               (process:wait ssh-wait-ms))))]
    (if (not ok)
        (do
          (vim.notify (.. "Workspaces: failed to write remote workspace request to " item.host
                          ": " (tostring result))
                      vim.log.levels.ERROR)
          false)
        (= result.code 0)
        true
        (do
          (vim.notify (.. "Workspaces: failed to write remote workspace request to " item.host
                          ": " (result-detail result))
                      vim.log.levels.ERROR)
          false))))

(lambda open-remote-workspace [item]
  (when (write-remote-request item)
    (let [(ok err) (pcall #(vim.cmd (.. "connect ssh://" item.host)))]
      (when (not ok)
        (vim.notify (.. "Workspaces: failed to connect to " item.host ": " (tostring err))
                    vim.log.levels.ERROR)))))

(lambda pick-workspaces []
  (let [items (icollect [_ item (ipairs (call-at :workspaces :get))]
                {:name item.name :path item.path :file item.path :text (.. item.name " " item.path)})
        open {:desc "Open Workspace"
              :action (lambda [picker item]
                        (picker:close)
                        (when item
                          (if item.remote
                              (vim.schedule #(open-remote-workspace item))
                              (vim.schedule #(open-workspace item.name false)))))}
        open-tab (lambda [picker item]
                   (picker:close)
                   (when item
                     (if item.remote
                         (vim.schedule #(open-remote-workspace item))
                         (vim.schedule #(open-workspace item.name true)))))]
    (each [_ item (ipairs (remote-workspaces))]
      (table.insert items item))
    (call-at :snacks.picker :pick
      {:title "Workspaces"
       :items items
       :format format-workspace
       :preview (lambda [ctx]
                  (if ctx.item.remote
                      (call-at :snacks.picker.preview :preview ctx)
                      (call-at :snacks.picker.preview :file ctx)))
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
(set M.maybe-open-remote-request maybe-open-remote-request)
(set M.repos repos)
(set M.repo-items repo-items)

M
