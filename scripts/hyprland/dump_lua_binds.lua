-- Evaluates a Hyprland Lua config against a mock `hl` API and prints every
-- hl.bind(...) call as JSON, one object per line. Used by get_keybinds_lua.py.
--
-- Usage: lua dump_lua_binds.lua /path/to/hyprland.lua
--
-- The config runs in a sandbox: no io/os/package, only a few pure standard
-- functions. Every hl.* call other than hl.bind is a no-op, and require()
-- loads modules relative to the root config's directory, like Hyprland does.
-- A module that fails is reported as an error and skipped; the rest still load.

local root_path = arg[1]
if not root_path then
    io.stderr:write("usage: lua dump_lua_binds.lua <hyprland.lua>\n")
    os.exit(2)
end
local config_dir = root_path:match("^(.*)/[^/]*$") or "."

-- ---------------------------------------------------------------- JSON output
local proxies = setmetatable({}, { __mode = "k" })

local function json(value, depth)
    depth = depth or 0
    local t = type(value)
    if t == "nil" then return "null" end
    if t == "boolean" then return tostring(value) end
    if t == "number" then
        if value ~= value or value == math.huge or value == -math.huge then return "null" end
        if math.type and math.type(value) == "integer" then return tostring(value) end
        if value == math.floor(value) and math.abs(value) < 2^53 then return string.format("%d", value) end
        return string.format("%.14g", value)
    end
    if t == "string" then
        return '"' .. value:gsub('[%c"\\]', function(c)
            local map = { ['"'] = '\\"', ['\\'] = '\\\\', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
            return map[c] or string.format("\\u%04x", c:byte())
        end) .. '"'
    end
    if t == "function" then return '"<function>"' end
    if t ~= "table" then return '"<' .. t .. '>"' end
    if proxies[value] then return json("<" .. proxies[value] .. ">") end
    if depth > 8 then return '"<deep>"' end

    -- Array if keys are exactly 1..n
    local n, count = 0, 0
    for k in pairs(value) do
        count = count + 1
        if type(k) == "number" and k >= 1 and math.floor(k) == k and k > n then n = k end
    end
    local parts = {}
    if count > 0 and n == count then
        for i = 1, n do parts[#parts + 1] = json(value[i], depth + 1) end
        return "[" .. table.concat(parts, ",") .. "]"
    end
    local keys = {}
    for k in pairs(value) do keys[#keys + 1] = k end
    table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
    for _, k in ipairs(keys) do
        parts[#parts + 1] = json(tostring(k)) .. ":" .. json(value[k], depth + 1)
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

local function emit(obj)
    io.write(json(obj), "\n")
end

-- ------------------------------------------------------------------ mock API
-- A proxy accepts any field access and any call. Calling one returns an
-- "action" table naming the path, e.g. hl.dsp.window.move{...} ->
-- { __action = "dsp.window.move", args = { {...} } }
local function make_proxy(path)
    local proxy = {}
    proxies[proxy] = path
    return setmetatable(proxy, {
        __index = function(self, key)
            local child = make_proxy(path .. "." .. tostring(key))
            rawset(self, key, child)
            return child
        end,
        __call = function(_, ...)
            return { __action = path, args = { ... } }
        end,
    })
end

local hl = make_proxy("hl")

-- Strip the "hl." prefix from action paths: "hl.dsp.exec_cmd" -> "dsp.exec_cmd"
local function describe_action(action)
    if type(action) == "function" then
        return { kind = "function" }
    end
    if type(action) == "table" and action.__action then
        return { kind = "action", path = action.__action:gsub("^hl%.", ""), args = action.args }
    end
    if type(action) == "string" then
        -- Allow hl.bind(keys, "dispatcher args") in case the API accepts it
        return { kind = "string", value = action }
    end
    return { kind = type(action) }
end

rawset(hl, "bind", function(keys, action, opts)
    local info = debug.getinfo(2, "Sl")
    local source = info and info.source or ""
    emit({
        type = "bind",
        file = source:sub(1, 1) == "@" and source:sub(2) or source,
        line = info and info.currentline or 0,
        keys = type(keys) == "string" and keys or json(keys),
        action = describe_action(action),
        opts = type(opts) == "table" and opts or nil,
    })
end)

-- --------------------------------------------------------------- sandbox env
local env
local loaded = {}

local function load_file(path)
    local f = io.open(path, "r")
    if not f then return nil, "cannot open " .. path end
    local src = f:read("*a")
    f:close()
    if setfenv then -- Lua 5.1 / LuaJIT
        local fn, err = loadstring(src, "@" .. path)
        if fn then setfenv(fn, env) end
        return fn, err
    end
    return load(src, "@" .. path, "t", env)
end

local function file_exists(path)
    local f = io.open(path, "r")
    if f then f:close() return true end
    return false
end

local function sandbox_require(name)
    if loaded[name] ~= nil then return loaded[name] end
    local rel = tostring(name):gsub("%.", "/")
    local candidates = { config_dir .. "/" .. rel .. ".lua", config_dir .. "/" .. rel .. "/init.lua" }
    for _, path in ipairs(candidates) do
        if file_exists(path) then
            loaded[name] = true -- guard against require cycles
            local fn, err = load_file(path)
            if not fn then
                emit({ type = "error", file = path, message = tostring(err) })
                return nil
            end
            local ok, result = pcall(fn, name)
            if not ok then
                emit({ type = "error", file = path, message = tostring(result) })
                return nil
            end
            loaded[name] = result == nil and true or result
            return loaded[name]
        end
    end
    -- Not a config file (a plugin or library): hand back an inert proxy
    loaded[name] = make_proxy("require." .. tostring(name))
    return loaded[name]
end

env = {
    hl = hl,
    require = sandbox_require,
    -- pure standard library pieces only
    assert = assert, error = error, ipairs = ipairs, pairs = pairs, next = next,
    select = select, tonumber = tonumber, tostring = tostring, type = type,
    pcall = pcall, xpcall = xpcall, unpack = unpack or table.unpack,
    rawget = rawget, rawset = rawset, rawequal = rawequal, rawlen = rawlen,
    setmetatable = setmetatable, getmetatable = getmetatable,
    string = string, table = table, math = math, utf8 = utf8,
    os = { getenv = os.getenv, time = os.time, date = os.date, clock = os.clock },
    print = function() end,
}
env._G = env
-- Unknown globals (e.g. plugin tables) become inert proxies instead of errors
setmetatable(env, {
    __index = function(_, key)
        return make_proxy(tostring(key))
    end,
})

-- ---------------------------------------------------------------------- run
local fn, err = load_file(root_path)
if not fn then
    emit({ type = "error", file = root_path, message = tostring(err) })
    os.exit(1)
end
local ok, run_err = pcall(fn)
if not ok then
    emit({ type = "error", file = root_path, message = tostring(run_err) })
end
