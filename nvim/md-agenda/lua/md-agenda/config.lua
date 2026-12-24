-- 默认配置 + deep-merge。
local M = {}

M.defaults = {
  -- agenda 扫描的目录列表(rg 递归扫 .md)
  scan_dirs = { "~/notes" },

  -- bulk buffer orphan 新 task 在 :w 时追加到此文件。支持 strftime 模板
  capture_file = "~/notes/journal/%Y-%m-%d.md",

  -- capture 模板。键为标识,值为 {desc=, template=}
  templates = {
    default = {
      desc = "Task",
      template = "# [ ][%^{from}] %?",
    },
  },

  -- 默认状态字符: [1]=todo 用于 :MdAgenda, [2]=done 用于 :MdAgendaDone
  default_states = { " ", "x" },

  -- 浮窗日历: week_start 为 ISO 周起始(1=周一..7=周日), min_step 为分钟步长
  calendar = {
    week_start = 1,
    min_step = 5,
  },

  -- 默认键位
  keymaps = {
    task = "<leader>mt",
    agenda = "<leader>ma",
    agenda_done = "<leader>md",
    set_state = "<leader>mx",
  },
}

M._config = nil

local function warn(message)
  vim.notify("md-agenda: " .. message, vim.log.levels.WARN)
end

local function is_string_list(value)
  if type(value) ~= "table" or not vim.islist(value) then return false end
  for _, item in ipairs(value) do
    if type(item) ~= "string" or item == "" then return false end
  end
  return true
end

local function validate_options(opts)
  if type(opts) ~= "table" then
    warn("配置必须为 table,已使用默认值")
    return {}
  end
  local clean = vim.deepcopy(opts)
  if clean.scan_dirs ~= nil and not is_string_list(clean.scan_dirs) then
    warn("配置 scan_dirs 必须为字符串列表,已使用默认值")
    clean.scan_dirs = nil
  end
  if clean.capture_file ~= nil and (type(clean.capture_file) ~= "string" or clean.capture_file == "") then
    warn("配置 capture_file 必须为非空字符串,已使用默认值")
    clean.capture_file = nil
  end
  if clean.default_states ~= nil then
    local ok = is_string_list(clean.default_states)
    if ok then
      for _, state in ipairs(clean.default_states) do
        if #state ~= 1 then ok = false end
      end
    end
    if not ok then
      warn("配置 default_states 必须为单字符字符串列表,已使用默认值")
      clean.default_states = nil
    end
  end
  if clean.calendar ~= nil then
    if type(clean.calendar) ~= "table" or (vim.islist(clean.calendar) and next(clean.calendar) ~= nil) then
      warn("配置 calendar 必须为映射表,已使用默认值")
      clean.calendar = nil
    else
      local calendar = vim.deepcopy(clean.calendar)
      if calendar.week_start ~= nil then
        local value = calendar.week_start
        if type(value) ~= "number" or value % 1 ~= 0 or value < 1 or value > 7 then
          warn("配置 calendar.week_start 必须为 1..7 的整数,已使用默认值")
          calendar.week_start = nil
        end
      end
      if calendar.min_step ~= nil then
        local value = calendar.min_step
        if type(value) ~= "number" or value % 1 ~= 0 or value < 1 or value > 60 then
          warn("配置 calendar.min_step 必须为 1..60 的整数,已使用默认值")
          calendar.min_step = nil
        end
      end
      clean.calendar = calendar
    end
  end
  if clean.templates ~= nil then
    if type(clean.templates) ~= "table" or (vim.islist(clean.templates) and next(clean.templates) ~= nil) then
      warn("配置 templates 必须为映射表,已使用默认值")
      clean.templates = nil
    else
      local templates = {}
      for key, tpl in pairs(clean.templates) do
        if type(key) ~= "string" or key == "" or type(tpl) ~= "table" then
          warn(("配置 templates.%s 无效,已忽略"):format(tostring(key)))
        elseif vim.islist(tpl) and next(tpl) ~= nil then
          warn(("配置 templates.%s 必须为映射表,已忽略"):format(tostring(key)))
        elseif tpl.template ~= nil and (type(tpl.template) ~= "string" or tpl.template == "") then
          warn(("配置 templates.%s 无效,已忽略"):format(tostring(key)))
        elseif tpl.desc ~= nil and type(tpl.desc) ~= "string" then
          warn(("配置 templates.%s.desc 必须为字符串,已忽略"):format(tostring(key)))
        else
          templates[key] = tpl
        end
      end
      clean.templates = templates
    end
  end
  if clean.keymaps ~= nil then
    if type(clean.keymaps) ~= "table" or (vim.islist(clean.keymaps) and next(clean.keymaps) ~= nil) then
      warn("配置 keymaps 必须为映射表,已使用默认值")
      clean.keymaps = nil
    else
      local keymaps = {}
      for name, lhs in pairs(clean.keymaps) do
        if type(name) ~= "string" or type(lhs) ~= "string" or lhs == "" then
          warn(("配置 keymaps.%s 必须为非空字符串,已忽略"):format(tostring(name)))
        else
          keymaps[name] = lhs
        end
      end
      clean.keymaps = keymaps
    end
  end
  return clean
end

local function is_nonempty_list(value)
  return vim.islist(value) and next(value) ~= nil
end

--- deep-merge 两个表(用户覆盖默认);数组(list)选项整体替换,映射表逐 key 合并。
--- 空 table 对映射表视为空覆盖(保留默认),对列表选项仍整体替换。
local function deep_merge(t1, t2)
  for k, v in pairs(t2) do
    if type(v) == "table" and type(t1[k]) == "table"
      and not is_nonempty_list(t1[k]) and not is_nonempty_list(v) then
      deep_merge(t1[k], v)
    else
      t1[k] = v
    end
  end
  return t1
end

local function validate_merged_templates(cfg)
  if type(cfg.templates) ~= "table" then
    warn("配置 templates 必须为映射表,已使用默认值")
    cfg.templates = vim.deepcopy(M.defaults.templates)
    return
  end
  for key, tpl in pairs(cfg.templates) do
    if type(tpl) ~= "table" or type(tpl.template) ~= "string" or tpl.template == "" then
      warn(("配置 templates.%s 缺少有效 template,已忽略"):format(tostring(key)))
      cfg.templates[key] = nil
    elseif tpl.desc ~= nil and type(tpl.desc) ~= "string" then
      warn(("配置 templates.%s.desc 必须为字符串,已忽略"):format(tostring(key)))
      cfg.templates[key] = nil
    end
  end
end

--- 初始化配置。
--- @param opts table|nil 用户配置
--- @return table  最终配置
function M.setup(opts)
  local cfg = vim.deepcopy(M.defaults)
  if opts ~= nil then
    deep_merge(cfg, validate_options(opts))
    validate_merged_templates(cfg)
  end
  M._config = cfg
  return cfg
end

--- 获取当前配置(若未 setup 则返回 defaults 副本)。
--- @return table
function M.get()
  if not M._config then
    M._config = vim.deepcopy(M.defaults)
  end
  return M._config
end

return M
