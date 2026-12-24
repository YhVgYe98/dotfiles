-- block 解析: 把 scan 切出的原始 block 转成 item 结构。
local M = {}
local date = require("md-agenda.date")

-- task 首行模式: ^#+ [c][ts] 标题
--   #+  = 任意标题级别(如 # / ## / ###)
--   c   = 单字符状态
--   ts  = 第一个方括号内容(可为空),由 date.parse_when 校验
--   标题 = 标记区后的内容,去前导空白
--   其余紧贴方括号(如 [ts-end] 完成时间戳)对解析透明,视为标题文本
-- 与 edit.lua 的 LINE_PAT 保持同步(后者多捕获一个 lead 用于回写)。
M.LINE_PAT = "^#+%s%[(.)%]%[(.-)%](.*)$"
local LINE_PAT = M.LINE_PAT

-- rg 默认 \s 是 Unicode 空白;Lua %s 只认 ASCII,这里补齐 rg 会返回的空白码点。
local UNICODE_WS = {
  "\194\133", "\194\160", "\225\154\128",
  "\226\128\128", "\226\128\129", "\226\128\130", "\226\128\131",
  "\226\128\132", "\226\128\133", "\226\128\134", "\226\128\135",
  "\226\128\136", "\226\128\137", "\226\128\138",
  "\226\128\168", "\226\128\169", "\226\128\175",
  "\226\129\159", "\227\128\128",
}

local function starts_with_whitespace(s)
  if s == "" then return false end
  if s:match("^%s") then return true end
  for _, ws in ipairs(UNICODE_WS) do
    if s:sub(1, #ws) == ws then return true end
  end
  return false
end

-- 标记区(ts + 紧贴的额外方括号)之后必须出现空白,与 scan.RG_PATTERN 保持一致。
-- rg 的贪婪 \[.*\] 会把后续方括号组(甚至方括号前的文本)吞进标记区,只要某个
-- 闭合 ] 后出现空白就视为命中;这里接受同样的形式,避免 rg 命中而 parse 丢弃。
local function marker_boundary_valid(rest)
  if starts_with_whitespace(rest) then return true end
  local open = rest:find("[", 1, true)
  if not open then return false end
  local i = open + 1
  while true do
    local close = rest:find("]", i, true)
    if not close then return false end
    if starts_with_whitespace(rest:sub(close + 1)) then return true end
    i = close + 1
  end
end

--- heading 级别(任何级别 heading,不必带 [c][ts] 标记)。
--- org 语义:heading 判定纯粹看 # 数量,与 TODO 关键字无关。
--- @param line string
--- @return number|nil  1=level-1 heading, 2=level-2, ...; 非 heading 返回 nil
function M.heading_level(line)
  local stars = line:match("^(#+)%s")
  return stars and #stars or nil
end

--- 判断一行是否为 task 首行(供 bulk_edit 检测 orphan 新 task 复用)。
--- @param line string
--- @return boolean
function M.is_task_line(line)
  local state, _, rest = line:match(LINE_PAT)
  return state ~= nil and marker_boundary_valid(rest)
end

--- 判断一行是否能被 parse_block 接受(语法 + 合法时间戳)。
--- scan.split_blocks 用它过滤 rg 命中行,避免被拒绝的父行隐藏有效子行。
--- @param line string
--- @return boolean
function M.is_parseable_task_line(line)
  local state, ts, rest = line:match(LINE_PAT)
  if state == nil then return false end
  if not marker_boundary_valid(rest) then return false end
  return date.parse_when(ts) ~= nil
end

--- 解析单个 block
--- @param block table {file, start_lnum, end_lnum, lines={...}}
--- @return table|nil item  ts 非法时返回 nil
function M.parse_block(block)
  local first = block.lines[1]
  if not first then return nil end

  local state, ts, rest = first:match(LINE_PAT)
  if not state then return nil end
  if not marker_boundary_valid(rest) then return nil end

  local when = date.parse_when(ts)
  if when == nil then return nil end

  local title = rest:match("^%s*(.*)") or ""

  local body
  if #block.lines > 1 then
    body = table.concat(block.lines, "\n", 2)
  else
    body = ""
  end

  return {
    state = state,
    title = title,
    body = body,
    when = when,
    raw = block.lines[1],
    file = block.file,
    lnum = block.start_lnum,
    col = 1,
  }
end

--- 批量解析
--- @param blocks table[]
--- @return table[] items
function M.parse_blocks(blocks)
  local out = {}
  for _, b in ipairs(blocks) do
    local item = M.parse_block(b)
    if item then table.insert(out, item) end
  end
  return out
end

return M
