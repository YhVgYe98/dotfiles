-- nvim/test/review_spec.lua
-- Complete isolated XDG/config/Fennel startup: see nvim/doc/workspace-git.md#Headless-隔离.
-- Git review 相关配置的行为测试 (fugitive + flog + vim-gitgutter)。
-- 运行: nvim --headless -u <隔离副本>/init.lua -c 'luafile test/review_spec.lua' -c 'qa!'
-- 有任何一条失败, 退出码为 1。

local suite_ok, suite_err = xpcall(function()

local expected_graph_failures = 0
local unexpected_graph_failures = {}
local notify = vim.notify
vim.notify = function(message, level, ...)
  local text = tostring(message)
  if text:find('Failed to open Git graph:', 1, true) then
    if text:find('intentional graph failure', 1, true) then
      expected_graph_failures = expected_graph_failures + 1
    else
      table.insert(unexpected_graph_failures, text)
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
  if not cond then error(msg or 'expectation failed', 2) end
end

expect(vim.env.XDG_DATA_HOME and vim.env.XDG_DATA_HOME ~= '', 'XDG_DATA_HOME isolation is required')
expect(vim.fn.stdpath('data'):find(vim.env.XDG_DATA_HOME, 1, true) == 1, 'real Neovim data would be used')
expect(vim.env.XDG_CONFIG_HOME and vim.fn.stdpath('config'):find(vim.env.XDG_CONFIG_HOME, 1, true) == 1,
  'config/init.lua is not loaded from the isolated XDG root')

-- 触发 VeryLazy, 让 lazy 加载 workspaces/snacks 之类的插件
vim.api.nvim_exec_autocmds('User', { pattern = 'VeryLazy' })

-- 造一个临时仓库: 两次提交 x.lua, 工作区再改第 2 行
local root = vim.fn.tempname()
vim.fn.mkdir(root, 'p')
local function git(...)
  local args = { 'git', '-C', root, '-c', 'user.name=t', '-c', 'user.email=t@t', ... }
  local out = vim.fn.system(args)
  if vim.v.shell_error ~= 0 then error('git failed: ' .. table.concat(args, ' ') .. '\n' .. out) end
  return out
end
git('init', '-q')
vim.fn.writefile({ 'a', 'b', 'c' }, root .. '/x.lua')
git('add', '.')
git('commit', '-qm', 'init')
vim.fn.writefile({ 'a', 'b2', 'c' }, root .. '/x.lua')
git('add', '.')
git('commit', '-qm', 'second')
vim.fn.writefile({ 'a', 'B', 'c' }, root .. '/x.lua')

vim.cmd.edit(root .. '/x.lua')

local review = require('git-review')
local function run(args)
  local res = vim.system(args, { text = true }):wait()
  expect(res.code == 0, table.concat(args, ' ') .. '\n' .. (res.stderr or ''))
  return vim.trim(res.stdout or '')
end
local function staged()
  return vim.trim(git('diff', '--cached', '--name-only'))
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
local function graph_text()
  return table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, false), '\n')
end
local function graph_workdir()
  return vim.b.flog_state and vim.b.flog_state.workdir
end
local function wait_graph()
  expect(vim.wait(5000, function() return vim.bo.filetype == 'floggraph' end, 20), 'floggraph did not open')
end
local function repo_toplevel(dir)
  local res = vim.system({ 'git', '-C', dir, 'rev-parse', '--show-toplevel' }, { text = true }):wait()
  expect(res.code == 0, 'git rev-parse failed in ' .. dir .. ': ' .. (res.stderr or ''))
  return vim.uv.fs_realpath(vim.trim(res.stdout or ''))
end
local function capture_notices(fn)
  local notices = {}
  local original = vim.notify
  vim.notify = function(message, level) table.insert(notices, { message = tostring(message), level = level }) end
  local ok, err = pcall(fn)
  vim.notify = original
  expect(ok, tostring(err))
  return notices
end
local function placed_signs()
  local placed = vim.fn.sign_getplaced(vim.api.nvim_get_current_buf(), { group = 'gitgutter' })
  return placed[1] and placed[1].signs or {}
end
local function wait_sign(name, lnum)
  return vim.wait(5000, function()
    for _, s in ipairs(placed_signs()) do
      if s.name:find(name, 1, true) == 1 and (lnum == nil or s.lnum == lnum) then return true end
    end
    return false
  end, 50)
end
local function close_diff_windows()
  vim.cmd('diffoff!')
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    local buf = vim.api.nvim_win_get_buf(w)
    if vim.api.nvim_buf_get_name(buf):find('^fugitive://') then
      vim.api.nvim_win_close(w, true)
    end
  end
end

check('gitgutter shows change signs without operation keys', function()
  expect(vim.g.gitgutter_map_keys == 0, 'gitgutter_map_keys is not 0')
  expect(wait_sign('GitGutterLineModified', 2), 'no GitGutterLineModified sign on line 2')
  for _, lhs in ipairs({ ']h', '[h', ' hp', ' hP', ' hb', ' hd', ' hD', ' hB', ' hs', ' hr', ' hu', ' hS', ' hU', ' hR', ' gS' }) do
    expect(vim.fn.maparg(lhs, 'n') == '', lhs .. ' must stay unmapped')
  end
  expect(vim.fn.maparg(' hs', 'x') == '' and vim.fn.maparg(' hr', 'x') == '', 'visual hunk keys must stay unmapped')
end)

check('gitgutter marks added and deleted lines', function()
  vim.fn.writefile({ 'a', 'b2', 'c', 'd' }, root .. '/x.lua')
  vim.cmd('edit!')
  expect(wait_sign('GitGutterLineAdded', 4), 'no GitGutterLineAdded sign on the appended line')
  vim.fn.writefile({ 'a', 'c' }, root .. '/x.lua')
  vim.cmd('edit!')
  expect(wait_sign('GitGutterLineRemoved', nil), 'no GitGutterLineRemoved sign after removing a line')
  vim.fn.writefile({ 'a', 'B', 'c' }, root .. '/x.lua')
  vim.cmd('edit!')
  expect(wait_sign('GitGutterLineModified', 2), 'change sign did not come back')
end)

check('Git keymap descriptions stay exact', function()
  for lhs, desc in pairs({
    [' gs'] = 'Git Status', [' gl'] = 'Git Graph', [' gL'] = 'File History Graph',
    [' gb'] = 'Git Blame', [' gd'] = 'Diff vs Index', [' gD'] = 'Diff vs HEAD~1',
    [' gr'] = 'Select Repository Graph', [' gq'] = 'Close Git View',
  }) do
    local map = vim.fn.maparg(lhs, 'n', false, true)
    expect(not vim.tbl_isempty(map), lhs .. ' missing')
    expect(map.desc == desc, lhs .. ' desc was ' .. tostring(map.desc))
  end
end)

check(':Git status stages and unstages with native s/u', function()
  use_source()
  vim.cmd('Git')
  expect(vim.bo.filetype == 'fugitive', 'status buffer filetype is ' .. vim.bo.filetype)
  local function find_file_line()
    for i, l in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
      if l:find('x.lua', 1, true) then return i end
    end
    return nil
  end
  local line = find_file_line()
  expect(line, 'status buffer does not list x.lua')
  expect(staged() == '', 'fixture started with staged changes')
  vim.api.nvim_win_set_cursor(0, { line, 0 })
  vim.cmd('normal s')
  expect(vim.wait(5000, function() return staged() == 'x.lua' end, 50), 'native s did not stage x.lua')
  line = find_file_line()
  expect(line, 'staged section does not list x.lua')
  vim.api.nvim_win_set_cursor(0, { line, 0 })
  vim.cmd('normal u')
  expect(vim.wait(5000, function() return staged() == '' end, 50), 'native u did not unstage x.lua')
  expect(vim.fn.readfile(root .. '/x.lua')[2] == 'B', 's/u changed worktree content')
  vim.cmd('bdelete')
end)

check(':Gdiffsplit opens a vim diff against the index', function()
  use_source()
  vim.cmd('Gdiffsplit')
  local diff_wins, fugitive_wins = 0, 0
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.wo[w].diff then diff_wins = diff_wins + 1 end
    if vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w)):find('^fugitive://') then
      fugitive_wins = fugitive_wins + 1
    end
  end
  expect(diff_wins == 2, 'expected two diff windows, got ' .. diff_wins)
  expect(fugitive_wins == 1, 'expected one fugitive index window, got ' .. fugitive_wins)
  close_diff_windows()
  expect(#vim.api.nvim_list_wins() == 1, 'diff windows were not closed')
end)

check(':Git blame opens a blame split', function()
  use_source()
  vim.cmd('Git blame')
  expect(vim.bo.filetype == 'fugitiveblame', 'blame buffer filetype is ' .. vim.bo.filetype)
  expect(#vim.api.nvim_list_wins() == 2, 'blame did not open a split')
  expect(graph_text():find('(t', 1, true) ~= nil, 'blame split does not show the fixture author')
  vim.cmd('close')
  expect(vim.api.nvim_buf_get_name(0) == root .. '/x.lua', 'closing blame did not return to the file')
end)

check(':Flog opens a graph tab with commits and native keys', function()
  use_source()
  local origin = vim.api.nvim_get_current_tabpage()
  vim.cmd('Flog')
  wait_graph()
  expect(vim.api.nvim_get_current_tabpage() ~= origin, 'Flog did not open a new tab')
  local text = graph_text()
  expect(text:find('second', 1, true) and text:find('init', 1, true), 'graph misses fixture commits: ' .. text)
  expect(graph_workdir() == vim.uv.fs_realpath(root), 'graph workdir mismatch: ' .. tostring(graph_workdir()))
  for _, lhs in ipairs({ 'g?', 'gq', 'dd', '<CR>', '<C-N>', '<C-P>' }) do
    expect(vim.fn.maparg(lhs, 'n') ~= '', 'floggraph native key missing: ' .. lhs)
  end
  review.close()
  expect(vim.api.nvim_get_current_tabpage() == origin, 'close did not restore the origin tab')
end)

check(':Flog renders multi-line commit messages', function()
  git('commit', '--allow-empty', '-qm', 'multi subject\n\nbody line one\nbody line two')
  use_source()
  vim.cmd([[Flog -format=%s%n%b]])
  wait_graph()
  local text = graph_text()
  expect(text:find('multi subject', 1, true), 'graph misses the multi-line subject')
  expect(text:find('body line one', 1, true) and text:find('body line two', 1, true),
    'graph does not render the commit body: ' .. text)
  vim.cmd('tabclose')
end)

check('gL graphs only the current file history', function()
  vim.fn.writefile({ 'y' }, root .. '/y.lua')
  git('add', 'y.lua')
  git('commit', '-qm', 'y commit')
  use_source()
  local tabs = #vim.api.nvim_list_tabpages()
  map_callback(' gL')
  wait_graph()
  expect(#vim.api.nvim_list_tabpages() == tabs, 'file history must stay in the current tab')
  expect(#vim.api.nvim_list_wins() == 2, 'file history did not open a split')
  local text = graph_text()
  expect(text:find('second', 1, true) and text:find('init', 1, true), 'file history misses x.lua commits')
  expect(not text:find('y commit', 1, true), 'file history leaked a commit that never touched x.lua')
  review.close()
  expect(vim.bo.filetype == 'lua' and #vim.api.nvim_list_wins() == 1, 'close did not return to the file window')
end)

local oil_fixtures = {}
local function open_oil(dir)
  require('oil').open(dir)
  expect(vim.wait(5000, function()
    return vim.bo.filetype == 'oil' and vim.uv.fs_realpath(require('oil').get_current_dir(0) or '') == dir
  end, 20), 'real Oil did not finish opening ' .. dir)
end

check('gl in Oil opens graph of the browsed repository, not the launch cwd', function()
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
  map_callback(' gl')
  wait_graph()
  expect(graph_workdir() == oil_top, 'Oil graph selected the wrong repository: ' .. tostring(graph_workdir()))
  local text = graph_text()
  expect(text:find('oil', 1, true), 'Oil graph misses the browsed repository commit')
  expect(not text:find('second', 1, true), 'Oil graph fell back to the launch cwd repository')
  review.close()
  expect(vim.api.nvim_get_current_tabpage() == origin, 'close did not restore the Oil origin tab')
  expect(vim.bo.filetype == 'oil', 'close did not return to the Oil buffer')
  use_source()
end)

check('gl in Oil outside a Git worktree only notifies without opening a view', function()
  local plain = vim.fn.tempname()
  vim.fn.mkdir(plain, 'p')
  plain = vim.uv.fs_realpath(plain)
  table.insert(oil_fixtures, plain)
  use_source()
  open_oil(plain)
  local tabs = #vim.api.nvim_list_tabpages()
  local notices = capture_notices(function() map_callback(' gl') end)
  expect(#notices == 1 and notices[1].level == vim.log.levels.ERROR
    and notices[1].message == 'Current buffer is not in a Git worktree',
    'expected one targeted ERROR notice: ' .. vim.inspect(notices))
  expect(#vim.api.nvim_list_tabpages() == tabs, 'gl outside a worktree opened a tab')
  use_source()
end)

check('Oil without a usable directory falls back to cwd for gl', function()
  use_source()
  open_oil(oil_fixtures[1])
  local cwd_top = repo_toplevel(vim.fn.getcwd())
  local oil = require('oil')
  local original_get_dir = oil.get_current_dir
  local ok, err = pcall(function()
    for _, empty in ipairs({ function() return nil end, function() return '' end }) do
      oil.get_current_dir = empty
      local origin = vim.api.nvim_get_current_tabpage()
      map_callback(' gl')
      wait_graph()
      expect(graph_workdir() == cwd_top, 'Oil fallback did not resolve the cwd repository: ' .. tostring(graph_workdir()))
      review.close()
      expect(vim.api.nvim_get_current_tabpage() == origin, 'fallback close did not restore the origin tab')
    end
  end)
  oil.get_current_dir = original_get_dir
  expect(ok, tostring(err))
  use_source()
end)

check('workspace repository picker opens the selected repository graph', function()
  local second = vim.fn.tempname()
  vim.fn.mkdir(second, 'p')
  run({ 'git', '-C', second, 'init', '-q' })
  vim.fn.writefile({ 'second' }, second .. '/second.txt')
  run({ 'git', '-C', second, 'add', '.' })
  run({ 'git', '-C', second, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qm', 'picked repo commit' })
  second = vim.uv.fs_realpath(second)
  table.insert(oil_fixtures, second)
  use_source()
  vim.t.workspace_root = root
  vim.t.workspace_repos = { root, second }
  local original_pick = require('snacks.picker').pick
  local opts
  require('snacks.picker').pick = function(o) opts = o end
  review['select-repository']()
  require('snacks.picker').pick = original_pick
  expect(opts and #opts.items == 2, 'repository picker did not receive both repositories')
  expect(opts.title == 'Repository Graph', 'picker title mismatch: ' .. tostring(opts.title))
  expect(opts.confirm.desc == 'Open Repository Graph', 'confirm desc mismatch')
  local origin = vim.api.nvim_get_current_tabpage()
  opts.confirm.action({ close = function() end }, opts.items[2])
  wait_graph()
  expect(graph_workdir() == second, 'selected repository graph used the wrong workdir: ' .. tostring(graph_workdir()))
  expect(graph_text():find('picked repo commit', 1, true), 'graph misses the selected repository commit')
  review.close()
  expect(vim.api.nvim_get_current_tabpage() == origin, 'close did not restore the origin tab')
  vim.t.workspace_root = nil
  vim.t.workspace_repos = nil
end)

check('close on a non-graph buffer notifies without closing anything', function()
  use_source()
  local tabs = #vim.api.nvim_list_tabpages()
  local notices = capture_notices(function() review.close() end)
  expect(#notices == 1 and notices[1].level == vim.log.levels.ERROR
    and notices[1].message == 'Current buffer is not a Git graph',
    'expected one targeted ERROR notice: ' .. vim.inspect(notices))
  expect(#vim.api.nvim_list_tabpages() == tabs, 'close on a file buffer closed a tab')
end)

check('failed Flog open rolls back the graph tab and notifies once', function()
  use_source()
  local original_cmd = vim.cmd
  local tabs = #vim.api.nvim_list_tabpages()
  local origin = vim.api.nvim_get_current_tabpage()
  vim.cmd = setmetatable({}, {
    __call = function(_, command, ...)
      if type(command) == 'string' and command:find('Flog', 1, true) then
        error('intentional graph failure')
      end
      return original_cmd(command, ...)
    end,
    __index = original_cmd,
  })
  local ok, err = pcall(map_callback, ' gl')
  vim.cmd = original_cmd
  expect(ok, tostring(err))
  expect(expected_graph_failures == 1, 'intentional graph failure was not reported once')
  expect(#vim.api.nvim_list_tabpages() == tabs, 'failed open left a graph tab behind')
  expect(vim.api.nvim_get_current_tabpage() == origin, 'failed open did not stay on the origin tab')
end)

check('open-file-graph refuses Oil and unnamed buffers', function()
  use_source()
  open_oil(oil_fixtures[1])
  local notices = capture_notices(function() review['open-file-graph']() end)
  expect(#notices == 1 and notices[1].message == 'Current buffer has no file history',
    'Oil buffer was not refused: ' .. vim.inspect(notices))
  use_source()
  local origin_buf = vim.api.nvim_get_current_buf()
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_current_buf(scratch)
  notices = capture_notices(function() review['open-file-graph']() end)
  vim.api.nvim_set_current_buf(origin_buf)
  vim.api.nvim_buf_delete(scratch, { force = true })
  expect(#notices == 1 and notices[1].message == 'Current buffer has no file history',
    'unnamed buffer was not refused: ' .. vim.inspect(notices))
end)

check('open-file-graph refuses files outside a Git worktree', function()
  local plain_file = oil_fixtures[2] .. '/plain.txt'
  vim.fn.writefile({ 'plain' }, plain_file)
  vim.cmd('edit ' .. plain_file)
  local notices = capture_notices(function() review['open-file-graph']() end)
  expect(#notices == 1 and notices[1].message == 'Current file is not in a Git worktree',
    'plain file was not refused: ' .. vim.inspect(notices))
  use_source()
end)

check('close deletes the graph buffer when it is the last tab', function()
  use_source()
  local origin = vim.api.nvim_get_current_tabpage()
  map_callback(' gl')
  wait_graph()
  vim.api.nvim_set_current_tabpage(origin)
  vim.cmd('tabclose')
  expect(#vim.api.nvim_list_tabpages() == 1, 'fixture must leave the graph as the only tab')
  review.close()
  expect(vim.bo.filetype ~= 'floggraph', 'close kept the graph buffer in the last tab')
  expect(#vim.api.nvim_list_tabpages() == 1, 'close created a replacement tab')
end)

check('C buffer 设置 tags 且有 gd 兜底', function()
  local c = root .. '/m.c'
  vim.fn.writefile({ 'int main(void) { return 0; }' }, c)
  vim.cmd.edit(c)
  expect(vim.bo.filetype == 'c', 'filetype 不是 c: ' .. vim.bo.filetype)
  expect(vim.bo.tags:find('tags', 1, true) ~= nil, 'tags 未设置: ' .. vim.bo.tags)
  expect(vim.fn.maparg('gd', 'n') ~= '', 'gd 未映射')
end)

check('NVIM_NO_LINT=1 关闭 C 的 lint', function()
  local c = root .. '/n.c'
  vim.fn.writefile({ 'int main(void) { return 0; }' }, c)
  local res = vim.system({
    vim.v.progpath, '--headless',
    '-c', 'edit ' .. c,
    "-c", "lua io.write(vim.inspect(require('lint').linters_by_ft.c))",
    '-c', 'qa!',
  }, { env = { NVIM_NO_LINT = '1' } }):wait()
  expect(res.code == 0, '子进程退出码 ' .. tostring(res.code))
  expect(res.stdout:find('nil', 1, true) or res.stdout:find('{}', 1, true),
    'lint 仍然启用: ' .. vim.inspect(res.stdout))
end)

check('远程走内置 :connect', function()
  expect(vim.fn.exists(':connect') > 0, ':connect 不存在')
  expect(vim.fn.maparg(' rc', 'n') ~= '', '<leader>rc 未映射')
  expect(vim.fn.maparg(' rs', 'n') ~= '', '<leader>rs 未映射')
  expect(vim.fn.exists(':RemoteStart') == 0, 'remote-nvim 仍然定义着 :RemoteStart')
end)

check('NO_LSP disabling behavior remains in force', function()
  expect(require('utils')['lsp-enabled'] == false, 'LSP was unexpectedly enabled in isolated test')
end)

vim.wait(200)
vim.fn.delete(root, 'rf')
for _, dir in ipairs(oil_fixtures) do vim.fn.delete(dir, 'rf') end

check('intentional graph failure was reported once', function()
  expect(expected_graph_failures == 1, 'intentional graph failure notice count: ' .. expected_graph_failures)
end)
check('no unexpected graph failures occurred', function()
  expect(#unexpected_graph_failures == 0, 'unexpected graph failures: ' .. table.concat(unexpected_graph_failures, '; '))
end)

if #fail == 0 then
  print(('TEST PASS: %d checks'):format(pass))
else
  for _, f in ipairs(fail) do
    io.stderr:write(('TEST FAIL: %s — %s\n'):format(f[1], f[2]))
  end
  print(('TEST FAIL: %d/%d checks failed'):format(#fail, pass + #fail))
  vim.cmd('cq')
end

end, debug.traceback)
if not suite_ok then
  io.stderr:write(('TEST ERROR: review suite aborted: %s\n'):format(tostring(suite_err)))
  vim.cmd('cq')
end