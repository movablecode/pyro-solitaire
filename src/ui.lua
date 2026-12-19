-- src/ui.lua — rendering + input for pyro-solitaire. Uses only src/model.lua;
-- it never touches the pyro API (init.lua owns all host glue), so the whole
-- thing runs under plain LuaJIT for tests.
--
--   local S = UI.new_session(rng, draw)      -- a session wraps one game
--   UI.render(S)            -> ANSI string for the whole screen
--   UI.on_mouse(S, ev)      -> true if the screen changed
--   UI.on_key(S, key)       -> true if the screen changed   (key names below)
--
-- The UI reads the model and only ever produces model actions.

-- "src.model" works both in pyro (plugin root is on package.path) and in
-- tests run from the repo root; the bare name "model" is avoided on purpose:
-- another plugin may already have claimed it in the shared main VM.
local Model = require("src.model")

local UI = {}

-- ───────────────────────── geometry ─────────────────────────

UI.CARD_W = 7
UI.CARD_H = 7
UI.PITCH = 8      -- card width + 1 gap
UI.TOP_Y = 2      -- first row of stock/waste/foundations
UI.TAB_Y = 10     -- first row of the tableau
UI.MIN_COLS = 7 * UI.PITCH - 1

-- piles on the top row: stock = slot 1, waste = slot 2, foundations = slots 4..7
local function slot_x(slot) return 1 + (slot - 1) * UI.PITCH end

local function top_rect(kind, i, slot, extra)
    local r = { kind = kind, i = i, x = slot_x(slot), y = UI.TOP_Y, w = UI.CARD_W, h = UI.CARD_H }
    if extra then for k, v in pairs(extra) do r[k] = v end end
    return r
end

-- Row offsets of every card in a tableau column. Face-down cards take 1 row,
-- face-up cards 2 (border + rank line); when the column would run off the
-- screen face-up cards squeeze to 1 and the rank moves onto the border line.
-- Returns ys (absolute row of each card), compact (bool).
function UI.column_ys(col, rows)
    local avail = (rows or 40) - 1 - UI.TAB_Y + 1 -- last row is the status bar
    local function total(up_step)
        local n = 0
        for k = 1, #col - 1 do n = n + (col[k].up and up_step or 1) end
        return n + UI.CARD_H
    end
    local up_step, compact = 2, false
    if total(2) > avail then up_step, compact = 1, true end
    local ys, y = {}, UI.TAB_Y
    for k = 1, #col do
        ys[k] = y
        y = y + (col[k].up and up_step or 1)
    end
    return ys, compact
end

local function waste_visible(game)
    -- draw-3 fans the last (up to) three waste cards two columns apart
    local n = #game.waste
    local show = (game.draw == 3) and math.min(3, n) or math.min(1, n)
    return show
end

-- All clickable rectangles, back-to-front (later entries are on top).
function UI.layout(game, rows)
    local rects = {}
    rects[#rects + 1] = top_rect("stock", 1, 1, { idx = #game.stock })
    do
        local show = waste_visible(game)
        if show == 0 then
            rects[#rects + 1] = top_rect("waste", 1, 2, { idx = 0 })
        else
            local n = #game.waste
            for k = 1, show do
                local r = top_rect("waste", 1, 2, { idx = n - show + k, card = game.waste[n - show + k] })
                r.x = r.x + (k - 1) * 2
                if k < show then r.w = 2 end -- only the uncovered strip of buried cards
                r.top = (k == show)
                rects[#rects + 1] = r
            end
        end
    end
    for i = 1, Model.SUITS do
        local pile = game.found[i]
        rects[#rects + 1] = top_rect("found", i, 3 + i, { idx = #pile, card = pile[#pile] })
    end
    for i = 1, Model.COLS do
        local col = game.tab[i]
        local x = slot_x(i)
        if #col == 0 then
            rects[#rects + 1] = { kind = "tab", i = i, idx = 0, x = x, y = UI.TAB_Y, w = UI.CARD_W, h = UI.CARD_H }
        else
            local ys = UI.column_ys(col, rows)
            for k = 1, #col do
                local h = (k == #col) and UI.CARD_H or (ys[k + 1] - ys[k])
                rects[#rects + 1] = { kind = "tab", i = i, idx = k, x = x, y = ys[k], w = UI.CARD_W, h = h, card = col[k] }
            end
        end
    end
    return rects
end

-- Topmost rectangle under (col,row), or nil.
function UI.hit(game, rows, col, row)
    local rects = UI.layout(game, rows)
    for n = #rects, 1, -1 do
        local r = rects[n]
        if col >= r.x and col < r.x + r.w and row >= r.y and row < r.y + r.h then
            return r
        end
    end
    return nil
end

-- Can this hit be picked up?
local function selectable(game, hit)
    if not hit then return false end
    if hit.kind == "waste" then return hit.top == true and #game.waste > 0 end
    if hit.kind == "found" then return #game.found[hit.i] > 0 end
    if hit.kind == "tab" then
        local col = game.tab[hit.i]
        return hit.idx >= 1 and col[hit.idx] ~= nil and col[hit.idx].up and Model.valid_run(col, hit.idx)
    end
    return false
end

local function ptr_of(game, hit)
    if hit.kind == "tab" then
        return { kind = "tab", i = hit.i, n = #game.tab[hit.i] - hit.idx + 1, idx = hit.idx }
    end
    return { kind = hit.kind, i = hit.i, n = 1, idx = hit.idx }
end

local function same_ptr(a, b)
    return a and b and a.kind == b.kind and a.i == b.i and a.idx == b.idx
end

-- ───────────────────────── session ─────────────────────────

function UI.new_session(rng, draw)
    return {
        game = Model.new_game(rng, draw),
        rng = rng,
        cols = 64, rows = 40,
        sel = nil,      -- selected pointer {kind,i,n,idx}
        drag = nil,     -- active mouse drag
        cur = nil,      -- keyboard cursor {slot=1..13, idx=n} (nil until used)
        msg = "",
        quit = false,
        dbl = false,    -- a double-click window is open
        dbl_t = 0,
        arm = nil,      -- optional host hook: arm(ms, fn) for the double-click window
        clock = os.time,
    }
end

function UI.resize(S, cols, rows)
    S.cols = math.max(UI.MIN_COLS, tonumber(cols) or S.cols)
    S.rows = math.max(UI.TAB_Y + UI.CARD_H + 1, tonumber(rows) or S.rows)
end

local function act(S, a)
    local g, ok = Model.apply(S.game, a)
    if ok then S.game = g end
    return ok
end

function UI.new_game(S)
    S.game = Model.new_game(S.rng, S.game.draw)
    S.sel, S.drag, S.msg, S.dbl = nil, nil, "New game", false
end

local function open_dbl(S)
    S.dbl = true
    S.dbl_t = S.clock()
    if S.arm then S.arm(400, function() S.dbl = false end) end
end

local function dbl_active(S)
    if not S.dbl then return false end
    if S.arm then return true end
    return (S.clock() - S.dbl_t) <= 1
end

local function target_of(hit)
    if hit.kind == "tab" or hit.kind == "found" then return { kind = hit.kind, i = hit.i } end
    return nil
end

-- A plain click (press+release without drag, or Enter) on `hit`.
local function click(S, hit)
    local g = S.game
    S.msg = ""
    if not hit then S.sel = nil; return end
    if hit.kind == "stock" then
        S.sel = nil
        if not act(S, { t = "draw" }) then S.msg = "Stock is empty" end
        return
    end
    if S.sel then
        local p = ptr_of(g, hit)
        if same_ptr(S.sel, p) then
            local was_dbl = dbl_active(S)
            local from = S.sel
            S.sel, S.dbl = nil, false
            if was_dbl then
                if not act(S, { t = "to_found", from = from }) then S.msg = "No foundation move" end
            end
            return
        end
        local to = target_of(hit)
        if to and act(S, { t = "move", from = S.sel, to = to }) then
            S.sel, S.dbl = nil, false
            return
        end
        if selectable(g, hit) then
            S.sel = p; open_dbl(S)
        else
            S.sel = nil; S.msg = "Illegal move"
        end
        return
    end
    if selectable(g, hit) then
        S.sel = ptr_of(g, hit)
        open_dbl(S)
    end
end

-- ───────────────────────── input: mouse ─────────────────────────

local function clamp(v, lo, hi) return math.max(lo, math.min(hi, v)) end

-- ev: { type = press|drag|release|wheel, col, row, button } (pyro.term.on_mouse)
function UI.on_mouse(S, ev)
    if type(ev) ~= "table" then return false end
    local col, row = math.floor(tonumber(ev.col) or 1), math.floor(tonumber(ev.row) or 1)
    local g = S.game

    if ev.type == "press" and ev.button == "left" then
        if Model.is_won(g) then return false end
        local hit = UI.hit(g, S.rows, col, row)
        if hit and selectable(g, hit) then
            S.drag = {
                hit = hit, from = ptr_of(g, hit),
                gx = col - hit.x, gy = row - hit.y,
                col = col, row = row, press_col = col, press_row = row, moved = false,
            }
            S.cur = nil
        else
            S.cur = nil
            click(S, hit)
        end
        return true
    elseif ev.type == "drag" then
        local d = S.drag
        if not d then return false end
        if col == d.col and row == d.row then return false end
        d.col, d.row = col, row
        if col ~= d.press_col or row ~= d.press_row then d.moved = true end
        return true
    elseif ev.type == "release" then
        local d = S.drag
        if not d then return false end
        S.drag = nil
        local hit = UI.hit(g, S.rows, col, row)
        if not d.moved then
            click(S, d.hit and UI.hit(g, S.rows, d.press_col, d.press_row))
            return true
        end
        S.msg = ""
        local to = hit and target_of(hit)
        if to and not act(S, { t = "move", from = d.from, to = to }) then
            S.msg = "Illegal move"
        end
        if to == nil then S.msg = "Dropped nowhere" end
        S.sel, S.dbl = nil, false
        return true
    end
    return false
end

-- ───────────────────────── input: keyboard ─────────────────────────
-- Key names: single chars ("n","u","1","3","f","q"," "), "UP","DOWN","LEFT",
-- "RIGHT","ENTER","ESC","TAB".

-- keyboard cursor slots: 1 stock, 2 waste, 3..6 foundations, 7..13 tableau 1..7
local function cursor_hit(S)
    local g, cur = S.game, S.cur
    local slot = cur.slot
    if slot == 1 then return { kind = "stock", i = 1, idx = #g.stock, x = 1, y = UI.TOP_Y, w = 7, h = 7 } end
    if slot == 2 then
        local n = #g.waste
        return { kind = "waste", i = 1, idx = n, top = true, x = slot_x(2), y = UI.TOP_Y, w = 7, h = 7 }
    end
    if slot <= 6 then
        local i = slot - 2
        return { kind = "found", i = i, idx = #g.found[i], x = slot_x(slot - 2 + 3), y = UI.TOP_Y, w = 7, h = 7 }
    end
    local i = slot - 6
    local col = g.tab[i]
    local idx = (#col == 0) and 0 or clamp(cur.idx or #col, 1, #col)
    -- never rest on a face-down card
    while idx > 1 and not col[idx].up do idx = idx + 1 end
    if #col > 0 and idx > #col then idx = #col end
    return { kind = "tab", i = i, idx = idx, x = slot_x(i), y = UI.TAB_Y, w = 7, h = 7 }
end

local TAB_TO_TOP = { 1, 2, 2, 3, 4, 5, 6 }   -- tableau column -> cursor slot above it
local TOP_TO_TAB = { 1, 2, 4, 5, 6, 7 }        -- cursor slot 1..6 -> tableau column below it

local function first_up(col)
    for k = 1, #col do if col[k].up then return k end end
    return #col
end

function UI.on_key(S, key)
    local g = S.game
    S.msg = ""
    if key == "q" or key == "TAB" then S.quit = true; return true end
    if key == "n" then UI.new_game(S); return true end
    if key == "u" then
        S.sel, S.drag = nil, nil
        if not act(S, { t = "undo" }) then S.msg = "Nothing to undo" end
        return true
    end
    if key == "1" or key == "3" then
        local n = tonumber(key)
        if act(S, { t = "set_draw", n = n }) then S.msg = "Draw " .. n else S.msg = "Already draw " .. n end
        return true
    end
    if key == "f" then
        S.sel = nil
        if not Model.can_auto_finish(g) then S.msg = "Flip every card first"
        elseif not act(S, { t = "auto_finish" }) then S.msg = "Nothing to collect" end
        return true
    end
    if key == " " then
        S.sel = nil
        if not act(S, { t = "draw" }) then S.msg = "Stock is empty" end
        return true
    end
    if key == "ESC" then
        S.sel, S.cur, S.drag = nil, nil, nil
        return true
    end
    if key == "LEFT" or key == "RIGHT" then
        if not S.cur then S.cur = { slot = 7 }
        else S.cur = { slot = clamp(S.cur.slot + (key == "RIGHT" and 1 or -1), 1, 13) } end
        if S.cur.slot > 6 then S.cur.idx = nil end
        return true
    end
    if key == "UP" or key == "DOWN" then
        if not S.cur then S.cur = { slot = 7 }; return true end
        if S.cur.slot > 6 then
            local i = S.cur.slot - 6
            local col = g.tab[i]
            local idx = S.cur.idx or #col
            if key == "DOWN" then
                S.cur.idx = math.min(#col, idx + 1)
            elseif #col > 0 and idx > first_up(col) then
                S.cur.idx = idx - 1
            else
                S.cur = { slot = TAB_TO_TOP[i] } -- off the top of the column
            end
        elseif key == "DOWN" then
            S.cur = { slot = 6 + TOP_TO_TAB[S.cur.slot] }
        end
        return true
    end
    if key == "ENTER" then
        if not S.cur then S.cur = { slot = 7 }; return true end
        local hit = cursor_hit(S)
        if hit.kind == "tab" then
            hit.card = g.tab[hit.i][hit.idx]
        elseif hit.kind == "waste" and #g.waste == 0 then
            hit.top = false
        end
        click(S, hit)
        return true
    end
    return false
end

-- ───────────────────────── rendering ─────────────────────────

local TABLE_BG = 22
local FACE_BG, SEL_BG = 255, 229
local BLACK_FG, RED_FG = 16, 160
local BACK_BG, BACK_FG = 24, 75
local OUTLINE_FG = 65
local CURSOR_FG = 201

local RANK_LABEL = { "A", "2", "3", "4", "5", "6", "7", "8", "9", "10", "J", "Q", "K" }
local SUIT_GLYPH = { "♠", "♥", "♦", "♣" }

local function new_grid(cols, rows)
    local g = {}
    for y = 1, rows do
        local row = {}
        for x = 1, cols do row[x] = { " ", 252, TABLE_BG } end
        g[y] = row
    end
    return g
end

local function put(grid, x, y, ch, fg, bg)
    local row = grid[y]
    if not row then return end
    local c = row[x]
    if not c then return end
    c[1], c[2], c[3] = ch, fg, bg
end

local function put_text(grid, x, y, s, fg, bg)
    local i = 0
    for ch in s:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        put(grid, x + i, y, ch, fg, bg)
        i = i + 1
    end
end

local function suit_fg(card) return Model.is_red(card) and RED_FG or BLACK_FG end

-- Draw rows 1..vis of a card frame whose top-left is (x,y).
-- opts: sel, cursor, compact (rank on the border line)
local function draw_card(grid, x, y, card, vis, opts)
    opts = opts or {}
    local border_fg
    if opts.cursor then border_fg = CURSOR_FG end
    if not card.up then
        local fg = border_fg or 117
        for r = 1, math.min(vis, UI.CARD_H) do
            for c = 1, UI.CARD_W do
                local ch
                if r == 1 then ch = (c == 1 and "┌") or (c == UI.CARD_W and "┐") or "─"
                elseif r == UI.CARD_H then ch = (c == 1 and "└") or (c == UI.CARD_W and "┘") or "─"
                elseif c == 1 or c == UI.CARD_W then ch = "│"
                else ch = "▒" end
                local f = (ch == "▒") and BACK_FG or fg
                put(grid, x + c - 1, y + r - 1, ch, f, BACK_BG)
            end
        end
        return
    end
    local bg = opts.sel and SEL_BG or FACE_BG
    local fg = suit_fg(card)
    local bfg = border_fg or 240
    local label = RANK_LABEL[card.r] .. SUIT_GLYPH[card.s]
    local lw = (card.r == 10) and 3 or 2
    for r = 1, math.min(vis, UI.CARD_H) do
        for c = 1, UI.CARD_W do
            local ch, f = " ", fg
            if r == 1 then
                ch = (c == 1 and "┌") or (c == UI.CARD_W and "┐") or "─"; f = bfg
            elseif r == UI.CARD_H then
                ch = (c == 1 and "└") or (c == UI.CARD_W and "┘") or "─"; f = bfg
            elseif c == 1 or c == UI.CARD_W then
                ch = "│"; f = bfg
            end
            put(grid, x + c - 1, y + r - 1, ch, f, bg)
        end
    end
    if opts.compact then
        if vis >= 1 then put_text(grid, x + 1, y, label, fg, bg) end
    else
        if vis >= 2 then put_text(grid, x + 1, y + 1, label, fg, bg) end
        if vis >= 4 then put(grid, x + 3, y + 3, SUIT_GLYPH[card.s], fg, bg) end
        if vis >= 6 then put_text(grid, x + UI.CARD_W - 1 - lw, y + 5, label, fg, bg) end
    end
end

local function draw_slot(grid, x, y, glyph, cursor)
    local fg = cursor and CURSOR_FG or OUTLINE_FG
    for r = 1, UI.CARD_H do
        for c = 1, UI.CARD_W do
            local ch = " "
            local corner = (r == 1 or r == UI.CARD_H) and (c == 1 or c == UI.CARD_W)
            if corner then
                ch = (r == 1 and (c == 1 and "┌" or "┐")) or (c == 1 and "└" or "┘")
            elseif (r == 1 or r == UI.CARD_H) and (c == 2 or c == UI.CARD_W - 1) then ch = "─"
            elseif (c == 1 or c == UI.CARD_W) and (r == 2 or r == UI.CARD_H - 1) then ch = "│" end
            put(grid, x + c - 1, y + r - 1, ch, fg, TABLE_BG)
        end
    end
    if glyph then put(grid, x + 3, y + 3, glyph, fg, TABLE_BG) end
end

local function shallow(t)
    local out = {}
    for k, v in pairs(t) do out[k] = v end
    return out
end

-- A copy of the game with the lifted (dragged) cards removed, for drawing.
local function view_without(game, from)
    if not from then return game end
    local v = {
        stock = game.stock, waste = game.waste, found = game.found, tab = game.tab,
        draw = game.draw, moves = game.moves,
    }
    local function slice(p, n)
        local out = {}
        for k = 1, #p - n do out[k] = p[k] end
        return out
    end
    if from.kind == "waste" then v.waste = slice(game.waste, 1)
    elseif from.kind == "found" then
        v.found = shallow(game.found)
        v.found[from.i] = slice(game.found[from.i], 1)
    else
        v.tab = shallow(game.tab)
        v.tab[from.i] = slice(game.tab[from.i], from.n)
    end
    return v
end

local function build_screen(S)
    local cols, rows = S.cols, S.rows
    local grid = new_grid(cols, rows)
    local game = S.game
    local view = view_without(game, S.drag and S.drag.moved and S.drag.from or nil)
    local cur = S.cur and cursor_hit(S) or nil
    local function is_cursor(kind, i) return cur and cur.kind == kind and cur.i == i end
    local function is_sel(kind, i, idx)
        local s = S.sel
        if not s or s.kind ~= kind or s.i ~= i then return false end
        if kind == "tab" then return idx >= s.idx end
        return true
    end

    -- title row
    put_text(grid, 1, 1, "Klondike", 229, TABLE_BG)

    -- stock
    if #view.stock > 0 then
        draw_card(grid, slot_x(1), UI.TOP_Y, { r = 1, s = 1, up = false }, 7, { cursor = is_cursor("stock", 1) })
    else
        draw_slot(grid, slot_x(1), UI.TOP_Y, (#view.waste > 0) and "↺" or nil, is_cursor("stock", 1))
    end
    -- waste
    do
        local n = #view.waste
        local show = waste_visible(view)
        if show == 0 then
            draw_slot(grid, slot_x(2), UI.TOP_Y, nil, is_cursor("waste", 1))
        else
            for k = 1, show do
                local card = view.waste[n - show + k]
                local top = (k == show)
                draw_card(grid, slot_x(2) + (k - 1) * 2, UI.TOP_Y, card, 7,
                    { sel = top and is_sel("waste", 1, n), cursor = top and is_cursor("waste", 1) })
            end
        end
    end
    -- foundations
    for i = 1, Model.SUITS do
        local pile = view.found[i]
        local x = slot_x(3 + i)
        if #pile == 0 then
            draw_slot(grid, x, UI.TOP_Y, SUIT_GLYPH[i], is_cursor("found", i))
        else
            draw_card(grid, x, UI.TOP_Y, pile[#pile], 7,
                { sel = is_sel("found", i, #pile), cursor = is_cursor("found", i) })
        end
    end
    -- tableau
    for i = 1, Model.COLS do
        local col = view.tab[i]
        local x = slot_x(i)
        if #col == 0 then
            draw_slot(grid, x, UI.TAB_Y, "K", cur and cur.kind == "tab" and cur.i == i)
        else
            local ys, compact = UI.column_ys(col, rows)
            for k = 1, #col do
                local last = (k == #col)
                local vis = last and 7 or (ys[k + 1] - ys[k])
                draw_card(grid, x, ys[k], col[k], vis, {
                    sel = is_sel("tab", i, k),
                    cursor = cur and cur.kind == "tab" and cur.i == i and cur.idx == k,
                    compact = compact and not last and col[k].up,
                })
            end
        end
    end
    -- floating dragged stack
    local d = S.drag
    if d and d.moved then
        local run = {}
        local from = d.from
        if from.kind == "tab" then
            for k = #game.tab[from.i] - from.n + 1, #game.tab[from.i] do run[#run + 1] = game.tab[from.i][k] end
        elseif from.kind == "waste" then run[1] = game.waste[#game.waste]
        else run[1] = game.found[from.i][#game.found[from.i]] end
        local x0 = clamp(d.col - d.gx, 1, math.max(1, cols - UI.CARD_W + 1))
        local y0 = clamp(d.row - d.gy, 1, math.max(1, rows - 1 - UI.CARD_H))
        for k, card in ipairs(run) do
            draw_card(grid, x0, y0 + (k - 1) * 2, card, (k == #run) and 7 or 2, { sel = true })
        end
    end
    -- win banner
    if Model.is_won(game) then
        local msg = { "  ★  YOU WIN!  ★  ", "  n: new game   q: quit  " }
        local w = 26
        local bx = math.max(1, math.floor((cols - w) / 2) + 1)
        local by = 12
        for r = 0, 3 do
            for c = 0, w - 1 do put(grid, bx + c, by + r, " ", 16, 220) end
        end
        put_text(grid, bx + 4, by + 1, msg[1], 16, 220)
        put_text(grid, bx + 1, by + 2, msg[2], 16, 220)
    end
    -- status bar
    local mode = "Draw:" .. game.draw
    local status = string.format(" Moves:%d Stock:%d %s%s | n new u undo 1/3 f fin q quit",
        game.moves, #game.stock, mode, (S.msg ~= "" and ("  [" .. S.msg .. "]") or ""))
    local x = 1
    for ch in status:gmatch("[%z\1-\127\194-\244][\128-\191]*") do
        if x > cols then break end
        put(grid, x, rows, ch, 252, 236); x = x + 1
    end
    while x <= cols do put(grid, x, rows, " ", 252, 236); x = x + 1 end
    return grid
end

-- Screen text without colours (used by tests and E2E assertions).
function UI.plain(S)
    local grid = build_screen(S)
    local lines = {}
    for y = 1, #grid do
        local t = {}
        for x = 1, #grid[y] do t[x] = grid[y][x][1] end
        lines[y] = table.concat(t)
    end
    return lines
end

function UI.render(S)
    local grid = build_screen(S)
    local out = {}
    for y = 1, #grid do
        out[#out + 1] = string.format("\27[%d;1H", y)
        local row = grid[y]
        local pf, pb
        for x = 1, #row do
            local c = row[x]
            if c[2] ~= pf or c[3] ~= pb then
                out[#out + 1] = string.format("\27[38;5;%d;48;5;%dm", c[2], c[3])
                pf, pb = c[2], c[3]
            end
            out[#out + 1] = c[1]
        end
    end
    out[#out + 1] = "\27[0m"
    return table.concat(out)
end

return UI
