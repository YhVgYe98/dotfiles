-- 异步 rg 扫描 + readfile 切 block。
-- block 边界采用 org mode subtree 语义:
--   - heading 判定:^#+\s (任何级别,不必带 [c][ts] 标记)
--   - top-level task:marked heading 在祖先链上无更浅 marked heading
--   - subtree 边界:从 heading 行到下一 heading_level ≤ 当前 level 的前一行(剥尾随空行),或 EOF
--   - 空行不算边界,作为 body 内容
--   - markdown fenced code block (``` 或 ~~~) 内的行不视为 heading,
--     即使以 # 开头也不切断父块(避免代码内 # comment 被误判)
local M = {}
local parse = require("md-agenda.parse")

--- 将路径规范化为真实绝对路径(展开 ~、解析符号链接与相对路径)。
--- 目标尚不存在时解析最近的已存在祖先目录,再拼回剩余部分。
--- @param path string
--- @return string
local function path_dirname(path)
  local trimmed = path:gsub("/+$", "")
  if trimmed == "" then return "/" end
  local dir = trimmed:match("^(.*)/[^/]*$")
  if not dir or dir == "" then return "/" end
  return dir
end

local function path_basename(path)
  local trimmed = path:gsub("/+$", "")
  return trimmed:match("([^/]*)$") or ""
end

local function literal_expand(path, no_tilde)
  local expanded = path
  if not no_tilde and (expanded == "~" or expanded:sub(1, 2) == "~/") then
    local home = vim.uv.os_homedir() or vim.env.HOME or ""
    expanded = home .. expanded:sub(2)
  end
  if expanded:sub(1, 1) ~= "/" then
    local cwd = vim.uv.cwd()
    if cwd then expanded = cwd .. "/" .. expanded end
  end
  return expanded
end

local function expand_tilde_prefix(path)
  local home = vim.uv.os_homedir() or vim.env.HOME or ""
  if path == "~" then
    return home ~= "" and home or path
  end
  if path:sub(1, 2) == "~/" then
    return home ~= "" and (home .. path:sub(2)) or path
  end
  local user, rest = path:match("^~([%w_%-%.]+)(/.*)$")
  if not user then
    local bare = path:match("^~([%w_%-%.]+)$")
    if bare then user, rest = bare, "" end
  end
  if user then
    -- 只展开 ~user 前缀本身,后缀按字面保留,不能触发 glob/花括号展开。
    local ok, user_home = pcall(vim.fn.expand, "~" .. user)
    if ok and type(user_home) == "string" and user_home ~= "" and user_home ~= ("~" .. user) then
      return user_home .. rest
    end
  end
  return path
end

local function expand_env_once(path)
  local out = {}
  local i = 1
  while i <= #path do
    local c = path:sub(i, i)
    if c == "$" then
      local braced = path:match("^%${([%w_]+)}", i)
      if braced then
        local value = vim.env[braced]
        if type(value) == "string" then
          table.insert(out, value)
        else
          table.insert(out, path:sub(i, i + #braced + 2))
        end
        i = i + #braced + 3
      else
        local name = path:match("^%$([%a_][%w_]*)", i)
        if name then
          local value = vim.env[name]
          if type(value) == "string" then
            table.insert(out, value)
          else
            table.insert(out, path:sub(i, i + #name))
          end
          i = i + #name + 1
        else
          table.insert(out, "$")
          i = i + 1
        end
      end
    else
      table.insert(out, c)
      i = i + 1
    end
  end
  return table.concat(out)
end

--- 展开用户配置路径中的环境变量与 ~user(仅用于 scan_dirs/capture_file 配置边界)。
--- 环境变量替换与 ~ 前缀展开各只做一次,替换结果不再二次解析。
--- 已解析的源文件名/移动目标必须继续走字面 canonical_path,不能调用此函数。
--- @param path string
--- @return string
function M.expand_config_path(path)
  if type(path) ~= "string" or path == "" then return path end
  return expand_env_once(expand_tilde_prefix(path))
end

function M.canonical_path(path, opts)
  if type(path) ~= "string" or path == "" then return path end
  local expanded = literal_expand(path, opts and opts.no_tilde)
  local real = vim.uv.fs_realpath(expanded)
  if real then return real end
  local suffix = {}
  local current = expanded
  while true do
    local parent = path_dirname(current)
    if not parent or parent == "" or parent == current then break end
    table.insert(suffix, 1, path_basename(current))
    current = parent
    local real_parent = vim.uv.fs_realpath(current)
    if real_parent then
      local result = real_parent
      for _, part in ipairs(suffix) do
        if result:sub(-1) == "/" then
          result = result .. part
        else
          result = result .. "/" .. part
        end
      end
      return result
    end
  end
  return expanded
end

-- task 首行 rg 正则 (rg 用 BRE/ERE 风格, 这里用 -e 传 PCRE-like)
-- ^#+\s\[.\](\[.*\])+\s
--   #+  = 任意标题级别; [c] 单字符状态; 其后一个或多个紧贴方括号(内容可空); 标题前须空白
local RG_PATTERN = "^#+\\s\\[.\\](\\[.*\\])+\\s"

--- 异步 rg 扫描目录下的 .md,收集所有 task 首行
--- @param dirs string[] 目录列表(支持 ~)
--- @param cb fun(file_lnums: table)  file_lnums = { [abs_path] = {lnum1,...}, ... }
function M.scan(dirs, cb)
  local expanded = {}
  for _, d in ipairs(dirs) do
    table.insert(expanded, M.canonical_path(M.expand_config_path(d), { no_tilde = true }))
  end

  local args = { "rg", "-n", "--with-filename", "--null", "--color=never", "-t", "markdown", "-e", RG_PATTERN }
  for _, d in ipairs(expanded) do
    table.insert(args, d)
  end

  local stdout_carry = ""
  local pending_path = nil
  local stderr = {}
  local result = {}

  local function record_match(file, lnum)
    if file and lnum then
      file = M.canonical_path(file)
      result[file] = result[file] or {}
      table.insert(result[file], lnum)
    end
  end

  local function consume_stdout(data, flush)
    stdout_carry = stdout_carry .. (data or "")
    while true do
      if pending_path == nil then
        -- rg --null 输出格式: <path>\0<lnum>:<line>\n。filename 本身可含换行,
        -- 因此必须先按 NUL 取路径,再按换行取 lnum:line,不能先按换行切分。
        local nul = stdout_carry:find("\0", 1, true)
        if not nul then break end
        pending_path = stdout_carry:sub(1, nul - 1)
        stdout_carry = stdout_carry:sub(nul + 1)
      else
        local newline = stdout_carry:find("\n", 1, true)
        if not newline then break end
        local record = stdout_carry:sub(1, newline - 1)
        stdout_carry = stdout_carry:sub(newline + 1)
        record_match(pending_path, tonumber(record:match("^(%d+):")))
        pending_path = nil
      end
    end
    if flush then
      if pending_path ~= nil and stdout_carry ~= "" then
        record_match(pending_path, tonumber(stdout_carry:match("^(%d+):")))
      end
      pending_path = nil
      stdout_carry = ""
    end
  end

  local function done(res)
    consume_stdout(nil, true)
    if res.code ~= 0 and res.code ~= 1 then
      local detail = vim.trim(table.concat(stderr))
      local msg = ("md-agenda: rg 退出码 %s"):format(tostring(res.code))
      if detail ~= "" then msg = msg .. ": " .. detail end
      vim.notify(msg, vim.log.levels.ERROR)
      cb({})
      return
    end
    cb(result)
  end

  local j = vim.system(args, {
    stdout = function(err, data)
      if err then table.insert(stderr, tostring(err)) end
      if data then consume_stdout(data, false) end
    end,
    stderr = function(err, data)
      if err then table.insert(stderr, tostring(err)) end
      if data then table.insert(stderr, data) end
    end,
  }, done)

  -- 保存 job 句柄避免被 GC
  M._job = j
end

--- 读取文件行与原始编码信息(UTF-8 BOM、换行风格)。
--- 行语义与 nvim buffer 一致:归一化 CRLF 的 \r,空文件和末尾无换行保持形状;
--- 独立 \r 原样保留;UTF-8 BOM 被剥除,避免 loaded buffer 对比误报。
--- @param file string
--- @return table|nil {lines=string[], bom=boolean, eol=string}
function M.read_file_info(file)
  local f = io.open(file, "rb")
  if not f then return nil end
  local data = f:read("*a")
  f:close()
  if not data then return nil end

  local bom = data:sub(1, 3) == "\239\187\191"
  if bom then data = data:sub(4) end
  local eol = "\n"
  local first_newline = data:find("\n", 1, true)
  if first_newline and first_newline > 1 and data:sub(first_newline - 1, first_newline - 1) == "\r" then
    eol = "\r\n"
  end

  local lines = {}
  local from = 1
  while true do
    local newline = data:find("\n", from, true)
    if not newline then break end
    local line = data:sub(from, newline - 1)
    if line:sub(-1) == "\r" then line = line:sub(1, -2) end
    table.insert(lines, line)
    from = newline + 1
  end
  if from <= #data then table.insert(lines, data:sub(from)) end
  return { lines = lines, bom = bom, eol = eol }
end

--- 按 nvim buffer 的行语义读取文件,仅归一化 CRLF 的 \r。
--- 空文件和末尾无换行的形状与逐行 io 读取一致;独立 \r 原样保留。
--- @param file string
--- @return string[]|nil
function M.read_lines(file)
  local info = M.read_file_info(file)
  return info and info.lines or nil
end

-- 给定文件所有行 + marked heading 行号列表(已排序),用栈算法算 top-level 集合。
-- 返回 is_top = { [lnum] = true/false },只对 marked lnums 设值。
-- 算法:扫 marked lnums,弹出栈顶所有 level >= 当前的(祖先级别更浅才保留);栈空 = top-level。
local function compute_top_level(lines, marked_lnums)
  local marked_level = {}
  for _, ln in ipairs(marked_lnums) do
    marked_level[ln] = parse.heading_level(lines[ln])
  end

  local is_top = {}
  local stack = {}
  for _, ln in ipairs(marked_lnums) do
    local lvl = marked_level[ln]
    while #stack > 0 and marked_level[stack[#stack]] >= lvl do
      table.remove(stack)
    end
    is_top[ln] = (#stack == 0)
    table.insert(stack, ln)
  end
  return is_top
end

-- 检测一行是否为 fenced code block 的围栏行(开/闭均返回 true)。
-- CommonMark 规则:行首 0-3 空格 + 3+ 个 ` 或 ~;开 fence 后可接 info string,闭 fence 后只能有空白。
-- 返回 fence 字符、长度和后续文本,或非围栏行时返回 nil。
local function fence_char(line)
  local indent, stripped = line:match("^( *)(%S.*)")
  if not stripped or #indent > 3 then return nil end
  local c = stripped:sub(1, 1)
  if c ~= "`" and c ~= "~" then return nil end
  -- 整行前缀是否全是同一字符(3+ 个)
  local run = stripped:match("^" .. c .. "+")
  if not run or #run < 3 then return nil end
  if run:sub(1, 1) ~= c then return nil end
  local trailing = stripped:sub(#run + 1)
  -- CommonMark: 反引号 fence 的 info string 不能包含反引号
  if c == "`" and trailing:find("`", 1, true) then return nil end
  return c, #run, trailing
end

-- 给定 top-level marked heading 行号 + 文件所有行,扫到下一 heading_level ≤ 它的前一行(剥尾随空行),或 EOF。
-- 维护 fenced code block 状态:fence 内的行不视为 heading,即使以 # 开头。
-- 返回 end_lnum(>= start_lnum,确保至少含 heading 本行)。
local function compute_subtree_end(lines, start_lnum, lvl)
  local end_lnum = #lines
  local in_fence = false
  local fence_c = nil
  local fence_len = nil
  for i = start_lnum + 1, #lines do
    local line = lines[i]
    local fc, fl, trailing = fence_char(line)
    if in_fence then
      -- 在 fence 内:同字符、长度不缩短且后续仅空白的围栏行才闭合
      if fc == fence_c and fl >= fence_len and trailing:match("^%s*$") then
        in_fence = false
        fence_c = nil
        fence_len = nil
      end
      -- fence 内的行一律不视为 heading
    else
      if fc then
        -- 开 fence
        in_fence = true
        fence_c = fc
        fence_len = fl
      else
        local l = parse.heading_level(line)
        if l and l <= lvl then
          end_lnum = i - 1
          break
        end
      end
    end
  end
  -- 剥尾随空行(org-end-of-subtree 默认语义)
  while end_lnum > start_lnum and lines[end_lnum] == "" do
    end_lnum = end_lnum - 1
  end
  return end_lnum
end

--- 给定文件与命中行号列表,readfile 后按 org subtree 语义切 block。
--- 接口签名未变:输入 marked heading lnums,输出只含 top-level 的 blocks。
--- 子 marked heading 自然归入父 block 的 lines 范围,不独立产 block。
--- @param file string  绝对路径
--- @param lnums number[]  命中行号(1-based,已排序)
--- @return table[]  blocks = { {file, start_lnum, end_lnum, lines}, ... }
function M.split_blocks(file, lnums)
  if not lnums or #lnums == 0 then return {} end

  -- 用 Lua io 读文件(避免 vim.fn.readfile 在 fast event 上下文受限)
  local lines = M.read_lines(file)
  if not lines or #lines == 0 then return {} end

  -- rg 已保证 lnums 是 marked heading 行;排序防御
  table.sort(lnums)

  local marked = {}
  for _, lnum in ipairs(lnums) do marked[lnum] = true end
  local filtered_lnums = {}
  local in_fence = false
  local fence_c = nil
  local fence_len = nil
  for i, line in ipairs(lines) do
    local fc, fl, trailing = fence_char(line)
    if in_fence then
      if fc == fence_c and fl >= fence_len and trailing:match("^%s*$") then
        in_fence = false
        fence_c = nil
        fence_len = nil
      end
    elseif fc then
      in_fence = true
      fence_c = fc
      fence_len = fl
    elseif marked[i] and parse.is_parseable_task_line(line) then
      table.insert(filtered_lnums, i)
    end
  end
  lnums = filtered_lnums
  if #lnums == 0 then return {} end

  local is_top = compute_top_level(lines, lnums)

  local blocks = {}
  for _, start_lnum in ipairs(lnums) do
    if is_top[start_lnum] then
      local lvl = parse.heading_level(lines[start_lnum])
      local end_lnum = compute_subtree_end(lines, start_lnum, lvl)

      local block_lines = {}
      for k = start_lnum, end_lnum do
        table.insert(block_lines, lines[k])
      end
      table.insert(blocks, {
        file = file,
        start_lnum = start_lnum,
        end_lnum = end_lnum,
        lines = block_lines,
      })
    end
  end
  return blocks
end

return M
