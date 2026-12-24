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
    vim.fn.stdpath('data') .. '/.workspace-request',
    vim.env.XDG_DATA_HOME .. '/nvim-remote/.workspace-request',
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
local workspaces = require('workspaces')
local snacks = require('snacks.picker')
local oil = require('oil')

local function map_callback(lhs)
  local map = vim.fn.maparg(lhs, 'n', false, true)
  expect(type(map.callback) == 'function', lhs .. ' does not have a callback mapping')
  return map.callback
end

local function spec_key_callback(pkg, lhs)
  for _, spec in ipairs(require(pkg)) do
    for _, key in ipairs(spec.keys or {}) do
      if key[1] == lhs then return key[2] end
    end
  end
  error('missing ' .. pkg .. ' keymap callback for ' .. lhs)
end

local workspaces_plugin = (function()
  for _, spec in ipairs(require('plugins.workspace')) do
    if spec[1] == 'natecraddock/workspaces.nvim' then return spec end
  end
  error('workspaces.nvim plugin spec is missing')
end)()

local function configure_workspaces()
  expect(type(workspaces_plugin.config) == 'function', 'workspaces.nvim config callback is missing')
  workspaces_plugin.config()
end

local default_remote_hosts = vim.g.workspace_remote_hosts
expect(vim.deep_equal(default_remote_hosts, { 'server' }),
  'workspace_remote_hosts default mismatch: ' .. vim.inspect(default_remote_hosts))
vim.g.workspace_remote_hosts = {}

local function stub_ssh(respond, fn)
  local original = vim.system
  local calls = {}
  vim.system = function(args, opts)
    local call = { args = args, opts = opts }
    table.insert(calls, call)
    return {
      wait = function(_, timeout)
        call.timeout = timeout
        return respond(call, #calls)
      end,
    }
  end
  local ok, err = xpcall(function()
    fn(calls)
  end, debug.traceback)
  vim.system = original
  if not ok then error(err, 0) end
end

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
  configure_workspaces()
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
    with_oil_buffer(oil_root, function() map_callback(' W')() end)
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
      map_callback(' W')()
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
      map_callback(' W')()
      returned_path = ''
      map_callback(' W')()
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
  map_callback(' ff')()
  map_callback(' fg')()
  expect(calls.files.n == 1 and calls.files[1].cwd == root_a, 'files did not receive workspace cwd')
  expect(calls.grep.n == 1 and calls.grep[1].cwd == root_a, 'grep did not receive workspace cwd')
  vim.t.workspace_root = nil
  map_callback(' ff')()
  map_callback(' fg')()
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
  map_callback(' fw')()
  map_callback(' fw')()
  expect(get_count == 2, 'picker did not reload workspaces on each open')
  expect(#opts.items == 1 and opts.items[1].name == 'root-a' and opts.items[1].path == root_a, 'picker item mismatch')
  expect(opts.confirm.desc == 'Open Workspace', 'confirm action desc mismatch')
  local key = opts.win.input.keys['<c-y>']
  expect(key and key[1] == 'open_workspace_tab' and key[2] == nil and key.desc == 'Open Workspace in New Tab',
    'C-y action mismatch: ' .. vim.inspect(key))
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

check('remote workspaces merge into the workspace picker with host labels', function()
  local original_get, original_pick = workspaces.get, snacks.pick
  local remote_data = table.concat({
    'phobosX', '/home/zhengye.yang/phobosX', '2026-12-23T10:00:00', '', '',
  }, '\0') .. '\n' .. table.concat({
    'zhengye.yang', '/home/zhengye.yang/', '2026-12-22T10:00:00', '', '',
  }, '\0') .. '\n' .. table.concat({
    'dirs', '/home/zhengye.yang/dirs', '2026-12-21T10:00:00', 'directory', '',
  }, '\0') .. '\n'
  local opts
  vim.g.workspace_remote_hosts = { 'server' }
  local ok, err = xpcall(function()
    stub_ssh(function() return { code = 0, stdout = remote_data, stderr = '' } end, function(calls)
      workspaces.get = function() return { { name = 'root-a', path = root_a } } end
      snacks.pick = function(o) opts = o end
      map_callback(' fw')()
      expect(#calls == 1, 'expected one remote query, got ' .. #calls)
      local argv = calls[1].args
      expect(argv[1] == 'ssh', 'remote query must invoke ssh: ' .. tostring(argv[1]))
      expect(vim.tbl_contains(argv, 'BatchMode=yes'), 'ssh BatchMode missing')
      expect(vim.tbl_contains(argv, 'ConnectTimeout=5'), 'ssh ConnectTimeout missing')
      expect(argv[#argv - 1] == 'server', 'ssh host mismatch: ' .. tostring(argv[#argv - 1]))
      local command = argv[#argv]
      expect(command:find('nvim-remote', 1, true) and command:find('XDG_DATA_HOME', 1, true)
        and command:find('workspaces', 1, true), 'remote query command mismatch: ' .. command)
      expect(#opts.items == 3, 'expected 1 local + 2 remote items (directory skipped), got ' .. #opts.items)
      local local_item, first, second = opts.items[1], opts.items[2], opts.items[3]
      expect(local_item.name == 'root-a' and not local_item.remote, 'local item mismatch')
      expect(first.remote == true and first.host == 'server', 'remote marker missing')
      expect(first.name == 'phobosX' and first.path == '/home/zhengye.yang/phobosX',
        'remote parse mismatch: ' .. vim.inspect(first))
      expect(first.text == '[server] phobosX  /home/zhengye.yang/phobosX',
        'remote text mismatch: ' .. tostring(first.text))
      expect(first.file == first.path, 'remote file field mismatch')
      expect(second.name == 'zhengye.yang', 'second remote item mismatch')
      expect(opts.format(first)[1][1] == '[server] phobosX  /home/zhengye.yang/phobosX', 'remote format mismatch')
      expect(opts.format(local_item)[1][1] == 'root-a  ' .. root_a, 'local format changed')
      local preview_lines
      opts.preview({
        item = first,
        preview = {
          reset = function() end,
          set_lines = function(_, lines) preview_lines = lines end,
          highlight = function() end,
        },
      })
      expect(preview_lines and table.concat(preview_lines, '\n'):find('/home/zhengye.yang/phobosX', 1, true),
        'remote preview did not render the remote path')
    end)
  end, debug.traceback)
  vim.g.workspace_remote_hosts = {}
  workspaces.get, snacks.pick = original_get, original_pick
  if not ok then error(err, 0) end
end)

check('failed or timed-out remote queries warn and keep local picker items', function()
  local original_get, original_pick, original_notify = workspaces.get, snacks.pick, vim.notify
  local notices, opts = {}, nil
  vim.g.workspace_remote_hosts = { 'offline', 'slow' }
  local responses = {
    offline = { code = 255, stdout = '', stderr = 'ssh: connect to host offline port 22: Connection refused\n' },
    slow = { code = 124, stdout = '', stderr = '' },
  }
  local ok, err = xpcall(function()
    stub_ssh(function(call)
      return responses[call.args[#call.args - 1]]
    end, function(calls)
      workspaces.get = function() return { { name = 'root-a', path = root_a } } end
      snacks.pick = function(o) opts = o end
      vim.notify = function(message, level)
        table.insert(notices, { message = tostring(message), level = level })
      end
      map_callback(' fw')()
      expect(#calls == 2, 'expected one query per host, got ' .. #calls)
      expect(#opts.items == 1 and opts.items[1].name == 'root-a' and not opts.items[1].remote,
        'local items changed after remote failures')
    end)
  end, debug.traceback)
  vim.g.workspace_remote_hosts = {}
  workspaces.get, snacks.pick, vim.notify = original_get, original_pick, original_notify
  if not ok then error(err, 0) end
  expect(#notices == 2, 'expected two remote failure warnings, got ' .. #notices)
  for i, notice in ipairs(notices) do
    expect(notice.level == vim.log.levels.WARN, 'remote failure warning level mismatch ' .. i)
    expect(notice.message:find('Workspaces: failed to read remote workspaces from ', 1, true) == 1,
      'unexpected remote failure warning: ' .. notice.message)
  end
  expect(notices[1].message:find('offline', 1, true) and notices[1].message:find('Connection refused', 1, true),
    'ssh stderr was not reported: ' .. notices[1].message)
  expect(notices[2].message:find('slow', 1, true) and notices[2].message:find('timed out', 1, true),
    'timeout was not reported: ' .. notices[2].message)
end)

check('remote picker confirm and C-y write the request before ssh connect', function()
  local original_get, original_pick = workspaces.get, snacks.pick
  local original_cmd, original_notify, original_open = vim.cmd, vim.notify, workspaces.open
  local opts, closed = nil, false
  local events, write_call, notices, local_opens = {}, nil, {}, 0
  local remote_item = {
    name = 'phobosX', path = '/home/zhengye.yang/phobosX', host = 'server', remote = true,
    text = '[server] phobosX  /home/zhengye.yang/phobosX', file = '/home/zhengye.yang/phobosX',
  }
  local ok, err = xpcall(function()
    workspaces.get = function() return { { name = 'root-a', path = root_a } } end
    workspaces.open = function() local_opens = local_opens + 1 end
    snacks.pick = function(o) opts = o end
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    vim.cmd = function(cmd)
      table.insert(events, 'cmd:' .. tostring(cmd))
    end
    stub_ssh(function(call)
      table.insert(events, 'ssh')
      write_call = call
      return { code = 0, stdout = '', stderr = '' }
    end, function()
      map_callback(' fw')()
      local picker = { close = function() closed = true end }
      opts.confirm.action(picker, remote_item)
      expect(vim.wait(2000, function() return #events >= 2 end, 10), 'remote confirm did not write and connect')
      expect(closed, 'remote confirm did not close picker')
      expect(#events == 2 and events[1] == 'ssh' and events[2] == 'cmd:connect ssh://server',
        'remote confirm order mismatch: ' .. vim.inspect(events))
      expect(write_call.args[1] == 'ssh' and write_call.args[#write_call.args - 1] == 'server',
        'request ssh arguments mismatch: ' .. vim.inspect(write_call.args))
      local write_cmd = write_call.args[#write_call.args]
      expect(write_cmd:find('mkdir -p', 1, true) and write_cmd:find('cat >', 1, true)
        and write_cmd:find('.workspace-request', 1, true), 'request write command mismatch: ' .. write_cmd)
      expect(write_cmd:find('umask 077', 1, true) and write_cmd:find('mktemp', 1, true)
        and write_cmd:find('ln ', 1, true) and write_cmd:find('trap', 1, true),
        'request write is not atomic/private/pending-safe: ' .. write_cmd)
      expect(write_call.opts.text == true, 'request write is not text mode')
      local request = vim.json.decode(write_call.opts.stdin)
      expect(request.name == 'phobosX' and request.path == remote_item.path and request.host == 'server',
        'request payload mismatch: ' .. vim.inspect(request))
      events, write_call = {}, nil
      opts.actions.open_workspace_tab(picker, remote_item)
      expect(vim.wait(2000, function() return #events >= 2 end, 10), 'remote C-y did not write and connect')
      expect(#events == 2 and events[1] == 'ssh' and events[2] == 'cmd:connect ssh://server',
        'remote C-y order mismatch: ' .. vim.inspect(events))
    end)
  end, debug.traceback)
  vim.g.workspace_remote_hosts = {}
  workspaces.get, snacks.pick, vim.cmd, vim.notify, workspaces.open =
    original_get, original_pick, original_cmd, original_notify, original_open
  if not ok then error(err, 0) end
  expect(local_opens == 0, 'remote items opened a local workspace')
  expect(#notices == 0, 'remote confirm emitted unexpected notices: ' .. vim.inspect(notices))
end)

check('remote request write failure reports ERROR and skips connect', function()
  local original_get, original_pick = workspaces.get, snacks.pick
  local original_cmd, original_notify = vim.cmd, vim.notify
  local opts, notices, events = nil, {}, {}
  local remote_item = {
    name = 'phobosX', path = '/home/zhengye.yang/phobosX', host = 'server', remote = true,
    text = '[server] phobosX  /home/zhengye.yang/phobosX', file = '/home/zhengye.yang/phobosX',
  }
  local ok, err = xpcall(function()
    workspaces.get = function() return { { name = 'root-a', path = root_a } } end
    snacks.pick = function(o) opts = o end
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    vim.cmd = function(cmd) table.insert(events, tostring(cmd)) end
    stub_ssh(function()
      return { code = 255, stdout = '', stderr = 'mkdir: cannot create directory: Permission denied\n' }
    end, function()
      map_callback(' fw')()
      opts.confirm.action({ close = function() end }, remote_item)
      expect(vim.wait(2000, function() return #notices >= 1 end, 10), 'write failure did not notify')
      vim.wait(100)
    end)
  end, debug.traceback)
  vim.g.workspace_remote_hosts = {}
  workspaces.get, snacks.pick, vim.cmd, vim.notify = original_get, original_pick, original_cmd, original_notify
  if not ok then error(err, 0) end
  expect(#events == 0, 'write failure must not connect: ' .. vim.inspect(events))
  expect(#notices == 1 and notices[1].level == vim.log.levels.ERROR,
    'write failure did not emit one ERROR: ' .. vim.inspect(notices))
  expect(notices[1].message:find('failed to write remote workspace request', 1, true)
    and notices[1].message:find('server', 1, true)
    and notices[1].message:find('Permission denied', 1, true),
    'unexpected write failure message: ' .. notices[1].message)
end)

check('remote request hook opens a workspace only under the nvim-remote appname', function()
  local original_appname = vim.env.NVIM_APPNAME
  local original_open, original_notify = workspaces.open, vim.notify
  local opened, notices = {}, {}
  local local_data = vim.env.XDG_DATA_HOME .. '/nvim'
  local remote_data = vim.env.XDG_DATA_HOME .. '/nvim-remote'
  local local_request = local_data .. '/.workspace-request'
  local remote_request = remote_data .. '/.workspace-request'
  local function write_request(path, request)
    vim.fn.mkdir(vim.fn.fnamemodify(path, ':h'), 'p')
    vim.fn.writefile({ vim.json.encode(request) }, path)
  end
  local function trigger_ui_enter()
    vim.api.nvim_exec_autocmds('UIEnter', { group = 'workspace-remote-request' })
  end
  local ok, err = xpcall(function()
    workspaces.open = function(name) table.insert(opened, name) end
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    vim.env.NVIM_APPNAME = nil
    configure_workspaces()
    write_request(local_request, { name = 'local-should-not-open', path = '/tmp/local', host = 'server' })
    trigger_ui_enter()
    vim.wait(100)
    expect(#opened == 0, 'hook opened a workspace outside nvim-remote appname')
    expect(vim.uv.fs_stat(local_request) ~= nil, 'hook consumed the request outside nvim-remote appname')
    vim.fn.delete(local_request)
    vim.env.NVIM_APPNAME = 'nvim-remote'
    expect(vim.fn.stdpath('data') == remote_data,
      'isolated remote data dir mismatch: ' .. vim.fn.stdpath('data'))
    configure_workspaces()
    vim.wait(100)
    write_request(remote_request, { name = 'phobosX', path = '/home/zhengye.yang/phobosX', host = 'server' })
    trigger_ui_enter()
    expect(vim.wait(1000, function() return #opened == 1 end, 10), 'hook did not open the pending workspace')
    expect(opened[1] == 'phobosX', 'hook opened the wrong workspace: ' .. tostring(opened[1]))
    expect(vim.uv.fs_stat(remote_request) == nil, 'hook did not delete the consumed request')
    trigger_ui_enter()
    vim.wait(100)
    expect(#opened == 1, 'hook opened the workspace more than once')
    vim.fn.writefile({ '{not json' }, remote_request)
    trigger_ui_enter()
    vim.wait(100)
    expect(#opened == 1, 'invalid request opened a workspace')
    expect(#notices == 1 and notices[1].level == vim.log.levels.WARN, 'invalid request did not WARN')
    expect(vim.uv.fs_stat(remote_request) == nil, 'invalid request was not consumed')
    workspaces.open = function() error('open exploded') end
    write_request(remote_request, { name = 'broken', path = '/home/zhengye.yang/broken', host = 'server' })
    trigger_ui_enter()
    expect(vim.wait(1000, function() return #notices == 2 end, 10), 'hook open failure did not notify')
    expect(notices[2].level == vim.log.levels.ERROR, 'hook open failure level mismatch')
    expect(notices[2].message:find('failed to open remote workspace', 1, true)
      and notices[2].message:find('broken', 1, true),
      'unexpected hook open failure message: ' .. notices[2].message)
    local symlink_target = remote_data .. '/symlink-target-request'
    write_request(symlink_target, { name = 'symlink-target', path = '/tmp/symlink-target', host = 'server' })
    vim.uv.fs_symlink(symlink_target, remote_request)
    trigger_ui_enter()
    vim.wait(100)
    expect(#opened == 1, 'symlink request opened a workspace')
    expect(vim.uv.fs_stat(symlink_target) ~= nil, 'symlink request consumed its target file')
    expect(vim.uv.fs_lstat(remote_request) == nil, 'symlink request was not removed')
    vim.fn.writefile({ '{"name":"partial"' }, remote_request)
    trigger_ui_enter()
    vim.wait(100)
    expect(#opened == 1, 'partial request opened a workspace')
    expect(vim.uv.fs_lstat(remote_request) == nil, 'partial request was not consumed')
    local notices_before = #notices
    write_request(remote_request, { name = 'expired', path = '/tmp/expired', host = 'server' })
    local old = os.time() - 3600
    expect(vim.uv.fs_utime(remote_request, old, old), 'could not age request')
    trigger_ui_enter()
    vim.wait(100)
    expect(#opened == 1, 'expired request opened a workspace')
    expect(vim.uv.fs_lstat(remote_request) == nil, 'expired request was not consumed')
    expect(#notices == notices_before + 1 and notices[#notices].level == vim.log.levels.WARN,
      'expired request did not WARN: ' .. vim.inspect(notices))
    expect(notices[#notices].message:find('expired', 1, true) ~= nil,
      'expired request warning unclear: ' .. notices[#notices].message)
  end, debug.traceback)
  vim.env.NVIM_APPNAME = original_appname
  local restore_ok, restore_err = xpcall(function() configure_workspaces() end, debug.traceback)
  workspaces.open, vim.notify = original_open, original_notify
  if not ok then error(err, 0) end
  if not restore_ok then error(restore_err, 0) end
end)

check('remote request hook claims before expiry and does not delete a fresh replacement', function()
  local original_appname = vim.env.NVIM_APPNAME
  local original_open, original_notify = workspaces.open, vim.notify
  local original_lstat = vim.uv.fs_lstat
  local opened, notices = {}, {}
  local remote_data = vim.env.XDG_DATA_HOME .. '/nvim-remote'
  local remote_request = remote_data .. '/.workspace-request'
  local function write_request(path, request)
    vim.fn.mkdir(vim.fn.fnamemodify(path, ':h'), 'p')
    vim.fn.writefile({ vim.json.encode(request) }, path)
  end
  local injected = false
  local ok, err = xpcall(function()
    workspaces.open = function(name) table.insert(opened, name) end
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    vim.env.NVIM_APPNAME = 'nvim-remote'
    configure_workspaces()
    vim.wait(100)
    write_request(remote_request, { name = 'stale', path = '/tmp/stale', host = 'server' })
    local old = os.time() - 3600
    expect(vim.uv.fs_utime(remote_request, old, old), 'could not age request')
    vim.uv.fs_lstat = function(path)
      local stat = original_lstat(path)
      if not injected and path == remote_request and stat then
        injected = true
        vim.fn.delete(remote_request)
        write_request(remote_request, { name = 'fresh', path = '/tmp/fresh', host = 'server' })
      end
      return stat
    end
    vim.api.nvim_exec_autocmds('UIEnter', { group = 'workspace-remote-request' })
    expect(vim.wait(1000, function() return #opened >= 1 end, 10),
      'hook did not open the fresh replacement: ' .. vim.inspect(notices))
    expect(opened[1] == 'fresh', 'hook opened the wrong request: ' .. vim.inspect(opened))
    expect(vim.uv.fs_lstat(remote_request) == nil, 'hook left the consumed request behind')
  end, debug.traceback)
  vim.uv.fs_lstat = original_lstat
  pcall(vim.fn.delete, remote_request)
  vim.env.NVIM_APPNAME = original_appname
  local restore_ok, restore_err = xpcall(function() configure_workspaces() end, debug.traceback)
  workspaces.open, vim.notify = original_open, original_notify
  if not ok then error(err, 0) end
  if not restore_ok then error(restore_err, 0) end
end)

check('remote appname setup registers a persistent UIEnter hook, local appname does not', function()
  local original_appname = vim.env.NVIM_APPNAME
  local ok, err = xpcall(function()
    vim.env.NVIM_APPNAME = 'nvim-remote'
    configure_workspaces()
    local remote_hooks = vim.api.nvim_get_autocmds({ event = 'UIEnter', group = 'workspace-remote-request' })
    expect(#remote_hooks == 1, 'expected one remote UIEnter hook, got ' .. #remote_hooks)
    expect(type(remote_hooks[1].callback) == 'function', 'remote UIEnter hook has no callback')
  end, debug.traceback)
  vim.env.NVIM_APPNAME = original_appname
  local restore_ok, restore_err = xpcall(function() configure_workspaces() end, debug.traceback)
  if not ok then error(err, 0) end
  if not restore_ok then error(restore_err, 0) end
  local local_hooks = vim.api.nvim_get_autocmds({ event = 'UIEnter', group = 'workspace-remote-request' })
  expect(#local_hooks == 0, 'local appname setup registered the remote UIEnter hook')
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
  local picker = map_callback(' fw')()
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
  local function has_ctrl_y(buf, mode)
    local map = vim.api.nvim_buf_call(buf, function() return vim.fn.maparg('<C-y>', mode, false, true) end)
    return not vim.tbl_isempty(map)
  end
  local input_win = picker.layout.wins.input
  local list_win = picker.layout.wins.list
  expect(input_win and input_win.buf and has_ctrl_y(input_win.buf, 'n') and has_ctrl_y(input_win.buf, 'i'),
    'C-y mapping missing from picker input buffer')
  expect(list_win and list_win.buf and has_ctrl_y(list_win.buf, 'n'),
    'C-y mapping missing from picker list buffer')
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
    map_callback(' fw')()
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
  local original_pick = snacks.pick
  local picks = {}
  snacks.pick = function(opts) table.insert(picks, opts) end
  local ok, err = xpcall(function()
    local gr = spec_key_callback('plugins.git', '<leader>gr')
    gr()
    local repos = vim.t.workspace_repos
    expect(repos ~= nil, 'repository discovery did not populate vim.t.workspace_repos')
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
    expect(seen[fixture .. '/loop'] == nil, 'symlink recursion produced a repository')
    local opts = picks[1]
    expect(opts ~= nil, 'repository picker was not opened')
    local items = opts.items
    expect(items and #items == #expected, 'repository picker did not receive all repositories')
    expect(items[1].text == '.', 'root label must be a dot')
    expect(items[1].file == fixture, 'repository item has no native directory preview path')
    expect(items[1].repo == fixture, 'root item repo mismatch')
    for i, repo in ipairs(repos) do
      expect(items[i].repo == repo and items[i].file == repo, 'repository item mismatch at ' .. i)
    end
    gr()
    expect(#picks == 2, 'repository picker did not reopen')
    expect(vim.deep_equal(picks[2].items, items), 'repository picker items changed on cache reuse')
    expect(vim.deep_equal(vim.t.workspace_repos, repos), 'repository cache changed after reuse')
    vim.t.workspace_repos = { fixture, app }
    gr()
    expect(#picks == 3, 'repository picker did not reopen for the cached list')
    expect(#picks[3].items == 2 and picks[3].items[1].repo == fixture and picks[3].items[2].repo == app,
      'repository picker ignored the cached tab repositories')
  end, debug.traceback)
  snacks.pick = original_pick
  vim.t.workspace_root = nil
  vim.t.workspace_repos = nil
  if not ok then error(err, 0) end
end)

check('workspace paths with Ex metacharacters and Lua injection are escaped', function()
  local origin = vim.api.nvim_get_current_tabpage()
  local origin_cwd = vim.fn.getcwd()
  local base = tmpdir()
  table.insert(oil_roots, base)
  local special = base .. '/ws %#|"$x'
  local evil = base .. "/evil|lua vim.fn.writefile({'pwned'},'pwned') --"
  vim.fn.mkdir(special, 'p')
  vim.fn.mkdir(evil, 'p')
  workspaces.add(special, 'special-path')
  workspaces.add(evil, 'evil-path')
  local notices = {}
  local original_notify = vim.notify
  local ok, err = xpcall(function()
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    workspaces.open('special-path')
    expect(vim.fn.getcwd() == special, 'special workspace path mismatch: ' .. vim.fn.getcwd())
    expect(vim.t.workspace_root == vim.uv.fs_realpath(special), 'special workspace root mismatch')
    workspaces.open('evil-path')
    expect(vim.fn.getcwd() == evil, 'injection workspace path mismatch: ' .. vim.fn.getcwd())
    expect(vim.fn.filereadable(origin_cwd .. '/pwned') == 0
      and vim.fn.filereadable(special .. '/pwned') == 0
      and vim.fn.filereadable(evil .. '/pwned') == 0, 'workspace path executed injected Lua')
  end, debug.traceback)
  vim.notify = original_notify
  if vim.api.nvim_get_current_tabpage() ~= origin then vim.cmd('tabclose') end
  vim.api.nvim_set_current_tabpage(origin)
  vim.cmd.cd(vim.fn.fnameescape(origin_cwd))
  if not ok then error(err, 0) end
  expect(#notices == 0, 'special workspace open emitted notices: ' .. vim.inspect(notices))
end)

check('duplicate workspace names validate and open the first registered path', function()
  local first, second = tmpdir(), tmpdir()
  table.insert(oil_roots, first)
  table.insert(oil_roots, second)
  local data_path = vim.fn.stdpath('data') .. '/workspaces'
  local file = assert(io.open(data_path, 'rb'))
  local existing = file:read('*a')
  file:close()
  local data = existing
    .. ('dup-name\0%s\0\0\0\0\ndup-name\0%s\0\0\0\0\n'):format(first, second)
  local out = assert(io.open(data_path, 'wb'))
  out:write(data)
  assert(out:close())
  local original_pick = snacks.pick
  local original_notify = vim.notify
  local opts, notices = nil, {}
  local origin = vim.api.nvim_get_current_tabpage()
  local origin_cwd = vim.fn.getcwd()
  local ok, err = xpcall(function()
    snacks.pick = function(o) opts = o end
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    map_callback(' fw')()
    local item
    for _, candidate in ipairs(opts.items) do
      if candidate.name == 'dup-name' then item = candidate break end
    end
    expect(item ~= nil, 'duplicate workspace missing from picker')
    opts.confirm.action({ close = function() end }, item)
    expect(vim.wait(1000, function() return vim.fn.getcwd() == first end, 10),
      'duplicate workspace did not open the first registered path: ' .. vim.fn.getcwd())
    expect(vim.t.workspace_name == 'dup-name', 'duplicate workspace hook did not record name')
  end, debug.traceback)
  snacks.pick = original_pick
  vim.notify = original_notify
  vim.api.nvim_set_current_tabpage(origin)
  vim.cmd.cd(vim.fn.fnameescape(origin_cwd))
  if not ok then error(err, 0) end
  expect(#notices == 0, 'duplicate workspace open emitted notices: ' .. vim.inspect(notices))
end)

check('workspace rename rejects duplicate names', function()
  local a, b = tmpdir(), tmpdir()
  table.insert(oil_roots, a)
  table.insert(oil_roots, b)
  workspaces.add(a, 'rename-a')
  workspaces.add(b, 'rename-b')
  local notices = {}
  local original_notify = vim.notify
  vim.notify = function(message, level)
    table.insert(notices, { message = tostring(message), level = level })
  end
  local ok, err = xpcall(function() workspaces.rename('rename-b', 'rename-a') end, debug.traceback)
  vim.notify = original_notify
  if not ok then error(err, 0) end
  local names = {}
  for _, item in ipairs(workspaces.get()) do names[item.name] = true end
  expect(names['rename-a'] and names['rename-b'], 'duplicate rename was accepted')
  expect(#notices == 1 and notices[1].level == vim.log.levels.WARN,
    'duplicate rename did not warn: ' .. vim.inspect(notices))
end)

check('remote connect failure cleans up only its own request', function()
  local original_get, original_pick = workspaces.get, snacks.pick
  local original_cmd, original_notify = vim.cmd, vim.notify
  local opts, notices, calls = nil, {}, {}
  local remote_item = {
    name = 'phobosX', path = '/home/zhengye.yang/phobosX', host = 'server', remote = true,
    text = '[server] phobosX  /home/zhengye.yang/phobosX', file = '/home/zhengye.yang/phobosX',
  }
  local ok, err = xpcall(function()
    workspaces.get = function() return { { name = 'root-a', path = root_a } } end
    snacks.pick = function(o) opts = o end
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    vim.cmd = function(cmd) error('connect failed: ' .. tostring(cmd)) end
    stub_ssh(function(call)
      table.insert(calls, call)
      return { code = 0, stdout = '', stderr = '' }
    end, function()
      map_callback(' fw')()
      opts.confirm.action({ close = function() end }, remote_item)
      expect(vim.wait(2000, function() return #notices >= 1 end, 10),
        'connect failure did not notify')
      expect(#calls == 2, 'expected write and cleanup ssh calls: ' .. #calls)
      local cleanup_cmd = calls[2].args[#calls[2].args]
      expect(cleanup_cmd:find('.workspace-request', 1, true) and cleanup_cmd:find('cmp -s', 1, true),
        'cleanup command is not scoped to matching request content: ' .. cleanup_cmd)
      expect(calls[2].opts.stdin == calls[1].opts.stdin,
        'cleanup payload did not match the written request')
    end)
  end, debug.traceback)
  vim.g.workspace_remote_hosts = {}
  workspaces.get, snacks.pick, vim.cmd, vim.notify =
    original_get, original_pick, original_cmd, original_notify
  if not ok then error(err, 0) end
  expect(#notices == 1 and notices[1].level == vim.log.levels.ERROR,
    'connect failure did not emit one ERROR: ' .. vim.inspect(notices))
end)

check('remote request write command rejects pending requests and symlinked data dirs', function()
  local original_get, original_pick = workspaces.get, snacks.pick
  local original_cmd, original_notify = vim.cmd, vim.notify
  local opts, write_cmd = nil, nil
  local remote_item = {
    name = 'phobosX', path = '/home/zhengye.yang/phobosX', host = 'server', remote = true,
    text = '[server] phobosX  /home/zhengye.yang/phobosX', file = '/home/zhengye.yang/phobosX',
  }
  local ok, err = xpcall(function()
    workspaces.get = function() return {} end
    snacks.pick = function(o) opts = o end
    vim.notify = function() end
    vim.cmd = function() end
    stub_ssh(function(call)
      write_cmd = call.args[#call.args]
      return { code = 0, stdout = '', stderr = '' }
    end, function()
      map_callback(' fw')()
      opts.confirm.action({ close = function() end }, remote_item)
      expect(vim.wait(2000, function() return write_cmd ~= nil end, 10), 'write command was not captured')
    end)
  end, debug.traceback)
  workspaces.get, snacks.pick, vim.cmd, vim.notify = original_get, original_pick, original_cmd, original_notify
  if not ok then error(err, 0) end
  expect(write_cmd, 'missing write command')
  expect(write_cmd:find('ln ', 1, true) and write_cmd:find('trap', 1, true),
    'write command lacks atomic link/trap: ' .. write_cmd)
  expect(write_cmd:find('.workspace-request.lock', 1, true) and write_cmd:find('mkdir', 1, true),
    'write command lacks stale-replacement lock: ' .. write_cmd)
  local xdg = tmpdir()
  local function run_write(data_home, payload)
    local env = vim.tbl_extend('force', vim.fn.environ(), { XDG_DATA_HOME = data_home })
    return vim.system({ 'sh', '-c', write_cmd }, { env = env, stdin = payload, text = true }):wait()
  end
  local payload1 = '{"name":"one","path":"/tmp/one","host":"server"}'
  local payload2 = '{"name":"two","path":"/tmp/two","host":"server"}'
  local first = run_write(xdg, payload1)
  expect(first.code == 0, 'write command failed: ' .. vim.inspect(first))
  local req = xdg .. '/nvim-remote/.workspace-request'
  expect(vim.fn.readfile(req)[1] == payload1, 'request payload mismatch')
  local dir_stat = vim.uv.fs_stat(xdg .. '/nvim-remote')
  local file_stat = vim.uv.fs_stat(req)
  expect(dir_stat and (dir_stat.mode % 512) == 448, 'request directory is not 0700: ' .. vim.inspect(dir_stat))
  expect(file_stat and (file_stat.mode % 512) == 384, 'request file is not 0600: ' .. vim.inspect(file_stat))
  local second = run_write(xdg, payload2)
  expect(second.code == 2, 'pending request write was not rejected: ' .. vim.inspect(second))
  expect(vim.fn.readfile(req)[1] == payload1, 'pending request was overwritten')

  local old = os.time() - 3600
  expect(vim.uv.fs_utime(req, old, old), 'could not age pending request')
  local stale = run_write(xdg, payload2)
  expect(stale.code == 0, 'stale request was not replaced: ' .. vim.inspect(stale))
  expect(vim.fn.readfile(req)[1] == payload2, 'stale request replacement payload mismatch')

  for round = 1, 3 do
    local stale_time = os.time() - 3600
    expect(vim.uv.fs_utime(req, stale_time, stale_time), 'could not age request for race round ' .. round)
    local payload3 = '{"name":"three","path":"/tmp/three","host":"server"}'
    local payload4 = '{"name":"four","path":"/tmp/four","host":"server"}'
    local env = vim.tbl_extend('force', vim.fn.environ(), { XDG_DATA_HOME = xdg })
    local p1 = vim.system({ 'sh', '-c', write_cmd }, { env = env, stdin = payload3, text = true })
    local p2 = vim.system({ 'sh', '-c', write_cmd }, { env = env, stdin = payload4, text = true })
    local r1, r2 = p1:wait(), p2:wait()
    local codes = { r1.code, r2.code }
    table.sort(codes)
    expect(codes[1] == 0 and codes[2] == 2,
      'stale replacement writers were not serialized: ' .. vim.inspect({ r1, r2 }))
    local final = vim.fn.readfile(req)[1]
    expect(final == payload3 or final == payload4,
      'serialized replacement payload mismatch: ' .. tostring(final))
    expect(vim.uv.fs_lstat(xdg .. '/nvim-remote/.workspace-request.lock') == nil,
      'request lock was left behind after race round ' .. round)
  end

  local xdg_link, victim_dir, victim_file = tmpdir(), tmpdir(), tmpdir() .. '/victim'
  vim.fn.mkdir(xdg_link .. '/nvim-remote', 'p')
  vim.fn.writefile({ 'VICTIM' }, victim_file)
  expect(vim.uv.fs_symlink(victim_dir, xdg_link .. '/nvim-remote/.workspace-request'),
    'could not create request symlink to directory')
  local linked_dir = run_write(xdg_link, payload1)
  expect(linked_dir.code == 1, 'symlink-to-directory request was not rejected as an error: ' .. vim.inspect(linked_dir))
  expect((linked_dir.stderr or ''):find('symlink', 1, true) ~= nil,
    'symlink request error was not explained: ' .. vim.inspect(linked_dir))
  expect(vim.uv.fs_lstat(xdg_link .. '/nvim-remote/.workspace-request').type == 'link',
    'request symlink was replaced')
  expect(#vim.fn.readdir(victim_dir) == 0, 'request payload was linked into symlink target directory')
  vim.uv.fs_unlink(xdg_link .. '/nvim-remote/.workspace-request')
  expect(vim.uv.fs_symlink(victim_file, xdg_link .. '/nvim-remote/.workspace-request'),
    'could not create request symlink to file')
  local linked_file = run_write(xdg_link, payload1)
  expect(linked_file.code == 1, 'symlink-to-file request was not rejected as an error: ' .. vim.inspect(linked_file))
  expect(vim.fn.readfile(victim_file)[1] == 'VICTIM', 'request symlink target file was modified')
  vim.fn.delete(xdg_link, 'rf')
  vim.fn.delete(victim_dir, 'rf')
  vim.fn.delete(vim.fn.fnamemodify(victim_file, ':h'), 'rf')

  local xdg2, victim = tmpdir(), tmpdir()
  expect(vim.uv.fs_chmod(victim, 493), 'could not chmod victim directory')
  expect(vim.uv.fs_symlink(victim, xdg2 .. '/nvim-remote'), 'could not create data-dir symlink')
  local third = run_write(xdg2, payload2)
  expect(third.code == 3, 'symlinked data dir was not rejected: ' .. vim.inspect(third))
  local victim_stat = vim.uv.fs_stat(victim)
  expect(victim_stat and (victim_stat.mode % 512) == 493, 'symlink target permissions changed: ' .. vim.inspect(victim_stat))
  expect(vim.uv.fs_stat(victim .. '/.workspace-request') == nil, 'request was written through symlinked data dir')

  vim.uv.fs_unlink(xdg2 .. '/nvim-remote')
  vim.fn.delete(xdg, 'rf')
  vim.fn.delete(xdg2, 'rf')
  vim.fn.delete(victim, 'rf')
end)

check('remote pending request warns and skips connect', function()
  local original_get, original_pick = workspaces.get, snacks.pick
  local original_cmd, original_notify = vim.cmd, vim.notify
  local opts, notices, events = nil, {}, {}
  local remote_item = {
    name = 'phobosX', path = '/home/zhengye.yang/phobosX', host = 'server', remote = true,
    text = '[server] phobosX  /home/zhengye.yang/phobosX', file = '/home/zhengye.yang/phobosX',
  }
  local ok, err = xpcall(function()
    workspaces.get = function() return {} end
    snacks.pick = function(o) opts = o end
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    vim.cmd = function(cmd) table.insert(events, tostring(cmd)) end
    stub_ssh(function() return { code = 2, stdout = '', stderr = '' } end, function()
      map_callback(' fw')()
      opts.confirm.action({ close = function() end }, remote_item)
      expect(vim.wait(2000, function() return #notices >= 1 end, 10), 'pending request did not notify')
      vim.wait(50)
    end)
  end, debug.traceback)
  workspaces.get, snacks.pick, vim.cmd, vim.notify = original_get, original_pick, original_cmd, original_notify
  if not ok then error(err, 0) end
  expect(#events == 0, 'pending request attempted connect: ' .. vim.inspect(events))
  expect(#notices == 1 and notices[1].level == vim.log.levels.WARN,
    'pending request did not warn: ' .. vim.inspect(notices))
  expect(notices[1].message:find('pending', 1, true) ~= nil,
    'pending warning did not explain pending request: ' .. notices[1].message)
end)

check('workspace registration and rename reject newline paths and names', function()
  local a = tmpdir()
  table.insert(oil_roots, a)
  workspaces.add(a, 'newline-safe')
  local bad_path = tmpdir() .. '/bad\npath'
  vim.fn.mkdir(bad_path, 'p')
  table.insert(oil_roots, bad_path)
  local notices = {}
  local original_notify = vim.notify
  vim.notify = function(message, level)
    table.insert(notices, { message = tostring(message), level = level })
  end
  local ok, err = xpcall(function()
    workspaces.add(bad_path)
    workspaces.add(a, 'bad\nname')
    workspaces.rename('newline-safe', 'bad\nname')
  end, debug.traceback)
  vim.notify = original_notify
  if not ok then error(err, 0) end
  expect(#notices == 3 and notices[1].level == vim.log.levels.WARN
    and notices[2].level == vim.log.levels.WARN and notices[3].level == vim.log.levels.WARN,
    'newline registration did not warn: ' .. vim.inspect(notices))
  for _, notice in ipairs(notices) do
    expect(notice.message:find('newline', 1, true) ~= nil or notice.message:find('换行', 1, true) ~= nil,
      'newline rejection warning unclear: ' .. notice.message)
  end
  local found_safe = false
  for _, item in ipairs(workspaces.get()) do
    expect(not item.name:find('\n', 1, true) and not item.path:find('\n', 1, true),
      'newline workspace reached registry: ' .. vim.inspect(item))
    if item.name == 'newline-safe' then found_safe = true end
  end
  expect(found_safe, 'existing safe workspace was lost after rejected newline registration')
end)

check('all workspace registration entry points reject newline paths and names', function()
  local notices = {}
  local original_notify = vim.notify
  local safe = tmpdir()
  local bad_path = tmpdir() .. '/bad\npath'
  vim.fn.mkdir(bad_path, 'p')
  local parent = tmpdir()
  vim.fn.mkdir(parent .. '/child\nname', 'p')
  local rel_parent = tmpdir() .. '/cwd\nnewline'
  vim.fn.mkdir(rel_parent .. '/sub', 'p')
  local sync_parent = tmpdir()
  vim.fn.mkdir(sync_parent .. '/good', 'p')
  table.insert(oil_roots, safe)
  table.insert(oil_roots, bad_path)
  table.insert(oil_roots, parent)
  table.insert(oil_roots, rel_parent)
  table.insert(oil_roots, sync_parent)
  local original_cwd = vim.fn.getcwd()
  vim.notify = function(message, level)
    table.insert(notices, { message = tostring(message), level = level })
  end
  local ok, err = xpcall(function()
    workspaces.add_swap('r3-safe', bad_path)
    workspaces.add_swap(bad_path, 'r3-safe')
    workspaces.add_swap('bad\nname', safe)
    workspaces.add_dir(parent)
    vim.fn.chdir(rel_parent)
    workspaces.add()
    workspaces.add('sub')
    vim.fn.chdir(original_cwd)
    workspaces.add_dir(sync_parent)
    vim.fn.mkdir(sync_parent .. '/bad\nchild', 'p')
    workspaces.sync_dirs()
  end, debug.traceback)
  pcall(vim.fn.chdir, original_cwd)
  vim.notify = original_notify
  if not ok then error(err, 0) end
  expect(#notices >= 7, 'not all newline entry points warned: ' .. vim.inspect(notices))
  local safe_registered = false
  for _, item in ipairs(workspaces.get()) do
    expect(not item.name:find('\n', 1, true) and not item.path:find('\n', 1, true),
      'newline workspace reached registry: ' .. vim.inspect(item))
    if item.name == 'r3-safe' then safe_registered = true end
  end
  expect(not safe_registered, 'rejected add_swap registered a workspace')
end)

check('add_dir expands $VAR before checking newline children', function()
  local parent = tmpdir()
  vim.fn.mkdir(parent .. '/child\nname', 'p')
  table.insert(oil_roots, parent)
  local previous = vim.env.WS4_ROOT
  vim.env.WS4_ROOT = parent
  local notices = {}
  local original_notify = vim.notify
  vim.notify = function(message, level)
    table.insert(notices, { message = tostring(message), level = level })
  end
  local ok, err = xpcall(function()
    workspaces.add_dir('$WS4_ROOT')
  end, debug.traceback)
  vim.notify = original_notify
  if previous == nil then vim.env.WS4_ROOT = nil else vim.env.WS4_ROOT = previous end
  if not ok then error(err, 0) end
  expect(#notices >= 1 and notices[1].level == vim.log.levels.WARN,
    '$VAR add_dir bypassed newline guard: ' .. vim.inspect(notices))
  for _, item in ipairs(workspaces.get()) do
    expect(not item.name:find('\n', 1, true) and not item.path:find('\n', 1, true),
      'newline workspace reached registry: ' .. vim.inspect(item))
  end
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
