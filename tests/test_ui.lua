-- tests/test_ui.lua — headless tests for src/ui.lua and init.lua (mocked pyro)
package.path = "./?.lua;" .. package.path
local Model = require("src.model")
local UI = require("src.ui")

local fails, total = 0, 0
local function t(name, fn)
    total = total + 1
    local ok, err = pcall(fn)
    if ok then print("ok   " .. name)
    else fails = fails + 1; print("FAIL " .. name .. ": " .. tostring(err)) end
end
local function eq(a, b, msg)
    if a ~= b then error((msg and msg .. ": " or "") .. "expected " .. tostring(b) .. ", got " .. tostring(a), 2) end
end
local function truthy(a, msg) if not a then error(msg or "expected truthy", 2) end end

local function mk(spec)
    local parts = { "D" .. (spec.D or 1), "M0", "S:" .. (spec.S or ""), "W:" .. (spec.W or "") }
    for i = 1, 4 do parts[#parts + 1] = "F" .. i .. ":" .. (spec["F" .. i] or "") end
    for i = 1, 7 do parts[#parts + 1] = "T" .. i .. ":" .. (spec["T" .. i] or "") end
    return assert(Model.deserialize(table.concat(parts, ";")))
end
local function session(spec)
    local S = UI.new_session(Model.lcg(1), spec and spec.D or 1)
    if spec then S.game = mk(spec) end
    return S
end
-- screen coordinates helpers
local function tab_xy(S, i, idx) -- a cell inside tableau card `idx` of column i
    local col = S.game.tab[i]
    local ys = UI.column_ys(col, S.rows)
    return 1 + (i - 1) * 8 + 2, (ys[idx] or UI.TAB_Y) + 0
end
local function press(S, c, r) return UI.on_mouse(S, { type = "press", button = "left", col = c, row = r }) end
local function release(S, c, r) return UI.on_mouse(S, { type = "release", button = "left", col = c, row = r }) end
local function drag(S, c, r) return UI.on_mouse(S, { type = "drag", button = "left", col = c, row = r }) end
local function click(S, c, r) press(S, c, r); release(S, c, r) end

t("layout: tableau columns are 8 wide, top row has stock/waste/4 foundations", function()
    local S = session()
    local rects = UI.layout(S.game, S.rows)
    local kinds = {}
    for _, r in ipairs(rects) do kinds[r.kind] = (kinds[r.kind] or 0) + 1 end
    eq(kinds.stock, 1); eq(kinds.found, 4)
    eq(kinds.tab, 28, "1+2+..+7 tableau cards")
    local h = UI.hit(S.game, S.rows, 2, UI.TOP_Y + 1)
    eq(h.kind, "stock")
    local f = UI.hit(S.game, S.rows, 1 + 3 * 8 + 1, UI.TOP_Y + 1)
    eq(f.kind, "found"); eq(f.i, 1)
end)

t("hit picks the topmost card of an overlapped column", function()
    local S = session{ T1 = "9Cd,8Hd,7Su,6Hu" }
    local ys = UI.column_ys(S.game.tab[1], S.rows)
    eq(UI.hit(S.game, S.rows, 3, ys[2]).idx, 2)
    eq(UI.hit(S.game, S.rows, 3, ys[4] + 3).idx, 4)
end)

t("click the stock draws; empty stock+waste says so", function()
    local S = session()
    click(S, 3, UI.TOP_Y + 2)
    eq(#S.game.waste, 1); eq(S.game.moves, 1)
    local E = session{}
    click(E, 3, UI.TOP_Y + 2)
    eq(E.msg, "Stock is empty")
end)

t("two-click move: select, then click target", function()
    local S = session{ T1 = "7Su", T2 = "6Hu" }
    local x, y = tab_xy(S, 2, 1)
    click(S, x, y)
    truthy(S.sel, "selected")
    eq(S.sel.kind, "tab")
    local tx, ty = tab_xy(S, 1, 1)
    click(S, tx, ty)
    eq(S.sel, nil)
    eq(#S.game.tab[1], 2); eq(#S.game.tab[2], 0)
end)

t("clicking the selected card again (after the double-click window) deselects", function()
    local S = session{ T1 = "7Su" }
    S.clock = function() return 100 end
    local x, y = tab_xy(S, 1, 1)
    click(S, x, y)
    S.clock = function() return 110 end
    click(S, x, y)
    eq(S.sel, nil)
    eq(S.game.moves, 0)
end)

t("double-click sends a card to its foundation", function()
    local S = session{ T1 = "KDu,AHu" }
    local x, y = tab_xy(S, 1, 2)
    click(S, x, y); click(S, x, y)
    eq(#S.game.found[2], 1)
    eq(S.sel, nil)
end)

t("double-click window via host timer hook expires", function()
    local S = session{ T1 = "AHu" }
    local pending
    S.arm = function(_, fn) pending = fn end
    local x, y = tab_xy(S, 1, 1)
    click(S, x, y)
    pending() -- 400ms passed
    click(S, x, y)
    eq(#S.game.found[2], 0, "late second click is a deselect, not auto-move")
    eq(S.sel, nil)
end)

t("illegal target clears the selection with a message", function()
    local S = session{ T1 = "9Su", T2 = "6Hu" }
    local x, y = tab_xy(S, 2, 1)
    click(S, x, y)
    local tx, ty = tab_xy(S, 1, 1)
    -- 9S is face-up and selectable, so this re-selects instead of failing
    click(S, tx, ty)
    eq(S.sel.i, 1)
    local E = session{ T1 = "9Su", S = "2Cd" }
    click(E, tab_xy(E, 1, 1))
    click(E, 1 + 3 * 8 + 2, UI.TOP_Y + 1) -- foundation slot 1 (empty): 9S refused
    eq(E.msg, "Illegal move"); eq(E.sel, nil)
end)

t("waste -> tableau by clicks", function()
    local S = session{ W = "6Hu", T1 = "7Cu" }
    click(S, 1 * 8 + 2, UI.TOP_Y + 2)  -- waste
    truthy(S.sel and S.sel.kind == "waste")
    click(S, tab_xy(S, 1, 1))
    eq(#S.game.waste, 0); eq(#S.game.tab[1], 2)
end)

t("drag and drop moves a whole valid stack", function()
    local S = session{ T1 = "9Su,8Hu,7Cu", T2 = "TDu" }
    local ys = UI.column_ys(S.game.tab[1], S.rows)
    local px, py = 3, ys[1]            -- grab the 9 (3-card run)
    press(S, px, py)
    truthy(S.drag)
    drag(S, 11, 12)
    drag(S, 11, 14)
    truthy(S.drag.moved)
    eq(#S.game.tab[1], 3, "nothing moves until the drop")
    release(S, 11, 14)                 -- over column 2
    eq(#S.game.tab[1], 0); eq(#S.game.tab[2], 4)
    eq(S.drag, nil)
end)

t("drag a card to the foundation and a bad drop leaves the game alone", function()
    local S = session{ T1 = "KDu,AHu", T2 = "QSu" }
    local x, y = tab_xy(S, 1, 2)
    press(S, x, y); drag(S, 1 + 4 * 8 + 2, UI.TOP_Y + 2); release(S, 1 + 4 * 8 + 2, UI.TOP_Y + 2)
    eq(#S.game.found[2], 1)
    local B = session{ T1 = "KDu", T2 = "QSu" }
    local bx, by = tab_xy(B, 2, 1)
    press(B, bx, by); drag(B, 30, 30); release(B, 30, 30)
    eq(#B.game.tab[2], 1); eq(B.msg, "Dropped nowhere")
end)

t("pressing a face-down card does nothing", function()
    local S = session{ T1 = "9Cd,5Hu" }
    local ys = UI.column_ys(S.game.tab[1], S.rows)
    click(S, 3, ys[1])
    eq(S.sel, nil); eq(S.drag, nil)
end)

t("keys: u undo, n new game, 1/3 draw mode, space draw, q quit", function()
    local S = session()
    UI.on_key(S, " ")
    eq(S.game.moves, 1)
    UI.on_key(S, "u")
    eq(S.game.moves, 0); eq(#S.game.waste, 0)
    UI.on_key(S, "u"); eq(S.msg, "Nothing to undo")
    UI.on_key(S, "3"); eq(S.game.draw, 3)
    UI.on_key(S, "1"); eq(S.game.draw, 1)
    local before = Model.serialize(S.game)
    UI.on_key(S, "n")
    truthy(Model.serialize(S.game) ~= before, "new shuffle")
    eq(#S.game.stock, 24)
    UI.on_key(S, "q"); eq(S.quit, true)
end)

t("f auto-finishes only when everything is face-up", function()
    local S = session{ T1 = "9Cd,AHu" }
    UI.on_key(S, "f"); eq(S.msg, "Flip every card first")
    local W = session{ T1 = "AHu", T2 = "ASu" }
    UI.on_key(W, "f")
    eq(Model.found_count(W.game), 2)
end)

t("keyboard cursor: arrows + Enter select and move a card", function()
    local S = session{ T1 = "7Su", T2 = "6Hu" }
    UI.on_key(S, "RIGHT")            -- cursor wakes on column 1
    UI.on_key(S, "RIGHT")            -- column 2
    UI.on_key(S, "ENTER")            -- select 6H
    truthy(S.sel and S.sel.i == 2)
    UI.on_key(S, "LEFT")             -- column 1
    UI.on_key(S, "ENTER")            -- drop onto 7S
    eq(#S.game.tab[1], 2); eq(S.sel, nil)
end)

t("keyboard: DOWN from the top row lands on a tableau column; ESC clears", function()
    local S = session{ T1 = "7Su" }
    UI.on_key(S, "UP")               -- wakes cursor on tableau col 1
    UI.on_key(S, "UP")               -- off the top of column 1 -> stock
    eq(S.cur.slot, 1)
    UI.on_key(S, "DOWN"); eq(S.cur.slot, 7)
    UI.on_key(S, "ESC"); eq(S.cur, nil)
end)

t("render: ANSI frame contains rank/suit text, 7x7 frames and the status bar", function()
    local S = session{ T1 = "KHu", T2 = "10Su" == nil and "" or "TSu" }
    local lines = UI.plain(S)
    local text = table.concat(lines, "\n")
    truthy(text:find("K♥", 1, true), "king of hearts label")
    truthy(text:find("10♠", 1, true), "ten renders as 10")
    truthy(text:find("┌─────┐", 1, true), "card frame")
    truthy(text:find("Moves:0", 1, true), "status bar")
    eq(#lines, S.rows)
    local ansi = UI.render(S)
    truthy(ansi:find("\27%[38;5;160;48;5;255m"), "red suit on white card")
end)

t("render: draw-3 waste fans three cards; win banner shows at 52", function()
    local S = session{ D = 3, W = "2Sd,3Sd,4Hu,5Hu,6Hu" }
    local rects = UI.layout(S.game, S.rows)
    local wastes = 0
    for _, r in ipairs(rects) do if r.kind == "waste" then wastes = wastes + 1 end end
    eq(wastes, 3)
    local spec = {}
    for s = 1, 4 do
        local cs = {}
        for r = 1, 13 do cs[#cs + 1] = Model.RANK_CHARS[r] .. Model.SUIT_CHARS[s] .. "u" end
        spec["F" .. s] = table.concat(cs, ",")
    end
    local W = session(spec)
    truthy(table.concat(UI.plain(W), "\n"):find("YOU WIN", 1, true))
    eq(press(W, 3, 3), false, "board is inert after winning")
end)

t("tall columns squeeze to fit the screen (compact rank on the border)", function()
    local up = {}
    for r = 13, 1, -1 do up[#up + 1] = Model.RANK_CHARS[r] .. "Su" end
    local S = session{ T1 = "9Cd,8Cd,7Cd,6Cd,5Cd,4Cd," .. table.concat(up, ",") }
    S.rows = 40
    local ys, compact = UI.column_ys(S.game.tab[1], S.rows)
    eq(compact, true)
    truthy(ys[#ys] + 6 <= S.rows - 1, "last card still on screen")
end)

-- ── init.lua with a mocked pyro ──
local function load_init(opts)
    opts = opts or {}
    local mock = { opens = 0, writes = {}, commands = {}, closes = 0, timers = {} }
    local pyro = {
        tui = { open = function(spec) mock.opens = mock.opens + 1; mock.spec = spec; return 7 end },
        term = {
            write = function(tid, d) mock.writes[#mock.writes + 1] = d end,
            close = function(tid) mock.closes = mock.closes + 1; if mock.spec.on_close then mock.spec.on_close(tid) end end,
        },
        timer = { after = function(ms, fn) mock.timers[#mock.timers + 1] = { ms = ms, fn = fn } end },
        command = function(name, fn, desc) mock.commands[name] = fn end,
    }
    if not opts.no_mouse then
        pyro.term.on_mouse = function(tid, fn) mock.mouse = fn; return true end
    end
    local env = setmetatable({ pyro = pyro }, { __index = _G })
    package.loaded["src.ui"], package.loaded["src.model"] = nil, nil
    local chunk = assert(loadfile("init.lua"))
    setfenv(chunk, env)
    return chunk(), mock
end

t("init: registers open/draw-one/draw-three, does not auto-open", function()
    local M, mock = load_init()
    truthy(mock.commands["open"]); truthy(mock.commands["draw-one"]); truthy(mock.commands["draw-three"])
    eq(mock.opens, 0)
end)

t("init: open creates a workarea tab, subscribes to the mouse, paints; reopen reuses it", function()
    local M, mock = load_init()
    mock.commands["open"]()
    eq(mock.opens, 1); eq(mock.spec.kind, "workarea")
    truthy(mock.mouse, "on_mouse subscribed")
    truthy(#mock.writes >= 1)
    mock.commands["open"]()
    eq(mock.opens, 1, "second open focuses, does not duplicate")
end)

t("init: keyboard bytes (arrows, enter, letters) reach the game; q closes; reopen resumes", function()
    local M, mock = load_init()
    mock.commands["open"]()
    local n0 = #mock.writes
    mock.spec.on_input(7, " ")
    eq(M._s.game.moves, 1); truthy(#mock.writes > n0)
    mock.spec.on_input(7, "\27[C\27[C\r")
    truthy(M._s.cur, "cursor woke from CSI arrows")
    local moves = M._s.game.moves
    mock.spec.on_input(7, "q")
    eq(mock.closes, 1); eq(M._term_id, nil)
    mock.commands["open"]()
    eq(mock.opens, 2); eq(M._s.game.moves >= moves, true, "game state kept")
end)

t("init: mouse events route to the game", function()
    local M, mock = load_init()
    mock.commands["open"]()
    mock.mouse({ type = "press", button = "left", col = 3, row = UI.TOP_Y + 2 })
    mock.mouse({ type = "release", button = "left", col = 3, row = UI.TOP_Y + 2 })
    eq(#M._s.game.waste, 1)
end)

t("init: without pyro.term.on_mouse it still opens (keyboard only)", function()
    local M, mock = load_init{ no_mouse = true }
    mock.commands["open"]()
    eq(M._mouse_ok, false)
    truthy(table.concat(UI.plain(M._s), "\n"):find("no mouse", 1, true))
end)

t("init: draw-three opens the tab in draw-3 mode", function()
    local M, mock = load_init()
    mock.commands["draw-three"]()
    eq(M._s.game.draw, 3); eq(mock.opens, 1)
    mock.commands["draw-one"]()
    eq(M._s.game.draw, 1)
end)

print(string.format("\n%d tests, %d failed", total, fails))
os.exit(fails == 0 and 0 or 1)
