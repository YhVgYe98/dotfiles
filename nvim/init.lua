-- 基础路径配置
local config_dir = vim.fn.stdpath('config')
local cache_dir = vim.fn.stdpath('cache')
local data_dir = vim.fn.stdpath('data')
local fennel_version = "1.6.1"
local fennel_name = "fennel-" .. fennel_version .. ".lua"
local fennel_path = vim.fs.joinpath(data_dir, fennel_name)
local fennel_temp_path = vim.fs.joinpath(cache_dir,
    fennel_name .. "." .. vim.fn.getpid() .. "." .. tostring(vim.uv.hrtime()) .. ".tmp")

local function ensure_dir(dir)
    if vim.fn.isdirectory(dir) == 0 then
        -- 并发首次启动时另一个 nvim 可能已创建目录;忽略 mkdir 竞态错误。
        pcall(vim.fn.mkdir, dir, "p")
    end
end

local function sweep_stale_fennel_temps()
    if vim.fn.isdirectory(cache_dir) == 0 then return end
    local handle = vim.uv.fs_scandir(cache_dir)
    if not handle then return end
    local prefix = fennel_name .. "."
    local suffix = ".tmp"
    while true do
        local name = vim.uv.fs_scandir_next(handle)
        if not name then break end
        if name:sub(1, #prefix) == prefix and name:sub(-#suffix) == suffix then
            local rest = name:sub(#prefix + 1, -#suffix - 1)
            local pid_text = rest:match("^(%d+)%.")
            local pid = pid_text and tonumber(pid_text)
            if pid and pid ~= vim.fn.getpid() then
                local ok, result, err = pcall(vim.uv.kill, pid, 0)
                local dead = (not ok)
                    or (result ~= 0 and (err == nil or tostring(err):find("ESRCH", 1, true) ~= nil))
                if dead then
                    pcall(vim.fn.delete, vim.fs.joinpath(cache_dir, name))
                end
            end
        end
    end
end

-- 下载 fennel.lua
if vim.fn.filereadable(fennel_path) == 0 then
    ensure_dir(cache_dir)
    ensure_dir(data_dir)
    sweep_stale_fennel_temps()

    local url = "https://fennel-lang.org/downloads/fennel-" .. fennel_version .. ".lua"
    print("Downloading Fennel compiler...")
    local output = vim.fn.system({ "curl", "--fail", "-L", url, "-o", fennel_temp_path })
    if vim.v.shell_error ~= 0 then
        vim.fn.delete(fennel_temp_path)
        vim.notify("Fennel download failed:\n" .. output, vim.log.levels.ERROR)
        return nil
    end

    local success, err = os.rename(fennel_temp_path, fennel_path)
    if not success then
        if vim.fn.filereadable(fennel_path) == 1 then
            -- 另一个并发实例已成功发布,丢弃本次临时文件即可。
            vim.fn.delete(fennel_temp_path)
        else
            vim.fn.delete(fennel_temp_path)
            vim.notify("Download success but failed to move file: " .. err, vim.log.levels.ERROR)
            return nil
        end
    end
    print("Fennel compiler download success!")
end

local fennel = dofile(fennel_path)

-- 配置 Fennel 搜索路径
local fnl_cfg_path = vim.fs.joinpath(config_dir, "fnl")
fennel['path'] = vim.fs.joinpath(fnl_cfg_path, "?.fnl") .. ";" .. vim.fs.joinpath(fnl_cfg_path, "?", "init.fnl")
fennel['macro-path'] = fennel.path

-- 注册 Fennel 加载器
table.insert(package.loaders or package.searchers, 1, fennel.makeSearcher({
    correlate = true, -- 出错时将 Lua 行号映射回 Fennel 行号
    useMetadata = false,
}))

-- 加载入口文件
require("init")
