-- DRAP/effects/CostumeRandomizer.lua
-- Costume randomization driven by three slot-data toggles:
-- random_starting_costume / costume_chaos_mode / dlc_outfits_enabled.
-- See docs/reframework/features/costume_randomizer.md.
--
-- Body pool 0..42 (regular) or 0..62 with DLC. Body in 0..42 also rolls
-- Foot/Hat/Glasses; DLC anchor (43..62) is a full-outfit replacement so
-- the engine handles the rest of the slots itself.

local M = {}

local FRANK_CHAR    = 285212929
local CHANGER_TYPE  = "app.solid.PlayerCostumeChanger"
local PM_TYPE       = "app.solid.PlayerManager"
local AM_TYPE       = "app.solid.gamemastering.AreaManager"

-- Valid pools per slot (verified empirically via drap_costume_cycle runs).
local POOL = {
    body_regular_hi = 42,                        -- IDs 0..42
    body_dlc_hi     = 62,                        -- IDs 0..62 when DLC enabled
    foot            = { lo = 0, hi = 9 },        -- IDs 0..9
    -- Hats 0..19 except 6, 12, 13 and 18: those leave the pause-menu Frank
    -- without a head, and the game drops a costume with hat 6 on a save load
    -- ("The costume Frank was wearing has been deleted").
    hat_set         = { 0, 1, 2, 3, 4, 5, 7, 8, 9, 10, 11, 14, 15, 16, 17, 19 },
    glasses_set     = { 0, 1, 2, 3, 4, 5, 6, 7, 10 },  -- non-contiguous (0 = "no glasses")
    -- DLC bodies 47, 50, 55 and 60 carry their own cutscene joint map. After
    -- one real cutscene with any of them on, the gun aim stays about 20 degrees
    -- off until the game is restarted, so the randomizer never picks them.
    body_excluded   = { [47] = true, [50] = true, [55] = true, [60] = true },
}

local function pick_body(dlc)
    local hi = dlc and POOL.body_dlc_hi or POOL.body_regular_hi
    local ids = {}
    for i = 0, hi do
        if not POOL.body_excluded[i] then ids[#ids + 1] = i end
    end
    return ids[math.random(1, #ids)]
end

local config = {
    chaos_mode       = false,
    starting_costume = false,
    dlc_enabled      = false,
}

-- A costume trap waiting for the next area load: { name, apply }.
-- Costume traps used to dress Frank the moment they fired, and testers saw
-- random crashes from all three. The randomizer only ever changes costume on
-- an area load and has never crashed, so traps now go through the same path.
-- A queued trap REPLACES that load's random pick rather than fighting it.
local pending_trap = nil
local last_load_at = 0
-- A trap queued this soon after a load is treated as having arrived DURING
-- that transition, and waits for the next one. Dressing Frank while the game
-- is still bringing an area up is the state the traps used to crash in.
local LOAD_SETTLE_SECONDS = 5.0

local state = {
    chaos_hook_installed = false,
    starting_pending     = false,
    starting_done        = false,
    on_frame_registered  = false,
}

local Shared = require("DRAP/Shared")
local log = Shared.create_logger("CostumeRandomizer")

-- Resolve the live PlayerCostumeChanger component (or nil if Frank isn't
-- spawned yet -- e.g. during the title screen).
local function get_changer()
    local pm = sdk.get_managed_singleton(PM_TYPE)
    if not pm then return nil end
    local ok_go, go = pcall(function() return pm:call("get_CurrentPlayer") end)
    if not ok_go or not go then return nil end
    local ok_c, comp = pcall(function()
        return go:call("getComponent(System.Type)", sdk.typeof(CHANGER_TYPE))
    end)
    if not ok_c then return nil end
    return comp
end

-- Fire one part swap via the canonical CHANGER.change(charType, costume, part)
-- primitive. Wrapped in pcall so a single bad costume can't crash the run.
-- What DRAP last put on each part (0=Body 1=Foot 2=Hat 3=Glasses), for the
-- gun-raise log line below. nil until DRAP changes that part.
local worn = {}
-- When DRAP last changed a part, and how many changes so far this session.
local dressed = { at = nil, n = 0 }
-- The last body below the DLC range (0..42) Frank was seen in, whether DRAP put
-- it on or a body read found it. nil until one is known.
local last_normal_body = nil

local function fire_change(part, id)
    local changer = get_changer()
    if not changer then return false end
    local ok = pcall(function()
        changer:call("change", FRANK_CHAR, id, part)
    end)
    if ok then
        worn[part] = id; worn.naked = nil
        if part == 0 and id < 43 then last_normal_body = id end
        -- a DLC body is a whole outfit: the other parts DRAP put on are gone
        if part == 0 and id >= 43 then worn[1], worn[2], worn[3] = nil, nil, nil end
        dressed.at, dressed.n = os.clock(), dressed.n + 1
    end
    return ok
end

-- ---------------------------------------------------------------------------
-- Public API
-- ---------------------------------------------------------------------------

-- Apply one costume part. Exposed so CostumeTraps can dress Frank without a
-- second copy of the changer lookup.
-- CostumePart: 0=Body 1=Foot 2=Hat 3=Glasses 4=Watch 5=Camera 7=Outfit.
-- @return boolean false if the player isn't spawned or the swap was rejected
function M.set_part(part, id)
    return fire_change(part, id)
end

-- What DRAP last put on Frank, as text for a log line ("vanilla" when DRAP has
-- changed nothing). Plain Lua, no game calls.
function M.worn_text()
    if worn.naked then return "naked" end
    if not next(worn) then return "vanilla" end
    local function p(i) return worn[i] ~= nil and tostring(worn[i]) or "-" end
    return string.format("body=%s foot=%s hat=%s glasses=%s", p(0), p(1), p(2), p(3))
end

-- The body id the game itself holds for Frank (0..62), or nil when it cannot be
-- read. This is the truth to check before a hat or foot change: DRAP's own
-- record only knows what DRAP put on, and a DLC outfit may have come from the
-- wardrobe.
function M.body_id()
    local cm = sdk.get_managed_singleton("app.solid.CostumeManager")
    if not cm then return worn[0] end
    local ok, v = pcall(function() return cm:call("getCurrentCostume", FRANK_CHAR, 0) end)
    v = ok and tonumber(tostring(v)) or nil
    if v == nil then return worn[0] end
    if v < 43 then last_normal_body = v end
    -- the wardrobe may have changed the body since DRAP last did: keep the
    -- record (and the gun-raise log) on what Frank actually wears. Not just
    -- after DRAP's own change, which the game reports a moment late.
    if worn[0] ~= nil and worn[0] ~= v
       and (dressed.at == nil or os.clock() - dressed.at > 2) then
        worn[0] = v
        if v >= 43 then worn[1], worn[2], worn[3] = nil, nil, nil end
    end
    return v
end

-- The last non-DLC body Frank was known to wear, or nil.
function M.last_normal_body()
    return last_normal_body
end

-- True when Frank exists and can be dressed. Traps use this to decline and be
-- re-banked rather than firing into a title screen.
function M.player_ready()
    return get_changer() ~= nil
end

-- Strip Frank to his boxers. The engine's own call, so it handles every slot
-- at once rather than needing a body/foot/hat combination.
-- @return boolean false if the player isn't spawned
function M.set_naked()
    local changer = get_changer()
    if not changer then return false end
    local ok = pcall(function()
        changer:call("change2Naked(app.solid.CharacterDefine.CharacterType)",
            FRANK_CHAR)
    end)
    if ok then
        worn = { naked = true }
        dressed.at, dressed.n = os.clock(), dressed.n + 1
    end
    return ok
end

-- Pick + apply a random outfit. Returns true if attempted, false if the
-- player isn't spawned yet.
function M.do_random_swap()
    if not get_changer() then
        return false
    end

    -- 1. Body pick.
    local body = pick_body(config.dlc_enabled)
    fire_change(0, body)

    if body >= 43 then
        -- DLC anchor: engine swaps the other slots itself.
        log(string.format("Random outfit (DLC anchor): body=%d", body))
        return true
    end

    -- 2. Regular body: also randomize accessories.
    local foot    = math.random(POOL.foot.lo, POOL.foot.hi)
    local hat     = POOL.hat_set[math.random(1, #POOL.hat_set)]
    local glasses = POOL.glasses_set[math.random(1, #POOL.glasses_set)]
    fire_change(1, foot)
    fire_change(2, hat)
    fire_change(3, glasses)
    log(string.format("Random outfit: body=%d foot=%d hat=%d glasses=%d",
        body, foot, hat, glasses))
    return true
end

-- Install the area-load hook on AreaManager.onLoadMapEvent. Idempotent.
-- Serves BOTH chaos mode and costume traps, so it is installed whenever
-- either needs it -- a trap has to work with chaos mode off.
local function install_chaos_hook()
    if state.chaos_hook_installed then return true end
    local td = sdk.find_type_definition(AM_TYPE)
    if not td then log("AreaManager type missing"); return false end
    local m = td:get_method("onLoadMapEvent")
    if not m then log("onLoadMapEvent method missing"); return false end
    sdk.hook(m,
        function(args) end,
        function(retval)
            -- A queued trap wins and consumes the load: dressing Frank in
            -- the trap costume IS this load's costume change, so a random
            -- pick would immediately undo it.
            last_load_at = os.clock()
            -- note the body Frank arrives in, so a later swap off a DLC outfit
            -- has a normal body to go back to
            pcall(M.body_id)
            if pending_trap and pending_trap.defer_one then
                -- Queued mid-transition: let this load finish untouched and
                -- dress him on the next one.
                pending_trap.defer_one = false
                log(string.format(
                    "costume trap '%s' arrived mid-transition -- holding for the next area load",
                    pending_trap.name))
                return retval
            end
            if pending_trap then
                local trap = pending_trap
                pending_trap = nil
                local ok, applied = pcall(trap.apply)
                log(string.format("costume trap '%s' applied on area load: %s",
                    trap.name, (ok and applied ~= false) and "ok" or "FAILED"))
                return retval
            end
            -- Gate on the live config flag so toggling chaos off via reload
            -- (or setup re-run) silences the hook without an unhook primitive.
            if not config.chaos_mode then return retval end
            -- The player may not be spawned for non-gameplay scenes (title,
            -- menu); do_random_swap returns early in that case.
            M.do_random_swap()
            return retval
        end)
    state.chaos_hook_installed = true
    log("area-load hook installed (AreaManager.onLoadMapEvent)")
    return true
end

--- Queue a costume trap for the next area load.
--- @param name string trap name, for the log
--- @param apply function dresses Frank; return false if it could not
--- @return boolean true once queued, so a trap is never wasted for firing
---         while Frank is between areas or on a menu. false while another trap
---         is still waiting, so the bank keeps this one and tries it later.
function M.queue_trap(name, apply)
    if pending_trap then
        log(string.format("costume trap '%s' waits -- '%s' is still queued",
            name, pending_trap.name))
        return false
    end
    pending_trap = {
        name = name,
        apply = apply,
        defer_one = (os.clock() - last_load_at) < LOAD_SETTLE_SECONDS,
    }
    -- Traps must work with chaos mode off, so make sure the hook exists.
    install_chaos_hook()
    log(string.format("costume trap '%s' queued for the next area load%s", name,
        pending_trap.defer_one and " (arrived mid-transition -- skipping one)" or ""))
    return true
end

function M.has_pending_trap()
    return pending_trap ~= nil
end

-- Cycle-tester state for the diagnostic stepper. cycle.active gates the
-- per-frame loop; cycle.next_at is an os.clock() deadline for the next swap.
local cycle = {
    active   = false,
    part     = 0,           -- 0=body, 1=foot, 2=hat, 3=glasses
    list     = {},          -- ordered list of ids to walk
    idx      = 1,
    interval = 1.0,         -- seconds
    next_at  = 0,
    label    = "",
}

local function cycle_stop(reason)
    if not cycle.active then return end
    cycle.active = false
    log(string.format("cycle stopped: %s", reason or "manual"))
end

local function cycle_step()
    if not cycle.active then return end
    if os.clock() < cycle.next_at then return end
    if cycle.idx > #cycle.list then
        cycle_stop("complete")
        return
    end
    local id = cycle.list[cycle.idx]
    log(string.format("cycle [%s] %d/%d -> id=%d",
        cycle.label, cycle.idx, #cycle.list, id))
    fire_change(cycle.part, id)
    cycle.idx = cycle.idx + 1
    cycle.next_at = os.clock() + cycle.interval
end

-- Gun-raise log line. A player saw Frank's gun point up and to the left of the
-- crosshair at some point with costume randomization on, and the costume could
-- not be told from the log. While the gun is up (PlayerActionOrderer FocusHold),
-- the gun's aim joint is sampled every 6 frames against the crosshair target,
-- and one line is logged when it comes down, so the log shows every raise,
-- good or bad:
--   to target: aim joint +Z against (target - aim joint). About 2 degrees on a
--     normal aim; large on a near target, because the gun sits beside the
--     camera.
--   vs crosshair ray: the same axis against (target - camera), the line the
--     crosshair draws, as left/up degrees. Read off a near target this is the
--     one to trust.
-- first is the reading 0.5 s into the raise, best the smallest over the raise.
-- A raise is OFF when the median crosshair-ray offset over the raise is above
-- AIM_OFF_DEG (to target only when there is no camera reading): to target
-- reads large on any near target, so it called normal close aims off.
-- Read only: a few getters per sample, nothing while the gun is down.
local AIM_OFF_DEG = 10
local aim = { up = false, frame = 0 }

local function worn_text()
    if worn.naked then return "naked" end
    local function v(p) return worn[p] ~= nil and tostring(worn[p]) or "-" end
    return string.format("body=%s foot=%s hat=%s glasses=%s", v(0), v(1), v(2), v(3))
end

local function v3(a) return a and { x = a.x, y = a.y, z = a.z } end
local function dot3(a, b) return a.x * b.x + a.y * b.y + a.z * b.z end
local function unit(a)
    local l = math.sqrt(dot3(a, a))
    if l < 1e-4 then return nil, 0 end
    return { x = a.x / l, y = a.y / l, z = a.z / l }, l
end
local function deg_between(a, b)
    return math.deg(math.acos(math.max(-1, math.min(1, dot3(a, b)))))
end
-- left (+) and up (+) of direction d seen from reference direction r
local function left_up(d, r)
    local right = unit({ x = -r.z, y = 0, z = r.x })   -- r x world up
    if not right then return 0, 0 end
    local up2 = { x = right.y * r.z - right.z * r.y, y = right.z * r.x - right.x * r.z,
                  z = right.x * r.y - right.y * r.x }
    local f, rx, ux = dot3(d, r), dot3(d, right), dot3(d, up2)
    return math.deg(math.atan(-rx, f)), math.deg(math.atan(ux, math.sqrt(f * f + rx * rx)))
end

local function camera_pos()
    local cam = sdk.get_primary_camera()
    local cgo = cam and cam:call("get_GameObject")
    local tr = cgo and cgo:call("get_Transform")
    return tr and v3(tr:call("get_Position"))
end

-- One reading of the held gun, or nil when no gun is out.
local function aim_sample(go)
    local eq = go:call("getComponent(System.Type)", sdk.typeof("app.solid.survivor.Equipment"))
    local gun = eq and eq:call("get_CurrentEquipedGun")
    if not gun then return nil end
    local m = gun:call("get_AimJointWorldMatrix")
    local tgt = v3(gun:call("getFireTargetPositionCamera", 1.0))
    if not m or not tgt then return nil end
    local z, p = unit(v3(m[2])), v3(m[3])
    if not z then return nil end
    local to_t = unit({ x = tgt.x - p.x, y = tgt.y - p.y, z = tgt.z - p.z })
    if not to_t then return nil end
    local s = { deg = deg_between(z, to_t), item = eq:call("get_CurrentEquipedItemNo") }
    local cp = camera_pos()
    local ctx = { gun = gun, cp = cp }
    if cp then
        local ray, dist = unit({ x = tgt.x - cp.x, y = tgt.y - cp.y, z = tgt.z - cp.z })
        if ray then
            s.dist = dist
            s.ray_deg = deg_between(z, ray)
            s.left, s.up = left_up(z, ray)
            ctx.ray = ray
        end
    end
    return s, ctx
end

-- What drives the aim, read once per raise while the gun is still up (the aim
-- state line below is written after it comes down): in an off raise once two
-- readings in a row are off, in a clean one at the first on-target reading from
-- 1 s, so the log has a clean baseline beside a break. All angles are degrees
-- with the same signs as the gun-raise line: left (+) and up (+) against the
-- crosshair ray (target - camera).
--   tt: the gun's target-based fire point (getFireTargetPositionTarget), as
--     bearing from the camera and distance.
--   la: the aim look-at (PlayerLookAt Main): active, blend, and the point it is
--     turning the spine toward, as bearing and distance.
--   spine yaw: each of C_Spine_00/01/02 turned against its parent (its local
--     rotation's twist about the joint axis that points up the spine), and the
--     sum. Left (+) as above. The aim look-at lets them turn 8, 10 and 12
--     degrees each side (30 together). The aim stance itself reads about -12
--     summed when clean, so read a break against the clean "aim state" line, not 0.
--   body yaw: Frank's root facing against the crosshair ray, on the floor plane.
-- Every read is guarded on its own; a failed one leaves its field out.
local function flat(v)
    return v and unit({ x = v.x, y = 0, z = v.z })
end

local function bearing_txt(cp, ray, p)
    local d = { x = p.x - cp.x, y = p.y - cp.y, z = p.z - cp.z }
    local u, l = unit(d)
    if not u then return nil end
    local lf, up = left_up(u, ray)
    return string.format("%.1f left %.1f up %.1f m", lf, up, l)
end

local function aim_diag(go, ctx)
    local cp, ray, gun = ctx.cp, ctx.ray, ctx.gun
    if not (cp and ray) then return nil end
    local parts = {}
    local ok, tt = pcall(function() return v3(gun:call("getFireTargetPositionTarget")) end)
    local txt = ok and tt and bearing_txt(cp, ray, tt)
    if txt then parts[#parts + 1] = "tt " .. txt end
    pcall(function()
        local la = go:call("getComponent(System.Type)", sdk.typeof("app.solid.PlayerLookAt"))
        local w = la and la:get_field("Main")
        if not w then return end
        local ok_on, on = pcall(function() return w:call("get_IsActiveLookAt") end)
        local _, blend = pcall(function() return w:call("get_WorkBlendRate") end)
        local t = "la " .. ((ok_on and type(on) == "boolean") and (on and "on" or "off") or "?")
        if tonumber(blend) then t = t .. string.format(", blend %.2f", tonumber(blend)) end
        local ok2, cur = pcall(function()
            return v3(w:get_field("LookAtPosition"):get_field("PositionDamping"):call("get_Current"))
        end)
        local b = ok2 and cur and bearing_txt(cp, ray, cur)
        if b then t = t .. ", " .. b end
        parts[#parts + 1] = t
    end)
    -- a failed transform read drops only the spine and body fields
    local ok_tr, tr = pcall(function() return go:call("get_Transform") end)
    if not ok_tr then tr = nil end
    pcall(function()
        local yaws = {}
        local arr = tr:call("get_Joints")
        local n = arr and arr:get_size() or 0
        for i = 0, n - 1 do
            local j = arr:get_element(i)
            local nm = j and tostring(j:call("get_Name"))
            local k = nm and nm:match("^C_Spine_0([012])$")
            if k then
                -- the joint axis nearest world up is the spine's own axis
                local best, bi, sign = 0, nil, 1
                for ai, ax in ipairs({ "get_AxisX", "get_AxisY", "get_AxisZ" }) do
                    local a = v3(j:call(ax))
                    if a and math.abs(a.y) > best then best, bi, sign = math.abs(a.y), ai, a.y < 0 and -1 or 1 end
                end
                local q = j:call("get_LocalRotation")
                if bi and q then
                    local c = ({ q.x, q.y, q.z })[bi] * sign
                    local y = math.deg(2 * math.atan(c, q.w))
                    if y > 180 then y = y - 360 elseif y < -180 then y = y + 360 end
                    yaws[tonumber(k) + 1] = y
                end
            end
        end
        if yaws[1] and yaws[2] and yaws[3] then
            parts[#parts + 1] = string.format("spine yaw %.1f/%.1f/%.1f (local 00/01/02), sum %.1f",
                yaws[1], yaws[2], yaws[3], yaws[1] + yaws[2] + yaws[3])
        end
    end)
    local ok3, rf = pcall(function() return flat(v3(tr:call("get_WorldMatrix")[2])) end)
    local rayf = flat(ray)
    if ok3 and rf and rayf then parts[#parts + 1] = string.format("body yaw %.1f", (left_up(rf, rayf))) end
    if #parts == 0 then return nil end
    return table.concat(parts, "; ")
end

local function aim_line()
    local f, b, l = aim.first, aim.best, aim.last
    local dressed_txt = dressed.at
        and string.format("dressed %.0f s ago (change %d)", os.clock() - dressed.at, dressed.n)
        or "not dressed yet"
    local line = string.format(
        "gun raised %.1f s, item %s: %s, %s; aim to target %.1f deg at 0.5 s, best %.1f, last %.1f",
        os.clock() - aim.since, tostring(f.item), worn_text(), dressed_txt, f.deg, b.deg, l.deg)
    if f.ray_deg then
        line = line .. string.format(
            "; vs crosshair ray %.1f deg (%.1f left, %.1f up), target %.1f m",
            f.ray_deg, f.left, f.up, f.dist)
    end
    return line
end

local function median(t)
    if #t == 0 then return nil end
    local c = {}
    for i, v in ipairs(t) do c[i] = v end
    table.sort(c)
    return c[math.floor((#c + 1) / 2)]
end

-- What the aim looks like from the inside, for the next time it goes wrong: the special-control status and unsteady
-- timer, the three lower spine joints' local rotation (angle off identity), the joint map in use, and whether the
-- spine bend's centre-of-gravity joint is Frank's own joint of that name. Written once per raise end, and only when
-- it changed since the last one or the raise was off with a weapon in hand, so a normal session adds a few lines.
local aim_state_sig = nil
local aim_bad_logged = false
local aim_clean_at = nil

local function aim_state_text()
    local pm = sdk.get_managed_singleton(PM_TYPE)
    local go = pm and pm:call("get_CurrentPlayer")
    local tr = go and go:call("get_Transform")
    if not tr then return nil end
    local parts = {}
    local cond = pm:call("get_CurrentPlayerCondition")
    if cond then
        parts[#parts + 1] = string.format("status %s, unsteady %s/%s", tostring(cond:call("get_SpControlStatus")),
            tostring(cond:call("get_UnSteadyType")), tostring(cond:get_field("CurrentUnSteadyTimer")))
    end
    local own, spine = {}, {}
    local arr = tr:call("get_Joints")
    local n = arr and arr:get_size() or 0
    for i = 0, n - 1 do
        local j = arr:get_element(i)
        local nm = j and j:call("get_Name")
        if nm then
            own[tostring(nm)] = j
            if tostring(nm):match("^C_Spine_0[012]$") then
                local q = j:call("get_LocalRotation")
                spine[#spine + 1] = string.format("%s %.1f", tostring(nm):sub(-2), math.deg(2 * math.acos(math.min(1, math.abs(q.w)))))
            end
        end
    end
    if #spine > 0 then parts[#parts + 1] = "spine " .. table.concat(spine, "/") end
    local mot = go:call("getComponent(System.Type)", sdk.typeof("via.motion.Motion"))
    local jm = mot and mot:call("get_JointMap")
    local jp = jm and jm:call("get_ResourcePath")
    if jp then parts[#parts + 1] = "jmap " .. (tostring(jp):match("([^/\\]+)$") or tostring(jp)) end
    local sb = go:call("getComponent(System.Type)", sdk.typeof("app.solid.IkSpineBendController"))
    local cog = sb and sb:call("get_COG")
    if cog then
        local cn = tostring(cog:call("get_Name"))
        local mine = own[cn]
        parts[#parts + 1] = string.format("cog %s %s", cn,
            (mine and mine:get_address() == cog:get_address()) and "own" or "NOT own")
    end
    return table.concat(parts, ", ")
end

local function log_aim_state(armed_bad, diag)
    local ok, text = pcall(aim_state_text)
    if not ok or not text then
        -- the reading taken while aiming still goes in when the state after it can't be read
        if not diag then return end
        text = "state after the raise not readable"
    end
    local sig = text:gsub("%.%d", "")      -- whole degrees only decide a change
    if armed_bad then
        -- a reading from inside the raise is logged with every off raise
        if aim_bad_logged and sig == aim_state_sig and not diag then return end
        aim_bad_logged = true
        aim_clean_at = nil
        log.warn("aim state (off with a weapon): " .. text .. (diag and ("; during raise: " .. diag) or ""))
    else
        aim_bad_logged = false
        -- with a reading from inside the raise: also after an off raise and every 30 s, as a clean baseline
        local due = sig ~= aim_state_sig
            or (diag and (aim_clean_at == nil or os.clock() - aim_clean_at > 30))
        if not due then return end
        if diag then aim_clean_at = os.clock() end
        log.info("aim state: " .. text .. (diag and ("; during raise: " .. diag) or ""))
    end
    aim_state_sig = sig
end

local function watch_aim()
    aim.frame = aim.frame + 1
    if aim.frame % 6 ~= 0 then return end
    -- only for players with a costume option on (or a costume trap received)
    if not (config.chaos_mode or config.starting_costume or next(worn)) then return end
    local pm = sdk.get_managed_singleton(PM_TYPE)
    local go = pm and pm:call("get_CurrentPlayer")
    local ord = go and go:call("getComponent(System.Type)",
        sdk.typeof("app.solid.survivor.player.PlayerActionOrderer"))
    local up = ord and ord:call("get_FocusHold") == true
    if not up then
        if aim.up and aim.first then
            local line = aim_line()
            local med = median(aim.rays or {})
            local off
            if med then off = med > AIM_OFF_DEG else off = aim.best.deg > AIM_OFF_DEG end
            if off then
                if med then line = line .. string.format("; crosshair ray median %.1f deg over %d readings", med, #aim.rays) end
                log.warn(line .. " -- OFF")
            else
                log.info(line)
            end
            local armed_off = off and tostring(aim.first.item) ~= "0"
            log_aim_state(armed_off, (armed_off and (aim.diag or aim.diag1) or (not off and aim.clean_diag)) or nil)
        end
        aim.up = false
        return
    end
    if not aim.up then
        aim.up, aim.since, aim.first, aim.best, aim.last = true, os.clock(), nil, nil, nil
        aim.rays, aim.off_run, aim.diag, aim.diag1, aim.clean_diag = {}, 0, nil, nil, nil
    end
    -- let the raise motion finish before the first reading
    if os.clock() - aim.since < 0.5 then return end
    local s, ctx = aim_sample(go)
    if not s then return end
    aim.first = aim.first or s
    if not aim.best or s.deg < aim.best.deg then aim.best = s end
    aim.last = s
    if s.ray_deg then aim.rays[#aim.rays + 1] = s.ray_deg end
    -- the inside reading: from two readings in a row off the crosshair, else from the first off one (an off raise
    -- can be off by median without two misses in a row)
    if (s.ray_deg or s.deg) > AIM_OFF_DEG then aim.off_run = aim.off_run + 1 else aim.off_run = 0 end
    -- a reading that fails stays nil, so the next qualifying sample tries again
    local function reading()
        local ok, d = pcall(aim_diag, go, ctx)
        return ok and d and string.format("at %.1f s, ", os.clock() - aim.since) .. d or nil
    end
    if aim.off_run >= 1 and aim.diag1 == nil then
        aim.diag1 = reading()
    elseif aim.off_run >= 2 and aim.diag == nil then
        aim.diag = reading()
    elseif aim.off_run == 0 and aim.clean_diag == nil and os.clock() - aim.since >= 1.0 then
        aim.clean_diag = reading()
    end
end

-- Per-frame waiter that drives starting-costume application once the player
-- is spawned. Registered at module load (registering re.on_frame from within
-- another on_frame disrupts REFramework's iteration).
re.on_frame(function()
    if state.starting_pending and not state.starting_done then
        local changer = get_changer()
        if changer then
            state.starting_done    = true
            state.starting_pending = false
            log("Applying random starting costume...")
            M.do_random_swap()
        end
    end
    cycle_step()
    pcall(watch_aim)
end)

-- Another slot is another Frank: forget what DRAP put on, the last normal
-- body seen, any trap still waiting for an area load and a starting outfit
-- not yet put on. A reconnect to the same slot keeps them.
function M.reset_world()
    worn = {}
    last_normal_body = nil
    pending_trap = nil
    state.starting_pending = false
end

-- Configure from slot data. Called from AP_DRDR_main on slot-connect.
function M.setup(opts)
    opts = opts or {}
    config.chaos_mode       = opts.chaos_mode       and true or false
    config.starting_costume = opts.starting_costume and true or false
    config.dlc_enabled      = opts.dlc_enabled      and true or false
    log(string.format("setup: chaos=%s starting=%s dlc=%s",
        tostring(config.chaos_mode),
        tostring(config.starting_costume),
        tostring(config.dlc_enabled)))

    -- The load hook also reads the body Frank arrives in, which the DLC swap
    -- of the Bald Trap needs even with Chaos off. A pick it makes is still
    -- gated on chaos_mode.
    install_chaos_hook()

    if config.starting_costume and not state.starting_done then
        state.starting_pending = true
    end
end

-- Manual re-roll of the starting-costume (dev console).
function M.reroll_starting_costume()
    state.starting_done    = false
    state.starting_pending = true
end

function M.register()
    -- No-op at module load time. setup() drives behavior based on slot data.
end

_G.drap_random_outfit       = function() M.do_random_swap() end
_G.drap_costume_set_chaos   = function(b) config.chaos_mode = b and true or false
                                          if config.chaos_mode then install_chaos_hook() end
                                          log("chaos_mode = " .. tostring(config.chaos_mode)) end
_G.drap_costume_set_dlc     = function(b) config.dlc_enabled = b and true or false
                                          log("dlc_enabled = " .. tostring(config.dlc_enabled)) end

-- Reset Frank to Body=0 / Foot=0 / Hat=0 / Glasses=0 (useful for isolating
-- a costume-specific model bug from a general aim-IK / mesh issue).
_G.drap_costume_reset_vanilla = function()
    fire_change(0, 0)
    fire_change(1, 0)
    fire_change(2, 0)
    fire_change(3, 0)
    log("reset to vanilla: body=0 foot=0 hat=0 glasses=0")
end

-- Apply a specific costume part by index/id (e.g. drap_costume_set(0, 21) = body 21).
_G.drap_costume_set = function(part, id)
    part = tonumber(part); id = tonumber(id)
    if not part or not id then log("usage: drap_costume_set(part_idx, id)"); return end
    fire_change(part, id)
    log(string.format("set part=%d id=%d", part, id))
end

-- Cycle through every id for a given part, swapping once per `interval` seconds.
-- Used to identify which costume entry causes Frank to render invisible: watch
-- the screen, note the id logged when invisibility hits.
local function start_cycle(part, label, ids, interval)
    if not get_changer() then
        log("cycle: player not spawned -- enter gameplay first")
        return false
    end
    cycle.active   = true
    cycle.part     = part
    cycle.list     = ids
    cycle.idx      = 1
    cycle.interval = tonumber(interval) or 1.0
    cycle.next_at  = 0   -- fire first swap immediately
    cycle.label    = label
    log(string.format("cycle started: part=%d (%s) ids=%d..%d step=%ss",
        part, label, ids[1], ids[#ids], tostring(cycle.interval)))
    return true
end

local function range(lo, hi)
    local out = {}
    for i = lo, hi do out[#out + 1] = i end
    return out
end

-- drap_costume_cycle_bodies([interval])
-- Cycles body ids (0..42 always; 0..62 if DLC enabled). 1-second default.
-- Every id, the excluded ones too: this is the tool for finding bad ones.
_G.drap_costume_cycle_bodies = function(interval)
    local hi = config.dlc_enabled and POOL.body_dlc_hi or POOL.body_regular_hi
    start_cycle(0, "body", range(0, hi), interval)
end

-- drap_costume_roll_check([count]): rolls the body pick without applying
-- anything and logs how many picks landed on an excluded body.
_G.drap_costume_roll_check = function(count)
    count = tonumber(count) or 2000
    local bad, seen = 0, {}
    for _ = 1, count do
        local b = pick_body(config.dlc_enabled)
        if POOL.body_excluded[b] then bad = bad + 1 end
        seen[b] = true
    end
    local distinct = 0
    for _ in pairs(seen) do distinct = distinct + 1 end
    log(string.format("roll check: %d rolls, %d excluded, %d distinct bodies",
        count, bad, distinct))
end

-- drap_costume_cycle_feet([interval])
_G.drap_costume_cycle_feet = function(interval)
    start_cycle(1, "foot", range(POOL.foot.lo, POOL.foot.hi), interval)
end

-- drap_costume_cycle_hats([interval])
_G.drap_costume_cycle_hats = function(interval)
    -- every id, the excluded ones too: this is the tool for finding bad ones
    start_cycle(2, "hat", range(0, 19), interval)
end

-- drap_costume_cycle_glasses([interval])
_G.drap_costume_cycle_glasses = function(interval)
    local ids = {}
    for _, v in ipairs(POOL.glasses_set) do ids[#ids + 1] = v end
    start_cycle(3, "glasses", ids, interval)
end

-- drap_costume_cycle_stop()
_G.drap_costume_cycle_stop = function() cycle_stop("manual") end

return M
