-- nvim/test/review_spec.lua
-- 代码 review 相关配置的行为测试。
-- 运行: nvim --headless -c 'luafile test/review_spec.lua' -c 'qa!'
-- 有任何一条失败, 退出码为 1。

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
  if not cond then error(msg or "expectation failed", 2) end
end

-- 触发 VeryLazy, 让 lazy 加载 gitsigns 之类的插件
vim.api.nvim_exec_autocmds("User", { pattern = "VeryLazy" })

-- 造一个临时仓库: 已提交 x.lua, 再把第 2 行改掉
local root = vim.fn.tempname()
vim.fn.mkdir(root, "p")
local function git(...)
  local args = { "git", "-C", root, "-c", "user.name=t", "-c", "user.email=t@t", ... }
  local out = vim.fn.system(args)
  if vim.v.shell_error ~= 0 then error("git failed: " .. table.concat(args, " ") .. "\n" .. out) end
  return out
end
git("init", "-q")
vim.fn.writefile({ "a", "b", "c" }, root .. "/x.lua")
git("add", ".")
git("commit", "-qm", "init")
vim.fn.writefile({ "a", "B", "c" }, root .. "/x.lua")

vim.cmd.edit(root .. "/x.lua")
-- attach 是异步的: 等 on_attach 把键位建出来
vim.wait(5000, function() return vim.fn.maparg("]h", "n") ~= "" end, 20)

check("gitsigns 挂到 buffer", function()
  expect(vim.b.gitsigns_status_dict ~= nil, "gitsigns 未 attach")
end)

check("开启 word_diff", function()
  expect(require("gitsigns.config").config.word_diff == true, "word_diff 未开启")
end)

check("]h / [h 跳 hunk", function()
  expect(vim.fn.maparg("]h", "n") ~= "", "]h 未映射")
  expect(vim.fn.maparg("[h", "n") ~= "", "[h 未映射")
end)

check("<leader>h* 键位齐全", function()
  -- leader 是空格, 所以 lhs 实际是 " hp" 之类
  for _, k in ipairs({ " hp", " hP", " hb", " hd", " hD", " hs", " hr", " hu", " hS", " hR" }) do
    expect(vim.fn.maparg(k, "n") ~= "", "<leader>" .. k:sub(2) .. " 未映射")
  end
end)

check("hunk 跳转可用", function()
  vim.wait(5000, function()
    local ok, hunks = pcall(require("gitsigns").get_hunks, 0)
    return ok and hunks and #hunks > 0
  end, 20)
  vim.api.nvim_win_set_cursor(0, { 1, 0 })
  vim.cmd("normal ]h") -- 走真实键位, 不走函数
  vim.wait(3000, function() return vim.fn.line(".") == 2 end, 20)
  expect(vim.fn.line(".") == 2, "光标未跳到第 2 行, 实际 " .. vim.fn.line("."))
end)

check("preview_hunk_inline 生成虚拟行", function()
  vim.api.nvim_win_set_cursor(0, { 2, 0 })
  require("gitsigns").preview_hunk_inline()
  local found = vim.wait(3000, function()
    for _, m in ipairs(vim.api.nvim_buf_get_extmarks(0, -1, 0, -1, { details = true })) do
      local d = m[4] or {}
      if d.virt_lines and #d.virt_lines > 0 then return true end
    end
    return false
  end, 50)
  expect(found, "没有生成 virt_lines")
  require("gitsigns").preview_hunk_inline() -- 关掉
end)

check("diffview 可打开当前仓库", function()
  local ok = pcall(vim.cmd, "DiffviewOpen")
  expect(ok, "DiffviewOpen 失败")
  vim.wait(3000, function() return #vim.api.nvim_list_tabpages() >= 2 end, 50)
  expect(#vim.api.nvim_list_tabpages() >= 2, "没有打开 diffview 标签页")
  local function count_diff()
    local n = 0
    for _, t in ipairs(vim.api.nvim_list_tabpages()) do
      for _, w in ipairs(vim.api.nvim_tabpage_list_wins(t)) do
        if vim.wo[w].diff then n = n + 1 end
      end
    end
    return n
  end
  vim.wait(3000, function() return count_diff() >= 2 end, 50)
  expect(count_diff() >= 2, "diff 窗口不足: " .. count_diff())
  pcall(vim.cmd, "DiffviewClose")
end)

check("C buffer 设置 tags 且有 gd 兜底", function()
  local c = root .. "/m.c"
  vim.fn.writefile({ "int main(void) { return 0; }" }, c)
  vim.cmd.edit(c)
  expect(vim.bo.filetype == "c", "filetype 不是 c: " .. vim.bo.filetype)
  expect(vim.bo.tags:find("tags", 1, true) ~= nil, "tags 未设置: " .. vim.bo.tags)
  expect(vim.fn.maparg("gd", "n") ~= "", "gd 未映射")
end)

check("NVIM_NO_LINT=1 关闭 C 的 lint", function()
  local c = root .. "/n.c"
  vim.fn.writefile({ "int main(void) { return 0; }" }, c)
  local res = vim.system({
    vim.v.progpath, "--headless",
    "-c", "edit " .. c,
    "-c", "lua io.write(vim.inspect(require('lint').linters_by_ft.c))",
    "-c", "qa!",
  }, { env = { NVIM_NO_LINT = "1" } }):wait()
  expect(res.code == 0, "子进程退出码 " .. tostring(res.code))
  expect(res.stdout:find("nil", 1, true) or res.stdout:find("{}", 1, true),
    "lint 仍然启用: " .. vim.inspect(res.stdout))
end)

check("远程走内置 :connect", function()
  expect(vim.fn.exists(":connect") > 0, ":connect 不存在")
  expect(vim.fn.maparg(" rc", "n") ~= "", "<leader>rc 未映射")
  expect(vim.fn.maparg(" rs", "n") ~= "", "<leader>rs 未映射")
  expect(vim.fn.exists(":RemoteStart") == 0, "remote-nvim 仍然定义着 :RemoteStart")
end)

vim.fn.delete(root, "rf")

if #fail == 0 then
  print(("TEST PASS: %d checks"):format(pass))
else
  for _, f in ipairs(fail) do
    io.stderr:write(("TEST FAIL: %s — %s\n"):format(f[1], f[2]))
  end
  print(("TEST FAIL: %d/%d checks failed"):format(#fail, pass + #fail))
  vim.cmd("cq")
end
