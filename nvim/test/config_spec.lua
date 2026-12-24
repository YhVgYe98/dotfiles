-- nvim/test/config_spec.lua
-- Run after the complete copied config with isolated XDG roots and NVIM_NO_LSP=1.

local suite_ok, suite_err = xpcall(function()
local pass, fail = 0, {}

local function expect(cond, msg)
  if not cond then error(msg or "expectation failed", 2) end
end

local function check(name, fn)
  local ok, err = pcall(fn)
  if ok then
    pass = pass + 1
    print("TEST OK: " .. name)
  else
    table.insert(fail, { name, tostring(err) })
  end
end

local function contains(list, value)
  return type(list) == "table" and vim.list_contains(list, value)
end

local function write_executable(path, lines)
  vim.fn.writefile(lines, path)
  expect(vim.uv.fs_chmod(path, 493), "chmod failed: " .. path)
end

local function read_all(path)
  return vim.fn.filereadable(path) == 1 and table.concat(vim.fn.readfile(path), "\n") or ""
end

for _, name in ipairs({ "config", "data", "state", "cache" }) do
  local env_name = "XDG_" .. name:upper() .. "_HOME"
  local root = vim.env[env_name]
  expect(root and root ~= "", env_name .. " isolation is required")
  expect(vim.fn.stdpath(name):find(root, 1, true) == 1, name .. " escapes its isolated XDG root")
end
expect(vim.env.NVIM_NO_LSP == "1", "config_spec must run with NVIM_NO_LSP=1")
expect(vim.env.NVIM_APPNAME == nil, "the parent NVIM_APPNAME must be unset")

local lazy_config = require("lazy.core.config")
local lazy_plugin = require("lazy.core.plugin")
local fixture = vim.fn.tempname()
vim.fn.mkdir(fixture, "p")
local fakebin = fixture .. "/bin"
vim.fn.mkdir(fakebin, "p")
local original_path = vim.env.PATH

check("R9/R15/R16: real lazy specs expose corrected fields", function()
  local conform = lazy_config.plugins["conform.nvim"]
  local lint = lazy_config.plugins["nvim-lint"]
  local luasnip = lazy_config.plugins["LuaSnip"]
  local which_key = lazy_config.plugins["which-key.nvim"]
  expect(conform and lint and luasnip and which_key, "required real lazy plugins are missing")
  local lint_opts = lazy_plugin.values(lint, "opts", false)
  for _, event in ipairs({ "BufNewFile", "BufWritePost", "BufReadPost" }) do
    expect(contains(conform.event, event), "conform lazy event missing " .. event)
    expect(contains(lint.event, event), "nvim-lint lazy event missing " .. event)
    expect(contains(lint_opts.events, event), "nvim-lint opts.events missing " .. event)
  end
  expect(luasnip.build == "make install_jsregexp", "LuaSnip build was not recognized by lazy")
  expect(luasnip.run == nil, "LuaSnip still uses the invalid run field")
  local which_key_opts = lazy_plugin.values(which_key, "opts", false)
  local spec = which_key_opts.spec
  expect(type(spec) == "table" and #spec == 1, "which-key opts.spec is missing")
  expect(spec[1][1] == "s" and spec[1].group == "Surround", "which-key Surround group mismatch")
end)

check("R14: merged tree-sitter config includes the tsx parser", function()
  local plugin = lazy_config.plugins["tree-sitter-manager.nvim"]
  local opts = plugin and lazy_plugin.values(plugin, "opts", false)
  expect(opts and contains(opts.ensure_installed, "tsx"), "tsx is absent from merged lazy opts")
end)

check("git and workspace specs register through their own modules", function()
  local function repos(specs)
    local by_name = {}
    for _, spec in ipairs(specs) do
      if type(spec) == "table" and type(spec[1]) == "string" then by_name[spec[1]] = spec end
    end
    return by_name
  end
  local git_repos = repos(require("plugins.git"))
  local workspace_repos = repos(require("plugins.workspace"))
  expect(git_repos["tpope/vim-fugitive"] and git_repos["rbong/vim-flog"] and git_repos["lewis6991/gitsigns.nvim"],
    "plugins.git must declare vim-fugitive, vim-flog and gitsigns.nvim")
  expect(git_repos["airblade/vim-gitgutter"] == nil and git_repos["sindrets/diffview.nvim"] == nil,
    "plugins.git must no longer declare vim-gitgutter or diffview.nvim")
  expect(workspace_repos["stevearc/oil.nvim"] and workspace_repos["natecraddock/workspaces.nvim"],
    "plugins.workspace must declare oil.nvim and workspaces.nvim")
  local pinned = "55a1eb6f5b72e07ee8333898254e113e927180ca"
  expect(workspace_repos["natecraddock/workspaces.nvim"].commit == pinned, "workspaces.nvim lost its commit pin")
  for _, name in ipairs({ "vim-fugitive", "vim-flog", "gitsigns.nvim", "oil.nvim", "workspaces.nvim" }) do
    expect(lazy_config.plugins[name], name .. " was not registered by lazy")
  end
  expect(lazy_config.plugins["vim-gitgutter"] == nil and lazy_config.plugins["diffview.nvim"] == nil,
    "lazy still registers vim-gitgutter or diffview.nvim")
  expect(lazy_config.plugins["workspaces.nvim"].commit == pinned, "lazy did not keep the workspaces.nvim commit pin")
end)

check("R11: lazy creates an executable Python venv key with English desc", function()
  local file = fixture .. "/new_config_spec.py"
  vim.cmd("edit " .. vim.fn.fnameescape(file))
  expect(vim.bo.filetype == "python", "Python filetype did not activate")
  local map
  expect(vim.wait(5000, function()
    map = vim.fn.maparg("\\vs", "n", false, true)
    return not vim.tbl_isempty(map)
  end, 20) == true, "lazy did not create the venv mapping")
  expect(map.rhs == "<cmd>VenvSelect<cr>", "venv rhs mismatch: " .. tostring(map.rhs))
  expect(map.desc == "Select Python venv", "venv desc mismatch: " .. tostring(map.desc))
  expect(vim.fn.exists(":VenvSelect") == 2, "VenvSelect command is unavailable")
  vim.cmd("bwipeout!")
end)

vim.env.CONFIG_SPEC_LOG = fixture .. "/cli.log"
write_executable(fakebin .. "/gofumpt", {
  "#!/bin/sh",
  "printf 'gofumpt' >> \"$CONFIG_SPEC_LOG\"",
  "printf ' %s' \"$@\" >> \"$CONFIG_SPEC_LOG\"",
  "printf '\\n' >> \"$CONFIG_SPEC_LOG\"",
  "IFS= read -r first_line || exit 64",
  "[ \"$first_line\" = 'package main' ] || exit 65",
  "printf 'package main\\n\\nfunc main() {}\\n'",
})
write_executable(fakebin .. "/golangci-lint", {
  "#!/bin/sh",
  "printf 'golangci-lint' >> \"$CONFIG_SPEC_LOG\"",
  "printf ' %s' \"$@\" >> \"$CONFIG_SPEC_LOG\"",
  "printf '\\n' >> \"$CONFIG_SPEC_LOG\"",
  "printf '{\"Issues\":[]}\\n'",
})

check("R9: the first save formats and lints a new Go file through fake CLIs", function()
  vim.env.PATH = fakebin .. ":" .. original_path
  local file = fixture .. "/first_save.go"
  expect(vim.uv.fs_stat(file) == nil, "new-file fixture already exists")
  vim.cmd("edit " .. vim.fn.fnameescape(file))
  expect(vim.bo.filetype == "go", "Go filetype did not activate")
  vim.api.nvim_buf_set_lines(0, 0, -1, true, { "package main" })
  vim.cmd.write()
  expect(vim.fn.filereadable(file) == 1, "first save did not create the Go file")
  expect(vim.wait(10000, function()
    local log = read_all(vim.env.CONFIG_SPEC_LOG)
    return log:find("gofumpt", 1, true) ~= nil and log:find("golangci-lint run", 1, true) ~= nil
  end, 50) == true, "first-save formatter/linter calls missing: " .. read_all(vim.env.CONFIG_SPEC_LOG))
  local log = read_all(vim.env.CONFIG_SPEC_LOG)
  expect(select(2, log:gsub("gofumpt", "")) == 1, "gofumpt did not run exactly once: " .. log)
  expect(select(2, log:gsub("golangci%-lint run", "")) == 1, "golangci-lint run did not execute exactly once: " .. log)
  expect(table.concat(vim.api.nvim_buf_get_lines(0, 0, -1, true), "\n"):find("func main", 1, true),
    "fake formatter output was not applied")
  vim.cmd.write()
  expect(vim.wait(10000, function()
    local log2 = read_all(vim.env.CONFIG_SPEC_LOG)
    return select(2, log2:gsub("golangci%-lint run", "")) >= 2
      and select(2, log2:gsub("gofumpt", "")) >= 2
  end, 50) == true, "second-save formatter/linter calls missing: " .. read_all(vim.env.CONFIG_SPEC_LOG))
  local log2 = read_all(vim.env.CONFIG_SPEC_LOG)
  expect(select(2, log2:gsub("gofumpt", "")) == 2, "gofumpt did not run on second save: " .. log2)
  expect(select(2, log2:gsub("golangci%-lint run", "")) == 2,
    "golangci-lint autocmd was lost after first save: " .. log2)
  vim.cmd("bwipeout!")
end)
vim.env.PATH = original_path

check("R12: <leader>lf calls Conform with LSP fallback", function()
  local conform = require("conform")
  local original_format = conform.format
  local captured, argument_count
  conform.format = function(opts)
    argument_count = select("#", opts)
    captured = opts
  end
  local map = vim.fn.maparg(" lf", "n", false, true)
  expect(type(map.callback) == "function", "<leader>lf has no Lua callback")
  local ok, err = pcall(map.callback)
  conform.format = original_format
  expect(ok, tostring(err))
  expect(argument_count == 1 and type(captured) == "table", "Conform format argument mismatch")
  expect(captured.lsp_format == "fallback" and captured.timeout_ms == nil, "Conform options mismatch: " .. vim.inspect(captured))
end)

check("R10: failed curl uses --fail and never leaves a Fennel cache", function()
  local argv_log = fixture .. "/curl.argv"
  write_executable(fakebin .. "/curl", {
    "#!/bin/sh",
    "out=",
    "while [ \"$#\" -gt 0 ]; do",
    "  printf '%s\\n' \"$1\" >> \"$CONFIG_SPEC_CURL_ARGV\"",
    "  if [ \"$1\" = -o ]; then shift; out=\"$1\"; fi",
    "  shift",
    "done",
    "printf 'not valid fennel\\n' > \"$out\"",
    "exit 22",
  })
  local child_root = fixture .. "/failed-download"
  vim.fn.mkdir(child_root, "p")
  local env = vim.fn.environ()
  env.NVIM_APPNAME = nil
  env.NVIM_NO_LSP = "1"
  env.PATH = fakebin .. ":" .. original_path
  env.XDG_DATA_HOME = child_root .. "/data"
  env.XDG_STATE_HOME = child_root .. "/state"
  env.XDG_CACHE_HOME = child_root .. "/cache"
  env.CONFIG_SPEC_CURL_ARGV = argv_log
  local verify = [[local cache = vim.fn.stdpath("cache") .. "/fennel-1.6.1.lua"
local data = vim.fn.stdpath("data") .. "/fennel-1.6.1.lua"
assert(vim.uv.fs_stat(cache) == nil, "failed curl left temp Fennel: " .. cache)
assert(vim.uv.fs_stat(data) == nil, "failed curl created negative Fennel cache: " .. data)
print("DOWNLOAD_CLEANUP_OK")]]
  local result = vim.system({
    vim.v.progpath, "--headless", "-u", vim.fn.stdpath("config") .. "/init.lua",
    "-c", "lua " .. verify, "-c", "qa!",
  }, { env = env, text = true, timeout = 30000 }):wait()
  expect(result.code == 0, "curl child failed: " .. vim.inspect(result))
  expect((result.stdout .. result.stderr):find("DOWNLOAD_CLEANUP_OK", 1, true), "cleanup assertion did not run")
  local argv = vim.fn.filereadable(argv_log) == 1 and vim.fn.readfile(argv_log) or {}
  expect(vim.list_contains(argv, "--fail"), "curl argv lacks --fail: " .. vim.inspect(argv))
  expect(vim.list_contains(argv, "-L") and vim.list_contains(argv, "-o"), "curl download argv changed unexpectedly")
end)

check("R10: concurrent first startup shares Fennel bootstrap", function()
  local fennel_src = vim.fn.stdpath("data") .. "/fennel-1.6.1.lua"
  expect(vim.fn.filereadable(fennel_src) == 1, "parent Fennel source is missing: " .. fennel_src)
  write_executable(fakebin .. "/curl", {
    "#!/bin/sh",
    "out=",
    "while [ \"$#\" -gt 0 ]; do",
    "  if [ \"$1\" = -o ]; then shift; out=\"$1\"; fi",
    "  shift",
    "done",
    "sleep 0.3",
    "cp \"$CONFIG_SPEC_FENNEL_SRC\" \"$out\"",
  })
  local root = fixture .. "/bootstrap-race"
  vim.fn.mkdir(root .. "/config/nvim/fnl", "p")
  vim.fn.writefile({ "(print \"BOOTSTRAP_OK\")" }, root .. "/config/nvim/fnl/init.fnl")
  local env = vim.fn.environ()
  env.NVIM_APPNAME = nil
  env.NVIM_NO_LSP = "1"
  env.PATH = fakebin .. ":" .. original_path
  env.XDG_CONFIG_HOME = root .. "/config"
  env.XDG_DATA_HOME = root .. "/data"
  env.XDG_STATE_HOME = root .. "/state"
  env.XDG_CACHE_HOME = root .. "/cache"
  env.CONFIG_SPEC_FENNEL_SRC = fennel_src
  local cmd = { vim.v.progpath, "--headless", "-u", vim.fn.stdpath("config") .. "/init.lua", "-c", "qa!" }
  local first = vim.system(cmd, { env = env, text = true, timeout = 30000 })
  local second = vim.system(cmd, { env = env, text = true, timeout = 30000 })
  local r1, r2 = first:wait(), second:wait()
  expect(r1.code == 0 and r2.code == 0, "concurrent bootstrap failed: " .. vim.inspect({ r1, r2 }))
  expect((r1.stdout .. r1.stderr):find("BOOTSTRAP_OK", 1, true) ~= nil
    and (r2.stdout .. r2.stderr):find("BOOTSTRAP_OK", 1, true) ~= nil,
    "concurrent bootstrap did not load config: " .. vim.inspect({ r1, r2 }))
  expect(vim.fn.filereadable(root .. "/data/nvim/fennel-1.6.1.lua") == 1,
    "concurrent bootstrap did not publish Fennel")
  local cache = root .. "/cache/nvim"
  for _, name in ipairs(vim.fn.readdir(cache)) do
    expect(name:match("^fennel%-1%.6%.1%.lua%..*%.tmp$") == nil,
      "concurrent bootstrap left a temporary Fennel file: " .. name)
  end
end)

check("R4: stale Fennel temp from a dead bootstrap is swept", function()
  local fennel_src = vim.fn.stdpath("data") .. "/fennel-1.6.1.lua"
  expect(vim.fn.filereadable(fennel_src) == 1, "parent Fennel source is missing: " .. fennel_src)
  write_executable(fakebin .. "/curl", {
    "#!/bin/sh",
    "out=",
    "while [ \"$#\" -gt 0 ]; do",
    "  if [ \"$1\" = -o ]; then shift; out=\"$1\"; fi",
    "  shift",
    "done",
    "cp \"$CONFIG_SPEC_FENNEL_SRC\" \"$out\"",
  })
  local root = fixture .. "/bootstrap-stale-temp"
  vim.fn.mkdir(root .. "/config/nvim/fnl", "p")
  vim.fn.mkdir(root .. "/cache/nvim", "p")
  vim.fn.writefile({ "(print \"BOOTSTRAP_OK\")" }, root .. "/config/nvim/fnl/init.fnl")
  local stale = root .. "/cache/nvim/fennel-1.6.1.lua.2147483647.123.tmp"
  vim.fn.writefile({ "stale temp" }, stale)
  local env = vim.fn.environ()
  env.NVIM_APPNAME = nil
  env.NVIM_NO_LSP = "1"
  env.PATH = fakebin .. ":" .. original_path
  env.XDG_CONFIG_HOME = root .. "/config"
  env.XDG_DATA_HOME = root .. "/data"
  env.XDG_STATE_HOME = root .. "/state"
  env.XDG_CACHE_HOME = root .. "/cache"
  env.CONFIG_SPEC_FENNEL_SRC = fennel_src
  local result = vim.system({
    vim.v.progpath, "--headless", "-u", vim.fn.stdpath("config") .. "/init.lua", "-c", "qa!",
  }, { env = env, text = true, timeout = 30000 }):wait()
  expect(result.code == 0 and (result.stdout .. result.stderr):find("BOOTSTRAP_OK", 1, true) ~= nil,
    "stale-temp bootstrap failed: " .. vim.inspect(result))
  expect(vim.uv.fs_stat(stale) == nil, "stale Fennel temp was not swept: " .. stale)
end)

check("R13: LspToggle reports failure without claiming success when LSP cannot start", function()
  local original_notify = vim.notify
  local original_disabled = vim.g.lsp_disabled
  local notices = {}
  local ok, err = pcall(function()
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    vim.g.lsp_disabled = true
    vim.cmd("LspToggle")
    expect(vim.g.lsp_disabled == true, "LspToggle cleared disabled state without an enabled LSP config")
    expect(#notices == 1 and notices[1].level == vim.log.levels.WARN, "unexpected notices: " .. vim.inspect(notices))
    expect(not notices[1].message:find("已启动", 1, true), "LspToggle falsely reported started: " .. notices[1].message)
  end)
  vim.notify = original_notify
  vim.g.lsp_disabled = original_disabled
  expect(ok, tostring(err))
end)

check("R13: LspToggle does not claim LSP stopped when LSP is unavailable", function()
  local original_notify = vim.notify
  local original_disabled = vim.g.lsp_disabled
  local original_get_clients = vim.lsp.get_clients
  local notices = {}
  local stop_calls = 0
  local ok, err = pcall(function()
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    vim.lsp.get_clients = function()
      stop_calls = stop_calls + 1
      return {}
    end
    vim.g.lsp_disabled = nil
    vim.cmd("LspToggle")
    expect(vim.g.lsp_disabled == nil, "LspToggle set disabled in a session without LSP")
    expect(stop_calls == 0, "LspToggle queried clients in a session without LSP")
    expect(#notices == 1 and notices[1].level == vim.log.levels.WARN, "unexpected notices: " .. vim.inspect(notices))
    expect(not notices[1].message:find("已停止", 1, true), "LspToggle falsely reported stopped: " .. notices[1].message)
    expect(notices[1].message:find("未启用", 1, true) or notices[1].message:find("无法", 1, true),
      "stop warning did not explain unavailable LSP: " .. notices[1].message)
  end)
  vim.notify = original_notify
  vim.lsp.get_clients = original_get_clients
  vim.g.lsp_disabled = original_disabled
  expect(ok, tostring(err))
end)

check("R13: NO_LSP restore never bypasses the startup disable guard", function()
  local original_cmd = vim.cmd
  local original_start = vim.lsp.start
  local original_disabled = vim.g.lsp_disabled
  local config_name = "config_spec_no_lsp"
  local filetype = "config_spec_no_lsp_ft"
  local resume_calls = 0
  local start_calls = 0
  vim.lsp.config(config_name, {
    cmd = function() error("NO_LSP fake server must not spawn") end,
    filetypes = { filetype },
  })
  vim.lsp.start = function()
    start_calls = start_calls + 1
  end
  local ok, err = pcall(function()
    for _, bufnr in ipairs(vim.api.nvim_list_bufs()) do
      expect(vim.bo[bufnr].filetype ~= filetype, "temporary LSP unexpectedly matches buffer " .. bufnr)
    end
    vim.lsp.enable(config_name)
    expect(vim.fn.exists("#nvim.lsp.enable#FileType") == 1, "test did not create the real enable autocmd")
    expect(start_calls == 0, "unmatched LSP config started during enable")
    vim.cmd = function(command, ...)
      if command == "doautoall nvim.lsp.enable FileType" then resume_calls = resume_calls + 1 end
      return original_cmd(command, ...)
    end
    vim.g.lsp_disabled = true
    original_cmd("LspToggle")
    expect(start_calls == 0 and resume_calls == 0, "disabled LSP attempted to resume")
    expect(vim.g.lsp_disabled == true, "LspToggle cleared the stop state without a startable LSP config")

    -- Negative control: an unguarded resume would be observed by this active probe.
    vim.cmd("doautoall nvim.lsp.enable FileType")
    expect(resume_calls == 1, "active enable autocmd was not observable")
    expect(start_calls == 0, "unmatched LSP config started during the negative control")
  end)
  vim.cmd = original_cmd
  vim.lsp.start = original_start
  vim.lsp.enable(config_name, false)
  vim.g.lsp_disabled = original_disabled
  expect(ok, tostring(err))
  expect(not vim.lsp.is_enabled(config_name), "temporary LSP enable state was not cleaned")
end)

check("R13: global stop and resume cover every loaded matching buffer", function()
  local actual_utils = package.loaded.utils
  local actual_core = package.loaded["plugins.core"]
  local original_disabled = vim.g.lsp_disabled
  package.loaded.utils = vim.tbl_extend("force", {}, actual_utils, { ["lsp-enabled"] = true })
  package.loaded["plugins.core"] = nil
  require("plugins.core")

  local original_get_clients = vim.lsp.get_clients
  local stopped = {}
  vim.lsp.get_clients = function()
    return {
      { stop = function() table.insert(stopped, "first") end },
      { stop = function() table.insert(stopped, "second") end },
    }
  end
  vim.lsp.config("config_toggle_spec", {
    cmd = function() error("fake server must not spawn") end,
    filetypes = { "configtoggle" },
  })
  vim.lsp.enable("config_toggle_spec")
  expect(vim.fn.exists("#nvim.lsp.enable#FileType") == 1, "global toggle test lacks an enabled LSP config")
  vim.g.lsp_disabled = false
  vim.cmd("LspToggle")
  vim.lsp.get_clients = original_get_clients
  expect(vim.g.lsp_disabled == true and #stopped == 2, "LspToggle no longer stops all clients")

  local original_start = vim.lsp.start
  local starts = {}
  vim.lsp.start = function(_, opts)
    table.insert(starts, opts.bufnr)
    return nil
  end
  local buffers = {}
  for _, name in ipairs({ "first.toggle", "second.toggle" }) do
    local bufnr = vim.fn.bufadd(fixture .. "/" .. name)
    vim.fn.bufload(bufnr)
    vim.bo[bufnr].filetype = "configtoggle"
    table.insert(buffers, bufnr)
  end
  starts = {}
  vim.cmd("LspToggle")
  vim.lsp.start = original_start
  vim.lsp.enable("config_toggle_spec", false)
  expect(vim.g.lsp_disabled == false, "LspToggle did not clear the global stop state")
  for _, bufnr in ipairs(buffers) do
    expect(vim.list_contains(starts, bufnr), "resume skipped loaded buffer " .. bufnr .. ": " .. vim.inspect(starts))
  end
  for _, bufnr in ipairs(buffers) do vim.cmd("bwipeout! " .. bufnr) end
  package.loaded.utils = actual_utils
  package.loaded["plugins.core"] = nil
  local reloaded, reload_err = pcall(require, "plugins.core")
  package.loaded["plugins.core"] = actual_core
  vim.g.lsp_disabled = original_disabled
  expect(reloaded, tostring(reload_err))
end)

check("R13: LspToggle can stop before LSP configs load", function()
  local actual_utils = package.loaded.utils
  local actual_core = package.loaded["plugins.core"]
  local original_disabled = vim.g.lsp_disabled
  local original_get_clients = vim.lsp.get_clients
  local original_notify = vim.notify
  local notices, stopped = {}, 0
  local ok, err = pcall(function()
    expect(vim.fn.exists("#nvim.lsp.enable#FileType") == 0,
      "early LspToggle test requires no enabled LSP config autocmd")
    package.loaded.utils = vim.tbl_extend("force", {}, actual_utils, { ["lsp-enabled"] = true })
    package.loaded["plugins.core"] = nil
    require("plugins.core")
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    vim.lsp.get_clients = function()
      return { { stop = function() stopped = stopped + 1 end } }
    end
    vim.g.lsp_disabled = nil
    vim.cmd("LspToggle")
    expect(vim.g.lsp_disabled == true, "early stop did not set disabled: " .. vim.inspect(vim.g.lsp_disabled))
    expect(stopped == 1, "early stop did not stop clients: " .. tostring(stopped))
    expect(#notices == 1 and notices[1].level == vim.log.levels.WARN,
      "early stop notice mismatch: " .. vim.inspect(notices))
    expect(notices[1].message:find("已停止", 1, true) ~= nil,
      "early stop did not report stopped: " .. notices[1].message)
  end)
  vim.lsp.get_clients = original_get_clients
  vim.notify = original_notify
  vim.g.lsp_disabled = original_disabled
  package.loaded.utils = actual_utils
  package.loaded["plugins.core"] = nil
  local reloaded, reload_err = pcall(require, "plugins.core")
  package.loaded["plugins.core"] = actual_core
  if not ok then error(err, 0) end
  expect(reloaded, tostring(reload_err))
end)

check("basic autocmds survive repeated events", function()
  local restore_file = fixture .. "/restore-cursor.txt"
  vim.fn.writefile({ "one", "two", "three", "four" }, restore_file)
  vim.cmd("edit! " .. vim.fn.fnameescape(restore_file))
  local buf = vim.api.nvim_get_current_buf()
  expect(vim.api.nvim_buf_set_mark(buf, '"', 3, 0, {}), "could not set cursor mark")
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_exec_autocmds("BufReadPost", { buffer = buf })
  expect(vim.api.nvim_win_get_cursor(0)[1] == 3, "first cursor restore failed")
  expect(#vim.api.nvim_get_autocmds({ event = "BufReadPost", group = "RestoreCursor" }) >= 1,
    "RestoreCursor autocmd was removed after first fire")
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.api.nvim_exec_autocmds("BufReadPost", { buffer = buf })
  expect(vim.api.nvim_win_get_cursor(0)[1] == 3, "second cursor restore failed")
  vim.cmd("bwipeout!")

  local first = fixture .. "/newdir-one/a.txt"
  local second = fixture .. "/newdir-two/b.txt"
  vim.cmd("edit! " .. vim.fn.fnameescape(first))
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "one" })
  vim.cmd.write()
  expect(vim.fn.filereadable(first) == 1, "first auto_create_dir write failed")
  expect(#vim.api.nvim_get_autocmds({ event = "BufWritePre", group = "auto_create_dir" }) >= 1,
    "auto_create_dir autocmd was removed after first fire")
  vim.cmd("edit! " .. vim.fn.fnameescape(second))
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { "two" })
  vim.cmd.write()
  expect(vim.fn.filereadable(second) == 1, "second auto_create_dir write failed")
  vim.cmd("bwipeout!")
end)

check("R13: reload test restores the real LspToggle command", function()
  local original_notify = vim.notify
  local original_disabled = vim.g.lsp_disabled
  local config_name = "config_reload_spec"
  local notices = {}
  vim.lsp.config(config_name, {
    cmd = function() error("fake server must not spawn") end,
    filetypes = { "configreload" },
  })
  local ok, err = pcall(function()
    vim.notify = function(message, level)
      table.insert(notices, { message = tostring(message), level = level })
    end
    vim.lsp.enable(config_name)
    expect(vim.fn.exists("#nvim.lsp.enable#FileType") == 1, "reload test did not create a real enable autocmd")
    vim.g.lsp_disabled = true
    vim.cmd("LspToggle")
    expect(vim.g.lsp_disabled == true, "restored LspToggle used the fake enabled state")
    expect(#notices == 1 and notices[1].level == vim.log.levels.WARN, "restored LspToggle notice mismatch: " .. vim.inspect(notices))
    expect(notices[1].message:find("无法启动", 1, true) ~= nil,
      "restored LspToggle warning mismatch: " .. notices[1].message)
  end)
  vim.notify = original_notify
  vim.lsp.enable(config_name, false)
  vim.g.lsp_disabled = original_disabled
  expect(ok, tostring(err))
end)

check("R13: full startup disables LSP for NVIM_APPNAME=nvim-remote only", function()
  local parent_config = vim.fn.stdpath("config")
  local parent_data = vim.fn.stdpath("data")
  local function make_root(name, appname)
    local root = fixture .. "/" .. name
    for _, sub in ipairs({ "config", "data", "state", "cache" }) do
      vim.fn.mkdir(root .. "/" .. sub, "p")
    end
    local app = appname or "nvim"
    local config_link = root .. "/config/" .. app
    expect(vim.uv.fs_symlink(parent_config, config_link), "failed to link child config: " .. config_link)
    local data_dir = root .. "/data/" .. app
    vim.fn.mkdir(data_dir, "p")
    for _, entry in ipairs({ "lazy", "site", "mason", "snacks", "fennel-1.6.1.lua" }) do
      local source = parent_data .. "/" .. entry
      if vim.uv.fs_stat(source) then
        expect(vim.uv.fs_symlink(source, data_dir .. "/" .. entry), "failed to link child data: " .. entry)
      end
    end
    return root
  end
  local function probe(root, appname, expect_enabled, no_lsp)
    local app = appname or "nvim"
    local env = vim.fn.environ()
    env.NVIM_APPNAME = appname
    env.NVIM_NO_LSP = no_lsp or "0"
    env.XDG_CONFIG_HOME = root .. "/config"
    env.XDG_DATA_HOME = root .. "/data"
    env.XDG_STATE_HOME = root .. "/state"
    env.XDG_CACHE_HOME = root .. "/cache"
    local verify = ([[
vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy" })
vim.wait(1000)
local lazy = require("lazy.core.config")
local enabled_count = 0
for _ in pairs(vim.lsp._enabled_configs or {}) do enabled_count = enabled_count + 1 end
local result = {
  registered_mason = lazy.plugins["mason-lspconfig.nvim"] ~= nil,
  registered_lspconfig = lazy.plugins["nvim-lspconfig"] ~= nil,
  loaded_mason = package.loaded["mason-lspconfig"] ~= nil,
  loaded_lspconfig = package.loaded["lspconfig"] ~= nil,
  enabled_count = enabled_count,
  clients = #vim.lsp.get_clients(),
  org = vim.lsp.is_enabled("org"),
}
print("PROBE=" .. vim.json.encode(result))
]])
    local result = vim.system({
      vim.v.progpath, "--headless", "-u", root .. "/config/" .. app .. "/init.lua",
      "-c", "lua " .. verify, "-c", "qa!",
    }, { env = env, text = true, timeout = 60000 }):wait()
    expect(result.code == 0, "startup probe failed: " .. vim.inspect(result))
    local encoded = (result.stdout .. result.stderr):match("PROBE=([^\n]+)")
    expect(encoded ~= nil, "startup probe produced no result: " .. vim.inspect(result))
    local state = vim.json.decode(encoded)
    expect(state.clients == 0, "unexpected LSP clients: " .. vim.inspect(state))
    expect(state.org == false, "org LSP unexpectedly enabled: " .. vim.inspect(state))
    if expect_enabled then
      expect(state.registered_mason and state.registered_lspconfig, "local control did not register LSP plugins: " .. vim.inspect(state))
      expect(state.loaded_mason, "local control did not load mason-lspconfig: " .. vim.inspect(state))
      expect(state.enabled_count > 0, "local control enabled no LSP configs: " .. vim.inspect(state))
    else
      expect(not state.registered_mason and not state.registered_lspconfig, "remote registered LSP plugins: " .. vim.inspect(state))
      expect(not state.loaded_mason and not state.loaded_lspconfig, "remote loaded LSP plugins: " .. vim.inspect(state))
      expect(state.enabled_count == 0, "remote enabled LSP configs: " .. vim.inspect(state))
    end
  end
  local remote_root = make_root("remote-startup", "nvim-remote")
  probe(remote_root, "nvim-remote", false, "0")
  local no_lsp_root = make_root("no-lsp-startup", nil)
  probe(no_lsp_root, nil, false, "1")
  local local_root = make_root("local-startup", nil)
  probe(local_root, nil, true, "0")
end)

check("R14: the real TSX parser parses typescriptreact syntax", function()
  expect(vim.treesitter.language.get_lang("typescriptreact") == "tsx", "typescriptreact does not select tsx")
  local function tsx_loaded()
    local ok, loaded = pcall(vim.treesitter.language.add, "tsx")
    return ok and loaded == true
  end
  local installed = vim.wait(120000, function()
    return tsx_loaded()
  end, 100)
  if installed ~= true then vim.cmd("TSInstallSync tsx") end
  local ok, loaded, err = pcall(vim.treesitter.language.add, "tsx")
  expect(ok and loaded == true, "real TSX parser is unavailable: " .. tostring(err or loaded))
  local parser = vim.treesitter.get_string_parser("const node: JSX.Element = <section id=\"ok\">text</section>;", "tsx")
  local trees = parser:parse()
  expect(type(trees) == "table" and #trees > 0, "TSX parser returned no tree")
  local root = trees[1]:root()
  expect(root:type() == "program" and root:child_count() > 0, "TSX syntax tree is empty")
  expect(root:sexpr():find("jsx_element", 1, true), "TSX tree contains no jsx_element")
end)

vim.fn.delete(fixture, "rf")
if #fail == 0 then
  print(("TEST PASS: %d checks"):format(pass))
else
  for _, item in ipairs(fail) do io.stderr:write(("TEST FAIL: %s — %s\n"):format(item[1], item[2])) end
  print(("TEST FAIL: %d/%d checks failed"):format(#fail, pass + #fail))
  vim.cmd("cq")
end
end, debug.traceback)

if not suite_ok then
  io.stderr:write(("TEST ERROR: config suite aborted: %s\n"):format(tostring(suite_err)))
  vim.cmd("cq")
end
