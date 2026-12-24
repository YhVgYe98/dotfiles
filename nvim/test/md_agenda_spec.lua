-- nvim/test/md_agenda_spec.lua
-- Run from nvim/: nvim --headless --clean -u NONE -i NONE -n -l test/md_agenda_spec.lua

local suite_ok, suite_err = xpcall(function()

vim.opt.runtimepath:prepend(vim.fn.getcwd() .. "/md-agenda")

local agenda = require("md-agenda.agenda")
local bulk = require("md-agenda.bulk_edit")
local calendar = require("md-agenda.calendar")
local capture = require("md-agenda.capture")
local config = require("md-agenda.config")
local date = require("md-agenda.date")
local edit = require("md-agenda.edit")
local scan = require("md-agenda.scan")
local parse = require("md-agenda.parse")
local ui = require("md-agenda.ui")

local uv = vim.uv
local real_system = vim.system
local tmp = ("/tmp/md-agenda-spec-%d-%d"):format(uv.os_getpid(), uv.hrtime())
vim.fn.mkdir(tmp, "p")
local case_index = 0
local notifications = {}
local pass, failures = 0, {}

vim.notify = function(message, level)
  table.insert(notifications, { message = tostring(message), level = level })
end

local function expect(value, message)
  if not value then error(message or "expectation failed", 2) end
end

local function contains(list, needle)
  for _, line in ipairs(list) do
    if line:find(needle, 1, true) then return true end
  end
  return false
end

local function read(path)
  return vim.fn.readfile(path)
end

local function write(path, lines)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  expect(vim.fn.writefile(lines, path) == 0, "fixture write failed: " .. path)
end

local function write_bytes(path, contents)
  vim.fn.mkdir(vim.fn.fnamemodify(path, ":h"), "p")
  local file = assert(io.open(path, "wb"))
  file:write(contents)
  assert(file:close())
end

local function read_bytes(path)
  local file = assert(io.open(path, "rb"))
  local contents = file:read("*a")
  assert(file:close())
  return contents
end

local function new_case()
  vim.system = real_system
  pcall(vim.cmd, "silent! %bwipeout!")
  notifications = {}
  case_index = case_index + 1
  local dir = ("%s/case-%02d"):format(tmp, case_index)
  vim.fn.mkdir(dir, "p")
  config.setup({
    scan_dirs = { dir },
    capture_file = dir .. "/capture.md",
    templates = { default = { desc = "Task", template = "# [ ][] Captured" } },
  })
  return dir
end

local function check(name, fn)
  local ok, err = xpcall(fn, debug.traceback)
  if ok then
    pass = pass + 1
  else
    table.insert(failures, { name = name, error = tostring(err) })
  end
end

local function replace_task_lines(buf, mapping)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for i, line in ipairs(lines) do
    for old, new in pairs(mapping) do
      if line:find(old, 1, true) then lines[i] = new end
    end
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
end

local function open_single(task)
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  expect(lines[2] == task, "unexpected rendered task: " .. vim.inspect(lines))
  return buf, lines
end

local function feed(keys)
  local encoded = vim.api.nvim_replace_termcodes(keys, true, false, true)
  vim.api.nvim_feedkeys(encoded, "x", false)
end

check("missing BEGIN never deletes or captures and stays modified", function()
  local dir = new_case()
  local src = dir .. "/source.md"
  local task = "# [ ][2026-01-01] Keep source"
  write(src, { task })
  local buf, lines = open_single(task)
  table.remove(lines, 1)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ok = bulk.writeback(buf)
  expect(ok == false, "malformed writeback must return false")
  expect(vim.bo[buf].modified, "malformed writeback cleared modified")
  expect(read(src)[1] == task, "source task was deleted")
  expect(vim.fn.filereadable(dir .. "/capture.md") == 0, "orphan task was captured")
end)

check("missing END, unknown id and duplicate id are all fatal", function()
  local dir = new_case()
  local a = dir .. "/a.md"
  local b = dir .. "/b.md"
  local task_a = "# [ ][2026-01-01] Alpha"
  local task_b = "# [ ][2026-01-02] Beta"
  write(a, { task_a })
  write(b, { task_b })

  local buf, lines = open_single(task_a)
  table.remove(lines, 3)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  expect(bulk.writeback(buf) == false and vim.bo[buf].modified, "missing END was accepted")
  expect(read(a)[1] == task_a, "missing END changed source")
  pcall(vim.cmd, "silent! %bwipeout!")

  bulk.open(" ")
  buf = vim.api.nvim_get_current_buf()
  lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  lines[1] = lines[1]:gsub("id=%d+", "id=999", 1)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  expect(bulk.writeback(buf) == false and vim.bo[buf].modified, "unknown id was accepted")
  expect(read(a)[1] == task_a, "unknown id changed source")
  pcall(vim.cmd, "silent! %bwipeout!")

  bulk.open(" ")
  buf = vim.api.nvim_get_current_buf()
  lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for i, line in ipairs(lines) do
    if i > 1 and line:find("md-agenda:begin", 1, true) then
      lines[i] = line:gsub("id=%d+", "id=1", 1)
      break
    end
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  expect(bulk.writeback(buf) == false and vim.bo[buf].modified, "duplicate id was accepted")
  expect(read(a)[1] == task_a and read(b)[1] == task_b, "duplicate id changed sources")
end)

check("deleting a complete marked block remains legal", function()
  local dir = new_case()
  local src = dir .. "/source.md"
  write(src, { "# [ ][2026-01-01] Delete me", "body", "", "# Divider" })
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, {})
  local ok = bulk.writeback(buf)
  expect(ok == true, "complete block deletion failed: " .. vim.inspect(notifications))
  local lines = read(src)
  expect(not contains(lines, "Delete me") and not contains(lines, "body"), "source block was not deleted")
  expect(contains(lines, "# Divider"), "unrelated heading was deleted")
end)

check("readonly failure keeps bulk and retry appends exactly once", function()
  local dir = new_case()
  local cap = dir .. "/capture.md"
  write(cap, { "Existing" })
  expect(uv.fs_chmod(cap, 292), "could not make capture readonly")
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  local task = "# [ ][2026-01-01] Append once"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { task })
  expect(bulk.writeback(buf) == false, "readonly capture unexpectedly succeeded")
  expect(vim.bo[buf].modified, "failed append cleared modified")
  expect(not contains(read(cap), "Append once"), "failed write changed capture")
  expect(uv.fs_chmod(cap, 420), "could not restore capture permissions")
  expect(bulk.writeback(buf) == true, "retry with the same bulk failed")
  local count = 0
  for _, line in ipairs(read(cap)) do
    if line == task then count = count + 1 end
  end
  expect(count == 1, "retry appended task " .. count .. " times")
end)

check("partial append never replays and discard-reopen stays idempotent", function()
  local dir = new_case()
  local cap = dir .. "/capture.md"
  local src = dir .. "/z.md"
  local orphan = "# [ ][2026-01-01] Append once after partial failure"
  write(cap, { "Capture seed" })
  write(src, { "# [ ][2026-01-02] Zulu" })
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for i, line in ipairs(lines) do
    if line:find("Zulu", 1, true) then lines[i] = "# [ ][2026-01-02] Zulu edited" end
  end
  table.insert(lines, orphan)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local unsaved = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local function orphan_count()
    local count = 0
    for _, line in ipairs(read(cap)) do
      if line == orphan then count = count + 1 end
    end
    return count
  end

  expect(uv.fs_chmod(src, 292), "could not make later source readonly")
  local first = bulk.writeback(buf)
  local first_count = orphan_count()
  expect(uv.fs_chmod(src, 420), "could not restore later source permissions")
  expect(first == false and first_count == 1,
    ("unexpected initial partial result: first=%s count=%d"):format(tostring(first), first_count))
  expect(vim.bo[buf].modified, "partial append failure cleared modified")

  local second = bulk.writeback(buf)
  local second_count = orphan_count()
  expect(second == false and second_count == 1,
    ("partial append replayed: second=%s count=%d"):format(tostring(second), second_count))
  expect(vim.bo[buf].modified, "blocked replay cleared modified")
  expect(vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), unsaved),
    "blocked replay changed the original bulk")
  local replay_error = false
  for _, notice in ipairs(notifications) do
    expect(not (notice.level == vim.log.levels.INFO and notice.message:find("写回完成", 1, true)),
      "partial bulk falsely announced success")
    if notice.level == vim.log.levels.ERROR and notice.message:find("禁止重试", 1, true)
      and notice.message:find(cap, 1, true) and notice.message:find("人工核对", 1, true) then
      replay_error = true
    end
  end
  expect(replay_error, "blocked replay did not explain the manual discard requirement")
  expect(read(src)[1] == "# [ ][2026-01-02] Zulu", "blocked replay changed the failed source")

  local original_confirm = vim.fn.confirm
  vim.fn.confirm = function() return 2 end
  bulk.open(" ")
  vim.fn.confirm = original_confirm
  local reopened = vim.api.nvim_get_current_buf()
  expect(reopened ~= buf, "explicit discard did not open a fresh bulk")
  expect(bulk.writeback(reopened) == true, "fresh bulk no-op write failed: " .. vim.inspect(notifications))
  expect(orphan_count() == 1, "explicit discard-reopen duplicated the append")
  expect(read(src)[1] == "# [ ][2026-01-02] Zulu", "discard-reopen silently applied the old replacement")
end)

check("one modified source blocks every file in a multi-file edit", function()
  local dir = new_case()
  local a = dir .. "/a.md"
  local b = dir .. "/b.md"
  write(a, { "# [ ][2026-01-01] Alpha" })
  write(b, { "# [ ][2026-01-02] Beta" })
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  replace_task_lines(buf, { Alpha = "# [ ][2026-01-01] Alpha edited", Beta = "# [ ][2026-01-02] Beta edited" })
  local external_buf = vim.fn.bufadd(b)
  vim.fn.bufload(external_buf)
  vim.api.nvim_buf_set_lines(external_buf, -1, -1, false, { "unsaved external edit" })
  expect(bulk.writeback(buf) == false, "modified loaded source was not rejected")
  expect(vim.bo[buf].modified, "conflict cleared bulk modified")
  expect(read(a)[1] == "# [ ][2026-01-01] Alpha", "other file was written before conflict")
  expect(read(b)[1] == "# [ ][2026-01-02] Beta", "conflicting file was written")
end)

check("same-timestamp external source content still conflicts", function()
  local dir = new_case()
  local src = dir .. "/source.md"
  local original = "# [ ][2026-01-01] Original"
  local external = "# [ ][2026-01-01] External"
  write(src, { original, "body" })
  local stamp = os.time() - 100
  expect(uv.fs_utime(src, stamp, stamp), "could not normalize fixture mtime")
  local buf = open_single(original)
  replace_task_lines(buf, { Original = "# [ ][2026-01-01] Bulk edit" })
  write(src, { external, "body changed externally" })
  expect(uv.fs_utime(src, stamp, stamp), "could not restore fixture mtime")
  expect(bulk.writeback(buf) == false, "same-mtime external content was overwritten")
  local lines = read(src)
  expect(lines[1] == external and lines[2] == "body changed externally", "external content was not preserved")

  pcall(vim.cmd, "silent! %bwipeout!")
  write(src, { original, "body" })
  expect(uv.fs_utime(src, stamp, stamp), "could not normalize loaded fixture mtime")
  local source_buf = vim.fn.bufadd(src)
  vim.fn.bufload(source_buf)
  buf = open_single(original)
  replace_task_lines(buf, { Original = "# [ ][2026-01-01] Loaded bulk edit" })
  write(src, { external, "body changed externally" })
  expect(uv.fs_utime(src, stamp, stamp), "could not restore loaded fixture mtime")
  expect(bulk.writeback(buf) == false, "loaded buffer hid same-mtime external content")
  lines = read(src)
  expect(lines[1] == external and lines[2] == "body changed externally", "loaded source external content was lost")
end)

check("partial filesystem failure lists written files and preserves the bulk", function()
  local dir = new_case()
  local a = dir .. "/a.md"
  local z = dir .. "/z.md"
  write(a, { "# [ ][2026-01-01] Alpha" })
  write(z, { "# [ ][2026-01-02] Zulu" })
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  replace_task_lines(buf, { Alpha = "# [ ][2026-01-01] Alpha written", Zulu = "# [ ][2026-01-02] Zulu edited" })
  local unsaved = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  expect(uv.fs_chmod(z, 292), "could not make second source readonly")
  expect(bulk.writeback(buf) == false, "partial filesystem failure returned success")
  expect(uv.fs_chmod(z, 420), "could not restore second source permissions")
  expect(read(a)[1] == "# [ ][2026-01-01] Alpha written", "first filesystem write was not durable")
  expect(read(z)[1] == "# [ ][2026-01-02] Zulu", "failed second filesystem write changed content")
  local listed = false
  for _, notice in ipairs(notifications) do
    if notice.level == vim.log.levels.ERROR and notice.message:find("已写入文件", 1, true)
      and notice.message:find(a, 1, true) then listed = true end
  end
  expect(listed, "partial failure did not list successfully written files: " .. vim.inspect(notifications))
  expect(vim.bo[buf].modified and vim.deep_equal(vim.api.nvim_buf_get_lines(buf, 0, -1, false), unsaved),
    "partial failure discarded the original bulk")
  expect(bulk.writeback(buf) == false, "retry blindly reapplied the partially completed bulk")
  expect(read(z)[1] == "# [ ][2026-01-02] Zulu", "retry wrote past the earlier conflict")
end)

check("move writes source deletion and target append", function()
  local dir = new_case()
  local src = dir .. "/source.md"
  local target = dir .. "/target.md"
  local task = "# [ ][2026-01-01] Move me"
  write(src, { task })
  write(target, { "Target heading" })
  local buf, lines = open_single(task)
  lines[1] = ("<!-- md-agenda:begin id=1 src=%s -->"):format(target)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ok = bulk.writeback(buf)
  expect(ok == true, "move failed: " .. vim.inspect(notifications))
  expect(not contains(read(src), "Move me"), "move left source task behind")
  local moved = 0
  for _, line in ipairs(read(target)) do
    if line == task then moved = moved + 1 end
  end
  expect(moved == 1, "move did not append exactly once")
end)

check("an unmodified loaded source is written through its buffer", function()
  local dir = new_case()
  local src = dir .. "/source.md"
  local original = "# [ ][2026-01-01] Buffer source"
  write(src, { original })
  local source_buf = vim.fn.bufadd(src)
  vim.fn.bufload(source_buf)
  local buf = open_single(original)
  replace_task_lines(buf, { ["Buffer source"] = "# [ ][2026-01-01] Buffer edited" })
  expect(bulk.writeback(buf) == true, "loaded unmodified source write failed: " .. vim.inspect(notifications))
  expect(read(src)[1] == "# [ ][2026-01-01] Buffer edited", "loaded source disk content was not updated")
  expect(vim.api.nvim_buf_get_lines(source_buf, 0, 1, false)[1] == "# [ ][2026-01-01] Buffer edited",
    "loaded source buffer was not updated")
  expect(not vim.bo[source_buf].modified, "successful loaded source write left modified set")
end)

check("empty loaded capture treats the two empty representations as equal", function()
  local dir = new_case()
  local cap = dir .. "/capture.md"
  write(cap, {})
  local capture_buf = vim.fn.bufadd(cap)
  vim.fn.bufload(capture_buf)
  expect(vim.deep_equal(scan.read_lines(cap), {}), "zero-byte capture disk representation is not empty")
  expect(vim.deep_equal(vim.api.nvim_buf_get_lines(capture_buf, 0, -1, false), { "" }),
    "loaded zero-byte capture buffer representation changed")
  expect(not vim.bo[capture_buf].modified, "zero-byte capture unexpectedly starts modified")
  local original_fileformat = vim.bo[capture_buf].fileformat
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  local task = "# [ ][2026-01-01] First task in empty loaded capture"
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, { task })
  expect(bulk.writeback(buf) == true, "empty loaded capture got a false conflict: " .. vim.inspect(notifications))
  expect(read(cap)[1] == task, "orphan was not appended to the empty capture")
  expect(vim.api.nvim_buf_get_lines(capture_buf, 0, 1, false)[1] == task,
    "loaded capture buffer did not receive the append")
  expect(vim.api.nvim_buf_is_loaded(capture_buf), "capture buffer was unloaded by the writeback")
  expect(vim.bo[capture_buf].fileformat == original_fileformat, "capture fileformat changed")
  expect(not vim.bo[capture_buf].modified, "successful capture append left the buffer modified")
end)

check("loaded CRLF sources compare and write with consistent line endings", function()
  local dir = new_case()
  local src = dir .. "/crlf.md"
  local original = "# [ ][2026-01-01] CRLF original"
  local edited = "# [ ][2026-01-01] CRLF edited"
  write_bytes(src, original .. "\r\nbody\r\n")
  local source_buf = vim.fn.bufadd(src)
  vim.fn.bufload(source_buf)
  expect(vim.bo[source_buf].fileformat == "dos", "fixture was not loaded as fileformat=dos")
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  replace_task_lines(buf, { ["CRLF original"] = edited })
  expect(bulk.writeback(buf) == true, "loaded CRLF source was rejected: " .. vim.inspect(notifications))
  expect(read_bytes(src) == edited .. "\r\nbody\r\n", "CRLF write changed line endings or body bytes")
  expect(vim.bo[source_buf].fileformat == "dos", "writing changed fileformat=dos")
  expect(not vim.bo[source_buf].modified, "CRLF write left the source modified")

  local binary = dir .. "/binary-lines.md"
  write_bytes(binary, "")
  expect(vim.deep_equal(scan.read_lines(binary), {}), "empty binary file must have no lines")
  write_bytes(binary, "first\r\nlast\r")
  expect(vim.deep_equal(scan.read_lines(binary), { "first", "last\r" }),
    "unterminated final line or standalone CR was not preserved")
  write_bytes(binary, "a\rb\r\nc\r\n")
  expect(vim.deep_equal(scan.read_lines(binary), { "a\rb", "c" }),
    "binary reader did not limit normalization to CRLF")
end)

check("failed save during reopen keeps the old bulk buffer", function()
  local dir = new_case()
  local src = dir .. "/source.md"
  local task = "# [ ][2026-01-01] Keep old buffer"
  write(src, { task })
  local buf, lines = open_single(task)
  table.remove(lines, 1)
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local original_confirm = vim.fn.confirm
  vim.fn.confirm = function() return 1 end
  bulk.open(" ")
  vim.fn.confirm = original_confirm
  expect(vim.api.nvim_get_current_buf() == buf, "failed save closed old bulk buffer")
  expect(vim.bo[buf].modified, "failed save during reopen cleared modified")
  expect(read(src)[1] == task, "failed save during reopen changed source")
end)

check("scan carries split stdout and flushes final unterminated record", function()
  local dir = new_case()
  local src = dir .. "/chunked.md"
  local task = "# [ ][2026-01-01] Chunked"
  write(src, { task })
  vim.system = function(args, opts, on_exit)
    local res = real_system(args):wait()
    expect(res.code == 0, "real rg failed: " .. tostring(res.stderr))
    local out = res.stdout:gsub("\n$", "")
    local split = math.max(1, math.floor(#out / 2))
    opts.stdout(nil, out:sub(1, 3))
    opts.stdout(nil, out:sub(4, split))
    opts.stdout(nil, out:sub(split + 1))
    on_exit({ code = res.code, signal = 0 })
    return {}
  end
  local result
  scan.scan({ dir }, function(file_lnums) result = file_lnums end)
  expect(result and result[src] and vim.deep_equal(result[src], { 1 }),
    "split scan result mismatch: " .. vim.inspect(result))
end)

check("scan reports stderr and non-normal exit codes", function()
  local dir = new_case()
  vim.system = function(_args, opts, on_exit)
    opts.stdout(nil, "/partial\0001:# [ ][] Partial")
    opts.stderr(nil, "rg: ")
    opts.stderr(nil, "intentional failure")
    on_exit({ code = 2, signal = 0 })
    return {}
  end
  local result
  scan.scan({ dir }, function(file_lnums) result = file_lnums end)
  expect(result and vim.tbl_isempty(result), "error exit exposed partial matches")
  local found = false
  for _, notice in ipairs(notifications) do
    if notice.level == vim.log.levels.ERROR and notice.message:find("intentional failure", 1, true)
      and notice.message:find("2", 1, true) then found = true end
  end
  expect(found, "stderr/exit code was not visibly reported: " .. vim.inspect(notifications))
end)

check("real collect handles NUL paths and ignores fenced examples", function()
  local dir = new_case()
  local src = dir .. "/project:123:notes.md"
  local real_task = "# [ ][2026-01-01] Real task"
  write(src, {
    "```markdown",
    "# [ ][2026-01-01] Fenced example",
    "```",
    real_task,
  })
  local items = agenda.collect()
  expect(#items == 1, "expected one real task, got " .. vim.inspect(items))
  expect(items[1].file == src, "NUL-delimited path was misparsed: " .. tostring(items[1] and items[1].file))
  expect(items[1].raw == real_task, "fenced example became a task")
end)

check("fences require matching length and a whitespace-only closing line", function()
  local dir = new_case()
  local outside = "# [ ][2026-01-06] Outside real task"
  local parent = "# [ ][2026-01-07] Parent real task"
  local sibling = "# [ ][2026-01-08] Sibling real task"
  write(dir .. "/filter.md", {
    "````markdown",
    "# [ ][2026-01-01] First fenced example",
    "```",
    "# [ ][2026-01-02] After short fence",
    "````info",
    "# [ ][2026-01-03] After closing fence info",
    "`````",
    outside,
  })
  write(dir .. "/subtree.md", {
    parent,
    "````markdown",
    "# Fenced heading one",
    "```",
    "# Fenced heading two",
    "````info",
    "# Fenced heading three",
    "``````",
    sibling,
  })
  local items = agenda.collect()
  local by_raw = {}
  for _, item in ipairs(items) do by_raw[item.raw] = item end
  expect(#items == 3, "short/info fences exposed examples: " .. vim.inspect(items))
  expect(by_raw[outside] and by_raw[outside].lnum == 8, "long fence did not expose the outside task")
  expect(by_raw[sibling], "long closing fence swallowed the sibling task")
  expect(by_raw[parent], "parent task was not collected")
  local body = by_raw[parent] and by_raw[parent].body or ""
  expect(body:find("# Fenced heading two", 1, true) and body:find("# Fenced heading three", 1, true),
    "subtree ended at a short or informative closing fence: " .. vim.inspect(body))
end)

check("four-space indented fences remain ordinary indented code", function()
  local dir = new_case()
  local first = "# [ ][2026-01-01] Task before indented fence"
  local second = "# [ ][2026-01-02] Task after indented fence"
  write(dir .. "/indented.md", { "    ```markdown", first, "    ```", second })
  local items = agenda.collect()
  expect(#items == 2, "four-space indentation hid real tasks: " .. vim.inspect(items))
  local raws = { items[1].raw, items[2].raw }
  table.sort(raws)
  local expected = { first, second }
  table.sort(expected)
  expect(vim.deep_equal(raws, expected), "four-space fence changed task collection")
end)

check("mixed fence characters cannot close a backtick fence", function()
  local dir = new_case()
  local outside = "# [ ][2026-01-02] Outside mixed fence"
  write(dir .. "/mixed.md", {
    "````markdown",
    "`````~~~~",
    "# [ ][2026-01-01] Mixed fence example",
    "````",
    outside,
  })
  local items = agenda.collect()
  expect(#items == 1 and items[1].raw == outside and items[1].lnum == 5,
    "mixed fence characters exposed an example or swallowed the outside task: " .. vim.inspect(items))
end)

check("date parser validates real calendar and clock boundaries", function()
  local valid = { "2024-02-29", "2026-04-30", "2026-12-31T23:59:59" }
  local invalid = {
    "2023-02-29", "2026-02-30", "2026-00-01", "2026-13-01",
    "2026-01-00", "2026-04-31", "2026-01-01T24:00:00",
    "2026-01-01T23:60:00", "2026-01-01T23:59:60",
  }
  for _, value in ipairs(valid) do
    expect(date.parse_point(value) == value, "valid date rejected: " .. value)
  end
  for _, value in ipairs(invalid) do
    expect(date.parse_point(value) == nil, "invalid date accepted: " .. value)
  end
end)

check("calendar public input accepts a complete datetime", function()
  new_case()
  local original_input = ui.input_text
  ui.input_text = function(_prompt, cb) cb("2026-02-28T12:34:56") end
  local result
  calendar.pick({}, function(value) result = value end)
  feed("i")
  feed("<CR>")
  ui.input_text = original_input
  expect(result == "2026-02-28T12:34:00", "datetime input produced " .. tostring(result))
end)

check("text date fallback rejects real invalid dates and accepts datetime", function()
  new_case()
  local original_pick = calendar.pick
  local original_input = vim.ui.input
  local input_callback
  calendar.pick = function() error("intentional calendar fallback") end
  vim.ui.input = function(_opts, cb) input_callback = cb end
  local received = {}
  ui.input_date("Fallback date", function(value) table.insert(received, value) end)
  expect(input_callback, "calendar failure did not reach text input fallback")
  input_callback("2026-02-30")
  input_callback("2026-02-28T12:34:56")
  calendar.pick = original_pick
  vim.ui.input = original_input
  expect(vim.deep_equal(received, { "2026-02-28T12:34:56" }),
    "text fallback validation mismatch: " .. vim.inspect(received))
  local warned_invalid = false
  for _, notice in ipairs(notifications) do
    if notice.level == vim.log.levels.WARN and notice.message:find("2026-02-30", 1, true) then
      warned_invalid = true
    end
  end
  expect(warned_invalid, "invalid text date did not warn: " .. vim.inspect(notifications))
end)

check("calendar counts shift both directions across years", function()
  new_case()
  local result
  calendar.pick({ default = "2026-12-15" }, function(value) result = value end)
  feed("24>")
  feed("<CR>")
  expect(result == "2028-12-01", "forward count mismatch: " .. tostring(result))
  result = nil
  calendar.pick({ default = "2027-01-15" }, function(value) result = value end)
  feed("25<")
  feed("<CR>")
  expect(result == "2024-12-01", "backward count mismatch: " .. tostring(result))
end)

check("calendar keeps cursor day when entering time mode", function()
  new_case()
  local result
  calendar.pick({ default = "2026-01-15" }, function(value) result = value end)
  feed("l")
  feed("t")
  feed("<CR>")
  expect(result and result:match("^2026%-01%-16T"),
    "cursor day was lost entering time mode: " .. tostring(result))
  result = nil
  calendar.pick({ default = "2026-01-15" }, function(value) result = value end)
  feed("l")
  feed("l")
  feed("t")
  feed("k")
  feed("<CR>")
  expect(result and result:match("^2026%-01%-17T"),
    "cursor day was lost after time navigation: " .. tostring(result))
  result = nil
  calendar.pick({ default = "2026-01-15" }, function(value) result = value end)
  feed("l")
  feed("t")
  feed("d")
  feed("<CR>")
  expect(result and result:match("^2026%-01%-16T"),
    "cursor day was lost after leaving time mode: " .. tostring(result))
end)

check("async capture edits its origin rather than the later buffer", function()
  local dir = new_case()
  local a = dir .. "/a.md"
  local b = dir .. "/b.md"
  write(a, { "Origin" })
  write(b, { "Later" })
  local original_pick = ui.pick_template
  local pending
  ui.pick_template = function(_templates, cb) pending = cb end
  vim.cmd.edit(vim.fn.fnameescape(a))
  local origin_buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  capture.task()
  expect(pending, "template picker did not capture a callback")
  vim.cmd.edit(vim.fn.fnameescape(b))
  local later_buf = vim.api.nvim_get_current_buf()
  pending("default", { template = "# [ ][] Captured origin" })
  ui.pick_template = original_pick
  expect(vim.api.nvim_buf_get_lines(origin_buf, 0, 1, false)[1] == "# [ ][] Captured origin",
    "origin buffer did not receive capture")
  expect(vim.deep_equal(vim.api.nvim_buf_get_lines(later_buf, 0, -1, false), { "Later" }),
    "later buffer received capture")
end)

check("relative scan and capture paths cannot bypass absolute loaded buffers", function()
  local dir = new_case()
  local src = dir .. "/source.md"
  local original = "# [ ][2026-01-01] Relative source"
  write(src, { original })
  local relative_dir = vim.fn.fnamemodify(dir, ":t")
  local relative_capture = relative_dir .. "/capture.md"
  config.setup({ scan_dirs = { relative_dir }, capture_file = relative_capture })
  local previous_cwd = vim.fn.getcwd()
  vim.cmd.cd(vim.fn.fnameescape(tmp))
  local resolved_capture = capture.resolve_target_file()
  local source_buf = vim.fn.bufadd(src)
  vim.fn.bufload(source_buf)
  vim.api.nvim_buf_set_lines(source_buf, -1, -1, false, { "unsaved absolute source edit" })
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  replace_task_lines(buf, { ["Relative source"] = "# [ ][2026-01-01] Bulk replacement" })
  local ok = bulk.writeback(buf)
  vim.cmd.cd(vim.fn.fnameescape(previous_cwd))
  expect(ok == false, "relative scan bypassed modified loaded source: " .. vim.inspect(notifications))
  expect(vim.bo[buf].modified, "relative source conflict cleared bulk modified")
  expect(read(src)[1] == original, "relative source conflict wrote the disk file")
  expect(vim.bo[source_buf].modified, "relative source conflict discarded loaded modified state")
  expect(resolved_capture == dir .. "/capture.md", "relative capture path was not absolute: " .. tostring(resolved_capture))
end)

check("async capture cancels when origin identity is invalid", function()
  local dir = new_case()
  local a = dir .. "/a.md"
  local b = dir .. "/b.md"
  write(a, { "Origin" })
  write(b, { "Later" })
  vim.cmd.edit(vim.fn.fnameescape(b))
  local later_buf = vim.api.nvim_get_current_buf()
  local original_pick = ui.pick_template
  local pending
  ui.pick_template = function(_templates, cb) pending = cb end
  vim.cmd.tabnew(vim.fn.fnameescape(a))
  local origin_buf = vim.api.nvim_get_current_buf()
  capture.task()
  vim.cmd.tabclose()
  vim.api.nvim_buf_delete(origin_buf, { force = true })
  pending("default", { template = "# [ ][] Must cancel" })
  ui.pick_template = original_pick
  expect(vim.deep_equal(vim.api.nvim_buf_get_lines(later_buf, 0, -1, false), { "Later" }),
    "invalid origin inserted into later buffer")
  local found = false
  for _, notice in ipairs(notifications) do
    if notice.message:find("取消", 1, true) then found = true end
  end
  expect(found, "invalid origin did not notify cancellation")
end)

check("set_state preserves every extra bracket in order", function()
  new_case()
  local buf = vim.api.nvim_get_current_buf()
  local original_ts = date.now_ts
  date.now_ts = function() return "2030-01-02T03:04:05" end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, {
    "# [ ][2026-01-01][2026-01-02T03:04:05][tag][] Task",
  })
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  edit.set_state("x", true)
  expect(vim.api.nvim_get_current_line() == "# [x][2026-01-01][2030-01-02T03:04:05][tag][] Task",
    "extra brackets were not preserved: " .. vim.api.nvim_get_current_line())
  edit.set_state(" ", false)
  expect(vim.api.nvim_get_current_line() == "# [ ][2026-01-01][tag][] Task",
    "ts-end removal changed another bracket: " .. vim.api.nvim_get_current_line())
  date.now_ts = original_ts
end)

check("config list options replace defaults while maps still merge", function()
  local dir = new_case()
  config.setup({ scan_dirs = {} })
  expect(#config.get().scan_dirs == 0,
    "empty scan_dirs did not replace defaults: " .. vim.inspect(config.get().scan_dirs))
  config.setup({ scan_dirs = { dir }, default_states = { "x" } })
  local cfg = config.get()
  expect(vim.deep_equal(cfg.scan_dirs, { dir }), "scan_dirs did not replace defaults exactly")
  expect(vim.deep_equal(cfg.default_states, { "x" }), "default_states did not replace defaults exactly")
  config.setup({ calendar = { min_step = 10 } })
  cfg = config.get()
  expect(cfg.calendar.week_start == 1 and cfg.calendar.min_step == 10,
    "calendar map options stopped merging: " .. vim.inspect(cfg.calendar))
  config.setup({
    scan_dirs = { dir },
    capture_file = dir .. "/capture.md",
    templates = { default = { desc = "Task", template = "# [ ][] Captured" } },
  })
end)

check("empty map config options merge instead of replacing defaults", function()
  new_case()
  config.setup({ calendar = {}, keymaps = {}, templates = {} })
  local cfg = config.get()
  expect(cfg.calendar.week_start == 1 and cfg.calendar.min_step == 5,
    "empty calendar map replaced defaults: " .. vim.inspect(cfg.calendar))
  expect(cfg.keymaps.task == "<leader>mt",
    "empty keymaps map replaced defaults: " .. vim.inspect(cfg.keymaps))
  expect(cfg.templates.default and cfg.templates.default.template == "# [ ][%^{from}] %?",
    "empty templates map replaced defaults: " .. vim.inspect(cfg.templates))
  config.setup({ templates = { default = {} } })
  cfg = config.get()
  expect(cfg.templates.default and cfg.templates.default.template ~= nil,
    "empty nested template map wiped defaults: " .. vim.inspect(cfg.templates))
  config.setup({ scan_dirs = {}, default_states = {} })
  expect(#config.get().scan_dirs == 0 and #config.get().default_states == 0,
    "empty list options did not replace defaults")
end)

check("config rejects malformed option types and invalid calendar step", function()
  new_case()
  config.setup({ scan_dirs = "~/notes" })
  local cfg = config.get()
  expect(type(cfg.scan_dirs) == "table" and #cfg.scan_dirs > 0,
    "malformed scan_dirs was not rejected: " .. vim.inspect(cfg.scan_dirs))
  local saw_scan_warning = false
  for _, notice in ipairs(notifications) do
    if notice.level == vim.log.levels.WARN and notice.message:find("scan_dirs", 1, true) then
      saw_scan_warning = true
    end
  end
  expect(saw_scan_warning, "malformed scan_dirs did not warn: " .. vim.inspect(notifications))
  notifications = {}
  config.setup({ calendar = { min_step = 0 } })
  cfg = config.get()
  expect(cfg.calendar.min_step == 5,
    "invalid min_step was not rejected: " .. vim.inspect(cfg.calendar))
  local saw_step_warning = false
  for _, notice in ipairs(notifications) do
    if notice.level == vim.log.levels.WARN and notice.message:find("min_step", 1, true) then
      saw_step_warning = true
    end
  end
  expect(saw_step_warning, "invalid min_step did not warn: " .. vim.inspect(notifications))
end)

check("backtick fence info strings containing backticks are not fences", function()
  local dir = new_case()
  local task = "# [ ][2026-01-01] Task after inline backticks"
  write(dir .. "/inline.md", { "# Notes", "", "``` inline code block ```", task })
  local items = agenda.collect()
  expect(#items == 1 and items[1].raw == task,
    "inline backtick info string hid task: " .. vim.inspect(items))
end)

check("aliased capture, move targets and edits share one canonical plan", function()
  local dir = new_case()
  local real = dir .. "/real"
  local link = dir .. "/link"
  vim.fn.mkdir(real .. "/journal", "p")
  local a = real .. "/a.md"
  local b = real .. "/b.md"
  local journal = real .. "/journal/2026-01-01.md"
  local task_a = "# [ ][2026-01-01] Alpha"
  local task_b = "# [ ][2026-01-02] Beta"
  local task_j = "# [ ][2026-01-03] Journal"
  write(a, { task_a })
  write(b, { task_b })
  write(journal, { task_j })
  expect(uv.fs_symlink(real, link), "could not create symlink")
  config.setup({ scan_dirs = { real }, capture_file = link .. "/journal/2026-01-01.md",
    templates = { default = { desc = "Task", template = "# [ ][] Captured" } } })
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for i, line in ipairs(lines) do
    if line:find("Alpha", 1, true) then
      lines[i] = "# [ ][2026-01-01] Alpha edited"
      lines[i - 1] = ("<!-- md-agenda:begin id=%s src=%s -->"):format(lines[i - 1]:match("id=(%d+)"), link .. "/b.md")
    elseif line:find("Beta", 1, true) then
      lines[i] = "# [ ][2026-01-02] Beta edited"
    elseif line:find("Journal", 1, true) then
      lines[i] = "# [ ][2026-01-03] Journal edited"
    end
  end
  table.insert(lines, "# [ ][2026-01-04] Orphan")
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  local ok = bulk.writeback(buf)
  expect(ok == true, "aliased writeback failed: " .. vim.inspect(notifications))
  expect(not contains(read(a), "Alpha"), "moved Alpha stayed in source: " .. vim.inspect(read(a)))
  local blines = read(b)
  expect(contains(blines, "# [ ][2026-01-02] Beta edited"),
    "Beta edit was lost to an alias plan: " .. vim.inspect(blines))
  expect(contains(blines, "# [ ][2026-01-01] Alpha edited"),
    "moved Alpha was lost: " .. vim.inspect(blines))
  local jlines = read(journal)
  expect(contains(jlines, "# [ ][2026-01-03] Journal edited"),
    "Journal edit was lost to an alias plan: " .. vim.inspect(jlines))
  expect(contains(jlines, "# [ ][2026-01-04] Orphan"),
    "orphan append was lost to an alias plan: " .. vim.inspect(jlines))
end)

check("symlinked paths cannot bypass loaded-buffer conflict checks", function()
  local dir = new_case()
  local real = dir .. "/real"
  local link = dir .. "/link"
  vim.fn.mkdir(real, "p")
  local src = real .. "/source.md"
  local target = real .. "/target.md"
  local task_src = "# [ ][2026-01-01] Source task"
  local task_tgt = "# [ ][2026-01-02] Target task"
  write(src, { task_src })
  write(target, { task_tgt })
  expect(uv.fs_symlink(real, link), "could not create symlink")
  config.setup({ scan_dirs = { link }, capture_file = link .. "/capture.md",
    templates = { default = { desc = "Task", template = "# [ ][] Captured" } } })
  local source_buf = vim.fn.bufadd(src)
  vim.fn.bufload(source_buf)
  vim.api.nvim_buf_set_lines(source_buf, -1, -1, false, { "unsaved source edit" })
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  replace_task_lines(buf, { ["Source task"] = "# [ ][2026-01-01] Source edited" })
  expect(bulk.writeback(buf) == false,
    "symlinked scan bypassed modified loaded source: " .. vim.inspect(notifications))
  expect(read(src)[1] == task_src, "modified loaded source was overwritten on disk")
  vim.bo[buf].modified = false
  vim.api.nvim_buf_set_lines(source_buf, 0, -1, false, { task_src })
  vim.bo[source_buf].modified = false
  local target_buf = vim.fn.bufadd(target)
  vim.fn.bufload(target_buf)
  vim.api.nvim_buf_set_lines(target_buf, -1, -1, false, { "unsaved target edit" })
  bulk.open(" ")
  buf = vim.api.nvim_get_current_buf()
  lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for i, line in ipairs(lines) do
    if line:find("Source task", 1, true) then
      lines[i - 1] = ("<!-- md-agenda:begin id=%s src=%s -->"):format(lines[i - 1]:match("id=(%d+)"), link .. "/target.md")
    end
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  expect(bulk.writeback(buf) == false,
    "aliased move target bypassed modified loaded buffer: " .. vim.inspect(notifications))
  expect(read(target)[1] == task_tgt, "modified loaded target was overwritten on disk")
end)

check("loaded and unloaded UTF-8 BOM files preserve a single BOM", function()
  local dir = new_case()
  local bom = "\239\187\191"
  local loaded = dir .. "/loaded-bom.md"
  local unloaded = dir .. "/unloaded-bom.md"
  write_bytes(loaded, bom .. "# [ ][2026-01-01] Loaded BOM task\n")
  write_bytes(unloaded, bom .. "# [ ][2026-01-02] Unloaded BOM task\n")
  local loaded_buf = vim.fn.bufadd(loaded)
  vim.fn.bufload(loaded_buf)
  expect(vim.bo[loaded_buf].bomb == true, "BOM fixture was not loaded with bomb")
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  replace_task_lines(buf, {
    ["Loaded BOM task"] = "# [ ][2026-01-01] Loaded BOM edited",
    ["Unloaded BOM task"] = "# [ ][2026-01-02] Unloaded BOM edited",
  })
  expect(bulk.writeback(buf) == true, "BOM writeback failed: " .. vim.inspect(notifications))
  expect(read_bytes(loaded) == bom .. "# [ ][2026-01-01] Loaded BOM edited\n",
    "loaded BOM bytes mismatch: " .. vim.inspect(read_bytes(loaded)))
  expect(read_bytes(unloaded) == bom .. "# [ ][2026-01-02] Unloaded BOM edited\n",
    "unloaded BOM bytes mismatch: " .. vim.inspect(read_bytes(unloaded)))
end)

check("unloaded CRLF sources preserve CRLF line endings", function()
  local dir = new_case()
  local src = dir .. "/unloaded-crlf.md"
  local original = "# [ ][2026-01-01] CRLF unloaded"
  local edited = "# [ ][2026-01-01] CRLF unloaded edited"
  write_bytes(src, original .. "\r\nbody\r\n")
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  replace_task_lines(buf, { ["CRLF unloaded"] = edited })
  expect(bulk.writeback(buf) == true, "unloaded CRLF write failed: " .. vim.inspect(notifications))
  expect(read_bytes(src) == edited .. "\r\nbody\r\n",
    "unloaded CRLF write changed EOL: " .. vim.inspect(read_bytes(src)))
end)

check("literal metacharacter paths are never expanded during scan or writeback", function()
  local dir = new_case()
  local names = { "money$100.md", "note[1].md", "a?b.md", "back\\slash.md" }
  local siblings = { ["money$100.md"] = "money.md", ["note[1].md"] = "note1.md", ["a?b.md"] = "a1b.md" }
  for _, name in ipairs(names) do
    write(dir .. "/" .. name, { "# [ ][2026-01-01] " .. name .. " task", "body" })
    expect(scan.canonical_path(dir .. "/" .. name) == dir .. "/" .. name,
      "literal path was expanded: " .. name .. " -> " .. scan.canonical_path(dir .. "/" .. name))
    if siblings[name] then
      write(dir .. "/" .. siblings[name], { "# sibling " .. siblings[name] })
    end
  end
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local edited = {}
  for i, line in ipairs(lines) do
    for _, name in ipairs(names) do
      if line:find(name .. " task", 1, true) then
        lines[i] = "# [ ][2026-01-01] " .. name .. " edited"
        edited[name] = true
      end
    end
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  expect(vim.tbl_count(edited) == #names, "not all literal tasks rendered: " .. vim.inspect(edited))
  expect(bulk.writeback(buf) == true,
    "literal metacharacter writeback failed: " .. vim.inspect(notifications))
  for _, name in ipairs(names) do
    local content = read(dir .. "/" .. name)
    expect(contains(content, name .. " edited"),
      "literal source was not edited in place: " .. name .. " " .. vim.inspect(content))
    if siblings[name] then
      local sibling = read(dir .. "/" .. siblings[name])
      expect(#sibling == 1 and sibling[1] == "# sibling " .. siblings[name],
        "writeback moved content into expanded sibling: " .. vim.inspect(sibling))
    end
  end
end)

check("hardlink aliases are rejected before any writeback", function()
  local dir = new_case()
  local a = dir .. "/hard-a.md"
  local b = dir .. "/hard-b.md"
  local task_a = "# [ ][2026-01-01] Hard alpha"
  write(a, { task_a })
  expect(uv.fs_link(a, b), "could not create hardlink")
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  for i, line in ipairs(lines) do
    if line:find("Hard alpha", 1, true) then
      lines[i] = "# [ ][2026-01-01] Hard edited"
    end
  end
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  expect(bulk.writeback(buf) == false, "hardlink alias writeback unexpectedly succeeded")
  expect(read(a)[1] == task_a, "hardlink writeback modified source despite abort")
  local saw_error = false
  for _, notice in ipairs(notifications) do
    if notice.level == vim.log.levels.ERROR and notice.message:find("硬链接", 1, true) then saw_error = true end
  end
  expect(saw_error, "hardlink abort did not explain alias: " .. vim.inspect(notifications))
end)

check("partial template overrides merge while entries without templates are rejected", function()
  new_case()
  notifications = {}
  config.setup({ templates = { default = { desc = "Custom" } } })
  local cfg = config.get()
  expect(cfg.templates.default.desc == "Custom" and cfg.templates.default.template == "# [ ][%^{from}] %?",
    "partial template override was dropped: " .. vim.inspect(cfg.templates))
  expect(#notifications == 0, "partial template override warned: " .. vim.inspect(notifications))
  notifications = {}
  config.setup({ templates = { custom = { desc = "Missing template" } } })
  cfg = config.get()
  expect(cfg.templates.custom == nil, "template without template field was accepted: " .. vim.inspect(cfg.templates))
  local saw_warning = false
  for _, notice in ipairs(notifications) do
    if notice.level == vim.log.levels.WARN and notice.message:find("template", 1, true) then saw_warning = true end
  end
  expect(saw_warning, "template missing template field did not warn: " .. vim.inspect(notifications))
end)

check("list-valued template entries are rejected without wiping defaults", function()
  new_case()
  notifications = {}
  config.setup({ templates = { default = { "# [ ] %?" } } })
  local cfg = config.get()
  expect(cfg.templates.default and cfg.templates.default.template == "# [ ][%^{from}] %?",
    "list template entry wiped default: " .. vim.inspect(cfg.templates))
  local warned = false
  for _, notice in ipairs(notifications) do
    if notice.level == vim.log.levels.WARN and notice.message:find("templates", 1, true) then warned = true end
  end
  expect(warned, "list template entry did not warn: " .. vim.inspect(notifications))
end)

check("calendar min_step above 60 is rejected", function()
  new_case()
  notifications = {}
  config.setup({ calendar = { min_step = 61 } })
  local cfg = config.get()
  expect(cfg.calendar.min_step == 5,
    "min_step above 60 was accepted: " .. vim.inspect(cfg.calendar))
  local warned = false
  for _, notice in ipairs(notifications) do
    if notice.level == vim.log.levels.WARN and notice.message:find("min_step", 1, true) then warned = true end
  end
  expect(warned, "min_step above 60 did not warn: " .. vim.inspect(notifications))
  for _, step in ipairs({ 0, 61, 120, 5, 60 }) do
    for _, start in ipairs({ 0, 1, 30, 59 }) do
      local _, minute = calendar.step_time(9, start, "min", -1, step)
      expect(minute >= 0 and minute < 60,
        ("step_time emitted invalid minute for step=%d start=%d: %d"):format(step, start, minute))
    end
  end
end)

check("capture placeholders accept non-ASCII and space names", function()
  new_case()
  local original_input_text = ui.input_text
  local prompts = {}
  local out
  local ok, err = xpcall(function()
    ui.input_text = function(name, cb)
      table.insert(prompts, name)
      cb("value-" .. name)
    end
    capture.render("%^{项目} %^{project name}", function(text) out = text end)
  end, debug.traceback)
  ui.input_text = original_input_text
  if not ok then error(err, 0) end
  expect(vim.deep_equal(prompts, { "项目", "project name" }),
    "non-ASCII/space placeholders were not prompted: " .. vim.inspect(prompts))
  expect(out == "value-项目 value-project name",
    "non-ASCII/space placeholder render mismatch: " .. vim.inspect(out))
end)

check("task-line recognition requires whitespace after the marker region", function()
  new_case()
  expect(parse.is_task_line("# [ ][2026-01-01]NoSpace") == false,
    "no-whitespace task line was accepted by parse")
  expect(parse.is_task_line("# [ ][2026-01-01] Valid") == true,
    "valid task line was rejected by parse")
  expect(parse.is_task_line("# [ ][2026-01-01][tag][] Valid") == true,
    "task line with extra bracket groups was rejected by parse")
  expect(parse.is_task_line("# [ ][2026-01-01][tag][]NoSpace") == false,
    "no-whitespace line with extra brackets was accepted by parse")
end)

check("loaded hardlink aliases cannot bypass conflict checks", function()
  local dir = new_case()
  local notes = dir .. "/notes"
  vim.fn.mkdir(notes, "p")
  local a = notes .. "/hard-a.md"
  local alias = dir .. "/hard-alias.md"
  local task_a = "# [ ][2026-01-01] Loaded hardlink alpha"
  write(a, { task_a })
  expect(uv.fs_link(a, alias), "could not create hardlink alias")
  config.setup({ scan_dirs = { notes }, capture_file = dir .. "/capture.md",
    templates = { default = { desc = "Task", template = "# [ ][] Captured" } } })
  local alias_buf = vim.fn.bufadd(alias)
  vim.fn.bufload(alias_buf)
  vim.api.nvim_buf_set_lines(alias_buf, -1, -1, false, { "unsaved hardlink edit" })
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  replace_task_lines(buf, { ["Loaded hardlink alpha"] = "# [ ][2026-01-01] Loaded hardlink edited" })
  expect(bulk.writeback(buf) == false,
    "modified loaded hardlink alias was ignored: " .. vim.inspect(notifications))
  expect(read(a)[1] == task_a, "writeback modified source behind loaded hardlink alias")
  vim.bo[buf].modified = false
  vim.bo[alias_buf].modified = false
  vim.api.nvim_buf_set_lines(alias_buf, 0, -1, false, { task_a })
  vim.bo[alias_buf].modified = false
  bulk.open(" ")
  buf = vim.api.nvim_get_current_buf()
  replace_task_lines(buf, { ["Loaded hardlink alpha"] = "# [ ][2026-01-01] Loaded hardlink edited" })
  expect(bulk.writeback(buf) == true,
    "unmodified loaded hardlink writeback failed: " .. vim.inspect(notifications))
  expect(read(alias_buf and alias)[1] == "# [ ][2026-01-01] Loaded hardlink edited",
    "hardlink source was not written: " .. vim.inspect(read(alias)))
  local alias_lines = vim.api.nvim_buf_get_lines(alias_buf, 0, -1, false)
  expect(alias_lines[1] == "# [ ][2026-01-01] Loaded hardlink edited",
    "unmodified loaded hardlink buffer became stale: " .. vim.inspect(alias_lines))
end)

check("env vars in scan_dirs and capture_file expand at config boundary", function()
  local dir = new_case()
  local notes = dir .. "/env-notes"
  vim.fn.mkdir(notes, "p")
  write(notes .. "/env.md", { "# [ ][2026-01-01] Env config task" })
  local previous = vim.env.MD_AGENDA_TEST_DIR
  vim.env.MD_AGENDA_TEST_DIR = notes
  local ok, err = xpcall(function()
    config.setup({ scan_dirs = { "$MD_AGENDA_TEST_DIR" },
      capture_file = "${MD_AGENDA_TEST_DIR}/%Y-%m-%d.md",
      templates = { default = { desc = "Task", template = "# [ ][] Captured" } } })
    local items = agenda.collect()
    expect(#items == 1 and items[1].title == "Env config task",
      "env var scan_dirs did not expand: " .. vim.inspect(items))
    expect(capture.resolve_target_file() == notes .. "/" .. os.date("%Y-%m-%d") .. ".md",
      "env var capture_file did not expand: " .. capture.resolve_target_file())
    expect(scan.canonical_path(dir .. "/money$100.md") == dir .. "/money$100.md",
      "literal dollar filename was expanded again")
  end, debug.traceback)
  if previous == nil then vim.env.MD_AGENDA_TEST_DIR = nil else vim.env.MD_AGENDA_TEST_DIR = previous end
  if not ok then error(err, 0) end
end)

check("config paths expand env once and tilde without globbing", function()
  new_case()
  local home = vim.uv.os_homedir() or vim.env.HOME
  expect(scan.expand_config_path("~/notes/[ab]") == home .. "/notes/[ab]",
    "tilde path expanded glob: " .. tostring(scan.expand_config_path("~/notes/[ab]")))
  expect(scan.expand_config_path("~/notes/{x,y}/cap.md") == home .. "/notes/{x,y}/cap.md",
    "tilde path expanded braces: " .. tostring(scan.expand_config_path("~/notes/{x,y}/cap.md")))
  local pw = vim.uv.os_get_passwd()
  if pw and pw.username and pw.username ~= "" then
    local bare = "~" .. pw.username
    expect(scan.expand_config_path(bare) == home,
      "bare ~user was not expanded: " .. tostring(scan.expand_config_path(bare)))
    expect(scan.expand_config_path(bare .. "/notes") == home .. "/notes",
      "~user/ path was not expanded: " .. tostring(scan.expand_config_path(bare .. "/notes")))
  end
  local names = { "MD4_INNER", "MD4_DOLLAR", "MD4_TILDE", "MD4_MISSING" }
  local previous = {}
  for _, name in ipairs(names) do previous[name] = vim.env[name] end
  vim.env.MD4_INNER = "/inner"
  vim.env.MD4_DOLLAR = "$MD4_INNER/x"
  vim.env.MD4_TILDE = "~/tilde/x"
  vim.env.MD4_MISSING = nil
  local ok, err = xpcall(function()
    expect(scan.expand_config_path("$MD4_DOLLAR") == "$MD4_INNER/x",
      "$VAR value was expanded twice: " .. tostring(scan.expand_config_path("$MD4_DOLLAR")))
    expect(scan.expand_config_path("${MD4_DOLLAR}") == "$MD4_INNER/x",
      "dollar-brace value was expanded twice: " .. tostring(scan.expand_config_path("${MD4_DOLLAR}")))
    expect(scan.expand_config_path("$MD4_TILDE") == "~/tilde/x",
      "env value tilde was expanded: " .. tostring(scan.expand_config_path("$MD4_TILDE")))
    expect(scan.expand_config_path("${MD4_TILDE}") == "~/tilde/x",
      "dollar-brace env value tilde was expanded: " .. tostring(scan.expand_config_path("${MD4_TILDE}")))
    expect(scan.expand_config_path("$MD4_MISSING/x") == "$MD4_MISSING/x",
      "undefined $VAR was not preserved")
    expect(scan.expand_config_path("${MD4_MISSING}/x") == "${MD4_MISSING}/x",
      "undefined dollar-brace VAR was not preserved")
  end, debug.traceback)
  for _, name in ipairs(names) do
    if previous[name] == nil then vim.env[name] = nil else vim.env[name] = previous[name] end
  end
  if not ok then error(err, 0) end
end)

check("newline filenames in scan dirs are parsed without misattribution", function()
  local dir = new_case()
  local weird = dir .. "/new\nline.md"
  write_bytes(weird, "# [ ][2026-01-01] Newline name task\n")
  local items = agenda.collect()
  expect(#items == 1 and items[1].title == "Newline name task",
    "newline filename task was dropped or misattributed: " .. vim.inspect(items))
end)

check("bulk open/edit/writeback supports newline filenames", function()
  local dir = new_case()
  local weird = dir .. "/bulk\nnewline.md"
  write_bytes(weird, "# [ ][2026-01-01] Newline bulk task\n")
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local found_marker = false
  for _, line in ipairs(lines) do
    if line:find("md-agenda:begin", 1, true) and line:find("src_enc=", 1, true) then
      found_marker = true
    end
    expect(not line:find("bulk\nnewline.md", 1, true),
      "newline path was embedded in marker line: " .. line)
  end
  expect(found_marker, "newline path marker was not encoded: " .. vim.inspect(lines))
  replace_task_lines(buf, { ["Newline bulk task"] = "# [ ][2026-01-01] Newline bulk edited" })
  expect(bulk.writeback(buf) == true,
    "newline filename bulk writeback failed: " .. vim.inspect(notifications))
  expect(read_bytes(weird) == "# [ ][2026-01-01] Newline bulk edited\n",
    "newline filename writeback mismatch: " .. vim.inspect(read_bytes(weird)))
end)

check("Unicode whitespace and rg bracket forms stay parseable; rejected lines do not hide children", function()
  local dir = new_case()
  local forms = {
    "# [ ][2026-01-01]\227\128\128Fullwidth",
    "# [ ][2026-01-02]\194\160NBSP",
    "# [ ][2026-01-03]\226\128\131EM",
    "# [ ][2026-01-04]Parent [x] ",
    "# [ ][2026-01-05][a[b] Title",
    "# [ ][2026-01-06][a]b] Title",
    "# [ ][2026-01-07]\\[x\\] title",
    "# [ ][2026-01-08]NoSpace",
  }
  write(dir .. "/forms.md", forms)
  for i = 1, 7 do
    expect(parse.is_task_line(forms[i]) == true,
      "rg-matched task form was rejected by parse: " .. forms[i])
  end
  expect(parse.is_task_line(forms[8]) == false, "no-space task line was accepted")
  local items = agenda.collect()
  expect(#items == 7, "scan/parse task form mismatch: " .. vim.inspect(items))
  local hide_dir = new_case()
  write(hide_dir .. "/hide.md", {
    "# [ ][not-a-date] Invalid parent",
    "## [ ][2026-01-02] Visible child",
  })
  local hidden = agenda.collect()
  expect(#hidden == 1 and hidden[1].title == "Visible child",
    "rejected parent hid valid child: " .. vim.inspect(hidden))
end)

check("malformed task-looking orphan aborts writeback instead of dropping text", function()
  local dir = new_case()
  local cap = dir .. "/capture.md"
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, -1, -1, false, {
    "# [ ][2026-01-02]NoSpace typo task",
  })
  notifications = {}
  expect(bulk.writeback(buf) == false, "malformed orphan writeback unexpectedly succeeded")
  expect(vim.bo[buf].modified, "malformed orphan abort cleared bulk modified")
  expect(vim.fn.filereadable(cap) == 0 or #read(cap) == 0,
    "malformed orphan was written to capture")
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  expect(contains(lines, "NoSpace typo task"), "malformed orphan line was dropped")
  local saw_error = false
  for _, notice in ipairs(notifications) do
    if notice.level == vim.log.levels.ERROR
      and (notice.message:find("orphan", 1, true) or notice.message:find("不合法", 1, true)) then
      saw_error = true
    end
  end
  expect(saw_error, "malformed orphan abort did not explain: " .. vim.inspect(notifications))
end)

check("capture named placeholders accept identifier characters", function()
  new_case()
  local original_input_text = ui.input_text
  local prompts = {}
  local out, cursor
  local ok, err = xpcall(function()
    ui.input_text = function(name, cb)
      table.insert(prompts, name)
      cb("value-" .. name)
    end
    capture.render("# [ ][%^{project_name}] %^{project-name} %?", function(text, cur)
      out, cursor = text, cur
    end)
  end, debug.traceback)
  ui.input_text = original_input_text
  if not ok then error(err, 0) end
  expect(vim.deep_equal(prompts, { "project_name", "project-name" }),
    "named placeholders were not prompted: " .. vim.inspect(prompts))
  expect(out == "# [ ][value-project_name] value-project-name " and cursor == #out + 1,
    "named placeholder render mismatch: " .. vim.inspect({ out = out, cursor = cursor }))
end)

check("bulk delete confirms large deletions and backs up sources first", function()
  local dir = new_case()
  local a = dir .. "/a.md"
  local b = dir .. "/b.md"
  local task_a = "# [ ][2026-01-01] Confirm backup alpha"
  local task_b = "# [ ][2026-01-02] Confirm backup beta"
  write(a, { task_a })
  write(b, { task_b })
  bulk.open(" ")
  local buf = vim.api.nvim_get_current_buf()
  vim.api.nvim_buf_set_lines(buf, 0, -1, false, {})

  local orig = bulk._confirm
  local ok, err = xpcall(function()
    local captured
    bulk._confirm = function(msg) captured = msg; return false end
    expect(bulk.writeback(buf) == false, "cancelled deletion returned true")
    expect(read(a)[1] == task_a and read(b)[1] == task_b, "cancelled deletion wrote sources")
    expect(vim.bo[buf].modified == true, "cancelled deletion cleared modified")
    expect(captured and captured:find("删除 2 个任务块", 1, true),
      "confirmation message lacked delete count: " .. tostring(captured))
    local warned = false
    for _, notice in ipairs(notifications) do
      if notice.level == vim.log.levels.WARN and notice.message:find("已取消删除,未写入任何文件", 1, true) then
        warned = true
      end
    end
    expect(warned, "cancelled deletion did not warn: " .. vim.inspect(notifications))

    bulk._confirm = function() return true end
    expect(bulk.writeback(buf) == true, "confirmed deletion failed: " .. vim.inspect(notifications))
    expect(vim.deep_equal(read(a), {}) and vim.deep_equal(read(b), {}),
      "confirmed deletion did not remove both source tasks")

    local backup_dir = vim.fn.stdpath("state") .. "/md-agenda-backups"
    local function find_backup(src, original)
      for _, path in ipairs(vim.fn.glob(backup_dir .. "/**/*", false, true)) do
        if vim.fn.filereadable(path) == 1 and path:sub(-#src) == src
          and vim.deep_equal(read(path), original) then
          return path
        end
      end
      return nil
    end
    expect(find_backup(a, { task_a }) ~= nil, "missing backup for " .. a)
    expect(find_backup(b, { task_b }) ~= nil, "missing backup for " .. b)
  end, debug.traceback)
  bulk._confirm = orig
  if not ok then error(err, 0) end
end)

pcall(vim.cmd, "silent! %bwipeout!")
vim.system = real_system
vim.fn.delete(tmp, "rf")

if #failures == 0 then
  print(("TEST PASS: %d md-agenda checks"):format(pass))
else
  for _, failure in ipairs(failures) do
    io.stderr:write(("TEST FAIL: %s — %s\n"):format(failure.name, failure.error))
  end
  print(("TEST FAIL: %d/%d md-agenda checks failed"):format(#failures, pass + #failures))
  vim.cmd("cq")
end

end, debug.traceback)

if not suite_ok then
  io.stderr:write(("TEST ERROR: md-agenda suite aborted: %s\n"):format(tostring(suite_err)))
  vim.cmd("cq")
end
