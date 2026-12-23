-- nvim/test/review_spec.lua
-- Complete isolated XDG/config/Fennel startup: see nvim/doc/workspace-git.md#Headless-隔离.
-- 代码 review 相关配置的行为测试。
-- 运行: nvim --headless -c 'luafile test/review_spec.lua' -c 'qa!'
-- 有任何一条失败, 退出码为 1。

local suite_ok, suite_err = xpcall(function()

local expected_diffview_failures = 0
local unexpected_diffview_failures = {}
local notify = vim.notify
vim.notify = function(message, level, ...)
  local text = tostring(message)
  if text:find('Failed to open Diffview:', 1, true) then
    if text:find('intentional review failure', 1, true) then
      expected_diffview_failures = expected_diffview_failures + 1
    else
      table.insert(unexpected_diffview_failures, text)
    end
    return nil
  end
  return notify(message, level, ...)
end

local pass, fail = 0, {}
local function check(name, fn)
  local ok, err = pcall(fn)
  if ok then
    pass = pass + 1
  else
    table.insert(fail, { name, tostring(err) })
  end
end

local function expect(cond, msg)
  if not cond then error(msg or "expectation failed", 2) end
end

expect(vim.env.XDG_DATA_HOME and vim.env.XDG_DATA_HOME ~= '', 'XDG_DATA_HOME isolation is required')
expect(vim.fn.stdpath('data'):find(vim.env.XDG_DATA_HOME, 1, true) == 1, 'real Neovim data would be used')
expect(vim.env.XDG_CONFIG_HOME and vim.fn.stdpath('config'):find(vim.env.XDG_CONFIG_HOME, 1, true) == 1,
  'config/init.lua is not loaded from the isolated XDG root')

-- 触发 VeryLazy, 让 lazy 加载 gitsigns 之类的插件
vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy" })

-- 造一个临时仓库: 已提交 x.lua, 再把第 2 行改掉
local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
local function git(...)
  local args = { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@t", ... }
  local out = vim.fn.system(args)
  if vim.v.shell_error ~= 0 then error("git failed: " .. table.concat(args, " ") .. "\n" .. out) end
  return out
end
git("init", "-q")
vim.fn.writefile({ "a", "b", "c" }, root .. "/x.lua")
git("add", ".")
git("commit", "-qm", "init")
vim.fn.writefile({ "a", "b2", "c" }, root .. "/x.lua")
git("add", ".")
git("commit", "-qm", "second")
vim.fn.writefile({ "a", "B", "c" }, root .. "/x.lua")

vim.cmd.edit(root .. "/x.lua")
-- attach 是异步的: 等 on_attach 把键位建出来
vim.wait(5000, function() return vim.fn.maparg("]h", "n") ~= "" end, 20)

check("gitsigns 挂到 buffer", function()
  expect(vim.b.gitsigns_status_dict ~= nil, "gitsigns 未 attach")
end)

check("开启 word_diff", function()
  expect(require("gitsigns.config").config.word_diff == true, "word_diff 未开启")
end)

check("]h / [h 跳 hunk", function()
  expect(vim.fn.maparg("]h", "n") ~= "", "]h 未映射")
  expect(vim.fn.maparg("[h", "n") ~= "", "[h 未映射")
end)

check("<leader>h* 键位齐全", function()
  -- leader 是空格, 所以 lhs 实际是 " hp" 之类
  for _, k in ipairs({ " hp", " hP", " hb", " hd", " hD", " hs", " hr", " hu", " hS", " hR" }) do
    expect(vim.fn.maparg(k, "n") ~= "", "<leader>" .. k:sub(2) .. " 未映射")
  end
end)

check("hunk 跳转可用", function()
  vim.wait(5000, function()
    local ok, hunks = pcall(require("gitsigns").get_hunks, 0)
    return ok and hunks and #hunks > 0
  end, 20)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd("normal ]h") -- 走真实键位, 不走函数
  vim.wait(3000, function() return vim.fn.line(".") == 2 end, 20)
  expect(vim.fn.line(".") == 2, "光标未跳到第 2 行, 实际 " .. vim.fn.line("."))
end)

check("preview_hunk_inline 生成虚拟行", function()
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  require("gitsigns").preview_hunk_inline()
  local found = vim.wait(3000, function()
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
      local d = m[4] or {}
      if d.virt_lines and #d.virt_lines > 0 then return true end
    end
    return false
  end, 50)
  expect(found, "没有生成 virt_lines")
  require("gitsigns").preview_hunk_inline() -- 关掉
end)

check("diffview 可打开当前仓库", function()
  local ok = pcall(vim.cmd, "DiffviewOpen")
  expect(ok, "DiffviewOpen 失败")
  vim.wait(3000, function() return #vim.api.nvim_list_tabpages() >= 2 end, 50)
  expect(#vim.api.nvim_list_tabpages() >= 2, "没有打开 diffview 标签页")
  local function count_diff()
    local n = 0
    for _, t in ipairs(vim.api.nvim_list_tabpages()) do
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(t)) do
        if vim.wo[w].diff then n = n + 1 end
      end
    end
    return n
  end
  vim.wait(3000, function() return count_diff() >= 2 end, 50)
  expect(count_diff() >= 2, "diff 窗口不足: " .. count_diff())
  pcall(vim.cmd, "DiffviewClose")
end)

check("C buffer 设置 tags 且有 gd 兜底", function()
  local c = root .. "/m.c"
  vim.fn.writefile({ "int main(void) { return 0; }" }, c)
  vim.cmd.edit(c)
  expect(vim.bo.filetype == "c", "filetype 不是 c: " .. vim.bo.filetype)
  expect(vim.bo.tags:find("tags", 1, true) ~= nil, "tags 未设置: " .. vim.bo.tags)
  expect(vim.fn.maparg("gd", "n") ~= "", "gd 未映射")
end)

check("NVIM_NO_LINT=1 关闭 C 的 lint", function()
  local c = root .. "/n.c"
  vim.fn.writefile({ "int main(void) { return 0; }" }, c)
  local res = vim.system({
    vim.v.progpath, "--headless",
    "-c", "edit " .. c,
    "-c", "lua io.write(vim.inspect(require('lint').linters_by_ft.c))",
    "-c", "qa!",
  }, { env = { NVIM_NO_LINT = "1" } }):wait()
  expect(res.code == 0, "子进程退出码 " .. tostring(res.code))
  expect(res.stdout:find("nil", 1, true) or res.stdout:find("{}", 1, true),
    "lint 仍然启用: " .. vim.inspect(res.stdout))
end)

check("远程走内置 :connect", function()
  expect(vim.fn.exists(":connect") > 0, ":connect 不存在")
  expect(vim.fn.maparg(" rc", "n") ~= "", "<leader>rc 未映射")
  expect(vim.fn.maparg(" rs", "n") ~= "", "<leader>rs 未映射")
  expect(vim.fn.exists(":RemoteStart") == 0, "remote-nvim 仍然定义着 :RemoteStart")
end)


local review = require('git-review')
local gitsigns = require('gitsigns')
local source_buf = vim.fn.bufnr(root .. '/x.lua')
local function staged()
  return vim.trim(git('diff', '--cached', '--name-only'))
end
local function run(args)
  local res = vim.system(args, { text = true }):wait()
  expect(res.code == 0, table.concat(args, ' ') .. '\n' .. (res.stderr or ''))
end
local main_tab = vim.api.nvim_get_current_tabpage()
local function use_source()
  if not vim.api.nvim_tabpage_is_valid(main_tab) then main_tab = vim.api.nvim_get_current_tabpage() end
  vim.api.nvim_set_current_tabpage(main_tab)
  vim.cmd('edit! ' .. root .. '/x.lua')
end
local function map_callback(lhs)
  return vim.fn.maparg(lhs, 'n', false, true).callback()
end
local function hunks()
  return gitsigns.get_hunks(source_buf) or {}
end
local function wait_staged(expected)
  return vim.wait(5000, function() return (staged() ~= '') == expected end, 50)
end
local function refresh_git()
  local done, refresh_err = false, nil
  gitsigns.refresh(function(err) done, refresh_err = true, err end)
  expect(vim.wait(5000, function() return done end, 20), 'gitsigns refresh timed out')
  expect(not refresh_err, tostring(refresh_err))
end
local function tab_state(tab)
  return vim.t[tab]
end
local function has_key(context, lhs)
  for _, map in ipairs(require('diffview.config').get_config().keymaps[context]) do
    if map[2] == lhs then return true end
  end
  return false
end

check('gitsigns and Diffview keymap descriptions stay exact', function()
  use_source()
  local expected = {
    [' hp'] = 'Preview hunk inline', [' hP'] = 'Preview hunk float', [' hb'] = 'Blame line',
    [' hd'] = 'Diff vs base', [' hD'] = 'Diff vs ~1', [' hB'] = 'Reset diff base',
    [' hs'] = 'Toggle hunk staging', [' hr'] = 'Discard hunk', [' hu'] = 'Undo hunk staging',
    [' hS'] = 'Stage buffer', [' hU'] = 'Unstage buffer', [' hR'] = 'Discard buffer changes',
    [' gS'] = 'Gitsigns diff',
  }
  for lhs, desc in pairs(expected) do
    local map = vim.fn.maparg(lhs, 'n', false, true)
    expect(not vim.tbl_isempty(map), lhs .. ' missing')
    expect(map.desc == desc, lhs .. ' desc was ' .. tostring(map.desc))
  end
  expect(vim.fn.maparg(' hs', 'x', false, true).desc == 'Toggle selection staging', 'visual hs desc mismatch')
  expect(vim.fn.maparg(' hr', 'x', false, true).desc == 'Discard selection', 'visual hr desc mismatch')
  for lhs, desc in pairs({ [' gr'] = 'Select Repository History', [' gH'] = 'Current Repository History',
    [' gh'] = 'Current File History', [' gd'] = 'Diff Workspace vs Index', [' gD'] = 'Diff Branch vs Upstream',
    [' gq'] = 'Close Diff and Return' }) do
    expect(vim.fn.maparg(lhs, 'n', false, true).desc == desc, lhs .. ' Diffview desc mismatch')
  end
end)

check('<leader>gS invokes Gitsigns diff, never diffthis', function()
  local map = vim.fn.maparg(' gS', 'n', false, true)
  expect(map.rhs and map.rhs:find('Gitsigns diff', 1, true) ~= nil, 'Gitsigns diff was not mapped: ' .. tostring(map.rhs))
  expect(not map.rhs:find('diffthis', 1, true), 'gS used diffthis')
  expect(map.rhs ~= nil or map.callback ~= nil, 'gS has no executable mapping')
end)

check('<leader>hs toggles a hunk without losing worktree content', function()
  use_source()
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  refresh_git()
  expect(wait_staged(false), 'fixture started with staged changes')
  vim.wait(3000, function() return #hunks() > 0 end, 50)
  map_callback(' hs')
  expect(wait_staged(true), 'hs did not stage hunk')
  refresh_git()
  vim.wait(3000, function() return #hunks() == 0 end, 50)
  map_callback(' hs')
  expect(wait_staged(false), 'second hs did not unstage hunk')
  refresh_git()
  vim.wait(3000, function() return #hunks() > 0 end, 50)
  expect(vim.fn.readfile(root .. '/x.lua')[2] == 'B', 'hs changed worktree content')
end)

check('<leader>hS and hU distinguish staging from discarding', function()
  local file = root .. '/buffer.lua'
  vim.fn.writefile({ 'one', 'two' }, file)
  git('add', 'buffer.lua')
  git('commit', '-qm', 'buffer fixture')
  vim.fn.writefile({ 'one', 'changed' }, file)
  vim.cmd('edit! ' .. file)
  vim.wait(3000, function() return vim.b.gitsigns_status_dict ~= nil end, 50)
  refresh_git()
  expect(vim.wait(3000, function()
    local current_hunks = gitsigns.get_hunks(0)
    return current_hunks and #current_hunks > 0
  end, 50), 'hS fixture has no unstaged hunk')
  map_callback(' hS')
  expect(wait_staged(true), 'hS did not stage buffer')
  refresh_git()
  map_callback(' hU')
  expect(wait_staged(false), 'hU did not reset index')
  expect(vim.fn.readfile(file)[2] == 'changed', 'hU discarded worktree content')
end)

check('<leader>hR discards only the temporary worktree change', function()
  use_source()
  refresh_git()
  expect(vim.wait(3000, function() return #hunks() > 0 end, 50), 'hR fixture has no unstaged hunk')
  map_callback(' hR')
  expect(vim.api.nvim_buf_get_lines(source_buf, 1, 2, false)[1] == 'b2', 'hR did not restore buffer content')
  vim.cmd.write()
  local ok = vim.wait(5000, function()
    return vim.fn.readfile(root .. '/x.lua')[2] == 'b2'
  end, 50)
  expect(ok, 'hR did not restore HEAD content')
  expect(staged() == '', 'hR left index changes')
  vim.fn.writefile({ 'a', 'B', 'c' }, root .. '/x.lua')
  vim.cmd('edit!')
  vim.wait(3000, function() return #hunks() > 0 end, 50)
end)

check('buffer base reset stays local and uses reset_base(false)', function()
  use_source()
  local config = require('gitsigns.config').config
  local original_global, original_reset = config.base, gitsigns.reset_base
  local called
  gitsigns.reset_base = function(global) called = global end
  vim.fn.maparg(' hB', 'n', false, true).callback()
  gitsigns.reset_base = original_reset
  expect(called == false, 'hB did not explicitly pass false')
  expect(config.base == original_global, 'global gitsigns base changed')
end)

check('revision helpers preserve commit, range, worktree and upstream semantics', function()
  use_source()
  local original = vim.cmd
  local calls = {}
  vim.cmd = function(command) table.insert(calls, command) end
  review.diff('abc123^!')
  review.diff('A..B')
  review.diff('abc123')
  review.diff()
  review['diff-upstream']()
  vim.cmd = original
  expect(#calls == 5, 'expected five DiffviewOpen calls')
  local expected = { 'abc123^!', 'A..B', 'abc123', nil, 'origin/master...HEAD' }
  for i, command in ipairs(calls) do
    expect(command.cmd == 'DiffviewOpen', 'revision used the wrong command')
    expect(command.args[1] == '-C' .. root, 'revision omitted repository -C')
    expect(command.args[2] == expected[i], 'revision mismatch at ' .. i .. ': ' .. tostring(command.args[2]))
    expect(command.args[2] ~= 'origin/master..HEAD', 'gD lost its three-dot comparison')
  end
  vim.wait(20)
end)

check('repository picker selects exactly one repository with structured -C', function()
  local second = root .. '/second'
  vim.fn.mkdir(second, 'p')
  run({ 'git', '-C', second, 'init', '-q' })
  vim.fn.writefile({ 'second' }, second .. '/second.txt')
  run({ 'git', '-C', second, 'add', '.' })
  run({ 'git', '-C', second, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qm', 'second' })
  vim.t.workspace_root = root
  vim.t.workspace_repos = { root, second }
  local original_pick, original_cmd = require('snacks.picker').pick, vim.cmd
  local opts, calls
  require('snacks.picker').pick = function(o) opts = o end
  vim.cmd = function(command) calls = { command } end
  review['select-repository']()
  expect(opts and #opts.items == 2, 'repository picker did not receive both repositories')
  opts.confirm.action({ close = function() end }, opts.items[2])
  vim.wait(1000, function() return calls ~= nil end, 10)
  vim.cmd = original_cmd
  require('snacks.picker').pick = original_pick
  expect(calls and calls[1].cmd == 'DiffviewFileHistory', 'selected repository did not open history')
  expect(calls[1].args[1] == '-C' .. second and #calls[1].args == 1, 'wrong selected repository or extra path')
  vim.wait(20)
end)

local function current_view()
  return require('diffview.lib').get_current_view()
end
local function wait_review(origin)
  local ready = vim.wait(5000, function()
    local view = current_view()
    return view and view.ready and vim.api.nvim_tabpage_is_valid(view.tabpage)
      and view.tabpage ~= origin and tab_state(view.tabpage).review_origin_tab == origin
  end, 50)
  expect(ready, 'timed out waiting for a fully inherited Diffview context')
  local view = current_view()
  expect(view and view.ready and vim.api.nvim_tabpage_is_valid(view.tabpage), 'Diffview view is not ready')
  expect(view.tabpage ~= origin and tab_state(view.tabpage).review_origin_tab == origin,
    'Diffview origin was not fully inherited')
  return view
end

local function select_panel_file(view, path, kind)
  vim.api.nvim_set_current_win(view.panel.winid)
  for i in ipairs(vim.api.nvim_buf_get_lines(view.panel.bufid, 0, -1, false)) do
    vim.api.nvim_win_set_cursor(view.panel.winid, { i, 0 })
    local item = view.panel:get_item_at_cursor()
    if item and item.path == path and (not kind or item.kind == kind) then return item end
  end
  return nil
end

check('Diffview native panel stages, unstages and restores a working entry', function()
  use_source()
  local origin = vim.api.nvim_get_current_tabpage()
  review.diff()
  local view = wait_review(origin)
  local loaded = vim.wait(5000, function()
    return #view.files.working > 0 and view.cur_entry and view.cur_entry.opened
  end, 50)
  expect(loaded, 'Diffview working panel did not finish loading')
  select_panel_file(view, 'x.lua')
  require('diffview.actions').toggle_stage_entry()
  expect(wait_staged(true), 'native stage panel action did not stage x.lua')
  expect(vim.wait(5000, function() return select_panel_file(view, 'x.lua', 'staged') ~= nil end, 50),
    'staged panel did not refresh after native stage')
  select_panel_file(view, 'x.lua', 'staged')
  require('diffview.actions').toggle_stage_entry()
  expect(wait_staged(false), 'native staged panel action did not unstage x.lua: ' .. staged())
  expect(vim.wait(5000, function() return select_panel_file(view, 'x.lua', 'working') ~= nil end, 50),
    'working panel did not refresh after native unstage')
  select_panel_file(view, 'x.lua', 'working')
  require('diffview.actions').restore_entry()
  expect(vim.wait(5000, function() return vim.fn.readfile(root .. '/x.lua')[2] == 'b2' end, 50),
    'native restore panel action did not restore x.lua')
  review.close()
  vim.fn.writefile({ 'a', 'B', 'c' }, root .. '/x.lua')
  vim.cmd('edit! ' .. root .. '/x.lua')
end)
check('repository history inherits context and close restores its origin tab', function()
  pcall(vim.cmd, 'DiffviewClose')
  vim.wait(50)
  use_source()
  vim.t.workspace_root = root
  vim.t.workspace_repos = nil
  local origin = vim.api.nvim_get_current_tabpage()
  review['current-repository-history']()
  local view = wait_review(origin)
  local state = tab_state(view.tabpage)
  expect(state.workspace_root == root and state.selected_repo == root, 'review context mismatch')
  expect(state.review_source_buf == nil and state.review_source_file == nil, 'repository history kept file context')
  local loaded = vim.wait(5000, function()
    return not view.panel.updating and #view.panel.entries > 0 and view.cur_entry and view.cur_entry.opened
  end, 50)
  expect(loaded, 'repository history panel did not finish loading')
  local folded
  vim.api.nvim_set_current_win(view.panel.winid)
  for i in ipairs(vim.api.nvim_buf_get_lines(view.panel.bufid, 0, -1, false)) do
    vim.api.nvim_win_set_cursor(view.panel.winid, { i, 0 })
    local entry = view.panel:get_log_entry_at_cursor()
    if entry then folded = entry; break end
  end
  expect(folded, 'no multi-file history entry found for fold action')
  local before_fold = folded.folded
  require('diffview.actions').toggle_fold()
  expect(folded.folded ~= before_fold, 'native history fold action did not change fold state')
  require('diffview.actions').toggle_fold()
  expect(folded.folded == before_fold, 'native history fold action did not restore fold state')
  review.close()
  expect(vim.api.nvim_get_current_tabpage() == origin, 'close did not restore origin tab')
  expect(state ~= nil, 'review tab state was not captured')
end)

check('failed Diffview open clears pending context before native history', function()
  use_source()
  vim.t.workspace_name = 'stale-pending-sentinel'
  vim.t.workspace_root = '/stale/workspace'
  local original = vim.cmd
  vim.cmd = function() error('intentional review failure') end
  review.diff()
  vim.cmd = original
  expect(expected_diffview_failures == 1, 'intentional open failure was not reported once')
  local origin = vim.api.nvim_get_current_tabpage()
  vim.cmd({ cmd = 'DiffviewFileHistory', args = { '-C' .. root } })
  local opened = vim.wait(5000, function()
    local view = current_view()
    return view and view.ready and vim.api.nvim_tabpage_is_valid(view.tabpage) and view.tabpage ~= origin
  end, 50)
  expect(opened, 'native Diffview history did not open after intentional failure')
  local state = tab_state(current_view().tabpage)
  expect(state.workspace_name == nil and state.workspace_name ~= 'stale-pending-sentinel',
    'stale pending workspace name leaked into native history')
  expect(state.selected_repo == nil and state.review_origin_tab == nil,
    'stale pending review context leaked into native history')
  review.close()
  vim.t.workspace_name = nil
  vim.t.workspace_root = root
end)
check('closing review with a deleted origin does not create a replacement tab', function()
  use_source()
  local origin = vim.api.nvim_get_current_tabpage()
  review['current-repository-history']()
  local view = wait_review(origin)
  local history_loaded = vim.wait(5000, function()
    return not view.panel.updating and #view.panel.entries > 0 and view.cur_entry and view.cur_entry.opened
  end, 50)
  expect(history_loaded == true, 'deleted-origin history panel did not finish loading')
  local before = #vim.api.nvim_list_tabpages()
  vim.api.nvim_set_current_tabpage(origin)
  vim.cmd.tabclose()
  vim.api.nvim_set_current_tabpage(view.tabpage)
  review.close()
  expect(not vim.api.nvim_tabpage_is_valid(origin), 'origin fixture was not closed')
  expect(#vim.api.nvim_list_tabpages() < before, 'close created an unexpected replacement tab')
end)

check('file history sets the selected commit on the original buffer only', function()
  use_source()
  vim.t.workspace_root = root
  local origin = vim.api.nvim_get_current_tabpage()
  review['current-file-history']()
  local view = wait_review(origin)
  local history_loaded = vim.wait(5000, function()
    return not view.panel.updating and view.cur_entry and view.cur_entry.opened
  end, 50)
  expect(history_loaded, 'file history initial entry did not finish loading')
  local state = tab_state(view.tabpage)
  expect(state.selected_repo == root, 'file history used the wrong repository')
  expect(state.review_source_buf == source_buf, 'file history source buffer mismatch')
  expect(state.review_source_file == root .. '/x.lua', 'file history source file mismatch')
  local selected
  vim.api.nvim_set_current_win(view.panel.winid)
  vim.wait(5000, function()
    for i in ipairs(vim.api.nvim_buf_get_lines(view.panel.bufid, 0, -1, false)) do
      vim.api.nvim_win_set_cursor(view.panel.winid, { i, 0 })
      local item = view.panel:get_item_at_cursor()
      if item and item.commit and item.commit.hash then selected = item; return true end
    end
    return false
  end, 50)
  expect(selected and selected.commit and selected.commit.hash, 'history panel did not select a commit entry')
  local config = require('gitsigns.config').config
  local original_global, original_change = config.base, gitsigns.change_base
  local base, global
  gitsigns.change_base = function(hash, all) base, global = hash, all end
  review['set-file-base']()
  gitsigns.change_base = original_change
  expect(base == selected.commit.hash, 'selected commit hash was not passed to change_base')
  expect(global == false, 'file base did not explicitly pass false')
  expect(config.base == original_global, 'file history changed global base')
  expect(vim.api.nvim_get_current_tabpage() == origin and vim.api.nvim_get_current_buf() == source_buf,
    'setting file base did not return to the source buffer')
  vim.api.nvim_set_current_tabpage(view.tabpage)
  vim.wait(5000, function() return view.cur_entry and view.cur_entry.opened end, 50)
  review.close()
  vim.wait(100)
end)

check('deleted origin keeps file history panel intact and base unchanged', function()
  use_source()
  vim.t.workspace_root = root
  local origin = vim.api.nvim_get_current_tabpage()
  review['current-file-history']()
  local view = wait_review(origin)
  expect(vim.wait(5000, function()
    return not view.panel.updating and view.cur_entry and view.cur_entry.opened
  end, 50), 'invalid-origin history did not finish loading')
  local selected
  vim.api.nvim_set_current_win(view.panel.winid)
  for i in ipairs(vim.api.nvim_buf_get_lines(view.panel.bufid, 0, -1, false)) do
    vim.api.nvim_win_set_cursor(view.panel.winid, { i, 0 })
    local item = view.panel:get_item_at_cursor()
    if item and item.commit and item.commit.hash then selected = item; break end
  end
  expect(selected, 'invalid-origin fixture selected no commit')
  vim.api.nvim_set_current_tabpage(origin)
  vim.cmd.tabclose()
  vim.api.nvim_set_current_tabpage(view.tabpage)
  vim.api.nvim_set_current_win(view.panel.winid)
  local panel_buf = vim.api.nvim_get_current_buf()
  local original_change = gitsigns.change_base
  local original_notify = vim.notify
  local called, notice, notice_level = false, nil, nil
  gitsigns.change_base = function() called = true end
  vim.notify = function(message, level) notice, notice_level = tostring(message), level end
  review['set-file-base']()
  gitsigns.change_base = original_change
  vim.notify = original_notify
  expect(not called, 'invalid origin unexpectedly called change_base')
  expect(notice == 'The original review tab is no longer valid' and notice_level == vim.log.levels.ERROR,
    'invalid origin did not produce a targeted ERROR notice: ' .. tostring(notice))
  expect(vim.api.nvim_get_current_tabpage() == view.tabpage, 'invalid origin left the review tab')
  expect(vim.api.nvim_get_current_buf() == panel_buf, 'invalid origin replaced the history panel buffer')
  review.close()
end)
check('Diffview native fold, stage and help mappings remain available', function()
  for _, lhs in ipairs({ 'za', 'zo', 'zc', 'zM', 'zR', 's', 'S', 'U', 'X', 'g?' }) do
    expect(has_key('file_panel', lhs), 'file panel default missing: ' .. lhs)
    if lhs ~= 's' and lhs ~= 'S' and lhs ~= 'U' and lhs ~= 'X' then
      expect(has_key('file_history_panel', lhs), 'history panel default missing: ' .. lhs)
    end
  end
  expect(has_key('file_history_panel', '<leader>gb'), 'file base mapping missing')
  local found_base_desc = false
  for _, map in ipairs(require('diffview.config').get_config().keymaps.file_history_panel) do
    if map[2] == '<leader>gb' then found_base_desc = map[4].desc == 'Set file diff base' end
  end
  expect(found_base_desc, 'file base mapping desc mismatch')
end)

check(':Gitsigns diff opens a real file tree with staged sections', function()
  use_source()
  refresh_git()
  git('add', 'x.lua')
  expect(wait_staged(true), 'gS fixture did not stage buffer')
  vim.fn.writefile({ 'a', 'B', 'C' }, root .. '/x.lua')
  vim.cmd('edit!')
  local origin = vim.api.nvim_get_current_tabpage()
  vim.cmd('Gitsigns diff')
  local found = vim.wait(5000, function()
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(buf):find('gitsigns%-diff://') then return true end
    end
    return false
  end, 50)
  expect(found, 'Gitsigns diff file tree did not open')
  local tree_lines = {}
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_get_name(buf):find('gitsigns%-diff://') then
      tree_lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
    end
  end
  local text = table.concat(tree_lines, '\n')
  expect(text:find('Staged', 1, true) and text:find('Unstaged', 1, true), 'staged file sections are missing: ' .. text)
  expect(vim.api.nvim_get_current_tabpage() ~= origin, 'Gitsigns diff did not open a separate view')
  vim.cmd.tabclose()
end)

local oil_fixtures = {}
local function repo_toplevel(dir)
  local res = vim.system({ 'git', '-C', dir, 'rev-parse', '--show-toplevel' }, { text = true }):wait()
  expect(res.code == 0, 'git rev-parse failed in ' .. dir .. ': ' .. (res.stderr or ''))
  return vim.uv.fs_realpath(vim.trim(res.stdout or ''))
end
local function open_oil(dir)
  require('oil').open(dir)
  expect(vim.wait(5000, function()
    return vim.bo.filetype == 'oil' and vim.uv.fs_realpath(require('oil').get_current_dir(0) or '') == dir
  end, 20), 'real Oil did not finish opening ' .. dir)
end

check('gH in Oil opens history of the browsed repository, not the launch cwd', function()
  local oil_repo = vim.fn.tempname()
  vim.fn.mkdir(oil_repo, 'p')
  run({ 'git', '-C', oil_repo, 'init', '-q' })
  vim.fn.writefile({ 'oil' }, oil_repo .. '/oil.txt')
  run({ 'git', '-C', oil_repo, 'add', '.' })
  run({ 'git', '-C', oil_repo, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qm', 'oil' })
  oil_repo = vim.uv.fs_realpath(oil_repo)
  table.insert(oil_fixtures, oil_repo)
  local oil_top = repo_toplevel(oil_repo)
  local cwd_top = repo_toplevel(vim.fn.getcwd())
  expect(oil_top ~= cwd_top, 'Oil fixture must differ from the launch cwd repository')
  use_source()
  open_oil(oil_repo)
  local origin = vim.api.nvim_get_current_tabpage()
  map_callback(' gH')
  local view = wait_review(origin)
  local state = tab_state(view.tabpage)
  expect(state.selected_repo == oil_top, 'Oil history selected the wrong repository: ' .. tostring(state.selected_repo))
  expect(state.selected_repo ~= cwd_top, 'Oil history fell back to the launch cwd repository')
  expect(state.review_source_buf == nil and state.review_source_file == nil, 'Oil repository history kept file context')
  local loaded = vim.wait(5000, function()
    return not view.panel.updating and #view.panel.entries > 0 and view.cur_entry and view.cur_entry.opened
  end, 50)
  expect(loaded, 'Oil repository history panel did not finish loading')
  review.close()
  expect(vim.api.nvim_get_current_tabpage() == origin, 'close did not restore the Oil origin tab')
  use_source()
end)

check('gH in Oil outside a Git worktree only notifies without opening a view', function()
  local plain = vim.fn.tempname()
  vim.fn.mkdir(plain, 'p')
  plain = vim.uv.fs_realpath(plain)
  table.insert(oil_fixtures, plain)
  use_source()
  open_oil(plain)
  local tabs = #vim.api.nvim_list_tabpages()
  local original_notify = vim.notify
  local notices = {}
  vim.notify = function(message, level) table.insert(notices, { message = tostring(message), level = level }) end
  local ok, err = pcall(map_callback, ' gH')
  vim.notify = original_notify
  expect(ok, 'gH outside a worktree raised: ' .. tostring(err))
  expect(#notices == 1 and notices[1].level == vim.log.levels.ERROR
    and notices[1].message == 'Current buffer is not in a Git worktree',
    'expected one targeted ERROR notice: ' .. vim.inspect(notices))
  expect(#vim.api.nvim_list_tabpages() == tabs, 'gH outside a worktree opened a tab')
  expect(current_view() == nil, 'gH outside a worktree opened a Diffview view')
  use_source()
end)

check('Oil without a usable directory falls back to cwd for gH', function()
  use_source()
  open_oil(oil_fixtures[1])
  local cwd_top = repo_toplevel(vim.fn.getcwd())
  local oil = require('oil')
  local original_get_dir, original_cmd = oil.get_current_dir, vim.cmd
  local calls = {}
  local ok, err = pcall(function()
    vim.cmd = function(command) table.insert(calls, command) end
    oil.get_current_dir = function() return nil end
    review['current-repository-history']()
    oil.get_current_dir = function() return '' end
    review['current-repository-history']()
  end)
  oil.get_current_dir, vim.cmd = original_get_dir, original_cmd
  expect(ok, 'Oil cwd fallback raised: ' .. tostring(err))
  expect(#calls == 2, 'expected two DiffviewFileHistory calls, got ' .. #calls)
  for _, command in ipairs(calls) do
    expect(command.cmd == 'DiffviewFileHistory', 'Oil fallback used the wrong command')
    expect(command.args[1] == '-C' .. cwd_top and #command.args == 1,
      'Oil fallback did not resolve the cwd repository: ' .. vim.inspect(command.args))
  end
  vim.wait(20)
  use_source()
end)
check('NO_LSP disabling behavior remains in force', function()
  expect(require('utils')['lsp-enabled'] == false, 'LSP was unexpectedly enabled in isolated test')
end)

vim.wait(200)
vim.fn.delete(root, "rf")
for _, dir in ipairs(oil_fixtures) do vim.fn.delete(dir, "rf") end

expect(expected_diffview_failures == 1, 'intentional Diffview failure notice count mismatch')
expect(#unexpected_diffview_failures == 0, 'unexpected Diffview failures: ' .. table.concat(unexpected_diffview_failures, '; '))

if #fail == 0 then
  print(("TEST PASS: %d checks"):format(pass))
else
  for _, f in ipairs(fail) do
    io.stderr:write(("TEST FAIL: %s — %s\n"):format(f[1], f[2]))
  end
  print(("TEST FAIL: %d/%d checks failed"):format(#fail, pass + #fail))
  vim.cmd("cq")
end

end, debug.traceback)
if not suite_ok then
  io.stderr:write(("TEST ERROR: review suite aborted: %s\n"):format(tostring(suite_err)))
  vim.cmd("cq")
end
