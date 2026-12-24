-- bulk_edit: 可编辑临时 buffer 聚合多文件 task; :w 写回各源文件。
-- 元数据用 HTML 注释包裹每块自包含,纯文本状态机 parse,无 extmark。
-- 复用 agenda.collect / parse.is_task_line / capture.resolve_target_file。
local M = {}

-- 删除确认钩子(测试可替换)
M._confirm = function(message) return vim.fn.confirm(message, "&Yes\n&No", 2) == 1 end

local agenda = require("md-agenda.agenda")
local parse = require("md-agenda.parse")
local capture = require("md-agenda.capture")
local scan = require("md-agenda.scan")

-- 注释格式: <!-- md-agenda:begin id=N src=PATH --> ... <!-- md-agenda:end -->
local BEGIN_FMT = "<!-- md-agenda:begin id=%d src=%s -->"
local BEGIN_ENC_FMT = "<!-- md-agenda:begin id=%d src_enc=%s -->"
local END_FMT = "<!-- md-agenda:end -->"
local BEGIN_PAT = "^<!%-%- md%-agenda:begin id=(%d+) src=(.+) %-%->$"
local BEGIN_ENC_PAT = "^<!%-%- md%-agenda:begin id=(%d+) src_enc=(%x+) %-%->$"
local END_PAT = "^<!%-%- md%-agenda:end %-%->$"

local function needs_src_encoding(path)
  return path:find("\n", 1, true) ~= nil or path:find("\r", 1, true) ~= nil
end

local function encode_src(path)
  return (path:gsub(".", function(c)
    return ("%02x"):format(c:byte())
  end))
end

local function decode_src(hex)
  return (hex:gsub("%x%x", function(byte)
    return string.char(tonumber(byte, 16))
  end))
end

-- 单 buffer 模型:同时只存在一个 bulk buffer
local state = {
  buf = nil,
  filter = " ",
  meta = {},    -- id -> {file, start_lnum, end_lnum, orig_lines}
  mtimes = {},  -- file -> mtime at collect
  partial_writes = {}, -- files successfully written before the last partial failure
  next_id = 1,
}

-- ========== helpers ==========

-- 从 item 还原原始 block 行(raw + body 拆分)
local function item_orig_lines(item)
  local lines = { item.raw }
  if item.body and item.body ~= "" then
    local rest = vim.split(item.body, "\n", { plain = true })
    vim.list_extend(lines, rest)
  end
  return lines
end

local function lines_equal(a, b)
  if #a ~= #b then return false end
  for i = 1, #a do
    if a[i] ~= b[i] then return false end
  end
  return true
end

local function get_mtime(file)
  local stat = vim.uv.fs_stat(file)
  return stat and vim.deepcopy(stat.mtime) or nil
end

local function same_mtime(a, b)
  return a ~= nil and b ~= nil and a.sec == b.sec and a.nsec == b.nsec
end

-- 按文件分组 items,同文件内按 lnum 升序
local function group_by_file(items)
  local by_file = {}
  for _, it in ipairs(items) do
    if not by_file[it.file] then by_file[it.file] = {} end
    table.insert(by_file[it.file], it)
  end
  for _, arr in pairs(by_file) do
    table.sort(arr, function(a, b) return a.lnum < b.lnum end)
  end
  return by_file
end

-- 找已加载的 nvim buffer(按规范化真实路径比较,别名/符号链接不能绕过)
local function find_loaded_buf(path)
  local target = scan.canonical_path(path)
  local target_stat = vim.uv.fs_stat(target)
  for _, b in ipairs(vim.api.nvim_list_bufs()) do
    if vim.api.nvim_buf_is_loaded(b) then
      local name = vim.api.nvim_buf_get_name(b)
      if name ~= "" then
        local buf_path = scan.canonical_path(name)
        if buf_path == target then return b end
        -- 硬链接别名:路径不同但 dev:ino 相同,也必须视为同一个已加载文件。
        if target_stat and target_stat.dev and target_stat.ino then
          local buf_stat = vim.uv.fs_stat(buf_path)
          if buf_stat and buf_stat.dev == target_stat.dev and buf_stat.ino == target_stat.ino then
            return b
          end
        end
      end
    end
  end
  return nil
end

-- 状态机 parse buffer
-- 返回 blocks = {{id, src, new_lines, malformed?}}, orphans = list of lines
local function parse_buffer(buf)
  local lines = vim.api.nvim_buf_get_lines(buf, 0, -1, false)
  local blocks = {}
  local orphans = {}
  local errors = {}
  local cur = nil
  for i = 1, #lines do
    local line = lines[i]
    local bid, bsrc = line:match(BEGIN_PAT)
    if not bid then
      local eid, hex = line:match(BEGIN_ENC_PAT)
      if eid then bid, bsrc = eid, decode_src(hex) end
    end
    if bid then
      if cur then
        cur.malformed = true
        table.insert(blocks, cur)
      end
      cur = { id = tonumber(bid), src = bsrc, new_lines = {} }
    elseif line:match(END_PAT) then
      if cur then
        table.insert(blocks, cur)
        cur = nil
      else
        table.insert(errors, "孤立 end 注释")
      end
    else
      if cur then
        table.insert(cur.new_lines, line)
      else
        table.insert(orphans, line)
      end
    end
  end
  if cur then
    cur.malformed = true
    table.insert(blocks, cur)
  end
  return blocks, orphans, errors
end

-- 从 orphan 行流提取新 task 块
-- task 首行(parse.is_task_line)起块;空行或下一 task 首行止
local function extract_new_tasks(orphans)
  local tasks = {}
  local cur = nil
  for _, line in ipairs(orphans) do
    if parse.is_task_line(line) then
      if cur then table.insert(tasks, cur) end
      cur = { line }
    elseif line == "" then
      if cur then
        table.insert(tasks, cur)
        cur = nil
      end
    else
      if cur then vim.list_extend(cur, { line }) end
    end
  end
  if cur then table.insert(tasks, cur) end
  return tasks
end

-- ========== render ==========

local function render(buf, items)
  local lines = {}
  state.meta = {}
  state.mtimes = {}
  state.partial_writes = {}
  state.next_id = 1

  local by_file = group_by_file(items)
  local files = {}
  for f, _ in pairs(by_file) do table.insert(files, f) end
  table.sort(files)

  for _, file in ipairs(files) do
    state.mtimes[file] = get_mtime(file)
    for _, it in ipairs(by_file[file]) do
      local id = state.next_id
      state.next_id = state.next_id + 1
      local orig = item_orig_lines(it)
      state.meta[id] = {
        file = file,
        start_lnum = it.lnum,
        end_lnum = it.lnum + #orig - 1,
        orig_lines = orig,
      }
      local marker = needs_src_encoding(file)
        and BEGIN_ENC_FMT:format(id, encode_src(file))
        or BEGIN_FMT:format(id, file)
      table.insert(lines, marker)
      vim.list_extend(lines, orig)
      table.insert(lines, END_FMT)
      table.insert(lines, "")
    end
  end

  vim.api.nvim_buf_set_lines(buf, 0, -1, false, lines)
  vim.bo[buf].modified = false
end

-- ========== writeback ==========

local function prepare_write_plan(file, file_ops)
  local stat = vim.uv.fs_stat(file)
  local expected_mtime = state.mtimes[file]
  if expected_mtime and (not stat or not same_mtime(vim.deepcopy(stat.mtime), expected_mtime)) then
    return nil, "mtime changed"
  end

  local loaded_buf = find_loaded_buf(file)
  if loaded_buf and vim.bo[loaded_buf].modified then
    return nil, "loaded and modified in nvim"
  end

  local loaded_lines = loaded_buf and vim.api.nvim_buf_get_lines(loaded_buf, 0, -1, false) or nil
  local file_info = scan.read_file_info(file)
  local cur_lines = file_info and file_info.lines or nil
  if not cur_lines then
    -- 文件不存在:若有 replace/delete op 则失败,只有 append 则从空开始(创建)
    if #file_ops.replaces > 0 or #file_ops.deletes > 0 then
      return nil, "file not found with replace/delete ops"
    end
    cur_lines = {}
  end
  -- 0-byte 文件在 nvim 中是一个空行,只豁免这两种空表示。
  local equivalent_empty = loaded_lines and #cur_lines == 0
    and #loaded_lines == 1 and loaded_lines[1] == ""
  if loaded_lines and not equivalent_empty and not lines_equal(loaded_lines, cur_lines) then
    return nil, "loaded buffer differs from file"
  end

  -- 合并 replace/delete,降序处理(后续块行号不受前面 op 影响)
  local all = {}
  for _, r in ipairs(file_ops.replaces) do
    table.insert(all, {
      type = "replace",
      start_lnum = r.start_lnum,
      end_lnum = r.end_lnum,
      new_lines = r.new_lines,
      orig_lines = r.orig_lines,
    })
  end
  for _, d in ipairs(file_ops.deletes) do
    table.insert(all, {
      type = "delete",
      start_lnum = d.start_lnum,
      end_lnum = d.end_lnum,
      orig_lines = d.orig_lines,
    })
  end
  table.sort(all, function(a, b) return a.start_lnum > b.start_lnum end)

  for _, op in ipairs(all) do
    local current = {}
    for i = op.start_lnum, op.end_lnum do
      table.insert(current, cur_lines[i])
    end
    if not lines_equal(current, op.orig_lines or {}) then
      return nil, ("original block changed at lines %d-%d"):format(op.start_lnum, op.end_lnum)
    end
  end

  local new_lines = vim.deepcopy(cur_lines)
  for _, op in ipairs(all) do
    local s, e = op.start_lnum, op.end_lnum
    local remove_count = e - s + 1
    if op.type == "delete" then
      -- 同时删尾随空行(块分隔)
      local extra = 0
      if cur_lines[e + 1] == "" then extra = 1 end
      for _ = 1, remove_count + extra do
        table.remove(new_lines, s)
      end
    else
      for _ = 1, remove_count do
        table.remove(new_lines, s)
      end
      for i, l in ipairs(op.new_lines) do
        table.insert(new_lines, s + i - 1, l)
      end
    end
  end

  -- appends:文件尾,空行分隔(空文件首块不加分隔) + 尾空行
  if #file_ops.appends > 0 then
    while #new_lines > 0 and new_lines[#new_lines] == "" do
      table.remove(new_lines)
    end
    for _, app in ipairs(file_ops.appends) do
      if #new_lines > 0 then
        table.insert(new_lines, "")
      end
      for _, l in ipairs(app) do
        table.insert(new_lines, l)
      end
    end
    table.insert(new_lines, "")
  end

  return {
    file = file,
    loaded_buf = loaded_buf,
    cur_lines = cur_lines,
    new_lines = new_lines,
    bom = file_info and file_info.bom or false,
    eol = file_info and file_info.eol or "\n",
  }
end

local function write_plan(plan)
  if plan.loaded_buf then
    local set_ok, set_err = pcall(vim.api.nvim_buf_set_lines,
      plan.loaded_buf, 0, -1, false, plan.new_lines)
    if not set_ok then return false, "buffer update failed: " .. tostring(set_err) end
    local ok, err = pcall(vim.api.nvim_buf_call, plan.loaded_buf, function()
      vim.cmd("noautocmd write")
    end)
    if not ok then
      pcall(vim.api.nvim_buf_set_lines, plan.loaded_buf, 0, -1, false, plan.cur_lines)
      pcall(function() vim.bo[plan.loaded_buf].modified = false end)
      return false, "write failed: " .. tostring(err)
    end
  else
    local dir = vim.fn.fnamemodify(plan.file, ":h")
    if vim.fn.isdirectory(dir) == 0 then
      local ok, result = pcall(vim.fn.mkdir, dir, "p")
      if not ok or result ~= 1 then return false, "mkdir failed: " .. tostring(result) end
    end
    local content = ""
    if #plan.new_lines > 0 then
      content = table.concat(plan.new_lines, plan.eol) .. plan.eol
    end
    if plan.bom then content = "\239\187\191" .. content end
    local f, open_err = io.open(plan.file, "wb")
    if not f then return false, "write failed: " .. tostring(open_err) end
    local wrote, write_err = f:write(content)
    local closed, close_err = f:close()
    if not wrote or not closed then return false, "write failed: " .. tostring(write_err or close_err) end
  end
  state.mtimes[plan.file] = get_mtime(plan.file)
  return true
end

--- 写回当前 bulk buffer:parse → diff → 所有文件预检 → 写入 → 重新渲染。
--- @return boolean  仅在全部预检和写入成功且已重新渲染后返回 true。
function M.writeback(buf)
  if buf ~= state.buf then
    vim.notify("md-agenda: buffer 状态不一致", vim.log.levels.ERROR)
    return false
  end

  if #state.partial_writes > 0 then
    local msg = "md-agenda: 上次写回已部分成功,此 bulk 禁止重试;已写入文件: "
      .. table.concat(state.partial_writes, ", ") .. ";请人工核对后明确丢弃并重新 open"
    vim.notify(msg, vim.log.levels.ERROR)
    return false
  end

  local blocks, orphans, validation_errors = parse_buffer(buf)
  local malformed_orphans = {}
  for _, line in ipairs(orphans) do
    if line:match("^#+%s%[.%]%[") and not parse.is_task_line(line) then
      table.insert(malformed_orphans, line)
    end
  end
  if #malformed_orphans > 0 then
    vim.notify(("md-agenda: 写回中止: orphan 区存在格式不合法的 task 行(标记区后缺少空白): %s"):format(
      malformed_orphans[1]), vim.log.levels.ERROR)
    return false
  end
  local ops = {}  -- file -> { replaces={}, deletes={}, appends={} }
  local seen = {}

  for _, blk in ipairs(blocks) do
    if seen[blk.id] then
      table.insert(validation_errors, ("重复 id=%s"):format(blk.id))
    end
    seen[blk.id] = true

    if blk.malformed then
      table.insert(validation_errors, ("块 id=%s 缺 end 注释"):format(blk.id))
    end
    local meta = state.meta[blk.id]
    if not meta then
      table.insert(validation_errors, ("未知 id=%s"):format(blk.id))
    end
  end

  if #validation_errors > 0 then
    vim.notify("md-agenda: 写回中止: " .. table.concat(validation_errors, "; "), vim.log.levels.ERROR)
    return false
  end

  local function file_ops(file)
    ops[file] = ops[file] or { replaces = {}, deletes = {}, appends = {} }
    return ops[file]
  end

  local function delete_op(meta)
    return {
      start_lnum = meta.start_lnum,
      end_lnum = meta.end_lnum,
      orig_lines = meta.orig_lines,
    }
  end

  for _, blk in ipairs(blocks) do
    local meta = state.meta[blk.id]
    local all_empty = true
    for _, l in ipairs(blk.new_lines) do
      if l ~= "" then all_empty = false; break end
    end

    local target = scan.canonical_path(blk.src)
    if target ~= meta.file then
      -- 移动语义:从原文件删 + 追加到新文件(路径按真实路径归并)
      if vim.fn.filereadable(target) ~= 1 then
        vim.notify(("md-agenda: 移动目标不存在 %s,写回中止 id=%s"):format(target, blk.id), vim.log.levels.ERROR)
        return false
      end
      table.insert(file_ops(meta.file).deletes, delete_op(meta))
      if not all_empty then
        table.insert(file_ops(target).appends, vim.deepcopy(blk.new_lines))
      end
    elseif all_empty then
      table.insert(file_ops(meta.file).deletes, delete_op(meta))
    elseif not lines_equal(blk.new_lines, meta.orig_lines) then
      table.insert(file_ops(meta.file).replaces, {
        start_lnum = meta.start_lnum,
        end_lnum = meta.end_lnum,
        new_lines = vim.deepcopy(blk.new_lines),
        orig_lines = meta.orig_lines,
      })
    end
  end

  -- 检测 meta 有、buffer 无的 id = 用户在 buffer 里删除了整块(含注释)
  -- (注:state.meta 只含本次渲染进 buffer 的块,所以 filtered-out 的 done task 不会误删)
  for id, meta in pairs(state.meta) do
    if not seen[id] then
      table.insert(file_ops(meta.file).deletes, delete_op(meta))
    end
  end

  -- orphan 新 task → capture_file
  local new_tasks = extract_new_tasks(orphans)
  local cap_path = capture.resolve_target_file()
  if #new_tasks > 0 then
    for _, t in ipairs(new_tasks) do
      table.insert(file_ops(cap_path).appends, t)
    end
  end

  local files = {}
  for file in pairs(ops) do table.insert(files, file) end
  table.sort(files)
  local seen_inodes = {}
  for _, file in ipairs(files) do
    local stat = vim.uv.fs_stat(file)
    if stat and stat.dev and stat.ino then
      local key = tostring(stat.dev) .. ":" .. tostring(stat.ino)
      if seen_inodes[key] then
        vim.notify(("md-agenda: 写回中止: %s 与 %s 是同一物理文件的硬链接别名,请一次只编辑其中一个路径"):format(
          seen_inodes[key], file), vim.log.levels.ERROR)
        return false
      end
      seen_inodes[key] = file
    end
  end

  -- 大量或全部任务删除前显式确认,取消则不写入任何文件
  local delete_count = 0
  for _, file_ops_entry in pairs(ops) do
    delete_count = delete_count + #file_ops_entry.deletes
  end
  local total = 0
  for _ in pairs(state.meta) do
    total = total + 1
  end
  if delete_count >= 2 and (delete_count >= total or delete_count >= 5) then
    if not M._confirm(("md-agenda: 本次写回将删除 %d 个任务块,确认继续?"):format(delete_count)) then
      vim.notify("md-agenda: 已取消删除,未写入任何文件", vim.log.levels.WARN)
      return false
    end
  end

  local plans = {}
  for _, file in ipairs(files) do
    local plan, err = prepare_write_plan(file, ops[file])
    if not plan then
      vim.notify(("md-agenda: %s 写回预检失败 (%s),未写入任何文件"):format(file, err), vim.log.levels.ERROR)
      return false
    end
    table.insert(plans, plan)
  end

  -- 写回前备份已存在的源文件,失败则中止且不写入任何文件
  local backup_root = vim.fn.stdpath("state") .. "/md-agenda-backups/"
    .. os.date("%Y%m%d-%H%M%S") .. "-" .. tostring(vim.uv.hrtime())
  for _, plan in ipairs(plans) do
    if vim.fn.filereadable(plan.file) == 1 then
      local dst = backup_root .. plan.file
      local parent = vim.fn.fnamemodify(dst, ":h")
      local backup_ok = true
      if vim.fn.isdirectory(parent) == 0 then
        local ok, result = pcall(vim.fn.mkdir, parent, "p")
        backup_ok = ok and result == 1
      end
      if backup_ok then
        local ok, result = pcall(vim.uv.fs_copyfile, plan.file, dst)
        backup_ok = ok and result
      end
      if not backup_ok then
        vim.notify("md-agenda: 备份失败,写回中止: " .. plan.file, vim.log.levels.ERROR)
        return false
      end
    end
  end

  local written = {}
  for _, plan in ipairs(plans) do
    local ok, err = write_plan(plan)
    if not ok then
      local msg = ("md-agenda: %s 写入失败 (%s),bulk 内容已保留"):format(plan.file, err)
      if #written > 0 then
        state.partial_writes = vim.deepcopy(written)
        msg = msg .. ";已写入文件: " .. table.concat(written, ", ")
          .. ";此 bulk 禁止重试,请人工核对后明确丢弃并重新 open"
      end
      vim.notify(msg, vim.log.levels.ERROR)
      return false
    end
    table.insert(written, plan.file)
  end

  -- 重新 collect + render,反映最新状态
  local all = agenda.collect()
  local items = agenda.filter_by_states(all, state.filter)
  render(buf, items)

  vim.bo[buf].modified = false
  vim.notify("md-agenda: 写回完成", vim.log.levels.INFO)
  return true
end

-- ========== open ==========

--- 打开可编辑 bulk buffer,展示按 state_filter 过滤的 task。
--- @param state_filter string  状态字符串,如 " " 或 "x"
function M.open(state_filter)
  state.filter = state_filter or " "

  -- 关闭已存在的 bulk buffer(modified 时询问)
  if state.buf and vim.api.nvim_buf_is_valid(state.buf) then
    if vim.bo[state.buf].modified then
      local choice = vim.fn.confirm("bulk buffer 已修改", "保存\n丢弃\n取消", 1)
      if choice == 1 then
        if not M.writeback(state.buf) then
          vim.api.nvim_set_current_buf(state.buf)
          return
        end
        vim.api.nvim_buf_delete(state.buf, { force = true })
      elseif choice == 2 then
        vim.api.nvim_buf_delete(state.buf, { force = true })
      else
        vim.api.nvim_set_current_buf(state.buf)
        return
      end
    else
      vim.api.nvim_buf_delete(state.buf, { force = true })
    end
  end

  local buf = vim.api.nvim_create_buf(false, true)
  vim.api.nvim_buf_set_name(buf, "md-agenda://bulk")
  vim.api.nvim_set_current_buf(buf)
  vim.bo[buf].filetype = "markdown"
  vim.bo[buf].buftype = "acwrite"
  vim.bo[buf].bufhidden = "wipe"
  vim.bo[buf].swapfile = false
  state.buf = buf

  local group = vim.api.nvim_create_augroup("md_agenda_bulk", { clear = true })
  vim.api.nvim_create_autocmd("BufWriteCmd", {
    buffer = buf,
    group = group,
    callback = function() M.writeback(buf) end,
  })
  vim.api.nvim_create_autocmd("BufWipeout", {
    buffer = buf,
    group = group,
    callback = function()
      if state.buf == buf then state.buf = nil end
    end,
    once = true,
  })

  local all = agenda.collect()
  local items = agenda.filter_by_states(all, state.filter)
  render(buf, items)
end

return M
