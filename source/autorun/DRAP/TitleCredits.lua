-- DRAP/TitleCredits.lua
-- The Archipelago lettering and a credits line drawn over the title screen.
--
-- Drawn from the frame callback (the lettering as filled rectangles, the credits as
-- a borderless, input-free ImGui window), so it needs neither a game asset nor
-- the REFramework menu to be open. It is
-- shown while the loaded scene is the title scene (s140) and no save is
-- loaded; nothing else is touched.

local Shared = require("DRAP/Shared")

local M = Shared.create_module("TitleCredits")

local LogoData = require("DRAP/TitleLogo")

local gui_mgr = M:add_singleton("gui", "app.solid.gui.GUIMaster")
local am_mgr = M:add_singleton("am", "app.solid.gamemastering.AreaManager")

local TITLE_SCENE = "s140"
local CREDITS = {
    "By Str8UpWHITE64",
    "Special thanks to Razgriz, Mr_Rippe, and Ice300",
}

-- ImGuiWindowFlags: NoTitleBar, NoResize, NoMove, NoScrollbar, NoScrollWithMouse,
-- NoCollapse, AlwaysAutoResize, NoBackground, NoSavedSettings, NoMouseInputs,
-- NoFocusOnAppearing, NoBringToFrontOnFocus, NoNav.
local FLAGS = 1 | 2 | 4 | 8 | 16 | 32 | 64 | 128 | 256 | 512 | 4096 | 8192 | 0x30000

local function on_title()
    local am = am_mgr:get()
    if not am then return false end
    local path = Shared.safe(function() return am:get_field("CurrentLevelPath") end)
    if not path then return false end
    return tostring(path):find(TITLE_SCENE, 1, true) ~= nil
end

local logged_shown = false

-- Where the logo sits, as fractions of the display height. The game's own
-- logo ends near 0.64 and the "Press" prompt starts near 0.80.
local LOGO_TOP = 0.665
local LOGO_HEIGHT = 0.10

local function draw_logo(disp, alpha)
    local cell = disp.y * LOGO_HEIGHT / LogoData.h
    local x0 = disp.x / 2 - LogoData.w * cell / 2
    local y0 = disp.y * LOGO_TOP
    local floor = math.floor
    for _, r in ipairs(LogoData.runs) do
        local x1 = floor(x0 + r[2] * cell)
        local x2 = floor(x0 + (r[2] + r[3]) * cell)
        local y1 = floor(y0 + r[1] * cell)
        local y2 = floor(y0 + (r[1] + r[5]) * cell)
        local c = r[4]
        if alpha < 1 then
            c = (floor((c >> 24) * alpha) << 24) | (c & 0xFFFFFF)
        end
        draw.filled_rect(x1, y1, x2 - x1, y2 - y1, c)
    end
end

-- Top of the first credits line. The last line's top sits at 0.955 of the height
-- at most, and always at least two line heights above 0.97, so the descenders of
-- p and g and the window's own minimum height stay on screen at any resolution.
local function credits_top(disp, line_h)
    local last = math.min(disp.y * 0.955, disp.y * 0.97 - 2 * line_h)
    return last - (#CREDITS - 1) * line_h
end

local function draw_credits(disp)
    local line_h = imgui.calc_text_size(CREDITS[1]).y
    local y = credits_top(disp, line_h)
    for i, text in ipairs(CREDITS) do
        local w = imgui.calc_text_size(text).x
        imgui.set_next_window_pos(Vector2f.new(disp.x / 2 - w / 2, y + (i - 1) * line_h))
        imgui.begin_window("##drap_title_credits" .. i, nil, FLAGS)
        imgui.push_style_var(14, Vector2f.new(0, 0))   -- no window padding
        imgui.text_colored(text, 0xFFE6E6E6)
        -- A blank line under the text: the window is sized to its contents and
        -- otherwise ends at the baseline, cutting off the bottom of p and g.
        imgui.text(" ")
        imgui.pop_style_var(1)
        imgui.end_window()
    end
end

-- The game's own logo is the PanelLogo panel of its press-start screen
-- (StartGameUI, GuiType 3). Ours follows it: drawn only while that screen is
-- open and the panel is visible, with the panel's own alpha so both fade
-- together. Four reads per frame, only on the title scene.
local GUI_START_GAME = 3

local function game_logo_alpha()
    local g = gui_mgr:get()
    if not g then return 0 end
    local ok, alpha = pcall(function()
        local ui = g:call("getGuiAny", GUI_START_GAME)
        if not ui or ui:call("get_Phase") ~= 0 or ui:call("isEnableGui") ~= true then return 0 end
        local panel = ui:get_field("PanelLogo")
        if not panel or panel:call("get_ActualVisible") ~= true then return 0 end
        local scale = panel:call("get_ColorScaleMixed")
        local a = scale and tonumber(scale.w)
        if not a or a ~= a then return 1 end
        return math.max(0, math.min(1, a))
    end)
    return ok and alpha or 0
end

-- One log line whenever the shown alpha changes by 0.1 or more, so the log shows
-- what the game's logo did (and any fade in between).
local last_logged = nil
local function note_alpha(alpha)
    if last_logged == nil or math.abs(alpha - last_logged) >= 0.1 or (alpha == 0) ~= (last_logged == 0) then
        last_logged = alpha
        M.log(string.format("game logo alpha %.2f", alpha))
    end
end

function M.on_frame()
    if not on_title() then
        logged_shown = false
        last_logged = nil
        return
    end
    local disp = imgui.get_display_size()
    if not logged_shown then
        logged_shown = true
        M.log(string.format("title screen: drawing at display %dx%d", disp.x, disp.y))
        local lh = imgui.calc_text_size(CREDITS[1]).y
        local top = credits_top(disp, lh)
        local need = top + (#CREDITS - 1) * lh + 2 * lh   -- last line's top plus two line heights
        M.log(string.format("credits layout: line_h %.1f, first top %.1f, last needs %.1f of %d, descender room %s",
            lh, top, need, disp.y, need <= disp.y * 0.97 + 0.01 and "ok" or "short"))
    end
    local alpha = game_logo_alpha()
    note_alpha(alpha)
    if alpha > 0 then draw_logo(disp, alpha) end
    draw_credits(disp)
end

M.log("TitleCredits loaded")

return M
