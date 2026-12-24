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
(local remote-appname "nvim-remote")
(local request-filename ".workspace-request")
(local remote-dir "${XDG_DATA_HOME:-$HOME/.local/share}/nvim-remote")
(local remote-read-command
  (.. "sh -c 'd=\"" remote-dir "\"; if [ -f \"$d/workspaces\" ]; then cat \"$d/workspaces\"; fi'"))
(local remote-write-command
  (.. "sh -c 'umask 077; d=\"" remote-dir "\"; f=\"$d/" request-filename "\"; lock=\"$d/.workspace-request.lock\"; "
      "if [ -L \"$d\" ]; then exit 3; fi; "
      "if [ -e \"$d\" ] && [ ! -d \"$d\" ]; then exit 3; fi; "
      "if [ ! -d \"$d\" ]; then mkdir -p \"$d\" || exit 1; chmod 700 \"$d\" 2>/dev/null || true; fi; "
      "tmp=\"\"; locked=0; cleanup() { if [ -n \"$tmp\" ]; then rm -f \"$tmp\"; fi; if [ \"$locked\" = 1 ]; then rmdir \"$lock\" 2>/dev/null || true; fi; }; "
      "trap cleanup EXIT; trap \"cleanup; exit 1\" HUP INT TERM; "
      "if mkdir \"$lock\" 2>/dev/null; then locked=1; "
      "elif [ -L \"$lock\" ]; then exit 1; "
      "elif [ -d \"$lock\" ] && [ -n \"$(find \"$lock\" -prune -mmin +5 -print 2>/dev/null)\" ]; then "
      "rmdir \"$lock\" 2>/dev/null || true; if mkdir \"$lock\" 2>/dev/null; then locked=1; fi; fi; "
      "if [ \"$locked\" != 1 ]; then exit 2; fi; "
      "if [ -L \"$f\" ]; then echo \"refusing symlink request path\" >&2; exit 1; fi; "
      "if [ -e \"$f\" ]; then if [ ! -f \"$f\" ]; then echo \"refusing non-regular request path\" >&2; exit 1; fi; "
      "if [ -n \"$(find \"$f\" -prune -mmin +5 -print 2>/dev/null)\" ]; then rm -f \"$f\" || exit 1; else exit 2; fi; fi; "
      "tmp=$(mktemp \"$d/" request-filename ".XXXXXX\") || exit 1; "
      "cat > \"$tmp\" || exit 1; "
      "if ln \"$tmp\" \"$f\" 2>/dev/null; then rm -f \"$tmp\"; tmp=\"\"; exit 0; "
      "else if [ -e \"$f\" ] || [ -L \"$f\" ]; then exit 2; else exit 1; fi; fi'"))
(local remote-delete-command
  (.. "sh -c 'd=\"" remote-dir "\"; f=\"$d/" request-filename "\"; if [ -f \"$f\" ] && cmp -s - \"$f\"; then rm -f \"$f\"; fi'"))
(local ssh-wait-ms 8000)
(local request-ttl-seconds 300)

(fn contains-newline? [value]
  (and (= (type value) :string)
       (or (not= nil (value:find "\n" 1 true))
           (not= nil (value:find "\r" 1 true)))))

(fn contains-unsafe? [value]
  (and (= (type value) :string)
       (or (contains-newline? value)
           (not= nil (value:find (string.char 0) 1 true)))))

(lambda normalize [path]
  (let [expanded (vim.fs.normalize path)]
    (or (vim.uv.fs_realpath expanded) (vim.fn.fnamemodify expanded ":p"))))

(fn dir-has-unsafe-entry? [dir]
  (let [handle (vim.uv.fs_scandir dir)]
    (if (not handle)
        false
        (do
          (var found false)
          (var running true)
          (while running
            (let [(name _) (vim.uv.fs_scandir_next handle)]
              (if name
                  (when (contains-unsafe? name)
                    (set found true)
                    (set running false))
                  (set running false))))
          found))))

(fn registry-has-unsafe-dir? []
  (let [path (.. (vim.fn.stdpath :data) "/workspaces")
        f (io.open path "rb")
        data (if f (let [content (f:read "*a")] (f:close) content) "")]
    (var unsafe false)
    (each [_ line (ipairs (vim.split data "\n" {:plain true}))]
      (when (not unsafe)
        (let [fields (vim.split line (string.char 0) {:plain true})
              name (. fields 1)
              dir-path (. fields 2)
              kind (. fields 4)]
          (when (and (= kind "directory") dir-path)
            (when (or (contains-unsafe? name)
                      (contains-unsafe? dir-path)
                      (contains-unsafe? (normalize dir-path))
                      (dir-has-unsafe-entry? dir-path))
              (set unsafe true))))))
    unsafe))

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
          stat (vim.uv.fs_lstat path)]
      (when stat
        (if (not= stat.type "file")
            (do
              (when (= stat.type "link") (vim.fn.delete path))
              (vim.notify "Workspaces: ignored invalid remote workspace request"
                          vim.log.levels.WARN))
            (let [claim (.. path ".claim." (tostring (vim.uv.os_getpid))
                            "." (tostring (vim.uv.hrtime)))]
              (let [(ok renamed) (pcall vim.uv.fs_rename path claim)]
                (when (and ok renamed)
                  (let [claim-stat (vim.uv.fs_lstat claim)]
                    (if (and claim-stat (= claim-stat.type "file"))
                        (if (> (- (os.time) (or (and claim-stat.mtime claim-stat.mtime.sec) 0))
                               request-ttl-seconds)
                            (do
                              (vim.fn.delete claim)
                              (vim.notify "Workspaces: ignored expired remote workspace request"
                                          vim.log.levels.WARN))
                            (let [(read-ok content) (pcall #(table.concat (vim.fn.readfile claim) "\n"))]
                              (vim.fn.delete claim)
                              (if (not read-ok)
                                  (vim.notify (.. "Workspaces: failed to read remote workspace request: " (tostring content))
                                              vim.log.levels.ERROR)
                                  (let [(decode-ok request) (pcall vim.json.decode content)]
                                    (if (and decode-ok (= (type request) :table)
                                             (= (type request.name) :string) (not= request.name ""))
                                        (vim.schedule #(open-remote-request request.name))
                                        (vim.notify "Workspaces: ignored invalid remote workspace request"
                                                    vim.log.levels.WARN))))))
                        (do
                          (vim.fn.delete claim)
                          (vim.notify "Workspaces: ignored invalid remote workspace request"
                                      vim.log.levels.WARN))))))))))))

(lambda setup []
  (call-at :workspaces :setup
    {:path (.. (vim.fn.stdpath :data) "/workspaces")
     :cd_type "tab"
     :sort true
     :mru_sort true
     :auto_open false
     :auto_dir false
     :hooks {:open record-tab-context}})
  (let [ws-mod (require :workspaces)]
    ;; 保护第三方 workspaces.nvim: 用 fnameescape 处理 tcd 路径,避免 | % # 等 Ex 元字符注入
    (when (not ws-mod._safe_open_installed)
      (let [original-open ws-mod.open]
        (tset ws-mod :open
              (lambda [name]
                (if (not name)
                    (original-open nil)
                    (let [original-cmd vim.cmd
                          wrapped (fn [arg]
                                    (if (and (= (type arg) :string)
                                             (arg:match "^tcd "))
                                        (original-cmd (.. "tcd " (vim.fn.fnameescape (arg:sub 5))))
                                        (original-cmd arg)))]
                      (set vim.cmd wrapped)
                      (let [(ok result) (pcall #(original-open name))]
                        (set vim.cmd original-cmd)
                        (if ok result (error result)))))))
        (tset ws-mod :_safe_open_installed true)))
    (when (not ws-mod._safe_rename_installed)
      (let [original-rename ws-mod.rename]
        (tset ws-mod :rename
              (lambda [name new-name]
                (if (or (contains-unsafe? name) (contains-unsafe? new-name))
                    (vim.notify "Workspaces: name cannot contain newlines" vim.log.levels.WARN)
                    (let [duplicate (do
                                      (var found false)
                                      (each [_ item (ipairs (call-at :workspaces :get))]
                                        (when (and (= item.name new-name) (not= item.name name))
                                          (set found true)))
                                      found)]
                      (if duplicate
                          (vim.notify (.. "Workspaces: name already exists: " new-name)
                                      vim.log.levels.WARN)
                          (original-rename name new-name))))))
        (tset ws-mod :_safe_rename_installed true)))
    (when (not ws-mod._safe_add_installed)
      (let [original-add ws-mod.add]
        (tset ws-mod :add
              (fn [path name]
                (let [resolved (normalize (or path (vim.fn.getcwd)))]
                  (if (or (contains-unsafe? path) (contains-unsafe? name) (contains-unsafe? resolved))
                      (vim.notify "Workspaces: path and name cannot contain newlines" vim.log.levels.WARN)
                      (original-add path name)))))
        (tset ws-mod :_safe_add_installed true)))
    (when (not ws-mod._safe_add_swap_installed)
      (let [original-add-swap ws-mod.add_swap]
        (tset ws-mod :add_swap
              (fn [name path]
                (let [resolved (if path (normalize path)
                                   name (normalize name)
                                   (normalize (vim.fn.getcwd)))]
                  (if (or (contains-unsafe? name) (contains-unsafe? path) (contains-unsafe? resolved))
                      (vim.notify "Workspaces: path and name cannot contain newlines" vim.log.levels.WARN)
                      (original-add-swap name path)))))
        (tset ws-mod :_safe_add_swap_installed true)))
    (when (not ws-mod._safe_add_dir_installed)
      (let [original-add-dir ws-mod.add_dir]
        (tset ws-mod :add_dir
              (fn [path]
                (let [resolved (normalize (or path (vim.fn.getcwd)))]
                  (if (or (contains-unsafe? path) (contains-unsafe? resolved)
                          (dir-has-unsafe-entry? resolved))
                      (vim.notify "Workspaces: path and name cannot contain newlines" vim.log.levels.WARN)
                      (original-add-dir path)))))
        (tset ws-mod :_safe_add_dir_installed true)))
    (when (not ws-mod._safe_sync_installed)
      (let [original-sync ws-mod.sync_dirs]
        (tset ws-mod :sync_dirs
              (fn []
                (if (registry-has-unsafe-dir?)
                    (vim.notify "Workspaces: refusing to sync directories containing newlines" vim.log.levels.WARN)
                    (original-sync))))
        (tset ws-mod :_safe_sync_installed true))))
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

(lambda format-workspace [item]
  (if item.remote
      [[(.. "[" item.host "] " item.name "  " item.path)]]
      [[(.. item.name "  " item.path)]]))

(lambda registered-workspace [name]
  (var found nil)
  (var matched false)
  (each [_ item (ipairs (call-at :workspaces :get))]
    (when (and (not matched) (= item.name name))
      (set matched true)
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
          nil)
        (= result.code 0)
        payload
        (= result.code 2)
        (do
          (vim.notify (.. "Workspaces: another remote workspace request is already pending on " item.host)
                      vim.log.levels.WARN)
          nil)
        (= result.code 3)
        (do
          (vim.notify (.. "Workspaces: refused unsafe remote data directory on " item.host)
                      vim.log.levels.ERROR)
          nil)
        (do
          (vim.notify (.. "Workspaces: failed to write remote workspace request to " item.host
                          ": " (result-detail result))
                      vim.log.levels.ERROR)
          nil))))

(lambda cleanup-remote-request [item payload]
  (pcall (lambda []
           (let [process (vim.system (ssh-args item.host remote-delete-command)
                                     {:stdin payload :text true})]
             (process:wait 2000)))))

(lambda open-remote-workspace [item]
  (let [payload (write-remote-request item)]
    (when payload
      (let [(ok err) (pcall #(vim.cmd (.. "connect ssh://" item.host)))]
        (when (not ok)
          (cleanup-remote-request item payload)
          (vim.notify (.. "Workspaces: failed to connect to " item.host ": " (tostring err))
                      vim.log.levels.ERROR))))))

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
       :win {:input {:keys {"<c-y>" (mt ["open_workspace_tab"] :mode ["n" "i"]
                                                  :desc "Open Workspace in New Tab")}}
             :list {:keys {"<c-y>" (mt ["open_workspace_tab"] :mode ["n"]
                                                 :desc "Open Workspace in New Tab")}}}})))

(table.insert PKG (mt
    ["natecraddock/workspaces.nvim"]
    :commit "55a1eb6f5b72e07ee8333898254e113e927180ca"
    :lazy true
    :init #(when (= vim.g.workspace_remote_hosts nil)
             (set vim.g.workspace_remote_hosts ["server"]))
    :event "VeryLazy"
    :cmd ["WorkspacesAdd" "WorkspacesRemove" "WorkspacesRename"
          "WorkspacesList" "WorkspacesOpen"]
    :config setup
    :keys [(mt ["<leader>fw" pick-workspaces] :desc "Workspaces")
           (mt ["<leader>W" add-oil-dir] :desc "Add Oil Workspace")]))

PKG
