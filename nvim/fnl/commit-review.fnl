;; Commit review: commit overview page and two-column Fugitive diff tabs.
(local M {})
(local hl-ns (vim.api.nvim_create_namespace :commit-review))

(lambda notify [message]
  (vim.notify message vim.log.levels.ERROR))

(lambda git-run [repo args]
  (let [process (vim.system (vim.list_extend ["git" "-C" repo] args) {:text true})]
    (process:wait)))

(lambda resolve-commit [repo rev]
  (let [result (git-run repo ["rev-parse" "--verify" (.. rev "^{commit}")])
        value (vim.trim (or result.stdout ""))]
    (when (and (= result.code 0) (not= value "")) value)))

(lambda short-sha [repo rev]
  (let [result (git-run repo ["rev-parse" "--short=12" rev])
        value (vim.trim (or result.stdout ""))]
    (when (and (= result.code 0) (not= value "")) value)))

(lambda nul-tokens [output]
  (vim.split (or output "") "\0" {:plain true :trimempty true}))

(lambda parse-name-status [output]
  (let [tokens (nul-tokens output)
        files []]
    (var i 1)
    (let [n (length tokens)]
      (while (<= i n)
        (let [status (. tokens i)]
          (if (status:match "^[RC]")
              (let [old-path (. tokens (+ i 1))
                    new-path (. tokens (+ i 2))]
                (table.insert files {:status status :old_path old-path :new_path new-path})
                (set i (+ i 3)))
              (let [path (. tokens (+ i 1))]
                (table.insert files
                  (if (= status "A")
                      {:status status :old_path nil :new_path path}
                      (= status "D")
                      {:status status :old_path path :new_path nil}
                      {:status status :old_path path :new_path path}))
                (set i (+ i 2)))))))
    files))

(lambda numstat-entry [add del]
  (if (or (= add "-") (= del "-"))
      {:binary true :additions nil :deletions nil}
      {:binary false :additions (tonumber add) :deletions (tonumber del)}))

(lambda parse-numstat [output]
  (let [tokens (nul-tokens output)
        stats []]
    (var i 1)
    (let [n (length tokens)]
      (while (<= i n)
        (let [token (. tokens i)
              (add del path) (token:match "^([^\t]*)\t([^\t]*)\t(.*)$")]
          (if (not add)
              (set i (+ i 1))
              (if (not= path "")
                  (do
                    (let [entry (numstat-entry add del)]
                      (tset entry :path path)
                      (table.insert stats entry))
                    (set i (+ i 1)))
                  (let [old-path (. tokens (+ i 1))
                        new-path (. tokens (+ i 2))
                        entry (numstat-entry add del)]
                    (tset entry :old_path old-path)
                    (tset entry :new_path new-path)
                    (table.insert stats entry)
                    (set i (+ i 3))))))))
    stats))

(lambda match-stat [file stats]
  (var found nil)
  (let [renamed? (or (file.status:match "^[RC]") false)]
    (each [_ stat (ipairs stats)]
      (when (and (not found) (not stat.used))
        (let [matches (if renamed?
                          (and stat.old_path stat.new_path
                               (= stat.old_path file.old_path)
                               (= stat.new_path file.new_path))
                          (if stat.path
                              (or (and file.new_path (= stat.path file.new_path))
                                  (and file.old_path (= stat.path file.old_path)))
                              false))]
          (when matches
            (tset stat :used true)
            (set found stat))))))
  found)

(lambda attach-stats [files stats]
  (each [_ file (ipairs files)]
    (let [stat (match-stat file stats)]
      (tset file :binary false)
      (tset file :additions nil)
      (tset file :deletions nil)
      (if (and stat stat.binary)
          (tset file :binary true)
          (do
            (tset file :additions (or (and stat stat.additions) 0))
            (tset file :deletions (or (and stat stat.deletions) 0))))))
  files)

(fn read-files [repo base target]
  (let [name-args (if base
                      ["diff" "--name-status" "-z" "-M" base target "--"]
                      ["diff-tree" "--root" "--no-commit-id" "-r" "--name-status" "-M" "-z" target])
        stat-args (if base
                      ["diff" "--numstat" "-z" "-M" base target "--"]
                      ["diff-tree" "--root" "--no-commit-id" "-r" "--numstat" "-M" "-z" target])
        name-result (git-run repo name-args)]
    (when (not= name-result.code 0)
      (error (.. "git diff failed: " (vim.trim (or name-result.stderr "")))))
    (let [stat-result (git-run repo stat-args)]
      (when (not= stat-result.code 0)
        (error (.. "git diff --numstat failed: " (vim.trim (or stat-result.stderr "")))))
      (attach-stats (parse-name-status (or name-result.stdout ""))
                    (parse-numstat (or stat-result.stdout ""))))))

(lambda parse-commit [repo target]
  (let [result (git-run repo ["show" "-s" "--date=format:%Y-%m-%d %H:%M"
                              "--format=%H%x00%h%x00%an%x00%ad%x00%s%x00%B" target])]
    (when (not= result.code 0)
      (error (.. "git show failed: " (vim.trim (or result.stderr "")))))
    (let [fields (vim.split (or result.stdout "") "\0" {:plain true})
          message (or (. fields 6) "")
          trimmed (message:gsub "[\r\n]+$" "")]
      {:sha (. fields 1)
       :short (. fields 2)
       :author (. fields 3)
       :date (. fields 4)
       :subject (. fields 5)
       :message trimmed})))

(lambda sanitize-display [text]
  (let [value (tostring (or text ""))]
    (var out value)
    (set out (out:gsub "\n" "\\n"))
    (set out (out:gsub "\r" "\\r"))
    (set out (out:gsub "\t" "\\t"))
    out))

(lambda display-path [file]
  (if (and file.old_path file.new_path (not= file.old_path file.new_path))
      (.. (sanitize-display file.old_path) " -> " (sanitize-display file.new_path))
      (sanitize-display (or file.new_path file.old_path))))

(lambda stat-text [file]
  (if file.binary
      "binary"
      (.. "+" (tostring (or file.additions 0)) " -" (tostring (or file.deletions 0)))))

(lambda file-line [file]
  (.. "  " file.status "  " (display-path file) "  " (stat-text file)))

(lambda status-group [status]
  (let [kind (status:sub 1 1)]
    (if (= kind "A") "DiffAdd"
        (= kind "D") "DiffDelete"
        (= kind "M") "DiffChange"
        (or (= kind "R") (= kind "C")) "Identifier"
        "Comment")))

(lambda highlight-mark [lnum start-col end-col group]
  {:lnum lnum :start_col start-col :end_col end-col :group group})

;; vim.b round-trips tables through Vimscript dictionaries; a numeric-key map such as
;; line_to_file would turn into a sparse list, so file line numbers are stored as string keys.
(fn render-overview [state base-short target-short]
  (let [lines []
        highlights []
        line-to-file {}
        files state.files
        add-line (fn [text group]
                   (table.insert lines text)
                   (when group
                     (table.insert highlights
                       (highlight-mark (length lines) 0 (length text) group))))]
    (if state.is_range
        (do
          (add-line (.. "range " (if state.base (or base-short state.base) "(empty)")
                        ".." (or target-short state.target))
                    "Title")
          (table.insert lines ""))
        (let [commit state.commit]
          (add-line (.. "commit " commit.short) "Title")
          (table.insert lines "")
          (add-line (.. "Author:  " commit.author) "Comment")
          (add-line (.. "Date:    " commit.date) "Comment")
          (add-line (.. "Subject: " commit.subject) "Title")
          (table.insert lines "")
          (each [_ text (ipairs (vim.split commit.message "\n" {:plain true}))]
            (table.insert lines text))
          (table.insert lines "")))
    (add-line (.. "Changed files (" (tostring (length files)) ")") "Title")
    (let [header-count (length lines)]
      (each [index file (ipairs files)]
        (let [lnum (+ header-count index)]
          (table.insert lines (file-line file))
          (tset line-to-file (tostring lnum) index)))
      (tset state :line_to_file line-to-file)
      (each [lnum-str index (pairs line-to-file)]
        (let [lnum (tonumber lnum-str)
              file (. files index)
              line (. lines lnum)
              status file.status
              stat (stat-text file)
              stat-start (- (length line) (length stat))]
          (table.insert highlights
            (highlight-mark lnum 2 (+ 2 (length status)) (status-group status)))
          (if file.binary
              (table.insert highlights
                (highlight-mark lnum stat-start (length line) "Comment"))
              (let [plus (or (stat:match "^%S+") stat)
                    plus-end (+ stat-start (length plus))
                    minus-start (+ plus-end 1)]
                (table.insert highlights
                  (highlight-mark lnum stat-start plus-end "DiffAdd"))
                (table.insert highlights
                  (highlight-mark lnum minus-start (length line) "DiffDelete"))))))
      {:lines lines
       :highlights highlights
       :first_file_line (if (> (length files) 0) (+ header-count 1) 1)})))

(lambda apply-overview-highlights [buf highlights]
  (each [_ mark (ipairs highlights)]
    (vim.api.nvim_buf_set_extmark buf hl-ns (- mark.lnum 1) mark.start_col
                                  {:end_col mark.end_col :hl_group mark.group})))

(lambda tab-set []
  (let [seen {}]
    (each [_ tab (ipairs (vim.api.nvim_list_tabpages))]
      (tset seen tab true))
    seen))

(lambda buf-set []
  (let [seen {}]
    (each [_ buf (ipairs (vim.api.nvim_list_bufs))]
      (tset seen buf true))
    seen))

(fn close-new-tabs [tabs-before fallback-tab]
  (let [tabs (vim.api.nvim_list_tabpages)]
    (for [i (length tabs) 1 -1]
      (let [tab (. tabs i)]
        (when (and (not (. tabs-before tab)) (vim.api.nvim_tabpage_is_valid tab))
          (pcall vim.api.nvim_set_current_tabpage tab)
          (pcall #(vim.cmd "tabclose!"))))))
  (when (and fallback-tab (vim.api.nvim_tabpage_is_valid fallback-tab))
    (pcall vim.api.nvim_set_current_tabpage fallback-tab)))

(lambda delete-new-buffers [bufs-before]
  (each [_ buf (ipairs (vim.api.nvim_list_bufs))]
    (when (and (not (. bufs-before buf)) (vim.api.nvim_buf_is_valid buf))
      (pcall vim.api.nvim_buf_delete buf {:force true}))))

(fn scratch-buffer [lines]
  (let [buf (vim.api.nvim_create_buf false true)]
    (when lines
      (vim.api.nvim_buf_set_lines buf 0 -1 false lines))
    (set (. vim.bo buf :buftype) "nofile")
    (set (. vim.bo buf :bufhidden) "wipe")
    (set (. vim.bo buf :swapfile) false)
    (set (. vim.bo buf :modifiable) false)
    (set (. vim.bo buf :readonly) true)
    buf))

(local diff-map-lhs [["q" "Close Diff"] ["<BS>" "Close Diff"] ["<leader>q" "Close Diff Tab"]])
(local installed-maps {})

(lambda capture-buffer-map [buf lhs]
  (let [info (vim.api.nvim_buf_call buf (fn [] (vim.fn.maparg lhs :n false true)))]
    (if (and (next info) (= info.buffer 1))
        {:exists true
         :callback (and (= (type info.callback) :function) info.callback)
         :rhs info.rhs
         :desc info.desc
         :expr (= info.expr 1)
         :noremap (= info.noremap 1)
         :silent (= info.silent 1)}
        {:exists false})))

(lambda restore-buffer-maps [buf]
  (let [saved (. installed-maps buf)]
    (when saved
      (when (vim.api.nvim_buf_is_valid buf)
        (each [lhs info (pairs saved)]
          (pcall vim.keymap.del :n lhs {:buffer buf})
          (when info.exists
            (let [opts {:buffer buf
                        :desc info.desc
                        :expr info.expr
                        :noremap info.noremap
                        :silent info.silent}]
              (if info.callback
                  (vim.keymap.set :n lhs info.callback opts)
                  (vim.keymap.set :n lhs (or info.rhs "") opts))))))
      (tset installed-maps buf nil))))

(lambda close-diff-single-tab [diff]
  (let [current-win (vim.api.nvim_get_current_win)
        wins (or diff.wins [])
        keep (if (vim.tbl_contains wins current-win)
                 current-win
                 (let [first-win (. wins 1)]
                   (if (and first-win (vim.api.nvim_win_is_valid first-win)) first-win current-win)))]
    (each [_ win (ipairs wins)]
      (when (and (vim.api.nvim_win_is_valid win) (not= win keep))
        (pcall vim.api.nvim_win_close win true)))
    (when (vim.api.nvim_win_is_valid keep)
      (let [scratch (scratch-buffer nil)]
        (pcall vim.api.nvim_win_set_buf keep scratch)))))

(var sync-diff-maps nil)

(lambda close-diff []
  (let [diff vim.t.commit_review_diff]
    (when diff
      (let [multi (> (length (vim.api.nvim_list_tabpages)) 1)]
        (var closed false)
        (var close-err nil)
        (if multi
            (do
              (each [_ buf (ipairs (or diff.buffers []))]
                (restore-buffer-maps buf))
              (tset vim.t :commit_review_diff nil)
              (let [(ok err) (pcall #(vim.cmd "tabclose"))]
                (set closed ok)
                (set close-err err)
                (when (not ok)
                  (tset vim.t :commit_review_diff diff)
                  (sync-diff-maps))))
            (do
              (close-diff-single-tab diff)
              (each [_ buf (ipairs (or diff.buffers []))]
                (restore-buffer-maps buf))
              (tset vim.t :commit_review_diff nil)
              (set closed true)))
        (if closed
            (do
              (let [overview (and diff.overview_tab (vim.api.nvim_tabpage_is_valid diff.overview_tab)
                                  diff.overview_tab)
                    origin (and diff.origin_tab (vim.api.nvim_tabpage_is_valid diff.origin_tab)
                                diff.origin_tab)]
                (if overview
                    (when (not= overview (vim.api.nvim_get_current_tabpage))
                      (pcall vim.api.nvim_set_current_tabpage overview))
                    origin
                    (when (not= origin (vim.api.nvim_get_current_tabpage))
                      (pcall vim.api.nvim_set_current_tabpage origin)))))
            (notify (.. "Failed to close diff: " (tostring close-err))))))))

(lambda install-buffer-maps [buf]
  (when (and (vim.api.nvim_buf_is_valid buf) (not (. installed-maps buf)))
    (let [saved {}]
      (each [_ entry (ipairs diff-map-lhs)]
        (let [lhs (. entry 1)
              desc (. entry 2)]
          (tset saved lhs (capture-buffer-map buf lhs))
          (vim.keymap.set :n lhs close-diff {:buffer buf :desc desc})))
      (tset installed-maps buf saved))))

(set sync-diff-maps
  (lambda []
    (let [diff vim.t.commit_review_diff
          current-tab (vim.api.nvim_get_current_tabpage)
          active (and diff (= diff.tab current-tab) diff.buffers)
          desired {}]
      (when active
        (each [_ buf (ipairs diff.buffers)]
          (tset desired buf true)))
      (let [stale []]
        (each [buf _ (pairs installed-maps)]
          (when (not (. desired buf))
            (table.insert stale buf)))
        (each [_ buf (ipairs stale)]
          (restore-buffer-maps buf)))
      (when active
        (each [_ buf (ipairs diff.buffers)]
          (install-buffer-maps buf))))))

(let [group (vim.api.nvim_create_augroup "commit-review-diff-maps" {:clear true})]
  (vim.api.nvim_create_autocmd ["TabEnter" "WinEnter"]
    {:group group :callback sync-diff-maps}))

(lambda check-diff-path [path kind]
  (when (or (path:find "\n" 1 true) (path:find "\r" 1 true))
    (error "Cannot open diff for a filename containing a newline"))
  ;; Fugitive parses `<rev>:<path>` and leading `ab:` as a URL-like revision.
  ;; Revision side is only ambiguous for a first component matching letters+colon;
  ;; index side (`:0:path`) is only ambiguous for a leading colon.
  (if (= kind :index)
      (when (path:match "^:")
        (error "Cannot open index diff for a filename starting with a colon"))
      (when (path:match "^%a+:")
        (error "Cannot open revision diff for a filename whose first path component starts with letters followed by a colon"))))

(fn place-side [win side]
  (if (or (not side) side.empty)
      (vim.api.nvim_win_set_buf win (scratch-buffer nil))
      side.binary
      (vim.api.nvim_win_set_buf win (scratch-buffer [(or side.text "")]))
      side.worktree
      (vim.api.nvim_win_set_buf win side.worktree)
      side.index
      (do
        (check-diff-path side.path :index)
        (vim.cmd (.. "Gedit " (vim.fn.fnameescape (.. ":" side.path)))))
      side.rev
      (do
        (check-diff-path side.path :rev)
        (vim.cmd (.. "Gedit " (vim.fn.fnameescape (.. side.rev ":" side.path)))))
      (error (.. "invalid diff side: " (vim.inspect side)))))

(lambda open-pair [opts]
  (let [repo opts.repo
        origin-tab (or opts.origin_tab (vim.api.nvim_get_current_tabpage))
        overview-tab opts.overview_tab
        meta (or opts.meta {})
        error-prefix (or opts.error_prefix "Failed to open diff: ")
        tabs-before (tab-set)
        bufs-before (buf-set)]
    (let [(ok err) (pcall (lambda []
      (vim.cmd.tabnew)
      (let [initial-buf (vim.api.nvim_get_current_buf)]
        (vim.cmd (.. "lcd " (vim.fn.fnameescape repo)))
        (let [left-win (vim.api.nvim_get_current_win)]
          (place-side left-win opts.left)
          (vim.cmd "rightbelow vsplit")
          (let [right-win (vim.api.nvim_get_current_win)]
            (place-side right-win opts.right)
            (each [_ win (ipairs [left-win right-win])]
              (vim.api.nvim_win_call win #(vim.cmd "diffthis")))
            (let [left-buf (vim.api.nvim_win_get_buf left-win)
                  right-buf (vim.api.nvim_win_get_buf right-win)
                  state {:overview_tab overview-tab
                         :origin_tab origin-tab
                         :tab (vim.api.nvim_get_current_tabpage)
                         :repo repo
                         :buffers [left-buf right-buf]
                         :wins [left-win right-win]}]
              (each [key value (pairs meta)]
                (tset state key value))
              (tset vim.t :commit_review_diff state)
              (when (and (not= initial-buf left-buf) (not= initial-buf right-buf)
                         (vim.api.nvim_buf_is_valid initial-buf))
                (pcall vim.api.nvim_buf_delete initial-buf {:force true}))
              (sync-diff-maps)))))))]
      (if ok
          vim.t.commit_review_diff
          (let [fallback (or overview-tab origin-tab)]
            (each [buf _ (pairs installed-maps)]
              (when (not (. bufs-before buf))
                (restore-buffer-maps buf)))
            (close-new-tabs tabs-before fallback)
            (delete-new-buffers bufs-before)
            (when (and fallback (vim.api.nvim_tabpage_is_valid fallback))
              (pcall vim.api.nvim_set_current_tabpage fallback))
            (notify (.. error-prefix (tostring err)))
            nil)))))

(lambda open-file [state index]
  (let [file (. state.files index)]
    (when file
      (open-pair
        {:repo state.repo
         :origin_tab state.origin_tab
         :overview_tab state.tab
         :error_prefix "Failed to open commit review: "
         :meta {:base state.base
                :target state.target
                :file_index index}
         :left (if (or (not state.base) (= file.status "A"))
                   {:empty true}
                   file.binary
                   {:binary true
                    :text (.. "Binary file (base): " (or file.old_path file.new_path))}
                   {:rev state.base :path file.old_path})
         :right (if (= file.status "D")
                    {:empty true}
                    file.binary
                    {:binary true
                     :text (.. "Binary file (target): " (or file.new_path file.old_path))}
                    {:rev state.target :path file.new_path})}))))

(lambda open-current-file [state]
  (let [win (vim.api.nvim_get_current_win)
        lnum (. (vim.api.nvim_win_get_cursor win) 1)
        index (. state.line_to_file (tostring lnum))]
    (when index
      (open-file state index))))

(lambda move-file [state direction]
  (let [win (vim.api.nvim_get_current_win)
        lnum (. (vim.api.nvim_win_get_cursor win) 1)
        line-count (vim.api.nvim_buf_line_count (vim.api.nvim_win_get_buf win))]
    (var target nil)
    (if (> direction 0)
        (for [line (+ lnum 1) line-count 1]
          (when (and (not target) (. state.line_to_file (tostring line)))
            (set target line)))
        (for [line (- lnum 1) 1 -1]
          (when (and (not target) (. state.line_to_file (tostring line)))
            (set target line))))
    (when target
      (vim.api.nvim_win_set_cursor win [target 0]))))

(lambda click-file [state]
  (let [mouse (vim.fn.getmousepos)
        line (. mouse :line)]
    (when (and line (> line 0))
      (let [win (vim.api.nvim_get_current_win)]
        (vim.api.nvim_win_set_cursor win [line 0])
        (let [index (. state.line_to_file (tostring line))]
          (when index
            (open-file state index)))))))

(lambda close-overview [state]
  (let [origin state.origin_tab]
    (if (> (length (vim.api.nvim_list_tabpages)) 1)
        (pcall #(vim.cmd "tabclose"))
        (pcall #(vim.cmd "bdelete")))
    (when (and origin (vim.api.nvim_tabpage_is_valid origin)
               (not= origin (vim.api.nvim_get_current_tabpage)))
      (pcall vim.api.nvim_set_current_tabpage origin))))

(fn open-overview [repo base target is-range data]
  (let [origin-tab (vim.api.nvim_get_current_tabpage)
        tabs-before (tab-set)
        bufs-before (buf-set)]
    (let [(ok result) (pcall (lambda []
      (vim.cmd.tabnew)
      (let [tab (vim.api.nvim_get_current_tabpage)
            win (vim.api.nvim_get_current_win)
            buf (vim.api.nvim_get_current_buf)
            state {:repo repo
                   :base base
                   :target target
                   :is_range is-range
                   :commit data.commit
                   :files data.files
                   :line_to_file {}
                   :tab tab
                   :origin_tab origin-tab
                   :win win
                   :buf buf}
            rendered (render-overview state data.base_short data.target_short)]
        (set (. vim.bo buf :buftype) "nofile")
        (set (. vim.bo buf :bufhidden) "wipe")
        (set (. vim.bo buf :swapfile) false)
        (set (. vim.bo buf :modifiable) true)
        (vim.api.nvim_buf_set_lines buf 0 -1 false rendered.lines)
        (apply-overview-highlights buf rendered.highlights)
        (set (. vim.bo buf :modifiable) false)
        (set (. vim.bo buf :readonly) true)
        (tset vim.b :commit_review state)
        (vim.api.nvim_win_set_cursor win [rendered.first_file_line 0])
        (vim.keymap.set :n "<CR>" #(open-current-file state)
                        {:buffer buf :desc "Open File Diff"})
        (vim.keymap.set :n "o" #(open-current-file state)
                        {:buffer buf :desc "Open File Diff"})
        (vim.keymap.set :n "q" #(close-overview state)
                        {:buffer buf :desc "Close Commit Review"})
        (vim.keymap.set :n "<leader>q" #(close-overview state)
                        {:buffer buf :desc "Close Review Tab"})
        (vim.keymap.set :n "]f" #(move-file state 1)
                        {:buffer buf :desc "Next File"})
        (vim.keymap.set :n "[f" #(move-file state -1)
                        {:buffer buf :desc "Previous File"})
        (vim.keymap.set :n "<LeftRelease>" #(click-file state)
                        {:buffer buf :desc "Open File Diff"})
        state)))]
      (if ok
          result
          (do
            (close-new-tabs tabs-before origin-tab)
            (delete-new-buffers bufs-before)
            (when (and origin-tab (vim.api.nvim_tabpage_is_valid origin-tab))
              (pcall vim.api.nvim_set_current_tabpage origin-tab))
            (notify (.. "Failed to open commit review: " (tostring result)))
            nil)))))

(lambda open [opts]
  (let [repo (and opts opts.repo)
        raw-target (and opts opts.target)
        raw-base (and opts opts.base)
        target-arg (if (and raw-target (not= raw-target "")) raw-target nil)
        base-arg (if (and raw-base (not= raw-base "")) raw-base nil)
        is-range (and opts opts.is_range true)]
    (if (or (not repo) (= repo "") (not target-arg))
        (do
          (notify "Failed to open commit review: missing repository or target")
          nil)
        (let [target (resolve-commit repo (tostring target-arg))]
          (if (not target)
              (do
                (notify (.. "Failed to open commit review: unable to resolve "
                            (tostring target-arg)))
                nil)
              (let [base (if base-arg (resolve-commit repo (tostring base-arg)) nil)]
                (if (and base-arg (not base))
                    (do
                      (notify (.. "Failed to open commit review: unable to resolve "
                                  (tostring base-arg)))
                      nil)
                    (let [(ok data) (pcall (lambda []
                      (let [files (read-files repo base target)
                            commit (if is-range nil (parse-commit repo target))
                            base-short (if base (short-sha repo base) nil)
                            target-short (short-sha repo target)]
                        {:files files
                         :commit commit
                         :base_short base-short
                         :target_short target-short})))]
                      (if (not ok)
                          (do
                            (notify (.. "Failed to open commit review: " (tostring data)))
                            nil)
                          (open-overview repo base target is-range data))))))))))

(lambda open-diff [opts]
  (let [opts (or opts {})
        repo (and opts.repo (tostring opts.repo))]
    (if (or (not repo) (= repo ""))
        (do
          (notify "Failed to open diff: missing repository")
          nil)
        (open-pair
          {:repo repo
           :left opts.left
           :right opts.right
           :origin_tab opts.origin_tab
           :overview_tab opts.overview_tab
           :meta opts.meta
           :error_prefix "Failed to open diff: "}))))

(set M.open open)
(set M.open_diff open-diff)

M
