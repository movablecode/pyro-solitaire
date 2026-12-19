-- init.lua — pyro-solitaire host glue: one Workarea TUI tab, commands, input
-- decoding. All rules live in src/model.lua and all drawing/input logic in
-- src/ui.lua; this file is the only one that touches the pyro API, and it also
-- loads as a plain LuaJIT chunk with a mocked `pyro` for headless tests.

local Model = require("src.model")
local UI = require("src.ui")

local M = {}

M.COLS = 64
M.ROWS = 40

M._s = nil        -- the UI session (survives closing the tab: reopen resumes)
M._term_id = nil
M._mouse_ok = false

local function session()
    if not M._s then
        M._s = UI.new_session(Model.default_rng(), 1)
        M._s.cols, M._s.rows = M.COLS, M.ROWS
        if pyro and pyro.timer and type(pyro.timer.after) == "function" then
            M._s.arm = function(ms, fn) pyro.timer.after(ms, fn) end
        end
    end
    return M._s
end

local function draw()
    if not M._term_id or not pyro or not pyro.term or not pyro.term.write then return end
    pyro.term.write(M._term_id, UI.render(session()))
end
M._draw = draw

local function close_tab()
    local tid = M._term_id
    M._term_id = nil
    session().quit, session().drag = false, nil
    if tid and pyro and pyro.term and pyro.term.close then pyro.term.close(tid) end
end

local function after_input(changed)
    if session().quit then close_tab(); return end
    if changed then draw() end
end

M._on_mouse = function(ev)
    if not M._term_id then return end
    after_input(UI.on_mouse(session(), ev))
end

local CSI = { A = "UP", B = "DOWN", C = "RIGHT", D = "LEFT" }

-- Decode raw bytes typed into the tab into key names for UI.on_key.
M._on_input = function(_tid, bytes)
    if type(bytes) ~= "string" then return end
    local changed = false
    local i = 1
    while i <= #bytes do
        local b = bytes:byte(i)
        local key
        if b == 27 then
            local final = bytes:match("^\27[%[O]([ABCD])", i)
            if final then key = CSI[final]; i = i + 3 else key = "ESC"; i = i + 1 end
        elseif b == 13 or b == 10 then key = "ENTER"; i = i + 1
        elseif b == 9 then key = "TAB"; i = i + 1
        else key = bytes:sub(i, i); i = i + 1 end
        if UI.on_key(session(), key) then changed = true end
        if session().quit then break end
    end
    after_input(changed)
end

function M.cmd_open()
    local S = session()
    if M._term_id then
        -- already open: bring it to the front when the host offers a way to
        for _, fn in ipairs({ pyro and pyro.term and pyro.term.focus, pyro and pyro.tui and pyro.tui.focus }) do
            if type(fn) == "function" then pcall(fn, M._term_id); break end
        end
        draw()
        return M._term_id
    end
    if not pyro or not pyro.tui or not pyro.tui.open then return nil end
    S.quit, S.drag = false, nil
    local tid = pyro.tui.open({
        kind = "workarea",
        title = "Solitaire",
        cols = M.COLS,
        rows = M.ROWS,
        on_input = function(id, bytes) M._on_input(id, bytes) end,
        on_resize = function(_id, cols, rows)
            UI.resize(S, cols, rows)
            draw()
        end,
        on_close = function(_id)
            M._term_id = nil
            S.drag = nil
        end,
    })
    M._term_id = tid
    if tid and pyro.term and type(pyro.term.on_mouse) == "function" then
        M._mouse_ok = pcall(pyro.term.on_mouse, tid, M._on_mouse) and true or false
    else
        M._mouse_ok = false
    end
    if not M._mouse_ok then S.msg = "no mouse: use keys" end
    if tid then pyro.term.write(tid, "\27[2J") end
    draw()
    return tid
end

function M.cmd_draw(n)
    local S = session()
    UI.on_key(S, tostring(n))
    if not M._term_id then M.cmd_open() else draw() end
end

if pyro and type(pyro.command) == "function" then
    pyro.command("open",       function() M.cmd_open() end,   "Solitaire: Open / Focus Game")
    pyro.command("draw-one",   function() M.cmd_draw(1) end,  "Solitaire: Draw-1 Mode")
    pyro.command("draw-three", function() M.cmd_draw(3) end,  "Solitaire: Draw-3 Mode")
end

return M
