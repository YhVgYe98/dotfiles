-- nvim/test/workspace_spec.lua
-- Workspace registration, per-tab state, pickers, and repository discovery.
local suite_ok, suite_err = xpcall(function()

local pass, fail = 0, {}
local function check(name, fn)
  local ok, err = pcall(fn)
  if ok then pass = pass + 1 else table.insert(fail, { name, tostring(err) }) end
end
local function expect(cond, msg)
  if not cond then error(msg or 'expectation failed', 2) end
end
local function tmpdir()
  local path = vim.fn.tempname()
  vim.fn.mkdir(path, 'p')
  return vim.uv.fs_realpath(path)
end
local function run(args, cwd)
  local res = vim.system(args, { cwd = cwd, text = true }):wait()
  expect(res.code == 0, table.concat(args, ' ') .. '\n' .. (res.stderr or res.stdout or ''))
  return vim.trim(res.stdout or '')
end
local function git(dir, ...)
  local args = { 'git', '-C', dir, '-c', 'user.name=t', '-c', 'user.email=t@t', ... }
  return run(args)
end
local function init_repo(dir)
  vim.fn.mkdir(dir, 'p')
  git(dir, 'init', '-q')
  vim.fn.writefile({ dir }, dir .. '/tracked.txt')
  git(dir, 'add', '.')
  git(dir, 'commit', '-qm', 'init')
end

expect(vim.env.XDG_DATA_HOME and vim.env.XDG_DATA_HOME ~= '', 'XDG_DATA_HOME isolation is required')
expect(vim.fn.stdpath('data'):find(vim.env.XDG_DATA_HOME, 1, true) == 1, 'real Neovim data would be used')
expect(vim.env.XDG_CONFIG_HOME and vim.fn.stdpath('config'):find(vim.env.XDG_CONFIG_HOME, 1, true) == 1,
  'config/init.lua is not loaded from the isolated XDG root')

local function clear_workspace_records()
  for _, path in ipairs({
    vim.fn.stdpath('data') .. '/workspaces',
    vim.env.XDG_DATA_HOME .. '/nvim-remote/workspaces',
  }) do
    local stat = vim.uv.fs_stat(path)
    if stat then
      expect(stat.type == 'file', 'refusing to clean a non-file workspace record: ' .. path)
      expect(vim.fn.delete(path) == 0, 'failed to clean isolated workspace record: ' .. path)
    end
  end
end
clear_workspace_records()

vim.api.nvim_exec_autocmds('User', { pattern = 'VeryLazy' })
local workspace = require('workspace')
local workspaces = require('workspaces')
local snacks = require('snacks.picker')
local oil = require('oil')

local function with_buffer(name, filetype, fn)
  local origin = vim.api.nvim_get_current_buf()
  local buf = vim.api.nvim_create_buf(false, true)
  local ok, err = xpcall(function()
    vim.api.nvim_buf_set_name(buf, name)
    vim.api.nvim_set_current_buf(buf)
    vim.bo[buf].filetype = filetype
    fn(buf)
  end, debug.traceback)
  local restore_ok, restore_err = pcall(vim.api.nvim_set_current_buf, origin)
  local delete_ok, delete_err = true, nil
  if vim.api.nvim_buf_is_valid(buf) then
    delete_ok, delete_err = pcall(vim.api.nvim_buf_delete, buf, { force = true })
  end
  expect(restore_ok, 'failed to restore the original buffer: ' .. tostring(restore_err))
  expect(delete_ok, 'failed to delete the test buffer: ' .. tostring(delete_err))
  if not ok then error(err, 0) end
end

local function with_oil_buffer(dir, fn)
  with_buffer('oil://' .. vim.fn.fnamemodify(dir, ':p'), 'oil', fn)
end

check('workspace setup uses isolated MRU and tab-local directories', function()
  local original = workspaces.setup
  local captured
  workspaces.setup = function(opts)
    captured = opts
    return original(opts)
  end
  workspace.setup()
  workspaces.setup = original
  expect(captured.path == vim.fn.stdpath('data') .. '/workspaces', 'unexpected workspaces path')
  expect(captured.cd_type == 'tab', 'cd_type must be tab')
  expect(captured.sort == true and captured.mru_sort == true, 'sorting must be enabled')
  expect(captured.auto_open == false and captured.auto_dir == false, 'automatic activation changed')
  expect(type(captured.hooks.open) == 'function', 'open hook is missing')
end)

local root_a, root_b = tmpdir(), tmpdir()
workspaces.add(root_a, 'root-a')
workspaces.add(root_b, 'root-b')
check('registration stores only explicit workspace roots', function()
  local list = workspaces.get()
  expect(#list == 2, 'expected two workspace roots, got ' .. #list)
  for _, item in ipairs(list) do
    expect(vim.tbl_contains({ root_a, root_b }, (item.path:gsub('/$', ''))), 'unexpected registration ' .. item.path)
  end
end)

local oil_roots = {}
check('Oil keymap registers the real Oil directory with its basename', function()
  local oil_root = tmpdir()
  table.insert(oil_roots, oil_root)
  local before = #workspaces.get()
  with_oil_buffer(oil_root, function(buf)
    local current_dir = oil.get_current_dir(buf)
    expect(current_dir ~= nil and vim.uv.fs_realpath(current_dir) == oil_root,
      'real Oil API did not return the controlled directory')
    local map = vim.fn.maparg(' W', 'n', false, true)
    expect(type(map.callback) == 'function', '<leader>W does not call the workspace wrapper')
    map.callback()
  end)
  local list = workspaces.get()
  expect(#list == before + 1, 'real Oil registration did not add exactly one workspace')
  local registered
  for _, item in ipairs(list) do
    local path = item.path and vim.uv.fs_realpath(item.path)
    if path == oil_root then registered = item end
  end
  expect(registered ~= nil, 'Oil browsing directory was not registered')
  expect(registered.name == vim.fn.fnamemodify(oil_root, ':t'),
    'Oil workspace name is not the directory basename: ' .. tostring(registered.name))
end)

check('Oil registration preserves cwd, tab, workspace and Git context', function()
  local oil_root = tmpdir()
  table.insert(oil_roots, oil_root)
  local context_keys = { 'workspace_name', 'workspace_root', 'workspace_repos', 'selected_repo' }
  local previous_context = {}
  local expected_context = {
    workspace_name = 'existing-context',
    workspace_root = root_a,
    workspace_repos = { root_a, root_b },
    selected_repo = root_b,
  }
  for _, key in ipairs(context_keys) do
    previous_context[key] = vim.t[key]
    vim.t[key] = expected_context[key]
  end
  local origin_tab = vim.api.nvim_get_current_tabpage()
  local origin_buf = vim.api.nvim_get_current_buf()
  local origin_cwd = vim.fn.getcwd()
  local tab_count = #vim.api.nvim_list_tabpages()
  local before = #workspaces.get()
  local original_open = workspaces.open
  local open_calls = 0
  local ok, err = xpcall(function()
    workspaces.open = function() open_calls = open_calls + 1 end
    with_oil_buffer(oil_root, function() workspace['add-oil-dir']() end)
    expect(#workspaces.get() == before + 1, 'context test did not register the Oil directory')
    expect(open_calls == 0, 'Oil registration automatically opened a workspace')
    expect(vim.api.nvim_get_current_tabpage() == origin_tab, 'Oil registration changed the current tab')
    expect(#vim.api.nvim_list_tabpages() == tab_count, 'Oil registration created or closed a tab')
    expect(vim.api.nvim_get_current_buf() == origin_buf, 'Oil registration did not restore the buffer')
    expect(vim.fn.getcwd() == origin_cwd, 'Oil registration changed cwd')
    for _, key in ipairs(context_keys) do
      expect(vim.deep_equal(vim.t[key], expected_context[key]), 'Oil registration changed ' .. key)
    end
  end, debug.traceback)
  workspaces.open = original_open
  for _, key in ipairs(context_keys) do vim.t[key] = previous_context[key] end
  if not ok then error(err, 0) end
end)

check('non-Oil buffers warn without calling Oil or registering cwd', function()
  with_buffer('workspace-add-oil-non-oil', 'lua', function()
    local original_get_dir = oil.get_current_dir
    local original_add = workspaces.add
    local original_notify = vim.notify
    local before = workspaces.get()
    local get_calls, add_calls = 0, 0
    local notices = {}
    local ok, err = xpcall(function()
      oil.get_current_dir = function()
        get_calls = get_calls + 1
        return vim.fn.getcwd()
      end
      workspaces.add = function() add_calls = add_calls + 1 end
      vim.notify = function(message, level)
        table.insert(notices, { message = tostring(message), level = level })
      end
      workspace['add-oil-dir']()
      expect(get_calls == 0, 'non-Oil buffer called oil.get_current_dir')
      expect(add_calls == 0, 'non-Oil buffer called workspaces.add')
      expect(vim.deep_equal(workspaces.get(), before), 'non-Oil buffer changed registrations')
      expect(#notices == 1 and notices[1].level == vim.log.levels.WARN,
        'non-Oil buffer did not emit exactly one WARN')
      expect(notices[1].message == 'Add Oil Workspace: current buffer is not Oil',
        'unexpected non-Oil warning: ' .. tostring(notices[1].message))
    end, debug.traceback)
    oil.get_current_dir = original_get_dir
    workspaces.add = original_add
    vim.notify = original_notify
    if not ok then error(err, 0) end
  end)
end)

check('nil or empty Oil paths warn without registration or cwd fallback', function()
  local oil_root = tmpdir()
  table.insert(oil_roots, oil_root)
  with_oil_buffer(oil_root, function()
    local original_get_dir = oil.get_current_dir
    local original_add = workspaces.add
    local original_notify = vim.notify
    local before = workspaces.get()
    local get_calls, add_calls = 0, 0
    local notices = {}
    local returned_path
    local ok, err = xpcall(function()
      oil.get_current_dir = function()
        get_calls = get_calls + 1
        return returned_path
      end
      workspaces.add = function() add_calls = add_calls + 1 end
      vim.notify = function(message, level)
        table.insert(notices, { message = tostring(message), level = level })
      end
      returned_path = nil
      workspace['add-oil-dir']()
      returned_path = ''
      workspace['add-oil-dir']()
      expect(get_calls == 2, 'Oil path branches did not call the Oil API twice')
      expect(add_calls == 0, 'nil or empty Oil path called workspaces.add')
      expect(vim.deep_equal(workspaces.get(), before), 'nil or empty Oil path changed registrations')
      expect(#notices == 2, 'nil or empty Oil path did not emit two warnings')
      for _, notice in ipairs(notices) do
        expect(notice.level == vim.log.levels.WARN, 'Oil path warning level mismatch')
        expect(notice.message == 'Add Oil Workspace: Oil directory is unavailable',
          'unexpected Oil path warning: ' .. notice.message)
      end
    end, debug.traceback)
    oil.get_current_dir = original_get_dir
    workspaces.add = original_add
    vim.notify = original_notify
    if not ok then error(err, 0) end
  end)
end)

check('workspace state and tcd are independent per tab', function()
  local first = vim.api.nvim_get_current_tabpage()
  workspaces.open('root-a')
  local second
  expect(vim.t.workspace_root == root_a, 'first tab root was not recorded')
  expect(vim.fn.getcwd() == root_a, 'first tab did not tcd to root-a: ' .. vim.fn.getcwd())
  vim.cmd.tabnew()
  second = vim.api.nvim_get_current_tabpage()
  workspaces.open('root-b')
  expect(vim.t.workspace_root == root_b and vim.fn.getcwd() == root_b, 'second tab context mismatch')
  vim.api.nvim_set_current_tabpage(first)
  expect(vim.t.workspace_root == root_a and vim.fn.getcwd() == root_a, 'first tab context was overwritten')
  vim.api.nvim_set_current_tabpage(second)
  vim.cmd.tabclose()
  vim.api.nvim_set_current_tabpage(first)
end)

check('NVIM_APPNAME keeps workspace MRU files separate', function()
  local plugin_dir = require('lazy.core.config').plugins['workspaces.nvim'].dir
  local xdg = vim.env.XDG_DATA_HOME
  vim.fn.mkdir(xdg .. '/nvim-remote', 'p')
  local mru_roots = { nvim = tmpdir(), ['nvim-remote'] = tmpdir() }
  for _, app in ipairs({ 'nvim', 'nvim-remote' }) do
    local marker = app == 'nvim' and 'local-mru' or 'remote-mru'
    local lua = string.format([[vim.opt.rtp:prepend(%q)
require('workspaces').setup({ path = vim.fn.stdpath('data') .. '/workspaces', cd_type = 'tab', sort = true, mru_sort = true })
require('workspaces').add(%q, %q)
require('workspaces').open(%q)]], plugin_dir, mru_roots[app], marker, marker)
    local res = vim.system({ vim.v.progpath, '--headless', '-u', 'NONE', '-c', 'lua ' .. lua, '-c', 'qa!' },
      { env = vim.tbl_extend('force', vim.fn.environ(), { NVIM_APPNAME = app }), text = true }):wait()
    expect(res.code == 0, app .. ' child failed: ' .. (res.stderr or ''))
  end
  local local_file = xdg .. '/nvim/workspaces'
  local remote_file = xdg .. '/nvim-remote/workspaces'
  expect(local_file ~= remote_file, 'storage paths are identical')
  local local_data = table.concat(vim.fn.readfile(local_file), '\n')
  local remote_data = table.concat(vim.fn.readfile(remote_file), '\n')
  expect(local_data:find('local-mru', 1, true) ~= nil, 'local MRU missing local entry')
  expect(local_data:find('remote-mru', 1, true) == nil, 'local MRU contains remote entry')
  expect(remote_data:find('remote-mru', 1, true) ~= nil, 'remote MRU missing remote entry')
  expect(remote_data:find('local-mru', 1, true) == nil, 'remote MRU contains local entry')
end)

check('files and grep preserve zero-argument behavior without a workspace', function()
  local original_files, original_grep = snacks.files, snacks.grep
  local calls = {}
  snacks.files = function(...) calls.files = { n = select('#', ...), ... } end
  snacks.grep = function(...) calls.grep = { n = select('#', ...), ... } end
  vim.t.workspace_root = root_a
  workspace.files()
  workspace.grep()
  expect(calls.files.n == 1 and calls.files[1].cwd == root_a, 'files did not receive workspace cwd')
  expect(calls.grep.n == 1 and calls.grep[1].cwd == root_a, 'grep did not receive workspace cwd')
  vim.t.workspace_root = nil
  workspace.files()
  workspace.grep()
  expect(calls.files.n == 0 and calls.grep.n == 0, 'workspace-free picker received an argument')
  snacks.files, snacks.grep = original_files, original_grep
end)

check('workspace keymaps and Trouble action remain distinct', function()
  for lhs, desc in pairs({ [' fw'] = 'Workspaces', [' W'] = 'Add Oil Workspace', [' ff'] = 'Files', [' fg'] = 'Grep', [' fr'] = 'Recent' }) do
    local map = vim.fn.maparg(lhs, 'n', false, true)
    expect(not vim.tbl_isempty(map), lhs .. ' is not mapped')
    expect(map.desc == desc, lhs .. ' desc: ' .. tostring(map.desc))
  end
  expect(vim.fn.maparg(' fW', 'n') == '', '<leader>fW must be unmapped')
  expect(vim.fn.maparg(' frw', 'n') == '', '<leader>frw must not exist')
  local keys = require('snacks.picker.config').get().win.input.keys
  local trouble = keys['<C-T>'] or keys['<C-t>'] or keys['<c-t>']
  expect(trouble and trouble[1] == 'trouble_open', '<C-t> is no longer Trouble')
end)

check('workspace picker refreshes entries and opens with confirm or C-y', function()
  local original_get, original_pick, original_open = workspaces.get, snacks.pick, workspaces.open
  local get_count, opened = 0, {}
  local opts
  workspaces.get = function() get_count = get_count + 1; return { { name = 'root-a', path = root_a } } end
  snacks.pick = function(o) opts = o end
  workspaces.open = function(name)
    local result = original_open(name)
    table.insert(opened, { name = name, tab = vim.api.nvim_get_current_tabpage() })
    return result
  end
  workspace['pick-workspaces']()
  workspace['pick-workspaces']()
  expect(get_count == 2, 'picker did not reload workspaces on each open')
  expect(#opts.items == 1 and opts.items[1].name == 'root-a' and opts.items[1].path == root_a, 'picker item mismatch')
  expect(opts.confirm.desc == 'Open Workspace', 'confirm action desc mismatch')
  local key = opts.win.input.keys['<c-y>']
  expect(key and key[1] == 'open_workspace_tab' and key[2].desc == 'Open Workspace in New Tab', 'C-y action mismatch')
  local closed = false
  local picker = { close = function() closed = true end }
  local origin = vim.api.nvim_get_current_tabpage()
  opts.confirm.action(picker, opts.items[1])
  vim.wait(1000, function() return #opened == 1 end, 10)
  expect(closed and #opened == 1 and opened[1].name == 'root-a', 'confirm did not close then open')
  expect(opened[1].tab == origin, 'confirm opened a new tab')
  opts.actions.open_workspace_tab(picker, opts.items[1])
  vim.wait(1000, function() return #opened == 2 end, 10)
  expect(#opened == 2 and opened[2].tab ~= origin, 'C-y did not open a new tab')
  vim.cmd.tabclose()
  vim.api.nvim_set_current_tabpage(origin)
  workspaces.get, snacks.pick, workspaces.open = original_get, original_pick, original_open
end)

check('NVIM_APPNAME=nvim-remote disables LSP without NO_LSP or remote data', function()
  local fennel = vim.fn.stdpath('data') .. '/fennel-1.6.1.lua'
  local fnl = vim.fn.stdpath('config') .. '/fnl'
  local lua = string.format([[assert(vim.env.NVIM_NO_LSP ~= '1')
local f = dofile(%q)
f.path = %q
table.insert(package.loaders or package.searchers, 1, f.makeSearcher({}))
assert(require('utils')['lsp-enabled'] == false)
print('REMOTE_LSP_DISABLED')]], fennel, fnl .. '/?.fnl;' .. fnl .. '/?/init.fnl')
  local env = vim.fn.environ()
  local res = vim.system({ vim.v.progpath, '--headless', '-u', 'NONE', '-c', 'lua ' .. lua, '-c', 'qa!' },
    { env = vim.tbl_extend('force', env, { NVIM_APPNAME = 'nvim-remote', NVIM_NO_LSP = '0' }), text = true }):wait()
  expect(res.code == 0 and res.stdout:find('REMOTE_LSP_DISABLED', 1, true) ~= nil,
    'remote LSP child failed: ' .. (res.stderr or res.stdout or ''))
  expect(vim.uv.fs_stat(env.XDG_DATA_HOME .. '/nvim-remote/lazy') == nil, 'remote lazy data was accessed')
end)

check('workspace picker uses native directory previews without errors', function()
  local picker = workspace['pick-workspaces']()
  expect(type(picker) == 'table' and picker.preview,
    'real workspace picker did not open: ' .. type(picker) .. '/' .. tostring(type(picker) == 'table' and picker.preview))
  expect(vim.wait(3000, function() return picker:current() ~= nil end, 20), 'picker entry did not load')
  local item = picker:current()
  expect(item.file and vim.uv.fs_stat(item.file).type == 'directory', 'picker item has no directory file field')
  local errors = {}
  local notify = vim.notify
  vim.notify = function(message, level)
    if level == vim.log.levels.ERROR then table.insert(errors, tostring(message)) end
  end
  picker.preview:show(picker, { force = true })
  vim.wait(100)
  vim.notify = notify
  local lines = table.concat(vim.api.nvim_buf_get_lines(picker.preview.win.buf, 0, -1, false), '\n')
  expect(#errors == 0, 'workspace preview errors: ' .. table.concat(errors, '; '))
  expect(not lines:find('Item has no file', 1, true), 'native preview was not selected: ' .. lines)
  picker:close()
end)

check('stale workspace rollback handles real plugin failure return and invalid directories', function()
  local original_get = workspaces.get
  local original_pick = snacks.pick
  local original_notify = vim.notify
  local notices = {}
  local opts
  local phantom_path = root_a
  workspaces.get = function() return { { name = 'phantom', path = phantom_path } } end
  snacks.pick = function(o) opts = o end
  vim.notify = function(message, level) table.insert(notices, { message = tostring(message), level = level }) end
  local function failure_count()
    local count = 0
    for _, notice in ipairs(notices) do
      if notice.level == vim.log.levels.ERROR and notice.message:find('Failed to open workspace:', 1, true) then
        count = count + 1
      end
    end
    return count
  end
  local origin = vim.api.nvim_get_current_tabpage()
  local tabs = #vim.api.nvim_list_tabpages()
  local cwd = vim.fn.getcwd()
  for i = 1, 2 do
    if i == 2 then phantom_path = phantom_path .. '/missing-workspace-directory' end
    workspace['pick-workspaces']()
    opts.actions.open_workspace_tab({ close = function() end }, opts.items[1])
    expect(vim.wait(2000, function() return failure_count() == i end, 20), 'missing open failure notice ' .. i)
  end
  workspaces.get = original_get
  snacks.pick = original_pick
  vim.notify = original_notify
  expect(vim.api.nvim_get_current_tabpage() == origin, 'failed workspace open did not restore origin')
  expect(#vim.api.nvim_list_tabpages() == tabs, 'failed workspace open left a new tab')
  expect(vim.fn.getcwd() == cwd, 'failed workspace open changed cwd')
  for i, notice in ipairs(notices) do
    if notice.message:find('Failed to open workspace:', 1, true) then
      expect(notice.level == vim.log.levels.ERROR, 'rollback error level mismatch ' .. i)
    end
  end
  expect(failure_count() == 2, 'expected two targeted workspace failures')
end)
local fixture = tmpdir()
init_repo(fixture)
local app = fixture .. '/app'
local nested = app .. '/nested'
init_repo(app)
init_repo(nested)
local linked = fixture .. '/linked'
git(fixture, 'worktree', 'add', '-q', '--detach', linked, 'HEAD')
local sub_source = tmpdir()
init_repo(sub_source)
git(fixture, '-c', 'protocol.file.allow=always', 'submodule', 'add', '-q', sub_source, 'modules/sub')
local submodule = fixture .. '/modules/sub'
vim.fn.mkdir(fixture .. '/plain', 'p')
git(fixture, 'init', '-q', '--bare', fixture .. '/bare.git')
vim.uv.fs_symlink(fixture, fixture .. '/loop')

check('repository discovery handles root, nested, worktree, submodule and bare repositories', function()
  expect(vim.uv.fs_lstat(app .. '/.git').type == 'directory', 'ordinary .git directory not built')
  expect(vim.uv.fs_lstat(linked .. '/.git').type == 'file', 'linked worktree .git file not built')
  expect(vim.uv.fs_lstat(submodule .. '/.git').type == 'file', 'submodule .git file not built')
  vim.t.workspace_root = fixture
  vim.t.workspace_repos = nil
  local repos = workspace.repos()
  local expected = { fixture, app, nested, linked, submodule }
  expect(#repos == #expected, 'expected ' .. #expected .. ' repos, got ' .. #repos .. ': ' .. vim.inspect(repos))
  local seen = {}
  for _, repo in ipairs(repos) do
    expect(not seen[repo], 'duplicate repository ' .. repo)
    seen[repo] = true
    local top = vim.uv.fs_realpath(git(repo, 'rev-parse', '--show-toplevel'))
    expect(repo == top, 'non-normalized repository ' .. repo .. ' != ' .. top)
  end
  for _, repo in ipairs(expected) do expect(seen[repo], 'missing repository ' .. repo) end
  expect(not seen[fixture .. '/bare.git'], 'bare repository was included')
  expect(repos[1] == fixture, 'workspace root is not first')
  local items = workspace['repo-items']()
  expect(items[1].text == '.', 'root label must be a dot')
  expect(items[1].file == fixture, 'repository item has no native directory preview path')
  expect(seen[fixture .. '/loop'] == nil, 'symlink recursion produced a repository')
  workspace.repos()
  expect(vim.deep_equal(workspace.repos(), repos), 'repository cache was not reused')
end)

for _, dir in ipairs({ fixture, sub_source, root_a, root_b }) do vim.fn.delete(dir, 'rf') end
for _, dir in ipairs(oil_roots) do vim.fn.delete(dir, 'rf') end
clear_workspace_records()
if #fail == 0 then
  print(('TEST PASS: %d checks'):format(pass))
else
  for _, f in ipairs(fail) do io.stderr:write(('TEST FAIL: %s — %s\n'):format(f[1], f[2])) end
  print(('TEST FAIL: %d/%d checks failed'):format(#fail, pass + #fail))
  vim.cmd('cq')
end

end, debug.traceback)
if not suite_ok then
  io.stderr:write(('TEST ERROR: workspace suite aborted: %s\n'):format(tostring(suite_err)))
  vim.cmd('cq')
end
