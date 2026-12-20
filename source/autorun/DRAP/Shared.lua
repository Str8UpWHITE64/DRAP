-- DRAP/Shared.lua
-- Shared utilities for Dead Rising Archipelago mod
-- Consolidates common patterns used across all modules

local Logger = require("DRAP/Logger")

local Shared = {}

Shared.Logger = Logger

------------------------------------------------------------
-- Logging Factory
------------------------------------------------------------

--- Sanitizes a string for safe logging (removes binary garbage). Delegates to
--- the sink's scrubber so console and file agree on what a message looks like;
--- callers get one behaviour to reason about instead of two near-copies.
--- @param s any The value to sanitize for logging
--- @return string The sanitized string
function Shared.safe_log_string(s)
    return Logger.scrub(s)
end

--- Creates a logger for a module. The result is callable -- log("message")
--- keeps working exactly as it always has, at INFO level -- and also carries
--- one method per severity:
---
---     local log = Shared.create_logger("MyModule")
---     log("routine progress")            -- INFO, console + file
---     log.debug("only in the log file")  -- DEBUG, file only by default
---     log.warn("something looks off")    -- WARN, flushed immediately
---     log.error("that call failed: " .. tostring(err))
---
--- Everything reaches the session log file (see DRAP/Logger.lua); the console
--- shows INFO and above, which is what it showed before file logging existed.
--- @param tag string The module name to prefix log messages with
--- @return table A callable logger with .debug/.info/.warn/.error
function Shared.create_logger(tag)
    local L = Logger.LEVELS
    local logger = {
        tag   = tag,
        debug = function(msg) Logger.write(tag, L.DEBUG, msg) end,
        info  = function(msg) Logger.write(tag, L.INFO,  msg) end,
        warn  = function(msg) Logger.write(tag, L.WARN,  msg) end,
        error = function(msg) Logger.write(tag, L.ERROR, msg) end,
    }
    return setmetatable(logger, {
        __call = function(_, msg) Logger.write(tag, L.INFO, msg) end,
    })
end

--- Emits at a chosen severity through a logger that may be either a full
--- create_logger table or a bare function (helpers here accept an optional
--- `logger` argument, and callers outside this repo may still pass a plain
--- function). Falls back to a plain call when the level method is absent.
--- @param logger table|function|nil
--- @param level string "debug" | "info" | "warn" | "error"
--- @param msg any
function Shared.log_at(logger, level, msg)
    if not logger then return end
    local fn = (type(logger) == "table") and logger[level] or nil
    if fn then fn(msg) else logger(msg) end
end

------------------------------------------------------------
-- Pcall Helpers
------------------------------------------------------------

--- Generic pcall wrapper. Returns the function's first return value, or nil
--- on error. Used by modules that frequently wrap engine calls in pcall.
--- @param fn function The function to call
--- @param ... any Arguments to pass to fn
--- @return any|nil The first return value, or nil on error
function Shared.safe(fn, ...)
    local ok, v = pcall(fn, ...)
    if ok then return v end
    return nil
end

------------------------------------------------------------
-- Vector3 Helpers
------------------------------------------------------------

--- Extracts a vec3-like value (userdata Vector3f, via.vec3, or table) to a
--- plain {x, y, z} table. Returns nil for nil input.
--- @param v any A Vector3f userdata or a table with x/y/z (or [1]/[2]/[3])
--- @return table|nil A new {x, y, z} table, or nil if v is nil
function Shared.vec3_extract(v)
    if v == nil then return nil end
    if type(v) == "table" then
        return {
            x = v.x or v[1] or 0,
            y = v.y or v[2] or 0,
            z = v.z or v[3] or 0,
        }
    end
    -- Userdata: pcall each component so a bad field access doesn't propagate.
    local result = {}
    local ok_x, x = pcall(function() return v.x end)
    local ok_y, y = pcall(function() return v.y end)
    local ok_z, z = pcall(function() return v.z end)
    result.x = (ok_x and x) or 0
    result.y = (ok_y and y) or 0
    result.z = (ok_z and z) or 0
    return result
end

--- Creates a Vector3f userdata from scalars, a {x,y,z} table, or returns
--- the input unchanged if it's already userdata. Falls back to
--- sdk.create_instance("via.vec3") when Vector3f.new isn't available.
--- @param x number|table|userdata x scalar, or {x,y,z} table, or userdata
--- @param y number|nil y scalar (ignored if x is a table/userdata)
--- @param z number|nil z scalar (ignored if x is a table/userdata)
--- @return userdata|nil Vector3f userdata, or nil on failure
function Shared.vec3_create(x, y, z)
    if type(x) == "userdata" then return x end
    if type(x) == "table" then
        local t = x
        x = t.x or t[1] or 0
        y = t.y or t[2] or 0
        z = t.z or t[3] or 0
    end
    x, y, z = x or 0, y or 0, z or 0
    if Vector3f and Vector3f.new then
        local ok, vec = pcall(Vector3f.new, x, y, z)
        if ok and vec then return vec end
    end
    local td = sdk.find_type_definition("via.vec3")
    if td then
        local ok, inst = pcall(sdk.create_instance, td)
        if ok and inst then
            pcall(function() inst.x = x end)
            pcall(function() inst.y = y end)
            pcall(function() inst.z = z end)
            return inst
        end
    end
    return nil
end

--- Formats a vec3 table for log lines: "(1.23, 4.56, 7.89)".
--- @param v table|nil A {x, y, z} table
--- @return string The formatted string, or "nil" for nil input
function Shared.vec3_format(v)
    if not v then return "nil" end
    return string.format("(%.2f, %.2f, %.2f)", v.x or 0, v.y or 0, v.z or 0)
end

------------------------------------------------------------
-- Scene Metadata
------------------------------------------------------------

--- Engine scene-code -> {name, index} lookup, where index is the AreaManager
--- mAreaIndex value. Lets door modules translate between the scene path string
--- ("SCN_s100") and the engine's numeric index (256), and gives every log line
--- the area's readable name. The rows live in the "scenes" section of
--- drdr_shared.json, the one name table; nothing here is kept by hand.
---
--- The indices were read in game rather than derived: the code looks like hex
--- and mostly is, but s135 is 287 rather than 309, so the pattern cannot be
--- trusted. A scene with no index has never been entered. The Clock Tower
--- Tunnel scenes are entered by cutscene, never through a door; sb01 and sb02
--- are joined by a load zone, so no areaJump fires between them.
Shared.SCENE_INFO = {}

do
    local rows
    if type(json) == "table" or type(json) == "userdata" then
        local ok, data = pcall(json.load_file, "drdr_shared.json")
        if ok and type(data) == "table" then rows = data.scenes end
    end
    if type(rows) ~= "table" then
        Logger.error("shared", "drdr_shared.json has no scenes section; areas will log as unknown")
    else
        for _, row in ipairs(rows) do
            if row.code and row.name then
                Shared.SCENE_INFO[row.code] = { name = row.name, index = row.index }
            end
        end
    end
end

--- Reverse map: engine area index → scene code. Built once at module load.
Shared.INDEX_TO_SCENE = {}
for code, info in pairs(Shared.SCENE_INFO) do
    -- Skips entries whose index is not known yet, rather than mapping nil.
    if info.index then Shared.INDEX_TO_SCENE[info.index] = code end
end

------------------------------------------------------------
-- Safe Value Conversion
------------------------------------------------------------

--- Safely converts a managed value to integer
--- @param val any The value to convert (number, managed int64, etc.)
--- @return number|nil The integer value or nil if conversion fails
function Shared.to_int(val)
    if val == nil then return nil end
    if type(val) == "number" then return math.floor(val) end

    local ok_i64, i64 = pcall(sdk.to_int64, val)
    if not ok_i64 or i64 == nil then return nil end

    if type(i64) == "number" then return math.floor(i64) end

    local ok_g, raw = pcall(i64.get_int64, i64)
    if not ok_g or raw == nil then return nil end

    return math.floor(raw)
end

--- Plain Lua string for a value that may be a managed string.
local function to_text(input)
    if type(input) == "string" then return input end
    local str
    -- Try to convert managed string properly
    local mo = sdk.to_managed_object(input)
    if mo ~= nil then
        local ok, s = pcall(sdk.to_string, mo)
        if ok and type(s) == "string" then
            str = s
        end
    end
    return str or tostring(input)
end

--- A name as the server spelled it, for identity: cut at the first NUL and
--- stripped of control characters, but keeping every UTF-8 byte. Use this
--- (not clean_string) wherever two names must stay different, such as the
--- slot a run is filed under; clean_string would turn "A<e acute>" and
--- "A<e grave>" into the same "A".
--- @param input any The value to read
--- @return string
function Shared.raw_name(input)
    if input == nil then return "" end
    local str = to_text(input)
    local null_pos = str:find("%z")
    if null_pos then
        str = str:sub(1, null_pos - 1)
    end
    return (str:gsub("%c", ""))
end

--- Cleans a string by removing null characters, control characters, and binary garbage
--- (display and logging; not for identity, see raw_name)
--- @param input any The value to clean
--- @return string The cleaned string
function Shared.clean_string(input)
    if input == nil then return "" end
    local str = Shared.raw_name(input)

    -- Remove any remaining high-byte garbage
    str = str:gsub("[\128-\255]", "")

    return str
end

--- Sanitizes a string for use as a filename/token
--- @param s any The value to sanitize
--- @return string The sanitized string
function Shared.sanitize_token(s)
    s = Shared.clean_string(s)
    s = s:gsub("[%c\128-\255]", "")
    s = s:gsub("[^%w%-%_%.]", "_")
    s = s:gsub("_+", "_"):gsub("^_+", ""):gsub("_+$", "")
    return s
end

--- A storage key for a slot name that is unique per raw name.
--- sanitize_token is lossy ("Player 1", "Player_1" and "Player__1" all
--- become Player_1, two non-ASCII names both become empty), so any file or
--- folder named by it alone is shared by slots that differ only in
--- punctuation. This keeps the readable part and appends a hash of the raw
--- name (FNV-1a, 32 bit, pure Lua). The "~" before the hash is a character
--- sanitize_token never produces, so no name an older version filed a run
--- under (even one literally called "Sam_h3fa7357c") can equal a new key.
--- @param raw any The slot name as Shared.raw_name returns it
--- @return string e.g. "Player_1~h1a2b3c4d"
local function fnv1a(str)
    local h = 2166136261
    for i = 1, #str do
        h = ((h ~ str:byte(i)) * 16777619) & 0xFFFFFFFF
    end
    return string.format("h%08x", h)
end

function Shared.slot_key(raw)
    local str = tostring(raw == nil and "" or raw)
    local readable = Shared.sanitize_token(str):sub(1, 40):gsub("_+$", "")
    return readable .. "~" .. fnv1a(str)
end

--- The seed part of a file or folder name, unique per raw seed. A seed
--- that sanitize_token leaves alone (every numeric seed, any plain name)
--- keeps its own text, so existing files stay where they are. One it would
--- change ("run__1" and "run_1" both become run_1) gets the readable part
--- plus a hash of the raw seed, as slot_key does.
--- @param raw any The seed as the server reports it
--- @return string
function Shared.seed_key(raw)
    local str = tostring(raw == nil and "unknown" or raw)
    if Shared.seed_is_path_safe(str) then return str end
    return Shared.seed_hash_key(str)
end

local RESERVED = { con = true, prn = true, aux = true, nul = true }
for i = 1, 9 do RESERVED["com" .. i] = true; RESERVED["lpt" .. i] = true end

--- True when the seed can be a path component as written: sanitize_token
--- leaves it alone and Windows will not rewrite it. Windows drops a
--- trailing dot or space ("run." opens "run") and treats device names
--- (CON, NUL, COM1, with or without an extension) specially, so those get
--- the hashed form like any other seed the file name would change.
function Shared.seed_is_path_safe(raw)
    local str = tostring(raw == nil and "unknown" or raw)
    if Shared.sanitize_token(str) ~= str then return false end
    if str:find("[%. ]$") then return false end
    if RESERVED[(str:match("^[^%.]*") or str):lower()] then return false end
    return true
end

--- The hashed form of a seed, used even for a seed that is already safe
--- when an older file of another seed occupies its plain name.
function Shared.seed_hash_key(raw)
    local str = tostring(raw == nil and "unknown" or raw)
    local readable = Shared.sanitize_token(str):sub(1, 40):gsub("_+$", "")
    return readable .. "~" .. fnv1a(str)
end

------------------------------------------------------------
-- Managed Collection Helpers
------------------------------------------------------------

--- Gets the count/length of a managed collection
--- @param container any The managed collection
--- @return number The count, or 0 if unavailable
function Shared.get_collection_count(container)
    if container == nil then return 0 end

    -- Try get_Count (List<T>)
    local ok, count = pcall(sdk.call_object_func, container, "get_Count")
    if ok and count ~= nil then
        return Shared.to_int(count) or 0
    end

    -- Try get_Length (arrays)
    ok, count = pcall(sdk.call_object_func, container, "get_Length")
    if ok and count ~= nil then
        return Shared.to_int(count) or 0
    end

    -- Try get_size
    ok, count = pcall(sdk.call_object_func, container, "get_size")
    if ok and count ~= nil then
        return Shared.to_int(count) or 0
    end

    return 0
end

--- Gets an item from a managed collection by index
--- @param container any The managed collection
--- @param index number The zero-based index
--- @return any The item, or nil if unavailable
function Shared.get_collection_item(container, index)
    if container == nil or index == nil then return nil end

    -- Try get_Item (List<T>)
    local ok, item = pcall(sdk.call_object_func, container, "get_Item", index)
    if ok then return item end

    -- Try get_element (native arrays)
    ok, item = pcall(function() return container:get_element(index) end)
    if ok then return item end

    return nil
end

--- Iterates over a managed collection
--- @param container any The managed collection
--- @return function Iterator that yields (index, item) pairs
function Shared.iter_collection(container)
    local count = Shared.get_collection_count(container)
    local i = -1
    return function()
        i = i + 1
        if i < count then
            return i, Shared.get_collection_item(container, i)
        end
    end
end

------------------------------------------------------------
-- Field Access Helpers
------------------------------------------------------------

--- Gets a field value from an object, trying multiple field name variants
--- @param obj any The managed object
--- @param variants table Array of field names to try
--- @return any|nil The field value, or nil if not found
--- @return any|nil The field object, or nil if not found
function Shared.get_field_value(obj, variants)
    if obj == nil then return nil, nil end

    local td = obj:get_type_definition()
    if not td then return nil, nil end

    for _, name in ipairs(variants) do
        local f = td:get_field(name)
        if f ~= nil then
            local ok, v = pcall(f.get_data, f, obj)
            if ok then
                return v, f
            end
        end
    end

    return nil, nil
end

--- Safely reads a field from an object
--- @param obj any The managed object
--- @param field any The field object
--- @return any|nil The field value, or nil on error
function Shared.safe_get_field(obj, field)
    if not obj or not field then return nil end
    local ok, val = pcall(field.get_data, field, obj)
    if ok then return val end
    return nil
end

--- Gets all fields from a type definition as a plain Lua array
--- @param td any The type definition
--- @return table Array of field objects
function Shared.get_fields_array(td)
    if not td then return {} end

    local raw = td:get_fields()
    if not raw then return {} end

    local fields = {}

    -- Try List-style access
    local get_count = raw.get_Count or raw.get_size
    if get_count and raw.get_Item then
        local count = get_count(raw)
        for i = 0, count - 1 do
            fields[#fields + 1] = raw:get_Item(i)
        end
        return fields
    end

    -- Try array-style access
    local i = 1
    while raw[i] ~= nil do
        fields[#fields + 1] = raw[i]
        i = i + 1
    end

    return fields
end

------------------------------------------------------------
-- Singleton Manager
------------------------------------------------------------

--- Creates a singleton manager with automatic change detection and caching
--- @param type_name string The full type name of the singleton
--- @param logger function|nil Optional logger function
--- @return table Singleton manager object
function Shared.create_singleton_manager(type_name, logger)
    local log = logger or function() end
    local short_name = type_name:match("%.([^%.]+)$") or type_name

    local mgr = {
        type_name = type_name,
        instance = nil,
        type_def = nil,
        fields = {},
        methods = {},
        missing_warned = {},
        on_instance_changed = nil,  -- callback(old_instance, new_instance)
    }

    --- Updates the singleton reference, detecting changes
    --- @return any|nil The current singleton instance
    function mgr:update()
        local current = sdk.get_managed_singleton(self.type_name)

        if current ~= self.instance then
            local old = self.instance

            if old ~= nil and current == nil then
                log(short_name .. " destroyed (likely title screen).")
            elseif old == nil and current ~= nil then
                log(short_name .. " created (likely entering game).")
            elseif old ~= nil and current ~= nil then
                log(short_name .. " instance changed.")
            end

            self.instance = current
            self.type_def = nil
            self.fields = {}
            self.methods = {}
            self.missing_warned = {}

            if self.on_instance_changed then
                pcall(self.on_instance_changed, old, current)
            end
        end

        return self.instance
    end

    --- Gets the singleton instance (calls update internally)
    --- @return any|nil The current singleton instance
    function mgr:get()
        return self:update()
    end

    --- Gets the type definition, caching it
    --- @return any|nil The type definition
    function mgr:get_type_def()
        if self.type_def then return self.type_def end
        if not self.instance then return nil end

        local ok, td = pcall(self.instance.get_type_definition, self.instance)
        if ok and td then
            self.type_def = td
        end
        return self.type_def
    end

    --- Gets a field, caching it
    --- @param field_name string The field name
    --- @param warn_once boolean|nil Whether to warn once if missing (default true)
    --- @return any|nil The field object
    function mgr:get_field(field_name, warn_once)
        if self.fields[field_name] then
            return self.fields[field_name]
        end

        local td = self:get_type_def()
        if not td then return nil end

        local f = td:get_field(field_name)
        if f then
            self.fields[field_name] = f
            return f
        end

        if warn_once ~= false and not self.missing_warned[field_name] then
            Shared.log_at(log, "warn", "Field '" .. field_name .. "' not found on " .. short_name)
            self.missing_warned[field_name] = true
        end

        return nil
    end

    --- Gets a method, caching it
    --- @param method_name string The method name
    --- @param warn_once boolean|nil Whether to warn once if missing (default true)
    --- @return any|nil The method object
    function mgr:get_method(method_name, warn_once)
        if self.methods[method_name] then
            return self.methods[method_name]
        end

        local td = self:get_type_def()
        if not td then return nil end

        local m = td:get_method(method_name)
        if m then
            self.methods[method_name] = m
            return m
        end

        if warn_once ~= false and not self.missing_warned[method_name] then
            Shared.log_at(log, "warn", "Method '" .. method_name .. "' not found on " .. short_name)
            self.missing_warned[method_name] = true
        end

        return nil
    end

    --- Reads a field value from the singleton
    --- @param field_name string The field name
    --- @return any|nil The field value
    function mgr:read_field(field_name)
        if not self.instance then return nil end
        local f = self:get_field(field_name)
        if not f then return nil end

        local ok, val = pcall(f.get_data, f, self.instance)
        if ok then return val end
        return nil
    end

    --- Calls a method on the singleton
    --- @param method_name string The method name
    --- @param ... any Arguments to pass
    --- @return boolean Success
    --- @return any Return value or error
    function mgr:call_method(method_name, ...)
        if not self.instance then return false, "No instance" end
        local m = self:get_method(method_name)
        if not m then return false, "Method not found" end

        return pcall(m.call, m, self.instance, ...)
    end

    return mgr
end

------------------------------------------------------------
-- Frame Throttling
------------------------------------------------------------

--- Creates a frame throttle that limits how often a function runs
--- @param interval number Minimum seconds between executions
--- @return function A function that returns true if enough time has passed
function Shared.create_throttle(interval)
    local last_time = 0
    return function()
        local now = os.clock()
        if now - last_time >= interval then
            last_time = now
            return true
        end
        return false
    end
end

------------------------------------------------------------
-- JSON Helpers
------------------------------------------------------------

--- Loads JSON only if the file exists and is non-empty. json.load_file logs a
--- loud parse error for missing/empty files (reads like data loss to players),
--- so probe with io.open first.
--- @param path string The file path
--- @param logger function|nil Optional logger for errors
--- @return table|nil The parsed data, or nil if absent/empty/error
function Shared.load_json_if_exists(path, logger)
    local probe = io.open(path, "r")
    if not probe then return nil end
    local has_content = probe:read(1) ~= nil
    probe:close()
    if not has_content then return nil end
    return Shared.load_json(path, logger)
end

function Shared.load_json(path, logger)
    local data = json.load_file(path)
    if not data then
        Shared.log_at(logger, "warn", "Failed to load JSON: " .. path)
    end
    return data
end

--- Safely saves a JSON file
--- @param path string The file path
--- @param data table The data to save
--- @param indent number|nil Indentation level (default 4)
--- @param logger function|nil Optional logger for errors
--- @return boolean True if successful
function Shared.save_json(path, data, indent, logger)
    local ok = json.dump_file(path, data, indent or 4)
    if not ok then
        Shared.log_at(logger, "error", "Failed to save JSON: " .. path)
    end
    return ok
end

------------------------------------------------------------
-- Module Pattern Helper
------------------------------------------------------------

--- Creates a standard module structure with common patterns
--- @param name string The module name (for logging)
--- @return table Module with standard structure
function Shared.create_module(name)
    local log = Shared.create_logger(name)

    local mod = {
        name = name,
        log = log,
        singletons = {},
        throttle = nil,
        initialized = false,
    }

    --- Adds a singleton manager to this module
    --- @param key string A short key to reference the singleton
    --- @param type_name string The full type name
    --- @return table The singleton manager
    function mod:add_singleton(key, type_name)
        local mgr = Shared.create_singleton_manager(type_name, self.log)
        self.singletons[key] = mgr
        return mgr
    end

    --- Gets a singleton manager by key
    --- @param key string The key
    --- @return table|nil The singleton manager
    function mod:get_singleton(key)
        return self.singletons[key]
    end

    --- Sets up frame throttling for this module
    --- @param interval number Seconds between updates
    function mod:set_throttle(interval)
        self.throttle = Shared.create_throttle(interval)
    end

    --- Checks if the module should run this frame (respects throttle)
    --- @return boolean True if should run
    function mod:should_run()
        if self.throttle then
            return self.throttle()
        end
        return true
    end

    log("Module created.")
    return mod
end

------------------------------------------------------------
-- Notify Helper
------------------------------------------------------------

--- Returns a closure that fires a Notify.trap_fired toast. Lazily requires
--- DRAP/Notify on first call to avoid load-order issues at module init time;
--- caches the result so the require only runs once.
--- @return function A function (name, detail) that fires the toast
function Shared.lazy_notify_trap()
    local _notify
    return function(name, detail)
        if _notify == nil then
            local ok, mod = pcall(require, "DRAP/Notify")
            if ok and mod then _notify = mod else _notify = false end
        end
        if _notify then pcall(_notify.trap_fired, name, detail) end
    end
end

------------------------------------------------------------
-- Scene/Game State Helpers
------------------------------------------------------------

--- Checks if we're currently in gameplay (not title screen/loading)
--- Uses PlayerStatusManager.PlayerLevel as indicator
--- @return boolean True if in game
--- Is the prologue over? Jessie's flag is the reliable "the world is really
--- up" signal, and unlike game time it survives Night Mode, which parks the
--- clock at midnight on purpose and makes mDate read near zero all run.
---
--- Her flag is tri-state: nil means unreadable, which is normal inside the
--- load window and is exactly when a readiness gate should still apply. Only
--- an explicit true counts.
--- @return boolean
function Shared.past_prologue()
    local ok, SU = pcall(require, "DRAP/ScoopUnlocker")
    if not (ok and SU and SU.has_met_jessie) then return false end
    local ok2, met = pcall(SU.has_met_jessie)
    return ok2 and met == true
end

function Shared.is_in_game()
    local ps = sdk.get_managed_singleton("app.solid.PlayerStatusManager")
    if not ps then return false end

    local td = ps:get_type_definition()
    if not td then return false end

    local f = td:get_field("PlayerLevel")
    if not f then return false end

    local ok, lvl = pcall(f.get_data, f, ps)
    if not ok or lvl == nil then return false end

    return true
end

return Shared
