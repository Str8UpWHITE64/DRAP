-- TODO: since we had to shove this into its own folder, maybe split this into multiple files?

-- DRAP addition: the session logger, required before anything can fail so the
-- DLL-load path below leaves a trace in the log file rather than only in a
-- message box the player has already dismissed by the time they file a report.
local Logger = require("DRAP/Logger")

local AP = nil
local load_err = nil
for attempt = 1, 3 do
    AP, load_err = package.loadlib("lua-apclientpp.dll", "luaopen_apclientpp")
    if AP then break end
end
if not AP then
    Logger.error("AP_REF", "lua-apclientpp.dll load failed after 3 attempts: " .. tostring(load_err))
    Logger.flush()
    re.msg("[DRAP] Could not load lua-apclientpp.dll: " .. tostring(load_err) ..
           "\nMake sure the DLL from the release zip is in the game folder next to the game exe.")
    error("lua-apclientpp.dll load failed: " .. tostring(load_err))
end
Logger.info("AP_REF", "lua-apclientpp.dll loaded")

AP = AP()
local AP_REF = {}
AP_REF.AP = AP

-- You should set these values from within your mod
AP_REF.APGameName = "Dead Rising Deluxe Remaster"
AP_REF.APItemsHandling = 7 -- shouldn't need to change this
AP_REF.APTags = {} -- these are reserved for any additional tags, Lua-APClientPP is always applied, and TextOnly when relevant

AP_REF.APColors = {
    red="EE0000",
    blue="6495ED",
    green="00FF7F",
    yellow="FAFAD2",
    cyan="00EEEE",
    magenta="EE00EE",
    black="000000",
    white="FFFFFF",
    red_bg="FF0000",
    blue_bg="0000FF",
    green_bg="00FF00",
    yellow_bg="FFFF00",
    cyan_bg="00FFFF",
    magenta_bg="FF00FF",
    black_bg="000000",
    white_bg="FFFFFF"
}

local function setDefault (t, d)
	local mt = {__index = function () return d end}
	setmetatable(t, mt)
end

setDefault(AP_REF.APColors, "FFFFFF")

AP_REF.APCurrentPlayerColor = "EE00EE"
AP_REF.APOtherPlayerColor = "FAFAD2"
AP_REF.APProgessionColor = "AF99EF"
AP_REF.APUsefulColor = "6D8BE8"
AP_REF.APFillerColor = "00EEEE"
AP_REF.APTrapColor = "FA8072"
AP_REF.APLocationColor = "00FF7F"
AP_REF.APEntranceColor = "6495ED"

-- Optional defaults; you already have them in the core
AP_REF.APHost     = "archipelago.gg:12345"
AP_REF.APSlot     = "Frank"
AP_REF.APPassword = ""

-- Save redirect option (redirects saves to AP-specific folder)
AP_REF.APSaveRedirect = true

function AP_REF.HexToImguiColor(color)
	local r = string.sub(color, 1, 2)
	local g = string.sub(color, 3, 4)
	local b = string.sub(color, 5, 6)
	return tonumber("FF"..b..g..r, 16)
end

AP_REF.clientEnabled = true
AP_REF.clientDisabledMessage = ""

function AP_REF.EnableInGameClient()
    AP_REF.clientEnabled = true
    AP_REF.clientDisabledMessage = ""
end

function AP_REF.DisableInGameClient(disable_message)
    AP_REF.clientEnabled = false

    if disable_message then
        AP_REF.clientDisabledMessage = disable_message
    end
end

function AP_REF.Sanitize(val)
    -- replace a single % in a string (which is reserved in Lua) with a properly-escaped %. so %%, but we have to escape both, so %%%%
    return val:gsub("%%", "%%%%")
end

-----------------------------------

-- Utilize at your own peril
AP_REF.APClient = nil
-----------------------------------

local mainWindowVisible = true
local showMainWindow = true
local textLog = {}
local connected = false
local current_text = ""

local disconnect_client = false
-- Host to connect to on the next frame, or nil. See the Connect button.
local connect_requested = nil

-- The client is touched from ONE thread: the UpdateBehavior loop that builds
-- and polls it. The window draws on the frame thread, so anything it wants to
-- know is cached here and anything it wants to do is queued below.
--
-- It used to call APClient:get_state() straight from the frame thread -- three
-- times a frame, since the connect-hang warning asked twice more -- while the
-- update thread was constructing that same client and registering handlers on
-- it. That is a race on a client the library does not promise is thread-safe,
-- and it fits the connect freeze: intermittent, always in the moment the
-- client goes from nil to live, with the game's update thread never reaching
-- its next poll.
local cached_state = nil

-- Raised BEFORE the constructor runs and lowered after it returns.
--
-- Pressing Connect repeatedly while a connect is still in flight freezes the
-- game -- reproduced deliberately. AP_REF.APClient is not assigned until the
-- constructor returns, so a check on it alone still lets a second press
-- through and overwrites a live client, leaving the GC to destruct one whose
-- workers are mid-handshake. This latch is set in Lua first, so the second
-- press sees it.
local connect_in_progress = false
local say_queue = {}

-- DRAP change: this used to call REFramework's log.debug behind a DEBUG flag
-- that is never on, so client chatter went nowhere a player could reach it.
-- It now lands in the session log file at DEBUG, and stays off the console
-- unless Debug Mode is ticked.
local function debug_print(str)
	Logger.debug("AP_REF", str)
end

local function callback_passthrough()
	a = 1 + 1
end

local function callback_passthrough_one_arg(pass)
	debug_print(pass)
	a = 1 + 1
end

local function callback_passthrough_two_arg(pass1, pass2)
	debug_print(pass1)
	debug_print(pass2)
	a = 1 + 1
end

local function callback_passthrough_three_arg(pass1, pass2, pass3)
	debug_print(pass1)
	debug_print(pass2)
	debug_print(pass3)
	a = 1 + 1
end

local function parse_json_msg(val)
	if val["type"] ~= nil then
		local text_type = val["type"]
		local text = val["text"]
		local color = "FFFFFF"
		if text_type == "color" then
			color = AP_REF.HexToImguiColor(AP_REF.APColors[val["color"]])
		elseif text_type == "player_id" then
			if tonumber(val["text"]) == AP_REF.APClient:get_player_number() then
				color = AP_REF.APCurrentPlayerColor
			else
				color = AP_REF.APOtherPlayerColor
			end
			text = AP_REF.APClient:get_player_alias(tonumber(val["text"]))
			color = AP_REF.HexToImguiColor(color)
		elseif text_type == "player_name" then
			-- according to network docs, this only appears when individual is not slot-resolvable?
			color = AP_REF.HexToImguiColor(AP_REF.APOtherPlayerColor)
		elseif text_type == "item_id" then
			-- resolve item flags
			local flags = tonumber(val["flags"]) or 0
			if (flags & 1) > 0 then
				color = AP_REF.APProgessionColor
			elseif (flags & 2) > 0 then
				color = AP_REF.APUsefulColor
			elseif (flags & 4) > 0 then
				color = AP_REF.APTrapColor
			else
				color = AP_REF.APFillerColor
			end
			text = AP_REF.APClient:get_item_name(tonumber(val["text"]), AP_REF.APClient:get_player_game(tonumber(val["player"])))
			color = AP_REF.HexToImguiColor(color)
		elseif text_type == "item_name" then
			-- resolve item flags (0 is truthy in Lua, so compare against 0)
			local flags = tonumber(val["flags"]) or 0
			if (flags & 1) > 0 then
				color = AP_REF.APProgessionColor
			elseif (flags & 2) > 0 then
				color = AP_REF.APUsefulColor
			elseif (flags & 4) > 0 then
				color = AP_REF.APTrapColor
			else
				color = AP_REF.APFillerColor
			end
			color = AP_REF.HexToImguiColor(color)
		elseif text_type == "location_id" then
			text = AP_REF.APClient:get_location_name(tonumber(val["text"]), AP_REF.APClient:get_player_game(tonumber(val["player"])))
			color = AP_REF.HexToImguiColor(AP_REF.APLocationColor)
		elseif text_type == "location_name" then
			color = AP_REF.HexToImguiColor(AP_REF.APLocationColor)
		elseif text_type == "entrance_name" then
			color = AP_REF.HexToImguiColor(AP_REF.APEntranceColor)
		else
			color = AP_REF.HexToImguiColor(color)
		end
		return {text = text, color = color}
	else
		return {text = val["text"]}
	end
end

AP_REF.on_socket_connected = callback_passthrough
AP_REF.on_socket_error = callback_passthrough_one_arg
AP_REF.on_socket_disconnected = callback_passthrough
AP_REF.on_room_info = callback_passthrough
AP_REF.on_slot_connected = callback_passthrough_one_arg
AP_REF.on_slot_refused = callback_passthrough_one_arg
AP_REF.on_items_received = callback_passthrough_one_arg
AP_REF.on_location_info = callback_passthrough_one_arg
AP_REF.on_location_checked = callback_passthrough_one_arg
AP_REF.on_data_package_changed = callback_passthrough_one_arg
AP_REF.on_print = callback_passthrough_one_arg
AP_REF.on_print_json = callback_passthrough_two_arg
AP_REF.on_bounced = callback_passthrough_one_arg
AP_REF.on_retrieved = callback_passthrough_three_arg
AP_REF.on_set_reply = callback_passthrough_one_arg


-- DRAP change: connection lifecycle is logged above DEBUG. "Could not connect"
-- is the most common report we get, and the answer is almost always in these
-- four lines.
local function set_socket_connected_handler(callback)
	function socket_connected()
		Logger.info("AP_REF", "socket connected")
		callback()
	end
	AP_REF.APClient:set_socket_connected_handler(socket_connected)
end
local function set_socket_error_handler(callback)
	function socket_error_handler(msg)
		Logger.error("AP_REF", "socket error: " .. tostring(msg))
		callback(msg)
	end
	AP_REF.APClient:set_socket_error_handler(socket_error_handler)
end
local function set_socket_disconnected_handler(callback)
	function socket_disconnected_handler()
		Logger.warn("AP_REF", "socket disconnected")
		callback()
	end
	AP_REF.APClient:set_socket_disconnected_handler(socket_disconnected_handler)
end
local function set_room_info_handler(callback)
	function room_info_handler()
		debug_print("Room info")
		callback()

		-- What this attempt authenticates with, kept so a success saves
		-- these values even if the fields are edited while it connects.
		AP_REF._attempt = {host = AP_REF.APHost, slot = AP_REF.APSlot,
			password = AP_REF.APPassword}
		AP_REF.APClient:ConnectSlot(AP_REF.APSlot, AP_REF.APPassword, AP_REF.APItemsHandling, {"Lua-APClientPP"}, {0, 6, 3})
	end
	AP_REF.APClient:set_room_info_handler(room_info_handler)
end
-- The slot's options, kept so the tags can be rebuilt later: /damagelink
-- changes them mid-session, and the server only learns tags via
-- ConnectUpdate.
AP_REF.last_slot_data = nil
-- nil follows the slot option; true/false is the player's in-session choice.
AP_REF.damage_link_override = nil
-- Set by the game side to arm or disarm its own DamageLink pieces.
AP_REF.on_damage_link_toggled = nil
local tag_update_pending = false

-- KnockbackLink and TrapLink follow the same pattern as DamageLink: nil
-- follows the slot option, true/false is the player's in-session choice.
AP_REF.knockback_link_override = nil
AP_REF.trap_link_override = nil
AP_REF.on_knockback_link_toggled = nil
AP_REF.on_trap_link_toggled = nil

function AP_REF.knockback_link_active()
    if AP_REF.knockback_link_override ~= nil then return AP_REF.knockback_link_override end
    local sd = AP_REF.last_slot_data
    return type(sd) == "table" and sd.knockback_link == true
end

function AP_REF.trap_link_active()
    if AP_REF.trap_link_override ~= nil then return AP_REF.trap_link_override end
    local sd = AP_REF.last_slot_data
    return type(sd) == "table" and sd.trap_link == true
end

function AP_REF.damage_link_active()
    if AP_REF.damage_link_override ~= nil then return AP_REF.damage_link_override end
    local sd = AP_REF.last_slot_data
    return type(sd) == "table" and sd.damage_link == true
end

local function build_tags(slot_data)
        local tags = {"Lua-APClientPP"}

		if AP_REF.APGameName == "" then
			table.insert(tags, "TextOnly")
		end

		for i, val in ipairs(AP_REF.APTags) do
			table.insert(tags, val)
		end

        if slot_data.death_link then
            table.insert(tags, "DeathLink")
        end

        -- DamageLink's protocol tag is SharedDamage. Without it the server
        -- does not route other players' damage bounces here.
        -- DamageLink's tag carries the group on the end, so only slots in the
        -- same group hear each other. An empty group leaves it as plain
        -- SharedDamage, which is what a game without groups uses.
        if AP_REF.damage_link_active() then
            table.insert(tags, "SharedDamage"
                .. tostring(slot_data.damage_link_group or ""))
        end

        if AP_REF.knockback_link_active() then
            table.insert(tags, "KnockbackLink")
        end

        -- TrapLink's tag is exactly "TrapLink" -- the server only routes
        -- other players' trap bounces to clients that carry it.
        if AP_REF.trap_link_active() then
            table.insert(tags, "TrapLink")
        end
        return tags
end

--- Turn DamageLink on or off for this session. The tag change goes out on
--- the next frame, from the same place Say is sent, not from the UI click.
function AP_REF.set_damage_link(on)
    AP_REF.damage_link_override = (on == true)
    tag_update_pending = true
    if AP_REF.on_damage_link_toggled then
        pcall(AP_REF.on_damage_link_toggled, on == true)
    end
end

--- Turn KnockbackLink on or off for this session (tag sent next frame).
function AP_REF.set_knockback_link(on)
    AP_REF.knockback_link_override = (on == true)
    tag_update_pending = true
    if AP_REF.on_knockback_link_toggled then
        pcall(AP_REF.on_knockback_link_toggled, on == true)
    end
end

--- Turn TrapLink on or off for this session (tag sent next frame).
function AP_REF.set_trap_link(on)
    AP_REF.trap_link_override = (on == true)
    tag_update_pending = true
    if AP_REF.on_trap_link_toggled then
        pcall(AP_REF.on_trap_link_toggled, on == true)
    end
end

-- The last connection the server accepted. It is what gets written as the
-- remembered host, slot and password, so a failed or cancelled attempt never
-- replaces it. Nil until a connect succeeds; SaveConfig is set further down.
local last_good = nil
local SaveConfig

local function set_slot_connected_handler(callback)
	function slot_connected_handler(slot_data)
		Logger.info("AP_REF", "slot connected: " .. tostring(AP_REF.APSlot))
		local a = AP_REF._attempt
		if a then
			last_good = {host = a.host, slot = a.slot, password = a.password}
			SaveConfig()
			Logger.info("AP_REF", "connection info saved")
		end
        AP_REF.last_slot_data = slot_data
        AP_REF.damage_link_override = nil
        AP_REF.knockback_link_override = nil
        AP_REF.trap_link_override = nil
        AP_REF.APClient:ConnectUpdate(nil, build_tags(slot_data))
		callback(slot_data)
	end
	AP_REF.APClient:set_slot_connected_handler(slot_connected_handler)
end
local function set_slot_refused_handler(callback)
	function slot_refused_handler(reasons)
        table.insert(textLog, {{text = table.concat(reasons, ", ")}})
		Logger.error("AP_REF", "slot refused: " .. table.concat(reasons, ", "))
		callback(reasons)
		disconnect_client = true
	end
	AP_REF.APClient:set_slot_refused_handler(slot_refused_handler)
end
local function set_items_received_handler(callback)
	function items_received_handler(items)
		debug_print("Items received")
		callback(items)
	end
	AP_REF.APClient:set_items_received_handler(items_received_handler)
end
local function set_location_info_handler(callback)
	function location_info_handler(items)
		debug_print("Locations info")
		callback(items)
	end
	AP_REF.APClient:set_location_info_handler(location_info_handler)
end
local function set_location_checked_handler(callback)
	function location_checked_handler(locations)
		debug_print("Locations checked")
		callback(locations)
	end
	AP_REF.APClient:set_location_checked_handler(location_checked_handler)
end
local function set_data_package_changed_handler(callback)
	function data_package_changed_handler(data_package)
		debug_print("Data package changed")
		callback(data_package)
	end
	AP_REF.APClient:set_data_package_changed_handler(data_package_changed_handler)
end
-- DRAP change: server text is recorded in the session log, not just in the
-- in-game text box that scrolls away. This is the transcript that answers
-- "did the item actually get sent?".
local function set_print_handler(callback)
	function print_handler(msg)
		Logger.info("AP_SERVER", tostring(msg))
		callback(msg)
		table.insert(textLog, {{text = msg}})
	end
	AP_REF.APClient:set_print_handler(print_handler)
end
local function set_print_json_handler(callback)
	function print_json_handler(msg, extra)
		callback(msg, extra)
		message = {}
		local flat = {}
		for i, val in ipairs(msg) do
			local part = parse_json_msg(val)
			table.insert(message, part)
			-- parse_json_msg returns {text=, color=}; text can be nil when the
			-- data package can't resolve an id yet.
			local piece = (type(part) == "table") and part.text or part
			flat[#flat + 1] = (piece ~= nil) and tostring(piece) or ""
		end
		table.insert(textLog, message)
		Logger.info("AP_SERVER", table.concat(flat))
	end
	AP_REF.APClient:set_print_json_handler(print_json_handler)
end
local function set_bounced_handler(callback)
	function bounced_handler(bounce)
		debug_print("Bounce")
		callback(bounce)
	end
	AP_REF.APClient:set_bounced_handler(bounced_handler)
end
local function set_retrieved_handler(callback)
	function retrieved_handler(map, keys, extra)
		debug_print("Retrieved")
		callback(map, keys, extra)
	end
	AP_REF.APClient:set_retrieved_handler(retrieved_handler)
end
local function set_set_reply_handler(callback)
	function set_reply_handler(message)
		debug_print("Set Reply")
		callback(message)
	end
	AP_REF.APClient:set_set_reply_handler(set_reply_handler)
end

-- "localhost" resolves to ::1 before 127.0.0.1 on Windows, and an
-- Archipelago server with host: "0.0.0.0" in host.yaml listens on IPv4 only.
-- The connect then goes to an address nothing is bound to and stalls with no
-- error, which reads as the game hanging. Loopback by name always means this
-- machine, so send it to IPv4 and skip the whole problem.
local function prefer_ipv4_loopback(host)
    if type(host) ~= "string" then return host end
    -- Match the host component only. A prefix test would rewrite the likes of
    -- "localhostings.example.com" into nonsense.
    local scheme, rest = host:match("^(%a+://)(.*)$")
    local body = rest or host
    local name, tail = body:match("^([^:/]*)(.*)$")
    if not name or name:lower() ~= "localhost" then return host end

    local fixed = (scheme or "") .. "127.0.0.1" .. (tail or "")
    Logger.info("AP_REF", string.format(
        "using %s instead of %s (localhost prefers IPv6, which an IPv4-only"
        .. " server never answers)", fixed, host))
    return fixed
end

function APConnect(host)
    -- Never build a second client over a live one. The assignment below is
    -- the only reference to the old one, so overwriting it hands a client
    -- whose workers are still running to the GC. Disconnect is the way to
    -- drop a client: it does it from the update loop, where nothing is
    -- mid-call.
    if AP_REF.APClient ~= nil or connect_in_progress then
        Logger.warn("AP_REF", "connect ignored -- already connected or connecting")
        return
    end
    connect_in_progress = true

    local uuid = ""
    host = prefer_ipv4_loopback(host)
    AP_REF.APClient = AP(uuid, AP_REF.APGameName, host)
    set_socket_connected_handler(AP_REF.on_socket_connected)
    set_socket_error_handler(AP_REF.on_socket_error)
    set_socket_disconnected_handler(AP_REF.on_socket_disconnected)
    set_room_info_handler(AP_REF.on_room_info)
    set_slot_connected_handler(AP_REF.on_slot_connected)
    set_slot_refused_handler(AP_REF.on_slot_refused)
    set_items_received_handler(AP_REF.on_items_received)
    set_location_info_handler(AP_REF.on_location_info)
    set_location_checked_handler(AP_REF.on_location_checked)
    set_data_package_changed_handler(AP_REF.on_data_package_changed)
    set_print_handler(AP_REF.on_print)
    set_print_json_handler(AP_REF.on_print_json)
    set_bounced_handler(AP_REF.on_bounced)
    set_retrieved_handler(AP_REF.on_retrieved)
    set_set_reply_handler(AP_REF.on_set_reply)

    table.insert(textLog, {{ text = "Connecting..." }})
    Logger.info("AP_REF", "connecting to " .. tostring(host))
    AP_REF._connect_started_at = os.clock()
    AP_REF._connect_warned = false
    connect_in_progress = false
end

local function DisplayClientCommand(line)
    local command, arg = tostring(line or ""):match("^%s*(%S*)%s*(.-)%s*$")
    command = (command or ""):lower()
    arg = (arg or ""):lower()
	if command == "help" then
		table.insert(textLog, {{text = "/help - this list"}})
		table.insert(textLog, {{text = "/damagelink [on|off] - share damage with the multiworld; no argument toggles"}})
		table.insert(textLog, {{text = "/knockbacklink [on|off] - share knockbacks with the multiworld; no argument toggles"}})
		table.insert(textLog, {{text = "/traplink [on|off] - trade traps with the multiworld; no argument toggles"}})
	elseif command == "damagelink" then
        local on
        if arg == "on" then on = true
        elseif arg == "off" then on = false
        elseif arg == "" then on = not AP_REF.damage_link_active()
        else
            table.insert(textLog, {{text = "Usage: /damagelink [on|off]"}})
            return
        end
        AP_REF.set_damage_link(on)
        table.insert(textLog, {{text = "DamageLink " .. (on and "on" or "off")
            .. (AP_REF.APClient and " -- tags updated" or "")}})
	elseif command == "knockbacklink" or command == "traplink" then
        local is_trap = (command == "traplink")
        local label = is_trap and "TrapLink" or "KnockbackLink"
        local current = is_trap and AP_REF.trap_link_active() or AP_REF.knockback_link_active()
        local on
        if arg == "on" then on = true
        elseif arg == "off" then on = false
        elseif arg == "" then on = not current
        else
            table.insert(textLog, {{text = "Usage: /" .. command .. " [on|off]"}})
            return
        end
        if is_trap then AP_REF.set_trap_link(on) else AP_REF.set_knockback_link(on) end
        table.insert(textLog, {{text = label .. " " .. (on and "on" or "off")
            .. (AP_REF.APClient and " -- tags updated" or "")}})
	else
		table.insert(textLog, {{text = "Could not identify command "..command.."."}})
	end
end


-- I had a hard time reading this the way it was, so I restructured it a bit when I was trying to fix it. 
local function main_menu()
	if mainWindowVisible then
		imgui.set_next_window_size(Vector2f.new(600, 300), 4)
		if showMainWindow then
			showMainWindow = imgui.begin_window("Archipelago Client for REFramework", showMainWindow, nil)
		else
			imgui.begin_window("Archipelago REFramework", nil, nil)
		end

        if not AP_REF.clientEnabled then
            imgui.text(AP_REF.clientDisabledMessage or "Disabled by game.")
            return
        end

        -- Connection status indicator
        do
            local status_text, status_color
            if AP_REF.APClient == nil then
                status_text = "Disconnected"
                status_color = 0xFF0000FF      -- red
            else
                local state = cached_state
                if state == AP.State.SLOT_CONNECTED then
                    status_text = "Connected"
                    status_color = 0xFF00FF00  -- green
                elseif state == AP.State.DISCONNECTED then
                    status_text = "Disconnected"
                    status_color = 0xFF0000FF  -- red
                else
                    status_text = "Connecting..."
                    status_color = 0xFFFFFF00  -- yellow
                end
            end
            imgui.text("Status: ")
            imgui.same_line()
            imgui.text_colored(status_text, status_color)
        end

		local size = imgui.get_window_size()
        local foo = ""
        imgui.push_item_width(0.001) 
        imgui.input_text("Host:", foo) 
        imgui.same_line()
        imgui.push_item_width(size.x / 5)

                -- Odd way of having the GUI since Host is attached to "Slot" and "Slot" to "Password" etc
		-- Host Input  
		changed, hostname = imgui.input_text("Slot:", AP_REF.APHost)
		if changed then
			AP_REF.APHost = hostname
		end

		imgui.same_line()

		-- Slotname Input
		changed, slotname = imgui.input_text("Password:", AP_REF.APSlot)
		if changed then
			AP_REF.APSlot = slotname
		end

		imgui.same_line()

		-- Password Input
		changed, pass = imgui.input_text(" ", AP_REF.APPassword)
		if changed then
			AP_REF.APPassword = pass
		end

		imgui.same_line()

		-- Connect/Disconnect Buttons
		if connected then
			if imgui.button("Disconnect") then
                disconnect_client = true
                table.insert(textLog, {{ text = "Disconnected." }})
			end
		elseif AP_REF.APClient ~= nil or connect_requested or connect_in_progress then
			-- Connecting: offer a way out rather than a button that builds a
			-- second client over the one still coming up.
			imgui.text("Connecting...")
			imgui.same_line()
			if imgui.button("Cancel") then
				disconnect_client = true
				table.insert(textLog, {{ text = "Connect canceled." }})
			end
		else
			if imgui.button("Connect") then
				-- Deferred to the frame loop, the way Disconnect already is.
				-- Building the client here builds it inside REFramework's UI
				-- draw, with its locks held, and the client spawns worker
				-- threads as it comes up.
				connect_requested = AP_REF.APHost
			end
		end

		imgui.same_line()

		-- Save Redirect Checkbox
		local save_changed, save_val = imgui.checkbox("Redirect Saves", AP_REF.APSaveRedirect)
		if save_changed then
			AP_REF.APSaveRedirect = save_val
			if not save_val then
				-- Clear redirect immediately when disabled
				if _G.AP and _G.AP.SaveSlot and _G.AP.SaveSlot.clear_redirect then
					_G.AP.SaveSlot.clear_redirect()
				end
			end
		end

		imgui.pop_item_width()
		imgui.separator()

		-- Chat Log Display
		imgui.begin_child_window("ScrollRegion", Vector2f.new(size.x-5, size.y-55), true, 0)
		imgui.push_style_var(14, Vector2f.new(0,0))

		for i, value in ipairs(textLog) do
			for _, val in ipairs(value) do
                if val["color"] == nil then
                    val["color"] = AP_REF.HexToImguiColor("FFFFFF")
                end
                imgui.text_colored(AP_REF.Sanitize(val["text"]), val["color"])
				imgui.same_line()
			end
			imgui.new_line()
		end

		-- Auto-scroll logic
		if imgui.get_scroll_y() >= imgui.get_scroll_max_y() then
			imgui.set_scroll_here_y(1.0)
		end

		imgui.pop_style_var()
		imgui.end_child_window()

        -- Input Box & Send Button
		imgui.text("Text Input:")
		imgui.same_line()
		imgui.push_item_width((size.x / 4) * 3)
		changed, input = imgui.input_text("", current_text)
		if changed then
			current_text = input
		end

		imgui.same_line()

		-- Send Button
		if imgui.button("Send") then
			if current_text and current_text ~= "" then
                -- A leading slash is a client command, not chat.
                if current_text:sub(1, 1) == "/" then
                    DisplayClientCommand(current_text:sub(2))
                else
				    table.insert(say_queue, current_text)
                end
				current_text = "" -- Clear input after sending
			end
		end

		imgui.pop_item_width()
		imgui.end_window()
	end
end

function SaveConfig()
    config = {}
    config["APCurrentPlayerColor"] = AP_REF.APCurrentPlayerColor
    config["APOtherPlayerColor"] = AP_REF.APOtherPlayerColor
    config["APProgessionColor"] = AP_REF.APProgessionColor
    config["APUsefulColor"] = AP_REF.APUsefulColor
    config["APFillerColor"] = AP_REF.APFillerColor
    config["APTrapColor"] = AP_REF.APTrapColor
    config["APLocationColor"] = AP_REF.APLocationColor
    config["APEntranceColor"] = AP_REF.APEntranceColor

    -- store last connection settings so they're restored on game relaunch
    -- Once a connect has succeeded, the typed fields are not written: a
    -- wrong address that never connected must not replace the good one.
    config["APHost"] = last_good and last_good.host or AP_REF.APHost
    config["APSlot"] = last_good and last_good.slot or AP_REF.APSlot
    config["APPassword"] = last_good and last_good.password or AP_REF.APPassword

    -- save redirect option
    config["APSaveRedirect"] = AP_REF.APSaveRedirect

    if not json.dump_file("AP_REF.json", config, 4) then
        Logger.error("AP_REF", "AP_REF.json config could not be saved")
    end
end

local function ReadConfig()
    config = json.load_file("AP_REF.json")
    if config ~= nil then
        if config["APCurrentPlayerColor"] ~= nil then
            AP_REF.APCurrentPlayerColor = config["APCurrentPlayerColor"]
        end
        if config["APOtherPlayerColor"] ~= nil then
            AP_REF.APOtherPlayerColor = config["APOtherPlayerColor"]
        end
        if config["APProgessionColor"] ~= nil then
            AP_REF.APProgessionColor = config["APProgessionColor"]
        end
        if config["APUsefulColor"] ~= nil then
            AP_REF.APUsefulColor = config["APUsefulColor"]
        end
        if config["APFillerColor"] ~= nil then
            AP_REF.APFillerColor = config["APFillerColor"]
        end
        if config["APTrapColor"] ~= nil then
            AP_REF.APTrapColor = config["APTrapColor"]
        end
        if config["APLocationColor"] ~= nil then
            AP_REF.APLocationColor = config["APLocationColor"]
        end
		if config["APEntranceColor"] ~= nil then
			AP_REF.APEntranceColor = config["APEntranceColor"]
		end

        -- save last connection settings so we can restore them when the game is closed and reopened
        if config["APHost"] ~= nil then
			AP_REF.APHost = config["APHost"]
		end
        if config["APSlot"] ~= nil then
			AP_REF.APSlot = config["APSlot"]
		end
        if config["APPassword"] ~= nil then
			AP_REF.APPassword = config["APPassword"]
		end

        -- save redirect option
        if config["APSaveRedirect"] ~= nil then
            AP_REF.APSaveRedirect = config["APSaveRedirect"]
        end
    else
        SaveConfig()
    end
end

-- A connect that never completes used to leave "connecting to" as the last
-- line in the log with no further sign of life. Say so once instead.
local CONNECT_WARN_SECONDS = 10.0

local function warn_if_connect_is_hanging()
	if not AP_REF._connect_started_at or AP_REF._connect_warned then return end
	if cached_state and cached_state > 0 then
		AP_REF._connect_started_at = nil
		return
	end
	if (os.clock() - AP_REF._connect_started_at) < CONNECT_WARN_SECONDS then return end
	AP_REF._connect_warned = true
	Logger.info("AP_REF", string.format(
		"still not connected after %.0fs -- check the server is up and that"
		.. " the address matches how it is listening (netstat -ano | find"
		.. " \"%s\")", CONNECT_WARN_SECONDS, tostring(AP_REF.APHost or "?")))
	table.insert(textLog, {{ text = "Still connecting -- see the DRAP log." }})
end

re.on_frame(function()
	pcall(warn_if_connect_is_hanging)
	if mainWindowVisible then
		main_menu()
	end
end)


re.on_draw_ui(function()
	changed, showWindow = imgui.checkbox("Show Archipelago Client UI", showMainWindow)
	if changed then
		showMainWindow = showWindow
	end
end)

re.on_script_reset(function()
	AP_REF.APClient = nil
	cached_state = nil
	collectgarbage("collect")
	disconnect_client = false
end)

ReadConfig()

re.on_pre_application_entry("UpdateBehavior", function() 
    --main loop access
	if reframework:is_drawing_ui() and showMainWindow then
		mainWindowVisible = true
	else
		mainWindowVisible = false
	end
	if connect_requested then
		local host = connect_requested
		connect_requested = nil
		APConnect(host)
	end
	if disconnect_client then
		AP_REF.APClient = nil
		cached_state = nil
		collectgarbage("collect")
		disconnect_client = false
	elseif AP_REF.APClient ~= nil then
		cached_state = AP_REF.APClient:get_state()
		connected = cached_state ~= AP.State.DISCONNECTED
		for i = 1, #say_queue do
			pcall(AP_REF.APClient.Say, AP_REF.APClient, say_queue[i])
			say_queue[i] = nil
		end
        if tag_update_pending and cached_state == AP.State.SLOT_CONNECTED then
            tag_update_pending = false
            local tags = build_tags(AP_REF.last_slot_data or {})
            local ok = pcall(AP_REF.APClient.ConnectUpdate, AP_REF.APClient, nil, tags)
            Logger.info("AP_REF", "ConnectUpdate tags: " .. table.concat(tags, " ")
                .. (ok and "" or " (failed)"))
        end
		AP_REF.APClient:poll()
	else
		connected = false
		cached_state = nil
	end
end)

re.on_config_save(function()
    SaveConfig()
end)

return AP_REF