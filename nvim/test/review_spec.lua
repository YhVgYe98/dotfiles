-- nvim/test/review_spec.lua
-- Git review 相关配置的行为测试 (fugitive + flog + gitsigns)。
-- 运行: nvim --headless -u <隔离副本>/init.lua -c 'luafile test/review_spec.lua' -c 'qa!'
-- 有任何一条失败, 退出码为 1。

local suite_ok, suite_err = xpcall(function()

local expected_graph_failures = 0
local unexpected_graph_failures = {}
local unexpected_diff_failures = {}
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
  elseif text:find('Failed to open commit review:', 1, true)
    or text:find('Graph has no commits', 1, true)
    or text:find('Unable to resolve', 1, true)
    or text:find('Selected commit is not an ancestor of HEAD', 1, true)
    or text:find('Unable to check whether the selected commit is an ancestor of HEAD', 1, true)
    or text:find('Range review from the root commit requires it to be HEAD', 1, true) then
    table.insert(unexpected_diff_failures, text)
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
local function press(keys)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(keys, true, false, true), 'mx', false)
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
local function placed_signs(buf)
  local ns = vim.api.nvim_get_namespaces()['gitsigns_signs_']
  if not ns then return {} end
  local signs = {}
  local marks = vim.api.nvim_buf_get_extmarks(buf or vim.api.nvim_get_current_buf(), ns, 0, -1, { details = true })
  for _, mark in ipairs(marks) do
    local detail = mark[4] or {}
    signs[#signs + 1] = { lnum = mark[2] + 1, name = detail.sign_hl_group or '', text = detail.sign_text or '' }
  end
  return signs
end
local function wait_sign(name, lnum, buf)
  return vim.wait(5000, function()
    for _, s in ipairs(placed_signs(buf)) do
      if s.name == name and (lnum == nil or s.lnum == lnum) then return true end
    end
    return false
  end, 30)
end
local function line_blame(lnum, buf)
  local ns = vim.api.nvim_get_namespaces()['gitsigns_blame']
  if not ns then return nil end
  local marks = vim.api.nvim_buf_get_extmarks(buf or vim.api.nvim_get_current_buf(), ns, 0, -1, { details = true })
  for _, mark in ipairs(marks) do
    if mark[2] + 1 == lnum then
      local text = {}
      for _, chunk in ipairs((mark[4] or {}).virt_text or {}) do text[#text + 1] = chunk[1] end
      if #text > 0 then return table.concat(text) end
    end
  end
  return nil
end
local function wait_blame(lnum, buf)
  local text
  local ok = vim.wait(5000, function()
    text = line_blame(lnum, buf)
    return text ~= nil
  end, 30)
  return ok, text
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

check('gitsigns shows signs and current line blame without operation keys or word diff', function()
  local cfg = require('gitsigns.config').config
  expect(cfg.signcolumn == true, 'gitsigns signcolumn is disabled')
  expect(cfg.current_line_blame == true, 'gitsigns current_line_blame must be enabled')
  expect(cfg.current_line_blame_opts.virt_text == true and cfg.current_line_blame_opts.virt_text_pos == 'eol',
    'gitsigns current line blame must render virtual text at end of line')
  expect(type(cfg.current_line_blame_formatter) == 'string'
    and cfg.current_line_blame_formatter:find('<summary>', 1, true),
    'gitsigns current line blame must keep the built-in formatter')
  expect(cfg.word_diff == false, 'gitsigns word_diff must stay off')
  expect(vim.fn.exists(':GitGutterEnable') == 0 and vim.g.gitgutter_map_keys == nil,
    'old vim-gitgutter configuration is still present')
  expect(wait_sign('GitSignsChange', 2), 'no GitSignsChange sign on line 2')
  -- 第 1 行已提交; 光标停在该行后应出现 current_line_blame 虚拟文本 (gitsigns 默认 delay 1s)。
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  local shown, blame = wait_blame(1)
  expect(shown, 'no current line blame virtual text on cursor line 1')
  expect(blame:match('^ .+, .+ %- init $'), 'unexpected current line blame text: ' .. blame)
  for _, lhs in ipairs({ ']h', '[h', ' hp', ' hP', ' hb', ' hd', ' hD', ' hB', ' hs', ' hr', ' hu', ' hS', ' hU', ' hR', ' gS' }) do
    expect(vim.fn.maparg(lhs, 'n') == '', lhs .. ' must stay unmapped')
  end
  expect(vim.fn.maparg(' hs', 'x') == '' and vim.fn.maparg(' hr', 'x') == '', 'visual hunk keys must stay unmapped')
end)

check('gitsigns marks added and deleted lines', function()
  vim.fn.writefile({ 'a', 'b2', 'c', 'd' }, root .. '/x.lua')
  vim.cmd('edit!')
  expect(wait_sign('GitSignsAdd', 4), 'no GitSignsAdd sign on the appended line')
  vim.fn.writefile({ 'a', 'c' }, root .. '/x.lua')
  vim.cmd('edit!')
  expect(wait_sign('GitSignsDelete', nil), 'no GitSignsDelete sign after removing a line')
  vim.fn.writefile({ 'a', 'B', 'c' }, root .. '/x.lua')
  vim.cmd('edit!')
  expect(wait_sign('GitSignsChange', 2), 'change sign did not come back')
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

check('gl opens a Flog graph tab with native and review keys', function()
  use_source()
  local origin = vim.api.nvim_get_current_tabpage()
  local tabs = #vim.api.nvim_list_tabpages()
  press('<Space>gl')
  wait_graph()
  expect(vim.api.nvim_get_current_tabpage() ~= origin, 'gl did not open a new tab')
  expect(#vim.api.nvim_list_tabpages() == tabs + 1, 'gl opened an unexpected number of tabs')
  local text = graph_text()
  expect(text:find('second', 1, true) and text:find('init', 1, true), 'graph misses fixture commits: ' .. text)
  expect(not text:find('hidden lines', 1, true), 'commits without bodies must not show hidden lines: ' .. text)
  expect(graph_workdir() == vim.uv.fs_realpath(root), 'graph workdir mismatch: ' .. tostring(graph_workdir()))
  for _, lhs in ipairs({ 'g?', 'gq', 'dd', '<CR>', '<C-N>', '<C-P>', '=', 'R', 'a' }) do
    expect(vim.fn.maparg(lhs, 'n') ~= '', 'floggraph native key missing: ' .. lhs)
  end
  for lhs, plug in pairs({ [']]'] = '<Plug>(FlogSkipAhead)', ['[['] = '<Plug>(FlogSkipBack)' }) do
    local map = vim.fn.maparg(lhs, 'n', false, true)
    expect(map.buffer == 1 and map.rhs == plug, 'floggraph ' .. lhs .. ' lost its paging mapping: ' .. vim.inspect(map))
  end
  expect(vim.fn.maparg('<CR>', 'n', false, true).desc == 'Review Commit', 'floggraph <CR> review mapping is missing')
  expect(vim.fn.maparg('R', 'n', false, true).desc == 'Review Range to HEAD', 'floggraph R review mapping is missing')
  map_callback(' gq')
  expect(vim.api.nvim_get_current_tabpage() == origin, 'close did not restore the origin tab')
end)

check('Flog defaults to compact bodies and = expands the full commit message', function()
  git('commit', '--allow-empty', '-qm', 'multi subject\n\nbody line one\nbody line two')
  use_source()
  local origin = vim.api.nvim_get_current_tabpage()
  press('<Space>gl')
  wait_graph()
  expect(vim.api.nvim_get_current_tabpage() ~= origin, 'gl did not open a graph tab')
  local buf = vim.api.nvim_get_current_buf()
  local subject_line
  for i, line in ipairs(vim.api.nvim_buf_get_lines(buf, 0, -1, false)) do
    if line:find('multi subject', 1, true) then subject_line = i break end
  end
  expect(subject_line, 'graph misses the multi-line subject: ' .. graph_text())
  expect(not graph_text():find('body line one', 1, true) and not graph_text():find('body line two', 1, true),
    'default graph is not compact: ' .. graph_text())
  vim.api.nvim_win_set_cursor(0, { subject_line, 0 })
  press('=')
  expect(vim.wait(5000, function()
    local text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
    return text:find('body line one', 1, true) ~= nil and text:find('body line two', 1, true) ~= nil
  end, 20), '= did not expand the full commit body: ' .. graph_text())
  expect(vim.bo.filetype == 'floggraph' and vim.api.nvim_get_current_buf() == buf,
    '= did not expand the body in place')
  map_callback(' gq')
  expect(vim.api.nvim_get_current_tabpage() == origin, 'close did not restore the origin tab')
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
  map_callback(' gq')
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
  map_callback(' gq')
  expect(vim.api.nvim_get_current_tabpage() == origin, 'close did not restore the Oil origin tab')
  expect(vim.bo.filetype == 'oil', 'close did not return to the Oil buffer')
  use_source()
end)

check('gl and gs in Oil outside a Git worktree only notify without opening a view', function()
  local plain = vim.fn.tempname()
  vim.fn.mkdir(plain, 'p')
  plain = vim.uv.fs_realpath(plain)
  table.insert(oil_fixtures, plain)
  use_source()
  open_oil(plain)
  local tabs = #vim.api.nvim_list_tabpages()
  for _, lhs in ipairs({ ' gl', ' gs' }) do
    local notices = capture_notices(function() map_callback(lhs) end)
    expect(#notices == 1 and notices[1].level == vim.log.levels.ERROR
      and notices[1].message == 'Current buffer is not in a Git worktree',
      lhs .. ' expected one targeted ERROR notice: ' .. vim.inspect(notices))
    expect(#vim.api.nvim_list_tabpages() == tabs, lhs .. ' outside a worktree opened a tab')
  end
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
      map_callback(' gq')
      expect(vim.api.nvim_get_current_tabpage() == origin, 'fallback close did not restore the origin tab')
    end
  end)
  oil.get_current_dir = original_get_dir
  expect(ok, tostring(err))
  use_source()
end)

check('gl shows commits that only exist on a local branch', function()
  local branch_repo = vim.fn.tempname()
  vim.fn.mkdir(branch_repo, 'p')
  run({ 'git', '-C', branch_repo, 'init', '-q', '-b', 'master' })
  vim.fn.writefile({ 'main' }, branch_repo .. '/main.txt')
  run({ 'git', '-C', branch_repo, 'add', '.' })
  run({ 'git', '-C', branch_repo, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qm', 'main-commit' })
  run({ 'git', '-C', branch_repo, 'checkout', '-q', '-b', 'backup/feature' })
  vim.fn.writefile({ 'backup' }, branch_repo .. '/backup.txt')
  run({ 'git', '-C', branch_repo, 'add', '.' })
  run({ 'git', '-C', branch_repo, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qm', 'branch-only-commit' })
  run({ 'git', '-C', branch_repo, 'checkout', '-q', 'master' })
  branch_repo = vim.uv.fs_realpath(branch_repo)
  table.insert(oil_fixtures, branch_repo)
  use_source()
  open_oil(branch_repo)
  local origin = vim.api.nvim_get_current_tabpage()
  map_callback(' gl')
  wait_graph()
  expect(graph_workdir() == branch_repo, 'branch graph used the wrong repository: ' .. tostring(graph_workdir()))
  local text = graph_text()
  expect(text:find('branch-only-commit', 1, true), 'graph misses a commit that only exists on a local branch')
  expect(text:find('backup/feature', 1, true), 'graph misses the local branch label')
  expect(text:find('main-commit', 1, true), 'graph misses the HEAD branch commit')
  expect(vim.fn.maparg('a', 'n') ~= '', 'flog all-branches toggle key is missing')
  map_callback(' gq')
  expect(vim.api.nvim_get_current_tabpage() == origin, 'close did not restore the Oil origin tab')
  expect(vim.bo.filetype == 'oil', 'close did not return to the Oil buffer')
  use_source()
end)

check('gs in Oil opens the browsed repository status when cwd is outside Git', function()
  local status_repo = vim.fn.tempname()
  vim.fn.mkdir(status_repo, 'p')
  run({ 'git', '-C', status_repo, 'init', '-q' })
  vim.fn.writefile({ 'a', 'b', 'c' }, status_repo .. '/x.lua')
  run({ 'git', '-C', status_repo, 'add', '.' })
  run({ 'git', '-C', status_repo, '-c', 'user.name=t', '-c', 'user.email=t@t', 'commit', '-qm', 'status init' })
  vim.fn.writefile({ 'a', 'B', 'c' }, status_repo .. '/x.lua')
  status_repo = vim.uv.fs_realpath(status_repo)
  table.insert(oil_fixtures, status_repo)
  local origin_cwd = vim.fn.getcwd()
  use_source()
  open_oil(status_repo)
  local origin_tab = vim.api.nvim_get_current_tabpage()
  local tabs = #vim.api.nvim_list_tabpages()
  vim.cmd('cd /tmp')
  local cwd_check = vim.system({ 'git', '-C', vim.fn.getcwd(), 'rev-parse', '--show-toplevel' }, { text = true }):wait()
  expect(cwd_check.code ~= 0, 'fixture cwd is unexpectedly a Git worktree')
  local notices = capture_notices(function() map_callback(' gs') end)
  local opened = vim.wait(5000, function() return vim.bo.filetype == 'fugitive' end, 20)
  local text = graph_text()
  local status_tab = vim.api.nvim_get_current_tabpage()
  local tab_wins = #vim.api.nvim_tabpage_list_wins(0)
  local tab_count = #vim.api.nvim_list_tabpages()
  if status_tab ~= origin_tab then vim.cmd('tabclose') end
  vim.cmd('cd ' .. vim.fn.fnameescape(origin_cwd))
  expect(opened, 'Oil gs did not open a fugitive status buffer')
  expect(#notices == 0, 'Oil gs emitted unexpected notices: ' .. vim.inspect(notices))
  expect(status_tab ~= origin_tab, 'Oil status did not open in a new tab')
  expect(tab_count == tabs + 1, 'Oil status left an unexpected tab count: ' .. tab_count)
  expect(tab_wins == 1, 'Oil status tab has extra windows: ' .. tab_wins)
  expect(text:find('x.lua', 1, true), 'Oil status does not list the repository file: ' .. text)
  expect(text:find('Unstaged', 1, true), 'Oil status does not show unstaged changes: ' .. text)
  expect(vim.api.nvim_get_current_tabpage() == origin_tab, 'closing Oil status did not restore the Oil tab')
  expect(vim.bo.filetype == 'oil', 'closing Oil status did not return to the Oil buffer')
  use_source()
end)

check('gs in a file buffer opens its repository status when cwd is outside Git', function()
  local origin_cwd = vim.fn.getcwd()
  use_source()
  vim.cmd('cd /tmp')
  local notices = capture_notices(function() map_callback(' gs') end)
  local opened = vim.wait(5000, function() return vim.bo.filetype == 'fugitive' end, 20)
  local text = graph_text()
  local wins = #vim.api.nvim_list_wins()
  local refresh_notices = capture_notices(function() map_callback(' gs') end)
  local refresh_ft = vim.bo.filetype
  vim.cmd('bdelete')
  vim.cmd('cd ' .. vim.fn.fnameescape(origin_cwd))
  expect(opened, 'file gs did not open a fugitive status buffer')
  expect(#notices == 0, 'file gs emitted unexpected notices: ' .. vim.inspect(notices))
  expect(#refresh_notices == 0 and refresh_ft == 'fugitive',
    'gs inside status did not refresh it: ' .. vim.inspect(refresh_notices))
  expect(wins == 2, 'file status did not open a split: ' .. wins)
  expect(text:find('x.lua', 1, true), 'file status does not list the repository file: ' .. text)
  expect(text:find('Unstaged', 1, true), 'file status does not show unstaged changes: ' .. text)
  expect(vim.api.nvim_buf_get_name(0) == root .. '/x.lua', 'closing file status did not return to the file')
end)

check('gD in a file buffer diffs the worktree against HEAD~1', function()
  use_source()
  local notices = capture_notices(function() map_callback(' gD') end)
  local diff_wins, fugitive_wins, ancestor_text = 0, 0, nil
  local diff_positions = {}
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.wo[w].diff then
      diff_wins = diff_wins + 1
      diff_positions[diff_wins] = vim.api.nvim_win_get_position(w)
    end
    local buf = vim.api.nvim_win_get_buf(w)
    if vim.api.nvim_buf_get_name(buf):find('^fugitive://') then
      fugitive_wins = fugitive_wins + 1
      ancestor_text = table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
    end
  end
  expect(#notices == 0, 'gD emitted unexpected notices: ' .. vim.inspect(notices))
  expect(diff_wins == 2, 'expected two diff windows, got ' .. diff_wins)
  local first, second = diff_positions[1], diff_positions[2]
  expect(first[1] == second[1] and first[2] ~= second[2],
    ('gD diff windows are not side by side: (%d,%d) and (%d,%d)'):format(first[1], first[2], second[1], second[2]))
  expect(fugitive_wins == 1, 'expected one fugitive ancestor window, got ' .. fugitive_wins)
  expect(ancestor_text == vim.trim(run({ 'git', '-C', root, 'show', 'HEAD~1:x.lua' })),
    'gD did not diff against HEAD~1: ' .. tostring(ancestor_text))
  close_diff_windows()
  expect(#vim.api.nvim_list_wins() == 1, 'diff windows were not closed')
  expect(vim.bo.filetype == 'lua' and vim.api.nvim_buf_get_name(0) == root .. '/x.lua',
    'gD close did not return to the file')
end)

check('gb and gd keymaps open blame and index diff for a file buffer', function()
  use_source()
  local notices = capture_notices(function() map_callback(' gb') end)
  expect(#notices == 0, 'gb emitted unexpected notices: ' .. vim.inspect(notices))
  expect(vim.bo.filetype == 'fugitiveblame', 'gb blame filetype is ' .. vim.bo.filetype)
  expect(#vim.api.nvim_list_wins() == 2, 'gb did not open a blame split')
  expect(graph_text():find('(t', 1, true) ~= nil, 'gb blame split does not show the fixture author')
  local blame_lines = vim.split(graph_text(), '\n', { trimempty = true })
  expect(#blame_lines == 3, 'gb blame split should annotate all three fixture lines, got ' .. #blame_lines)
  for i, line in ipairs(blame_lines) do
    expect(line:match('%d+ seconds? ago') or line:match('%d+ minutes? ago') or line:match('%d+ hours? ago')
      or line:match('%d+ days? ago') or line:match('%d+ weeks? ago') or line:match('%d+ months? ago')
      or line:match('%d+ years? ago'), 'gb blame line ' .. i .. ' is not a relative time: ' .. line)
    expect(not line:match('%d%d%d%d%-%d%d%-%d%d'), 'gb blame line ' .. i .. ' leaks an ISO date: ' .. line)
  end
  vim.cmd('close')
  expect(vim.api.nvim_buf_get_name(0) == root .. '/x.lua', 'closing blame did not return to the file')
  notices = capture_notices(function() map_callback(' gd') end)
  expect(#notices == 0, 'gd emitted unexpected notices: ' .. vim.inspect(notices))
  local diff_wins, fugitive_wins = 0, 0
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.wo[w].diff then diff_wins = diff_wins + 1 end
    if vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w)):find('^fugitive://') then fugitive_wins = fugitive_wins + 1 end
  end
  expect(diff_wins == 2 and fugitive_wins == 1, 'gd diff windows mismatch: ' .. diff_wins .. '/' .. fugitive_wins)
  close_diff_windows()
  expect(#vim.api.nvim_list_wins() == 1, 'gd diff windows were not closed')
end)

check('Oil file-level Git actions notify clearly without opening views', function()
  use_source()
  open_oil(oil_fixtures[1])
  local buf = vim.api.nvim_get_current_buf()
  local tabs = #vim.api.nvim_list_tabpages()
  local wins = #vim.api.nvim_list_wins()
  local cases = {
    { ' gb', 'Blame needs a file buffer; open a file first' },
    { ' gd', 'Diff vs index needs a file buffer; open a file first' },
    { ' gD', 'Diff vs HEAD~1 needs a file buffer; open a file first' },
    { ' gL', 'File history needs a file buffer; open a file first, or use gl for the repository graph' },
  }
  for _, case in ipairs(cases) do
    local lhs, expected = case[1], case[2]
    local notices = capture_notices(function() map_callback(lhs) end)
    expect(#notices == 1 and notices[1].level == vim.log.levels.ERROR and notices[1].message == expected,
      lhs .. ' did not emit the expected notice: ' .. vim.inspect(notices))
    expect(vim.bo.filetype == 'oil' and vim.api.nvim_get_current_buf() == buf,
      lhs .. ' left the Oil buffer')
    expect(#vim.api.nvim_list_tabpages() == tabs, lhs .. ' opened a tab')
    expect(#vim.api.nvim_list_wins() == wins and not vim.wo.diff, lhs .. ' opened a window')
  end
  use_source()
end)

check('Git actions outside a worktree notify once without opening views', function()
  use_source()
  local plain_file = oil_fixtures[2] .. '/plain.txt'
  vim.fn.writefile({ 'plain' }, plain_file)
  vim.cmd('edit ' .. plain_file)
  local buf = vim.api.nvim_get_current_buf()
  local tabs = #vim.api.nvim_list_tabpages()
  local wins = #vim.api.nvim_list_wins()
  for _, lhs in ipairs({ ' gs', ' gb', ' gd', ' gD', ' gL' }) do
    local notices = capture_notices(function() map_callback(lhs) end)
    expect(#notices == 1 and notices[1].level == vim.log.levels.ERROR
      and notices[1].message == 'Current buffer is not in a Git worktree',
      lhs .. ' outside a worktree: ' .. vim.inspect(notices))
    expect(vim.api.nvim_get_current_buf() == buf and #vim.api.nvim_list_tabpages() == tabs
      and #vim.api.nvim_list_wins() == wins, lhs .. ' opened a view outside a worktree')
  end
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
  map_callback(' gr')
  vim.wait(5000, function() return opts ~= nil end, 20)
  require('snacks.picker').pick = original_pick
  expect(opts and #opts.items == 2, 'repository picker did not receive both repositories')
  expect(opts.title == 'Repository Graph', 'picker title mismatch: ' .. tostring(opts.title))
  expect(opts.confirm.desc == 'Open Repository Graph', 'confirm desc mismatch')
  local origin = vim.api.nvim_get_current_tabpage()
  opts.confirm.action({ close = function() end }, opts.items[2])
  wait_graph()
  expect(graph_workdir() == second, 'selected repository graph used the wrong workdir: ' .. tostring(graph_workdir()))
  expect(graph_text():find('picked repo commit', 1, true), 'graph misses the selected repository commit')
  map_callback(' gq')
  expect(vim.api.nvim_get_current_tabpage() == origin, 'close did not restore the origin tab')
  vim.t.workspace_root = nil
  vim.t.workspace_repos = nil
end)

check('close on a non-graph buffer notifies without closing anything', function()
  use_source()
  local tabs = #vim.api.nvim_list_tabpages()
  local notices = capture_notices(function() map_callback(' gq') end)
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
  local notices = capture_notices(function() map_callback(' gL') end)
  expect(#notices == 1
    and notices[1].message == 'File history needs a file buffer; open a file first, or use gl for the repository graph',
    'Oil buffer was not refused: ' .. vim.inspect(notices))
  use_source()
  local origin_buf = vim.api.nvim_get_current_buf()
  local scratch = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_set_current_buf(scratch)
  notices = capture_notices(function() map_callback(' gL') end)
  vim.api.nvim_set_current_buf(origin_buf)
  vim.api.nvim_buf_delete(scratch, { force = true })
  expect(#notices == 1 and notices[1].message == 'Current buffer has no file history',
    'unnamed buffer was not refused: ' .. vim.inspect(notices))
end)

check('open-file-graph refuses files outside a Git worktree', function()
  local plain_file = oil_fixtures[2] .. '/plain.txt'
  vim.fn.writefile({ 'plain' }, plain_file)
  vim.cmd('edit ' .. plain_file)
  local notices = capture_notices(function() map_callback(' gL') end)
  expect(#notices == 1 and notices[1].message == 'Current buffer is not in a Git worktree',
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
  map_callback(' gq')
  expect(vim.bo.filetype ~= 'floggraph', 'close kept the graph buffer in the last tab')
  expect(#vim.api.nvim_list_tabpages() == 1, 'close created a replacement tab')
end)

-- Review fixture: base <- first <- second (HEAD), plus an unmerged side branch.
local review_repo = vim.fn.tempname()
vim.fn.mkdir(review_repo, 'p')
local function review_git(...)
  return run({ 'git', '-C', review_repo, '-c', 'user.name=t', '-c', 'user.email=t@t', ... })
end
local function review_commit(message)
  review_git('add', '.')
  review_git('commit', '-qm', message)
  return review_git('rev-parse', 'HEAD')
end
review_git('init', '-q', '-b', 'master')
local alpha = {}
for i = 1, 62 do alpha[i] = ('local alpha_%02d = %d'):format(i, i) end
alpha[30] = 'local label = "甲乙丙丁戊"'
vim.fn.writefile(alpha, review_repo .. '/a.lua')
vim.fn.writefile({ 'return "b base"' }, review_repo .. '/b.lua')
vim.fn.writefile({ 'return "keep"' }, review_repo .. '/keep.lua')
local c_base = review_commit('base commit')
alpha[3], alpha[30], alpha[57] = 'local alpha_03 = 103', 'local label = "甲己丙辛戊"', 'local alpha_57 = 157'
vim.fn.writefile(alpha, review_repo .. '/a.lua')
vim.fn.writefile({ 'return "b task first"' }, review_repo .. '/b.lua')
vim.fn.writefile({ 'return "added by first commit"' }, review_repo .. '/first.lua')
local c_first = review_commit('task first')
alpha[15] = 'local alpha_15 = 215'
vim.fn.writefile(alpha, review_repo .. '/a.lua')
vim.fn.writefile({ 'return "c added in second"' }, review_repo .. '/c.lua')
local c_head = review_commit('task second')
review_git('checkout', '-q', '-b', 'side', c_first)
vim.fn.writefile({ 'return "side branch only"' }, review_repo .. '/side.lua')
review_commit('side branch commit')
review_git('checkout', '-q', 'master')

-- Commit review fixture: root -> modify (M/A/D/R, multiline body) -> binary (HEAD).
-- Uses its own directory so the review_repo commits above keep their original hashes.
local fixture_repo = vim.fn.tempname()
vim.fn.mkdir(fixture_repo, 'p')
fixture_repo = vim.uv.fs_realpath(fixture_repo)
local function fixture_git(...)
  return run(vim.list_extend({
    'git', '-C', fixture_repo,
    '-c', 'user.name=Fixture Author', '-c', 'user.email=fixture@example.com',
  }, { ... }))
end
local function fixture_commit(author, date, message)
  fixture_git('add', '-A')
  run({
    'git', '-C', fixture_repo,
    '-c', 'user.name=' .. author, '-c', 'user.email=fixture@example.com',
    'commit', '-q', '--date=' .. date, '-m', message,
  })
  return run({ 'git', '-C', fixture_repo, 'rev-parse', 'HEAD' })
end
local function write_binary(path, data)
  local file = assert(io.open(path, 'wb'))
  file:write(data)
  file:close()
end
fixture_git('init', '-q', '-b', 'master')
local f_base = {}
for i = 1, 10 do f_base[i] = ('local base_%02d = %d'):format(i, i) end
vim.fn.writefile(f_base, fixture_repo .. '/base.lua')
vim.fn.writefile({ 'return "rename source"' }, fixture_repo .. '/old-name.lua')
vim.fn.writefile({ 'return "keep"' }, fixture_repo .. '/keep.lua')
vim.fn.writefile({ 'line one', 'line two' }, fixture_repo .. '/delete-me.lua')
vim.fn.mkdir(fixture_repo .. '/dir with space', 'p')
vim.fn.writefile({ 'return "chinese root"' }, fixture_repo .. '/dir with space/中文 名.lua')
write_binary(fixture_repo .. '/blob.bin', '\0\1\2BIN\0\255')
local f_root = fixture_commit('Root Author', '2026-01-01 10:00:00 +0800', 'fixture root commit')
f_base[2], f_base[9] = 'local base_02 = 20', 'local base_09 = 90'
vim.fn.writefile(f_base, fixture_repo .. '/base.lua')
vim.fn.writefile({ 'return "chinese modified"' }, fixture_repo .. '/dir with space/中文 名.lua')
vim.fn.writefile({ 'local added_1 = 1', 'local added_2 = 2', 'return { added_1, added_2 }' }, fixture_repo .. '/added.lua')
vim.fn.delete(fixture_repo .. '/delete-me.lua')
fixture_git('mv', 'old-name.lua', 'new-name.lua')
write_binary(fixture_repo .. '/blob.bin', '\0\1\2BIN-modified\0\255')
local f_modify = fixture_commit('Modify Author', '2026-01-02 11:30:00 +0800',
  'fixture modify commit\n\nbody line one\nbody line two')
write_binary(fixture_repo .. '/blob.bin', '\0\1\2BIN-final\0\255')
write_binary(fixture_repo .. '/extra.bin', '\0\1EXTRA\0\255')
local f_binary = fixture_commit('Binary Author', '2026-01-03 12:45:00 +0800', 'fixture binary commit')

-- Single-commit repository so a root commit is also HEAD for range review.
local root_only_repo = vim.fn.tempname()
vim.fn.mkdir(root_only_repo, 'p')
root_only_repo = vim.uv.fs_realpath(root_only_repo)
run({
  'git', '-C', root_only_repo,
  '-c', 'user.name=Root Only', '-c', 'user.email=root@example.com',
  'init', '-q', '-b', 'master',
})
vim.fn.writefile({ 'return "only root"' }, root_only_repo .. '/only.lua')
run({
  'git', '-C', root_only_repo,
  '-c', 'user.name=Root Only', '-c', 'user.email=root@example.com',
  'add', 'only.lua',
})
run({
  'git', '-C', root_only_repo,
  '-c', 'user.name=Root Only', '-c', 'user.email=root@example.com',
  'commit', '-q', '--date=2026-02-01 09:00:00 +0800', '-m', 'root only commit',
})
local f_only_root = run({ 'git', '-C', root_only_repo, 'rev-parse', 'HEAD' })

local function graph_commit(subject)
  for i, line in ipairs(vim.api.nvim_buf_get_lines(0, 0, -1, false)) do
    if line:find(subject, 1, true) then
      vim.api.nvim_win_set_cursor(0, { i, 0 })
      return true
    end
  end
end
local function close_graph(origin)
  if vim.bo.filetype == 'floggraph' then map_callback(' gq') end
  expect(vim.wait(5000, function() return vim.api.nvim_get_current_tabpage() == origin end, 20),
    'closing the graph did not restore the origin tab')
end
local function open_graph(repo)
  repo = repo or review_repo
  use_source()
  local file = repo == review_repo and 'a.lua' or (repo == fixture_repo and 'keep.lua' or 'only.lua')
  vim.cmd('edit! ' .. vim.fn.fnameescape(repo .. '/' .. file))
  local origin, tabs = vim.api.nvim_get_current_tabpage(), #vim.api.nvim_list_tabpages()
  press('<Space>gl')
  wait_graph()
  expect(vim.api.nvim_get_current_tabpage() ~= origin and #vim.api.nvim_list_tabpages() == tabs + 1,
    'gl did not open a graph tab')
  expect(graph_workdir() == vim.uv.fs_realpath(repo), 'graph workdir mismatch')
  return { origin = origin, tabs = tabs, tab = vim.api.nvim_get_current_tabpage(), buf = vim.api.nvim_get_current_buf() }
end
local function buf_text(buf)
  return table.concat(vim.api.nvim_buf_get_lines(buf, 0, -1, false), '\n')
end
local function file_index(state, path)
  for i, file in ipairs(state.files) do
    if file.new_path == path or file.old_path == path then return i end
  end
end
local function row_for_file(state, path)
  local idx = file_index(state, path)
  expect(idx, 'overview is missing file ' .. path)
  for lnum, i in pairs(state.line_to_file) do
    if i == idx then return tonumber(lnum), idx end
  end
  error('overview has no line mapping for ' .. path)
end
local function line_present(lines, expected)
  for _, line in ipairs(lines) do
    if line == expected then return true end
  end
  return false
end
local function open_commit_overview(graph, subject, key)
  vim.api.nvim_set_current_tabpage(graph.tab)
  expect(graph_commit(subject), 'graph misses commit ' .. subject)
  local tabs_before = #vim.api.nvim_list_tabpages()
  press(key or '<CR>')
  local ok = vim.wait(8000, function()
    return #vim.api.nvim_list_tabpages() == tabs_before + 1
      and vim.api.nvim_get_current_tabpage() ~= graph.tab
      and vim.b.commit_review ~= nil
  end, 20)
  expect(ok, (key or '<CR>') .. ' on ' .. subject .. ' did not open a commit overview')
  local state = vim.b.commit_review
  expect(state.tab == vim.api.nvim_get_current_tabpage(), 'overview tab does not match state.tab')
  expect(state.origin_tab == graph.tab, 'overview origin_tab does not match the Flog tab')
  expect(state.buf == vim.api.nvim_get_current_buf() and state.win == vim.api.nvim_get_current_win(),
    'overview buffer/window does not match state')
  expect(vim.api.nvim_tabpage_is_valid(graph.tab), 'Flog tab did not survive opening the overview')
  return state
end
local function wait_diff(tabs_before, label)
  local ok = vim.wait(8000, function()
    return #vim.api.nvim_list_tabpages() == tabs_before + 1
      and vim.t.commit_review_diff ~= nil
      and #vim.api.nvim_tabpage_list_wins(0) == 2
  end, 20)
  expect(ok, label .. ': file diff did not open')
  return vim.t.commit_review_diff
end
local function open_file_diff(overview, path, key)
  local row, idx = row_for_file(overview, path)
  expect(vim.api.nvim_get_current_tabpage() == overview.tab, 'overview is not the current tab')
  vim.api.nvim_win_set_cursor(overview.win, { row, 0 })
  local tabs_before = #vim.api.nvim_list_tabpages()
  press(key or '<CR>')
  local d = wait_diff(tabs_before, path)
  expect(d.overview_tab == overview.tab and d.origin_tab == overview.origin_tab and d.repo == overview.repo
    and d.base == overview.base and d.target == overview.target and d.file_index == idx,
    'diff tab state does not match the overview: ' .. vim.inspect(d))
  return d, row, idx
end
local function diff_wins()
  local wins = vim.api.nvim_tabpage_list_wins(0)
  expect(#wins == 2, 'diff tab must contain exactly two windows, got ' .. #wins)
  table.sort(wins, function(a, b) return vim.api.nvim_win_get_position(a)[2] < vim.api.nvim_win_get_position(b)[2] end)
  return wins[1], wins[2]
end
local function side_by_side(left_win, right_win, label)
  local lp, rp = vim.api.nvim_win_get_position(left_win), vim.api.nvim_win_get_position(right_win)
  expect(lp[1] == rp[1], label .. ': diff windows are not on the same row: ' .. vim.inspect({ lp, rp }))
  expect(lp[2] < rp[2], label .. ': left window is not left of the right window: ' .. vim.inspect({ lp, rp }))
end
local function expect_buf_text(buf, expected, label)
  expect(buf_text(buf) == expected, label .. ' mismatch:\nwant:\n' .. expected .. '\ngot:\n' .. buf_text(buf))
end
local function show_text(repo, spec)
  return run({ 'git', '-C', repo, 'show', spec })
end
local function wait_current_tab(tab, label)
  expect(vim.wait(5000, function() return vim.api.nvim_get_current_tabpage() == tab end, 20),
    label .. ': did not return to the expected tab')
end
local function close_diff_to_overview(overview, row, key)
  local notices = capture_notices(function() press(key) end)
  wait_current_tab(overview.tab, 'diff close ' .. key)
  expect(#notices == 0, 'closing the diff emitted notices: ' .. vim.inspect(notices))
  expect(vim.api.nvim_get_current_buf() == overview.buf, 'diff close did not focus the overview buffer')
  expect(vim.api.nvim_win_get_cursor(overview.win)[1] == row,
    'overview cursor moved after closing the diff: ' .. vim.api.nvim_win_get_cursor(overview.win)[1] .. ' ~= ' .. row)
end
local function close_overview_with_q(overview, graph)
  local notices = capture_notices(function() press('q') end)
  expect(#notices == 0, 'closing the overview emitted notices: ' .. vim.inspect(notices))
  wait_current_tab(graph.tab, 'overview q')
  expect(vim.api.nvim_get_current_buf() == graph.buf and vim.bo.filetype == 'floggraph',
    'overview q did not restore the Flog graph buffer')
  expect(not vim.api.nvim_tabpage_is_valid(overview.tab), 'overview tab is still valid after q')
end
local function read_only(buf)
  return not vim.bo[buf].modifiable and not pcall(vim.api.nvim_buf_set_lines, buf, 0, 1, false, { 'changed' })
end

local function diff_hl_at(win, lnum, col)
  return vim.api.nvim_win_call(win, function()
    local id = vim.fn.diff_hlID(lnum, col)
    return id ~= 0 and vim.fn.synIDattr(id, 'name') or nil
  end)
end
local function check_panel_style(panes)
  expect(vim.o.diffopt == 'internal,filler,closeoff,indent-heuristic,algorithm:histogram,inline:char,linematch:60,context:8',
    'effective diffopt is ' .. vim.o.diffopt)
  expect(vim.api.nvim_get_option_value('diff', { win = panes.left_win })
    and vim.api.nvim_get_option_value('diff', { win = panes.right_win }), 'review panes are not in native diff mode')
  for _, win in ipairs({ panes.left_win, panes.right_win }) do
    local winhl = vim.api.nvim_get_option_value('winhighlight', { win = win })
    expect(winhl == '', 'diff window overrides theme colors: ' .. vim.inspect(winhl))
  end
  local old = vim.api.nvim_buf_get_lines(panes.left_buf, 29, 30, false)[1]
  local new = vim.api.nvim_buf_get_lines(panes.right_buf, 29, 30, false)[1]
  expect(old == 'local label = "甲乙丙丁戊"' and new == 'local label = "甲己丙辛戊"', 'review fixture line 30 changed')
  local function expect_char(win, line, char, native, label)
    local col = line:find(char, 1, true)
    expect(col and vim.wait(3000, function() return diff_hl_at(win, 30, col) ~= nil end, 20), label .. ': no diff highlight')
    local got = diff_hl_at(win, 30, col)
    expect(got == native, ('%s: diff_hlID(30,%d)=%s, want %s'):format(label, col, tostring(got), native))
  end
  for _, c in ipairs({ { '乙', 'DiffText' }, { '丁', 'DiffText' }, { '甲', 'DiffChange' }, { '丙', 'DiffChange' } }) do
    expect_char(panes.left_win, old, c[1], c[2], 'old ' .. c[1])
  end
  for _, c in ipairs({ { '己', 'DiffText' }, { '辛', 'DiffText' }, { '甲', 'DiffChange' }, { '丙', 'DiffChange' } }) do
    expect_char(panes.right_win, new, c[1], c[2], 'new ' .. c[1])
  end
  for _, item in ipairs({ { panes.left_buf, old, 'old' }, { panes.right_buf, new, 'new' } }) do
    local col = item[2]:find('甲', 1, true)
    expect(vim.wait(3000, function() return #vim.inspect_pos(item[1], 29, col - 1).treesitter > 0 end, 20),
      item[3] .. ' pane lost syntax highlighting on the changed line')
  end
end
local function guard(fn)
  return function()
    local tabs, tab = #vim.api.nvim_list_tabpages(), vim.api.nvim_get_current_tabpage()
    local ok, err = pcall(fn)
    if ok then return end
    for _ = 1, #vim.api.nvim_list_tabpages() - tabs do
      if #vim.api.nvim_list_tabpages() <= tabs then break end
      local list = vim.api.nvim_list_tabpages()
      vim.api.nvim_set_current_tabpage(list[#list] == tab and list[#list - 1] or list[#list])
      if not pcall(vim.cmd, 'tabclose!') then break end
    end
    for _, buf in ipairs(vim.api.nvim_list_bufs()) do
      if vim.api.nvim_buf_get_name(buf):find('^gitsigns') then pcall(vim.api.nvim_buf_delete, buf, { force = true }) end
    end
    if vim.api.nvim_tabpage_is_valid(tab) then vim.api.nvim_set_current_tabpage(tab) end
    pcall(use_source)
    error(err, 0)
  end
end

check('CR on a commit opens a read-only overview with full message, stats, and M/A/D/R file rows', guard(function()
  local graph = open_graph(fixture_repo)
  local state = open_commit_overview(graph, 'fixture modify commit', '<CR>')
  local buf = state.buf
  expect(state.repo == fixture_repo, 'state.repo mismatch: ' .. tostring(state.repo))
  expect(state.base == f_root and state.target == f_modify and state.is_range == false,
    'state revisions mismatch: ' .. vim.inspect({ state.base, state.target, state.is_range }))
  expect(state.commit and state.commit.sha == f_modify and state.commit.author == 'Modify Author'
    and state.commit.date == '2026-01-02 11:30' and state.commit.subject == 'fixture modify commit',
    'commit metadata mismatch: ' .. vim.inspect(state.commit))
  local short = state.commit.short
  expect(type(short) == 'string' and #short >= 7 and f_modify:sub(1, #short) == short,
    'commit short sha is not a prefix of the full sha: ' .. tostring(short))
  expect(state.commit.message == 'fixture modify commit\n\nbody line one\nbody line two',
    'commit message mismatch: ' .. vim.inspect(state.commit.message))
  expect(vim.bo[buf].buftype == 'nofile' and vim.bo[buf].bufhidden == 'wipe' and vim.bo[buf].swapfile == false
    and vim.bo[buf].modifiable == false and vim.bo[buf].readonly == true,
    'overview buffer is not a read-only scratch buffer')
  expect(not pcall(vim.api.nvim_buf_set_lines, buf, 0, 1, false, { 'changed' }), 'overview buffer is editable')
  for _, lhs in ipairs({ '<CR>', 'o', 'q', ']f', '[f', '<LeftRelease>' }) do
    local map = vim.fn.maparg(lhs, 'n', false, true)
    expect(map.buffer == 1 and type(map.callback) == 'function' and map.desc ~= nil and map.desc ~= '',
      'overview buffer-local mapping missing for ' .. lhs)
  end
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  expect(lines[1] == 'commit ' .. short, 'overview first line is ' .. tostring(lines[1]))
  for _, expected in ipairs({
    'Author:  Modify Author',
    'Date:    2026-01-02 11:30',
    'Subject: fixture modify commit',
    'fixture modify commit',
    'body line one',
    'body line two',
    'Changed files (6)',
    '  A  added.lua  +3 -0',
    '  M  base.lua  +2 -2',
    '  M  blob.bin  binary',
    '  D  delete-me.lua  +0 -2',
    '  M  dir with space/中文 名.lua  +1 -1',
    '  R100  old-name.lua -> new-name.lua  +0 -0',
  }) do
    expect(line_present(lines, expected), 'overview misses line: ' .. expected .. '\n' .. table.concat(lines, '\n'))
  end
  local subject_row, body1_row, body2_row
  for i, line in ipairs(lines) do
    if line == 'fixture modify commit' then subject_row = i end
    if line == 'body line one' then body1_row = i end
    if line == 'body line two' then body2_row = i end
  end
  expect(subject_row and body1_row and body2_row and body1_row == subject_row + 2 and body2_row == body1_row + 1,
    'multiline commit message was not preserved in order')
  expect(#state.files == 6, 'expected six changed files, got ' .. #state.files)
  local expected_files = {
    ['added.lua'] = { status = 'A', old_path = nil, new_path = 'added.lua', additions = 3, deletions = 0, binary = false },
    ['base.lua'] = { status = 'M', old_path = 'base.lua', new_path = 'base.lua', additions = 2, deletions = 2, binary = false },
    ['blob.bin'] = { status = 'M', old_path = 'blob.bin', new_path = 'blob.bin', binary = true },
    ['delete-me.lua'] = { status = 'D', old_path = 'delete-me.lua', new_path = nil, additions = 0, deletions = 2, binary = false },
    ['dir with space/中文 名.lua'] = { status = 'M', old_path = 'dir with space/中文 名.lua', new_path = 'dir with space/中文 名.lua', additions = 1, deletions = 1, binary = false },
    ['old-name.lua'] = { status = 'R100', old_path = 'old-name.lua', new_path = 'new-name.lua', additions = 0, deletions = 0, binary = false },
  }
  for _, file in ipairs(state.files) do
    local key = file.old_path or file.new_path
    local want = expected_files[key]
    expect(want, 'unexpected file entry: ' .. vim.inspect(file))
    expect(file.status == want.status and file.old_path == want.old_path and file.new_path == want.new_path,
      'file path/status mismatch: ' .. vim.inspect(file))
    expect(file.binary == want.binary, 'binary flag mismatch for ' .. key)
    if want.binary then
      expect(file.additions == nil and file.deletions == nil, 'binary file must not report line counts: ' .. vim.inspect(file))
    else
      expect(file.additions == want.additions and file.deletions == want.deletions,
        'line stats mismatch for ' .. key .. ': ' .. vim.inspect(file))
    end
  end
  local file_lines = {}
  for lnum, idx in pairs(state.line_to_file) do
    expect(state.files[idx] ~= nil, 'line_to_file points at a missing file index')
    file_lines[#file_lines + 1] = tonumber(lnum)
  end
  table.sort(file_lines)
  expect(#file_lines == 6, 'line_to_file must map exactly the six file rows')
  expect(file_lines[1] == #lines - #state.files + 1, 'file rows are not the trailing six lines')
  expect(vim.api.nvim_win_get_cursor(state.win)[1] == file_lines[1],
    'overview cursor did not start on the first file row: ' .. vim.api.nvim_win_get_cursor(state.win)[1])
  close_overview_with_q(state, graph)
  close_graph(graph.origin)
end))

check('overview file row opens a two-column Fugitive diff with base left and target right', guard(function()
  local graph = open_graph(fixture_repo)
  local overview = open_commit_overview(graph, 'fixture modify commit', '<CR>')
  local d, row = open_file_diff(overview, 'base.lua')
  expect(#vim.api.nvim_list_tabpages() == graph.tabs + 3, 'diff did not open in its own tab')
  expect(vim.api.nvim_tabpage_is_valid(graph.tab) and vim.api.nvim_tabpage_is_valid(overview.tab),
    'opening a diff closed the graph or overview tab')
  expect(#vim.api.nvim_tabpage_list_wins(0) == 2, 'diff tab must have exactly two windows')
  local left_win, right_win = diff_wins()
  expect(d.wins[1] == left_win and d.wins[2] == right_win, 'diff window order does not match recorded state')
  side_by_side(left_win, right_win, 'base.lua diff')
  local left_buf, right_buf = vim.api.nvim_win_get_buf(left_win), vim.api.nvim_win_get_buf(right_win)
  expect(d.buffers[1] == left_buf and d.buffers[2] == right_buf, 'diff buffer order does not match recorded state')
  for _, item in ipairs({ { left_buf, 'left' }, { right_buf, 'right' } }) do
    local buf, side = item[1], item[2]
    local name = vim.api.nvim_buf_get_name(buf)
    expect(name:find('^fugitive://', 1) ~= nil, side .. ' diff buffer is not a fugitive blob: ' .. name)
    expect(not name:find('gitsigns', 1, true), side .. ' diff buffer is a gitsigns buffer: ' .. name)
    expect(read_only(buf), side .. ' diff buffer must be read-only')
  end
  for _, win in ipairs({ left_win, right_win }) do
    expect(vim.api.nvim_get_option_value('diff', { win = win }), 'diff window is not in vimdiff mode')
    expect(vim.api.nvim_get_option_value('winhighlight', { win = win }) == '',
      'diff window overrides theme colors: ' .. vim.inspect(vim.api.nvim_get_option_value('winhighlight', { win = win })))
  end
  expect(vim.o.diffopt == 'internal,filler,closeoff,indent-heuristic,algorithm:histogram,inline:char,linematch:60,context:8',
    'effective diffopt is ' .. vim.o.diffopt)
  expect_buf_text(left_buf, show_text(fixture_repo, f_root .. ':base.lua'), 'base.lua left side')
  expect_buf_text(right_buf, show_text(fixture_repo, f_modify .. ':base.lua'), 'base.lua right side')
  expect(buf_text(left_buf):find('local base_02 = 2\n', 1, true) ~= nil
    and buf_text(right_buf):find('local base_02 = 20\n', 1, true) ~= nil, 'base.lua left/right contents are swapped or stale')
  expect(buf_text(right_buf):find('local base_09 = 90', 1, true) ~= nil, 'base.lua right side misses the second changed line')
  expect(not buf_text(right_buf):find('= 215', 1, true), 'single-commit diff leaked later changes')
  expect(vim.wait(3000, function() return diff_hl_at(right_win, 2, 1) ~= nil end, 20),
    'no native diff highlight on the changed base.lua line')
  vim.api.nvim_set_current_win(left_win)
  close_diff_to_overview(overview, row, 'q')
  for _, buf in ipairs({ left_buf, right_buf }) do
    if vim.api.nvim_buf_is_valid(buf) then
      local map = vim.api.nvim_buf_call(buf, function() return vim.fn.maparg('q', 'n', false, true) end)
      expect(map.buffer ~= 1, 'diff buffer q mapping leaked after closing the diff')
    end
  end
  close_overview_with_q(overview, graph)
  close_graph(graph.origin)
end))

check('q in a diff returns to the overview with the file-row cursor preserved and the next file still opens', guard(function()
  local graph = open_graph(fixture_repo)
  local overview = open_commit_overview(graph, 'fixture modify commit', '<CR>')
  local first_row = vim.api.nvim_win_get_cursor(overview.win)[1]
  expect(overview.line_to_file[tostring(first_row)] == 1, 'cursor did not start on the first file row')
  -- <CR> on a header line must be a no-op.
  vim.api.nvim_win_set_cursor(overview.win, { 1, 0 })
  local off_row_tabs = #vim.api.nvim_list_tabpages()
  local off_row_notices = capture_notices(function() press('<CR>') end)
  expect(#off_row_notices == 0 and #vim.api.nvim_list_tabpages() == off_row_tabs,
    '<CR> off a file row opened a diff or notified: ' .. vim.inspect(off_row_notices))
  vim.api.nvim_win_set_cursor(overview.win, { first_row, 0 })
  press(']f')
  expect(vim.api.nvim_win_get_cursor(overview.win)[1] == first_row + 1, ']f did not move to the next file row')
  press('[f')
  expect(vim.api.nvim_win_get_cursor(overview.win)[1] == first_row, '[f did not move back to the first file row')
  press('[f')
  expect(vim.api.nvim_win_get_cursor(overview.win)[1] == first_row, '[f did not stop at the first file row')
  for _ = 1, #overview.files do press(']f') end
  local last_row = vim.api.nvim_win_get_cursor(overview.win)[1]
  expect(last_row == first_row + #overview.files - 1 and overview.line_to_file[tostring(last_row)] == #overview.files,
    ']f did not stop on the last file row')
  press(']f')
  expect(vim.api.nvim_win_get_cursor(overview.win)[1] == last_row, ']f wrapped past the last file row')
  local first_path = overview.files[1].new_path or overview.files[1].old_path
  expect(first_path == 'added.lua', 'fixture order changed: first file is ' .. first_path)
  local d, row = open_file_diff(overview, first_path, '<CR>')
  local left_win, right_win = diff_wins()
  local left_buf, right_buf = vim.api.nvim_win_get_buf(left_win), vim.api.nvim_win_get_buf(right_win)
  expect_buf_text(left_buf, '', 'added.lua left side')
  expect_buf_text(right_buf, show_text(fixture_repo, f_modify .. ':added.lua'), 'added.lua right side')
  close_diff_to_overview(overview, row, '<BS>')
  press(']f')
  local base_row, base_idx = row_for_file(overview, 'base.lua')
  expect(vim.api.nvim_win_get_cursor(overview.win)[1] == base_row and base_row == row + 1,
    ']f did not move to the next file row after closing the diff')
  local tabs = #vim.api.nvim_list_tabpages()
  press('<CR>')
  local d2 = wait_diff(tabs, 'second file diff')
  expect(d2.file_index == base_idx and d2.overview_tab == overview.tab, 'second diff state mismatch: ' .. vim.inspect(d2))
  local left2, right2 = diff_wins()
  side_by_side(left2, right2, 'second file diff')
  local left2_buf, right2_buf = vim.api.nvim_win_get_buf(left2), vim.api.nvim_win_get_buf(right2)
  expect_buf_text(left2_buf, show_text(fixture_repo, f_root .. ':base.lua'), 'second diff left side')
  expect_buf_text(right2_buf, show_text(fixture_repo, f_modify .. ':base.lua'), 'second diff right side')
  close_diff_to_overview(overview, base_row, 'q')
  close_overview_with_q(overview, graph)
  close_graph(graph.origin)
end))

check('q on the overview closes it and restores the Flog graph tab', guard(function()
  local graph = open_graph(fixture_repo)
  local overview = open_commit_overview(graph, 'fixture modify commit', '<CR>')
  local tabs = #vim.api.nvim_list_tabpages()
  local notices = capture_notices(function() press('q') end)
  expect(#notices == 0, 'q on the overview emitted notices: ' .. vim.inspect(notices))
  wait_current_tab(graph.tab, 'overview q')
  expect(vim.api.nvim_get_current_buf() == graph.buf and vim.bo.filetype == 'floggraph',
    'overview q did not restore the original Flog buffer')
  expect(not vim.api.nvim_tabpage_is_valid(overview.tab), 'overview tab is still valid after q')
  expect(#vim.api.nvim_list_tabpages() == tabs - 1, 'overview q did not close the overview tab')
  close_graph(graph.origin)
  -- Closing q on an overview whose origin graph tab is already gone must stay safe.
  graph = open_graph(fixture_repo)
  overview = open_commit_overview(graph, 'fixture root commit', '<CR>')
  vim.api.nvim_set_current_tabpage(graph.tab)
  vim.cmd('tabclose')
  vim.api.nvim_set_current_tabpage(overview.tab)
  notices = capture_notices(function() press('q') end)
  expect(#notices == 0, 'q on an overview without origin emitted notices: ' .. vim.inspect(notices))
  expect(vim.wait(5000, function() return vim.api.nvim_get_current_tabpage() == main_tab end, 20),
    'overview q without origin did not stay on the remaining valid tab')
  expect(not vim.api.nvim_tabpage_is_valid(overview.tab), 'overview tab is still valid after q without origin')
  expect(#vim.api.nvim_list_tabpages() == graph.tabs, 'overview q without origin left tabs behind')
  use_source()
end))

check('closing the overview tab manually keeps closing a diff safe and returns to the Flog tab', guard(function()
  local graph = open_graph(fixture_repo)
  local overview = open_commit_overview(graph, 'fixture modify commit', '<CR>')
  local d = open_file_diff(overview, 'base.lua')
  local diff_tab = vim.api.nvim_get_current_tabpage()
  expect(diff_tab ~= overview.tab and diff_tab ~= graph.tab, 'diff did not open in a separate tab')
  vim.api.nvim_set_current_tabpage(overview.tab)
  vim.cmd('tabclose')
  expect(not vim.api.nvim_tabpage_is_valid(overview.tab), 'overview tab was not closed manually')
  expect(vim.api.nvim_tabpage_is_valid(diff_tab), 'closing the overview also closed the diff tab')
  vim.api.nvim_set_current_tabpage(diff_tab)
  local notices = capture_notices(function() press('q') end)
  expect(#notices == 0, 'closing the diff after the overview was closed emitted notices: ' .. vim.inspect(notices))
  wait_current_tab(graph.tab, 'diff close without overview')
  expect(vim.api.nvim_tabpage_is_valid(graph.tab) and vim.bo.filetype == 'floggraph'
    and vim.api.nvim_get_current_buf() == graph.buf, 'Flog tab was not restored after the overview was closed')
  expect(not vim.api.nvim_tabpage_is_valid(diff_tab), 'diff tab is still valid after q')
  expect(#vim.api.nvim_list_tabpages() == graph.tabs + 1, 'unexpected tabs remain after manual overview close')
  close_graph(graph.origin)
end))

check('a failed file diff rolls back the diff tab and reports the error', guard(function()
  local graph = open_graph(fixture_repo)
  local overview = open_commit_overview(graph, 'fixture modify commit', '<CR>')
  local row = row_for_file(overview, 'base.lua')
  vim.api.nvim_win_set_cursor(overview.win, { row, 0 })
  local tabs = #vim.api.nvim_list_tabpages()
  local bufs = #vim.api.nvim_list_bufs()
  local original_cmd = vim.cmd
  local gedit_calls = 0
  vim.cmd = setmetatable({}, {
    __call = function(_, command, ...)
      if type(command) == 'string' and command:find('^Gedit ', 1) then
        gedit_calls = gedit_calls + 1
        if gedit_calls == 2 then error('intentional diff failure') end
      end
      return original_cmd(command, ...)
    end,
    __index = original_cmd,
  })
  local ok, notices = pcall(function()
    return capture_notices(function() press('<CR>') end)
  end)
  vim.cmd = original_cmd
  expect(ok, tostring(notices))
  expect(gedit_calls == 2, 'fixture did not reach the failing right-side Gedit: ' .. tostring(gedit_calls))
  expect(#notices == 1 and notices[1].level == vim.log.levels.ERROR
    and notices[1].message:find('^Failed to open commit review:', 1) ~= nil
    and notices[1].message:find('intentional diff failure', 1, true) ~= nil,
    'failed diff open emitted the wrong notice: ' .. vim.inspect(notices))
  expect(#vim.api.nvim_list_tabpages() == tabs, 'failed diff open left a tab behind')
  expect(vim.api.nvim_get_current_tabpage() == overview.tab, 'failed diff open did not return to the overview tab')
  expect(vim.api.nvim_get_current_buf() == overview.buf and vim.b.commit_review ~= nil,
    'failed diff open did not restore the overview buffer')
  expect(#vim.api.nvim_list_bufs() == bufs, 'failed diff open left buffers behind')
  close_overview_with_q(overview, graph)
  close_graph(graph.origin)
end))

check('closing a diff after both the overview and graph tabs are gone stays safe', guard(function()
  local graph = open_graph(fixture_repo)
  local overview = open_commit_overview(graph, 'fixture modify commit', '<CR>')
  local d = open_file_diff(overview, 'base.lua')
  local diff_tab = vim.api.nvim_get_current_tabpage()
  vim.api.nvim_set_current_tabpage(overview.tab)
  vim.cmd('tabclose')
  vim.api.nvim_set_current_tabpage(graph.tab)
  vim.cmd('tabclose')
  expect(not vim.api.nvim_tabpage_is_valid(overview.tab) and not vim.api.nvim_tabpage_is_valid(graph.tab),
    'manual teardown did not close the overview and graph tabs')
  vim.api.nvim_set_current_tabpage(diff_tab)
  local notices = capture_notices(function() press('q') end)
  expect(#notices == 0, 'closing a diff with no overview or graph tab emitted notices: ' .. vim.inspect(notices))
  expect(vim.wait(5000, function() return vim.api.nvim_get_current_tabpage() == main_tab end, 20),
    'diff close did not stay on the remaining valid tab')
  expect(not vim.api.nvim_tabpage_is_valid(diff_tab), 'diff tab is still valid after q')
  expect(#vim.api.nvim_list_tabpages() == 1, 'closing the diff left extra tabs: ' .. #vim.api.nvim_list_tabpages())
  use_source()
end))

check('Fugitive native diff supports ]] / [[ with counts and boundary stops', guard(function()
  use_source()
  vim.cmd('edit! ' .. vim.fn.fnameescape(review_repo .. '/a.lua'))
  vim.cmd('Gdiffsplit ' .. c_base)
  local source_win
  for _, w in ipairs(vim.api.nvim_list_wins()) do
    if vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(w)) == review_repo .. '/a.lua' then source_win = w end
  end
  expect(source_win and vim.wo[source_win].diff, 'Gdiffsplit did not open the source file in diff mode')
  vim.api.nvim_set_current_win(source_win)
  local function cursor_line() return vim.api.nvim_win_get_cursor(source_win)[1] end
  for _, step in ipairs({
    { 1, '2]]', 15 }, { nil, ']]', 30 }, { nil, ']]', 57 }, { nil, ']]', 57 },
    { nil, '[[', 30 }, { nil, '2[[', 3 }, { nil, '[[', 3 }, { nil, ']]', 15 },
    { 1, '3]]', 30 }, { 57, '2[[', 15 },
  }) do
    if step[1] then vim.api.nvim_win_set_cursor(source_win, { step[1], 0 }) end
    press(step[2])
    expect(vim.wait(3000, function() return cursor_line() == step[3] end, 20),
      ('fugitive diff %s: cursor line was %d, want %d'):format(step[2], cursor_line(), step[3]))
  end
  expect(vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(source_win)) == review_repo .. '/a.lua',
    'fugitive change-block navigation crossed files')
  close_diff_windows()
  expect(#vim.api.nvim_list_wins() == 1, 'fugitive diff windows were not closed')
  use_source()
end))

check('review diff supports native ]] / [[ navigation and closing the review restores normal editing', guard(function()
  local graph = open_graph()
  local overview = open_commit_overview(graph, 'task first', '<CR>')
  local d, row = open_file_diff(overview, 'a.lua')
  local left_win, right_win = diff_wins()
  side_by_side(left_win, right_win, 'task first a.lua')
  local left_buf, right_buf = vim.api.nvim_win_get_buf(left_win), vim.api.nvim_win_get_buf(right_win)
  expect_buf_text(left_buf, show_text(review_repo, c_base .. ':a.lua'), 'task first a.lua left')
  expect_buf_text(right_buf, show_text(review_repo, c_first .. ':a.lua'), 'task first a.lua right')
  expect(not buf_text(right_buf):find('= 215', 1, true), 'single-commit review leaked later changes')
  check_panel_style({ left_win = left_win, right_win = right_win, left_buf = left_buf, right_buf = right_buf })
  local function line_of(w) return vim.api.nvim_win_get_cursor(w)[1] end
  local function expect_line(w, want, label)
    expect(vim.wait(3000, function() return line_of(w) == want end, 20),
      ('%s: cursor line was %d, want %d'):format(label, line_of(w), want))
  end
  local function run_steps(win, label, steps)
    vim.api.nvim_set_current_win(win)
    for _, step in ipairs(steps) do
      if step[1] then vim.api.nvim_win_set_cursor(win, { step[1], 0 }) end
      press(step[2])
      expect_line(win, step[3], ('%s %s'):format(label, step[2]))
    end
  end
  -- c_base -> c_first changes at lines 3, 30, 57; counts clamp and stop at both ends.
  local moves = {
    { 1, '2]]', 30 }, { nil, ']]', 57 }, { nil, ']]', 57 },
    { nil, '[[', 30 }, { nil, '2[[', 3 }, { nil, '[[', 3 }, { nil, ']]', 30 },
    { 1, '2]]', 30 }, { 57, '2[[', 3 }, { 30, '3]]', 57 }, { 30, '2[[', 3 },
  }
  run_steps(right_win, 'right diff', moves)
  local right_name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(right_win))
  expect(right_name:find('^fugitive://', 1) ~= nil and right_name:find('a.lua', 1, true) ~= nil,
    'change-block navigation left a.lua on the right side: ' .. right_name)
  run_steps(left_win, 'left diff', { { 1, '2]]', 30 }, { nil, ']]', 57 }, { nil, ']]', 57 }, { nil, '[[', 30 } })
  local left_name = vim.api.nvim_buf_get_name(vim.api.nvim_win_get_buf(left_win))
  expect(left_name:find('^fugitive://', 1) ~= nil and left_name:find('a.lua', 1, true) ~= nil,
    'change-block navigation left a.lua on the left side: ' .. left_name)
  vim.api.nvim_set_current_win(left_win)
  close_diff_to_overview(overview, row, 'q')
  close_overview_with_q(overview, graph)
  close_graph(graph.origin)
  expect(vim.api.nvim_get_current_tabpage() == graph.origin and vim.bo.filetype == 'lua',
    'review did not restore the source buffer')
  local win = vim.api.nvim_get_current_win()
  expect(not vim.api.nvim_get_option_value('diff', { win = win }), 'source window kept diff mode')
  expect(vim.api.nvim_get_option_value('winhighlight', { win = win }) == '', 'source window kept review winhighlight')
  expect(vim.bo.modifiable and not vim.bo.readonly, 'source buffer is not editable after review')
  expect(#vim.api.nvim_list_tabpages() == graph.tabs, 'review left extra tabs behind')
  vim.api.nvim_buf_set_lines(0, 0, 1, false, { 'local alpha_01 = 1001' })
  vim.cmd('write')
  expect(wait_sign('GitSignsChange', 1), 'gitsigns did not update signs during normal editing')
  -- Ordinary windows keep Vim's native section motions.
  run_steps(win, 'normal window', { { 1, ']]', vim.api.nvim_buf_line_count(0) }, { nil, '[[', 1 } })
  for _, lhs in ipairs({ ']h', '[h', ' hp', ' hP', ' hb', ' hd', ' hD', ' hB', ' hs', ' hr', ' hu', ' hS', ' hU', ' hR', ' gS' }) do
    expect(vim.fn.maparg(lhs, 'n') == '', lhs .. ' leaked into normal editing')
  end
  for lhs, desc in pairs({ [']c'] = 'Next class start', ['[c'] = 'Previous class start' }) do
    expect(vim.fn.maparg(lhs, 'n', false, true).desc == desc, lhs .. ' class navigation was not restored')
  end
  use_source()
end))

check('added, deleted, renamed, and Unicode/space paths open the correct two-column diffs', guard(function()
  local graph = open_graph(fixture_repo)
  local overview = open_commit_overview(graph, 'fixture modify commit', '<CR>')
  local function open_and_expect(path, left_spec, right_spec, key)
    local d, row = open_file_diff(overview, path, key)
    local left_win, right_win = diff_wins()
    side_by_side(left_win, right_win, path)
    local left_buf, right_buf = vim.api.nvim_win_get_buf(left_win), vim.api.nvim_win_get_buf(right_win)
    expect(d.buffers[1] == left_buf and d.buffers[2] == right_buf, path .. ': diff buffers are not in left/right order')
    expect(read_only(left_buf) and read_only(right_buf), path .. ': diff panes must be read-only')
    if left_spec then
      expect(vim.api.nvim_buf_get_name(left_buf):find('^fugitive://', 1) ~= nil,
        path .. ': left pane is not a fugitive blob: ' .. vim.api.nvim_buf_get_name(left_buf))
      expect_buf_text(left_buf, show_text(fixture_repo, left_spec), path .. ' left')
    else
      expect(vim.api.nvim_buf_get_name(left_buf):find('^fugitive://', 1) == nil,
        path .. ': added file left pane must be a scratch buffer')
      expect(buf_text(left_buf) == '' and #vim.api.nvim_buf_get_lines(left_buf, 0, -1, false) == 1,
        path .. ': added file left pane must contain one empty line')
    end
    if right_spec then
      expect(vim.api.nvim_buf_get_name(right_buf):find('^fugitive://', 1) ~= nil,
        path .. ': right pane is not a fugitive blob: ' .. vim.api.nvim_buf_get_name(right_buf))
      expect_buf_text(right_buf, show_text(fixture_repo, right_spec), path .. ' right')
    else
      expect(vim.api.nvim_buf_get_name(right_buf):find('^fugitive://', 1) == nil,
        path .. ': deleted file right pane must be a scratch buffer')
      expect(buf_text(right_buf) == '' and #vim.api.nvim_buf_get_lines(right_buf, 0, -1, false) == 1,
        path .. ': deleted file right pane must contain one empty line')
    end
    close_diff_to_overview(overview, row, 'q')
  end
  -- A: added.lua (empty scratch left, target right)
  open_and_expect('added.lua', nil, f_modify .. ':added.lua')
  -- D: delete-me.lua (base left, empty scratch right)
  open_and_expect('delete-me.lua', f_root .. ':delete-me.lua', nil)
  -- R100: old-name.lua -> new-name.lua
  open_and_expect('new-name.lua', f_root .. ':old-name.lua', f_modify .. ':new-name.lua', 'o')
  -- M with spaces and CJK characters
  open_and_expect('dir with space/中文 名.lua',
    f_root .. ':dir with space/中文 名.lua', f_modify .. ':dir with space/中文 名.lua')
  close_overview_with_q(overview, graph)
  close_graph(graph.origin)
end))

check('root commit overview opens every file with an empty base side', guard(function()
  local graph = open_graph(fixture_repo)
  local overview = open_commit_overview(graph, 'fixture root commit', '<CR>')
  expect(overview.base == nil, 'root commit must use an empty base, got ' .. tostring(overview.base))
  expect(overview.commit and overview.commit.sha == f_root and overview.is_range == false,
    'root commit metadata mismatch: ' .. vim.inspect(overview.commit))
  expect(#overview.files == 6, 'root commit should list six added files, got ' .. #overview.files)
  for _, file in ipairs(overview.files) do
    expect(file.status == 'A' and file.old_path == nil and file.new_path ~= nil,
      'root file is not an addition: ' .. vim.inspect(file))
  end
  for idx, file in ipairs(overview.files) do
    local d, row, opened_idx = open_file_diff(overview, file.new_path)
    expect(opened_idx == idx, 'opened the wrong root file index: ' .. tostring(opened_idx) .. ' ~= ' .. idx)
    local left_win, right_win = diff_wins()
    side_by_side(left_win, right_win, file.new_path)
    local left_buf, right_buf = vim.api.nvim_win_get_buf(left_win), vim.api.nvim_win_get_buf(right_win)
    expect(read_only(left_buf) and read_only(right_buf), file.new_path .. ': root diff panes must be read-only')
    expect(vim.api.nvim_buf_get_name(left_buf):find('^fugitive://', 1) == nil,
      file.new_path .. ': root left pane must be a scratch buffer')
    expect(buf_text(left_buf) == '' and #vim.api.nvim_buf_get_lines(left_buf, 0, -1, false) == 1,
      file.new_path .. ': root left pane must contain one empty line')
    if file.binary then
      expect(vim.api.nvim_buf_get_name(right_buf):find('^fugitive://', 1) == nil,
        file.new_path .. ': root binary right pane must be a placeholder')
      expect_buf_text(right_buf, 'Binary file (target): ' .. file.new_path, file.new_path .. ' placeholder')
    else
      expect(vim.api.nvim_buf_get_name(right_buf):find('^fugitive://', 1) ~= nil,
        file.new_path .. ': root right pane must be a fugitive blob')
      expect_buf_text(right_buf, show_text(fixture_repo, f_root .. ':' .. file.new_path), file.new_path .. ' right')
    end
    close_diff_to_overview(overview, row, 'q')
  end
  close_overview_with_q(overview, graph)
  close_graph(graph.origin)
end))

check('binary files show binary stats and placeholder panes without errors', guard(function()
  local graph = open_graph(fixture_repo)
  local overview = open_commit_overview(graph, 'fixture binary commit', '<CR>')
  expect(overview.base == f_modify and overview.target == f_binary and overview.is_range == false,
    'binary commit revisions mismatch: ' .. vim.inspect({ overview.base, overview.target }))
  expect(#overview.files == 2, 'binary commit should list two files, got ' .. #overview.files)
  local lines = vim.api.nvim_buf_get_lines(overview.buf, 0, -1, false)
  expect(line_present(lines, '  M  blob.bin  binary'), 'overview misses the modified binary row')
  expect(line_present(lines, '  A  extra.bin  binary'), 'overview misses the added binary row')
  for _, file in ipairs(overview.files) do
    expect(file.binary == true and file.additions == nil and file.deletions == nil,
      'binary file stats mismatch: ' .. vim.inspect(file))
  end
  local d, row = open_file_diff(overview, 'blob.bin')
  local left_win, right_win = diff_wins()
  side_by_side(left_win, right_win, 'blob.bin')
  local left_buf, right_buf = vim.api.nvim_win_get_buf(left_win), vim.api.nvim_win_get_buf(right_win)
  expect(vim.api.nvim_buf_get_name(left_buf):find('^fugitive://', 1) == nil
    and vim.api.nvim_buf_get_name(right_buf):find('^fugitive://', 1) == nil,
    'modified binary diff should use placeholder scratch buffers')
  expect_buf_text(left_buf, 'Binary file (base): blob.bin', 'binary base placeholder')
  expect_buf_text(right_buf, 'Binary file (target): blob.bin', 'binary target placeholder')
  expect(read_only(left_buf) and read_only(right_buf), 'binary placeholder panes must be read-only')
  close_diff_to_overview(overview, row, 'q')
  d, row = open_file_diff(overview, 'extra.bin')
  left_win, right_win = diff_wins()
  left_buf, right_buf = vim.api.nvim_win_get_buf(left_win), vim.api.nvim_win_get_buf(right_win)
  expect(vim.api.nvim_buf_get_name(left_buf):find('^fugitive://', 1) == nil
    and vim.api.nvim_buf_get_name(right_buf):find('^fugitive://', 1) == nil,
    'added binary diff should use scratch placeholder buffers')
  expect_buf_text(left_buf, '', 'added binary empty base pane')
  expect_buf_text(right_buf, 'Binary file (target): extra.bin', 'added binary target placeholder')
  close_diff_to_overview(overview, row, 'q')
  close_overview_with_q(overview, graph)
  close_graph(graph.origin)
end))
check('R on the task first commit opens a range overview and diffs its first parent against HEAD', guard(function()
  local graph = open_graph()
  local overview = open_commit_overview(graph, 'task first', 'R')
  local base_short = run({ 'git', '-C', review_repo, 'rev-parse', '--short=12', c_base })
  local target_short = run({ 'git', '-C', review_repo, 'rev-parse', '--short=12', c_head })
  expect(overview.repo == vim.uv.fs_realpath(review_repo), 'range overview repo mismatch: ' .. tostring(overview.repo))
  expect(overview.base == c_base and overview.target == c_head and overview.is_range == true,
    'range revisions mismatch: ' .. vim.inspect({ overview.base, overview.target, overview.is_range }))
  expect(overview.commit == nil, 'range overview must not carry single-commit metadata')
  local lines = vim.api.nvim_buf_get_lines(overview.buf, 0, -1, false)
  local text = table.concat(lines, '\n')
  expect(lines[1] == ('range %s..%s'):format(base_short, target_short),
    'range header is ' .. tostring(lines[1]) .. ', want ' .. ('range %s..%s'):format(base_short, target_short))
  expect(not text:find('Author:', 1, true) and not text:find('Subject:', 1, true),
    'range overview must not render commit metadata: ' .. text)
  expect(line_present(lines, 'Changed files (4)'), 'range overview misses Changed files (4)')
  for _, expected in ipairs({
    '  M  a.lua  +4 -4',
    '  M  b.lua  +1 -1',
    '  A  c.lua  +1 -0',
    '  A  first.lua  +1 -0',
  }) do
    expect(line_present(lines, expected), 'range overview misses line: ' .. expected .. '\n' .. text)
  end
  local status_text = run({ 'git', '-C', review_repo, 'diff', '--name-status', c_base, c_head })
  expect(status_text == table.concat({ 'M\ta.lua', 'M\tb.lua', 'A\tc.lua', 'A\tfirst.lua' }, '\n'),
    'range fixture changed; update expectations: ' .. status_text)
  expect(#overview.files == 4, 'range overview should list four files')
  -- a.lua diff: base = parent of task first, target = HEAD (includes later task second changes)
  local d, row = open_file_diff(overview, 'a.lua')
  local left_win, right_win = diff_wins()
  side_by_side(left_win, right_win, 'range a.lua')
  local left_buf, right_buf = vim.api.nvim_win_get_buf(left_win), vim.api.nvim_win_get_buf(right_win)
  expect_buf_text(left_buf, show_text(review_repo, c_base .. ':a.lua'), 'range a.lua left')
  expect_buf_text(right_buf, show_text(review_repo, c_head .. ':a.lua'), 'range a.lua right')
  local right_text = buf_text(right_buf)
  expect(right_text:find('= 103', 1, true) and right_text:find('= 157', 1, true) and right_text:find('= 215', 1, true),
    'range a.lua right side misses first-commit or later changes')
  expect(read_only(left_buf) and read_only(right_buf), 'range diff panes must be read-only')
  close_diff_to_overview(overview, row, 'q')
  -- b.lua diff: first parent .. HEAD
  press(']f')
  local b_row, b_idx = row_for_file(overview, 'b.lua')
  expect(vim.api.nvim_win_get_cursor(overview.win)[1] == b_row and b_row == row + 1,
    ']f did not land on the b.lua row')
  local tabs = #vim.api.nvim_list_tabpages()
  press('<CR>')
  d = wait_diff(tabs, 'range b.lua')
  expect(d.file_index == b_idx, 'range b.lua diff used the wrong file index')
  left_win, right_win = diff_wins()
  side_by_side(left_win, right_win, 'range b.lua')
  left_buf, right_buf = vim.api.nvim_win_get_buf(left_win), vim.api.nvim_win_get_buf(right_win)
  expect_buf_text(left_buf, show_text(review_repo, c_base .. ':b.lua'), 'range b.lua left')
  expect_buf_text(right_buf, show_text(review_repo, c_head .. ':b.lua'), 'range b.lua right')
  close_diff_to_overview(overview, b_row, 'q')
  close_overview_with_q(overview, graph)
  close_graph(graph.origin)
end))

check('R on a root commit that is not HEAD is refused', guard(function()
  local graph = open_graph()
  expect(graph_commit('base commit'), 'graph does not show the root commit')
  local tabs = #vim.api.nvim_list_tabpages()
  local bufs = #vim.api.nvim_list_bufs()
  local notices = capture_notices(function() press('R') end)
  expect(#notices == 1 and notices[1].level == vim.log.levels.ERROR
    and notices[1].message == 'Range review from the root commit requires it to be HEAD',
    'R on a non-HEAD root commit emitted the wrong notice: ' .. vim.inspect(notices))
  expect(#vim.api.nvim_list_tabpages() == tabs and vim.api.nvim_get_current_tabpage() == graph.tab
    and vim.api.nvim_get_current_buf() == graph.buf and vim.bo.filetype == 'floggraph'
    and vim.b.commit_review == nil and #vim.api.nvim_list_bufs() == bufs,
    'R on a non-HEAD root commit opened or left a review view')
  close_graph(graph.origin)
end))

check('R on the root commit when it is HEAD opens an empty-base range overview', guard(function()
  local graph = open_graph(root_only_repo)
  local overview = open_commit_overview(graph, 'root only commit', 'R')
  local target_short = run({ 'git', '-C', root_only_repo, 'rev-parse', '--short=12', f_only_root })
  expect(overview.base == nil and overview.target == f_only_root and overview.is_range == true,
    'root range revisions mismatch: ' .. vim.inspect({ overview.base, overview.target, overview.is_range }))
  local lines = vim.api.nvim_buf_get_lines(overview.buf, 0, -1, false)
  expect(lines[1] == ('range (empty)..%s'):format(target_short), 'root range header is ' .. tostring(lines[1]))
  expect(line_present(lines, 'Changed files (1)') and line_present(lines, '  A  only.lua  +1 -0'),
    'root range overview misses only.lua: ' .. table.concat(lines, '\n'))
  local d, row = open_file_diff(overview, 'only.lua')
  local left_win, right_win = diff_wins()
  side_by_side(left_win, right_win, 'root range only.lua')
  local left_buf, right_buf = vim.api.nvim_win_get_buf(left_win), vim.api.nvim_win_get_buf(right_win)
  expect(vim.api.nvim_buf_get_name(left_buf):find('^fugitive://', 1) == nil and buf_text(left_buf) == '',
    'root range left pane must be an empty scratch buffer')
  expect_buf_text(right_buf, show_text(root_only_repo, f_only_root .. ':only.lua'), 'root range only.lua right')
  close_diff_to_overview(overview, row, 'q')
  close_overview_with_q(overview, graph)
  close_graph(graph.origin)
end))

check('R rejects a side-branch commit that is not an ancestor of HEAD', guard(function()
  local graph = open_graph()
  expect(graph_commit('side branch commit'), 'graph does not show the side-branch commit')
  local tabs = #vim.api.nvim_list_tabpages()
  local bufs = #vim.api.nvim_list_bufs()
  local notices = capture_notices(function() press('R') end)
  expect(#notices == 1 and notices[1].level == vim.log.levels.ERROR
    and notices[1].message == 'Selected commit is not an ancestor of HEAD',
    'R on a side branch emitted the wrong notice: ' .. vim.inspect(notices))
  expect(#vim.api.nvim_list_tabpages() == tabs and vim.api.nvim_get_current_tabpage() == graph.tab
    and vim.api.nvim_get_current_buf() == graph.buf and vim.bo.filetype == 'floggraph'
    and vim.b.commit_review == nil and #vim.api.nvim_list_bufs() == bufs,
    'R on a side branch opened or left a review view')
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    expect(not vim.api.nvim_buf_get_name(buf):find('^gitsigns%-diff://'), 'R on a side branch opened a diff panel')
  end
  close_graph(graph.origin)
end))


check('C buffer 设置 tags 且有 gd 兜底', function()
  local c = root .. '/m.c'
  vim.fn.writefile({ 'int main(void) { return 0; }' }, c)
  vim.cmd.edit(c)
  expect(vim.bo.filetype == 'c', 'filetype 不是 c: ' .. vim.bo.filetype)
  expect(vim.bo.tags:find('tags', 1, true) ~= nil, 'tags 未设置: ' .. vim.bo.tags)
  expect(vim.fn.maparg('gd', 'n') ~= '', 'gd 未映射')
  use_source()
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

vim.wait(1000)
vim.fn.delete(root, 'rf')
for _, dir in ipairs(oil_fixtures) do vim.fn.delete(dir, 'rf') end
vim.fn.delete(review_repo, 'rf')
vim.fn.delete(fixture_repo, 'rf')
vim.fn.delete(root_only_repo, 'rf')

check('intentional graph failure was reported once', function()
  expect(expected_graph_failures == 1, 'intentional graph failure notice count: ' .. expected_graph_failures)
end)
check('no unexpected graph failures occurred', function()
  expect(#unexpected_graph_failures == 0, 'unexpected graph failures: ' .. table.concat(unexpected_graph_failures, '; '))
end)
check('no unexpected diff review failures occurred', function()
  expect(#unexpected_diff_failures == 0, 'unexpected diff review failures: ' .. table.concat(unexpected_diff_failures, '; '))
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
