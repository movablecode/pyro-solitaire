-- src/model.lua — Klondike solitaire rules. PURE: no pyro API, no I/O.
--
-- Card:   { r = 1..13, s = 1..4, up = bool }   (r: A=1 .. K=13)
-- Suits:  1 spades, 2 hearts, 3 diamonds, 4 clubs  (2,3 are red)
-- State:  { stock = {card..}, waste = {card..}, found = {pile x4}, tab = {col x7},
--           draw = 1|3, moves = n, history = { snapshot.. } }
--   * every pile is a list, bottom first; the LAST element is the top card
--   * foundation pile i holds suit i
--   * stock cards are face-down, waste/foundation cards face-up
-- Pointers:  { kind = "waste" | "found" | "tab", i = pile index, n = run length }
--
-- State is treated as immutable: Model.apply never mutates its argument.
-- Randomness is injected: rng(n) must return an integer in 1..n
-- (Model.lcg(seed) builds a seedable one).

local Model = {}

Model.SUITS = 4
Model.COLS = 7
Model.RANK_CHARS = { "A", "2", "3", "4", "5", "6", "7", "8", "9", "T", "J", "Q", "K" }
Model.SUIT_CHARS = { "S", "H", "D", "C" }

-- ───────────────────────── helpers ─────────────────────────

function Model.is_red(card) return card.s == 2 or card.s == 3 end

local function copy_pile(p)
    local out = {}
    for i = 1, #p do
        local c = p[i]
        out[i] = { r = c.r, s = c.s, up = c.up }
    end
    return out
end

local function snapshot(st)
    local tab = {}
    for i = 1, Model.COLS do tab[i] = copy_pile(st.tab[i]) end
    local found = {}
    for i = 1, Model.SUITS do found[i] = copy_pile(st.found[i]) end
    return {
        stock = copy_pile(st.stock), waste = copy_pile(st.waste),
        found = found, tab = tab, moves = st.moves,
    }
end

-- Fresh mutable copy of `st`, sharing the (never mutated) history array.
local function clone(st)
    local c = snapshot(st)
    c.draw = st.draw
    c.history = st.history
    return c
end

local function push_history(c, before)
    local h = {}
    local old = before.history
    for i = 1, #old do h[i] = old[i] end
    h[#h + 1] = snapshot(before)
    c.history = h
end

-- Seedable LCG (Numerical Recipes constants, fits in a double exactly).
function Model.lcg(seed)
    local s = (tonumber(seed) or 1) % 4294967296
    return function(n)
        s = (s * 1664525 + 1013904223) % 4294967296
        return 1 + math.floor((s / 4294967296) * n)
    end
end

function Model.default_rng()
    return Model.lcg(os.time() + math.floor((os.clock() * 1000) % 100000))
end

-- ───────────────────────── rules ─────────────────────────

-- May `card` be placed on tableau column `col` (list)?
function Model.can_stack(card, col)
    local top = col[#col]
    if not top then return card.r == 13 end
    return top.up and top.r == card.r + 1 and Model.is_red(top) ~= Model.is_red(card)
end

-- May `card` go on foundation pile `pile` (the pile of card.s)?
function Model.can_found(card, pile)
    local top = pile[#pile]
    if not top then return card.r == 1 end
    return top.s == card.s and top.r + 1 == card.r
end

-- Is col[idx..] a movable run (all face-up, descending, alternating colour)?
function Model.valid_run(col, idx)
    if idx < 1 or idx > #col then return false end
    for i = idx, #col do
        local c = col[i]
        if not c.up then return false end
        if i > idx then
            local p = col[i - 1]
            if p.r ~= c.r + 1 or Model.is_red(p) == Model.is_red(c) then return false end
        end
    end
    return true
end

function Model.is_won(st)
    local n = 0
    for i = 1, Model.SUITS do n = n + #st.found[i] end
    return n == 52
end

-- ───────────────────────── new game ─────────────────────────

-- Build + shuffle a 52 card deck and deal. rng(n)->1..n; draw = 1 | 3.
function Model.new_game(rng, draw)
    rng = rng or Model.default_rng()
    local deck = {}
    for s = 1, 4 do
        for r = 1, 13 do deck[#deck + 1] = { r = r, s = s, up = false } end
    end
    for i = #deck, 2, -1 do -- Fisher-Yates
        local j = rng(i)
        deck[i], deck[j] = deck[j], deck[i]
    end
    local tab = {}
    local k = 1
    for col = 1, Model.COLS do
        tab[col] = {}
        for row = 1, col do
            local c = deck[k]; k = k + 1
            c.up = (row == col)
            tab[col][row] = c
        end
    end
    local stock = {}
    while k <= #deck do stock[#stock + 1] = deck[k]; k = k + 1 end
    local found = {}
    for i = 1, Model.SUITS do found[i] = {} end
    return {
        stock = stock, waste = {}, found = found, tab = tab,
        draw = (draw == 3) and 3 or 1, moves = 0, history = {},
    }
end

-- ───────────────────────── locating cards ─────────────────────────

-- The cards a pointer would pick up (list, bottom first) or nil.
local function pick(st, from)
    if from.kind == "waste" then
        local c = st.waste[#st.waste]
        return c and { c } or nil, #st.waste
    elseif from.kind == "found" then
        local pile = st.found[from.i]
        if not pile then return nil end
        local c = pile[#pile]
        return c and { c } or nil, #pile
    elseif from.kind == "tab" then
        local col = st.tab[from.i]
        if not col then return nil end
        local n = from.n or 1
        local idx = #col - n + 1
        if n < 1 or not Model.valid_run(col, idx) then return nil end
        local run = {}
        for i = idx, #col do run[#run + 1] = col[i] end
        return run, idx
    end
    return nil
end

-- Remove the picked cards from the source pile of mutable state `c`.
local function take(c, from)
    if from.kind == "waste" then
        c.waste[#c.waste] = nil
    elseif from.kind == "found" then
        local p = c.found[from.i]; p[#p] = nil
    else
        local col = c.tab[from.i]
        local n = from.n or 1
        for _ = 1, n do col[#col] = nil end
        local top = col[#col]
        if top and not top.up then top.up = true end -- auto flip
    end
end

-- Where could `from` go? Returns true if the target accepts the run.
local function accepts(st, run, to)
    if to.kind == "tab" then
        local col = st.tab[to.i]
        return col ~= nil and Model.can_stack(run[1], col)
    elseif to.kind == "found" then
        if #run ~= 1 then return false end
        local pile = st.found[to.i]
        return pile ~= nil and to.i == run[1].s and Model.can_found(run[1], pile)
    end
    return false
end

-- ───────────────────────── actions ─────────────────────────
-- { t = "draw" }                       stock -> waste (or recycle waste)
-- { t = "move", from = ptr, to = ptr } to.kind = "tab" | "found" (to.i = pile)
-- { t = "to_found", from = ptr }       move a top card to its foundation
-- { t = "auto_finish" }                sweep everything possible to foundations
-- { t = "undo" }
-- { t = "set_draw", n = 1|3 }          not undoable, no move counted
-- Returns state', ok. On failure state' == state and ok == false.

local function do_draw(c)
    if #c.stock > 0 then
        for _ = 1, math.min(c.draw, #c.stock) do
            local card = c.stock[#c.stock]
            c.stock[#c.stock] = nil
            card.up = true
            c.waste[#c.waste + 1] = card
        end
        return true
    elseif #c.waste > 0 then -- recycle: waste flips over into the stock
        for i = #c.waste, 1, -1 do
            local card = c.waste[i]
            card.up = false
            c.stock[#c.stock + 1] = card
        end
        c.waste = {}
        return true
    end
    return false
end

local function find_found_target(st, card)
    local pile = st.found[card.s]
    if pile and Model.can_found(card, pile) then return card.s end
    return nil
end

local function top_sources(st)
    local list = {}
    if #st.waste > 0 then list[#list + 1] = { kind = "waste", i = 1, n = 1 } end
    for i = 1, Model.COLS do
        local col = st.tab[i]
        if #col > 0 then list[#list + 1] = { kind = "tab", i = i, n = 1 } end
    end
    return list
end

function Model.apply(st, action)
    local t = action.t
    if t == "undo" then
        local h = st.history
        if #h == 0 then return st, false end
        local snap = h[#h]
        local c = snapshot(snap)
        c.draw = st.draw
        local nh = {}
        for i = 1, #h - 1 do nh[i] = h[i] end
        c.history = nh
        return c, true
    elseif t == "set_draw" then
        local n = (action.n == 3) and 3 or 1
        if n == st.draw then return st, false end
        local c = clone(st); c.draw = n
        return c, true
    elseif t == "draw" then
        if #st.stock == 0 and #st.waste == 0 then return st, false end
        local c = clone(st)
        push_history(c, st)
        do_draw(c)
        c.moves = st.moves + 1
        return c, true
    elseif t == "move" then
        local run = pick(st, action.from)
        if not run then return st, false end
        local to = action.to
        if action.from.kind == to.kind and action.from.i == to.i then return st, false end
        if not accepts(st, run, to) then return st, false end
        local c = clone(st)
        push_history(c, st)
        take(c, { kind = action.from.kind, i = action.from.i, n = #run })
        local dest = (to.kind == "tab") and c.tab[to.i] or c.found[to.i]
        for _, card in ipairs(run) do
            dest[#dest + 1] = { r = card.r, s = card.s, up = true }
        end
        c.moves = st.moves + 1
        return c, true
    elseif t == "to_found" then
        local from = { kind = action.from.kind, i = action.from.i, n = 1 }
        local run = pick(st, from)
        if not run or from.kind == "found" then return st, false end
        local fi = find_found_target(st, run[1])
        if not fi then return st, false end
        return Model.apply(st, { t = "move", from = from, to = { kind = "found", i = fi } })
    elseif t == "auto_finish" then
        local c = clone(st)
        push_history(c, st)
        local any = false
        local guard = 0
        while guard < 400 do
            guard = guard + 1
            local progressed = false
            for _, src in ipairs(top_sources(c)) do
                local run = pick(c, src)
                if run then
                    local fi = find_found_target(c, run[1])
                    if fi then
                        take(c, src)
                        local pile = c.found[fi]
                        pile[#pile + 1] = { r = run[1].r, s = run[1].s, up = true }
                        progressed, any = true, true
                        break
                    end
                end
            end
            if not progressed then
                -- need the stock? cycle through it at most once per stuck round
                if (#c.stock > 0 or #c.waste > 0) and not Model.is_won(c) then
                    local cycles = #c.stock + #c.waste
                    local found_one = false
                    for _ = 1, cycles + 1 do
                        do_draw(c)
                        local w = c.waste[#c.waste]
                        if w and find_found_target(c, w) then found_one = true; break end
                    end
                    if not found_one then break end
                else
                    break
                end
            end
        end
        if not any then return st, false end
        c.moves = st.moves + 1
        return c, true
    end
    return st, false
end

-- ───────────────────────── queries ─────────────────────────

-- Every legal action (draw, moves). Pointless king shuffles (a king already at
-- the bottom of its column onto an empty column) are omitted.
function Model.legal_moves(st)
    local out = {}
    if #st.stock > 0 or #st.waste > 0 then out[#out + 1] = { t = "draw" } end

    local function try(from, run, bottom_idx)
        -- foundations
        if #run == 1 and from.kind ~= "found" then
            local fi = find_found_target(st, run[1])
            if fi then
                out[#out + 1] = { t = "move", from = from, to = { kind = "found", i = fi } }
            end
        end
        for i = 1, Model.COLS do
            if not (from.kind == "tab" and from.i == i) then
                local col = st.tab[i]
                if Model.can_stack(run[1], col) then
                    local pointless = (#col == 0 and from.kind == "tab" and bottom_idx == 1)
                    if not pointless then
                        out[#out + 1] = { t = "move", from = from, to = { kind = "tab", i = i } }
                    end
                end
            end
        end
    end

    if #st.waste > 0 then
        try({ kind = "waste", i = 1, n = 1 }, { st.waste[#st.waste] }, #st.waste)
    end
    for i = 1, Model.SUITS do
        local p = st.found[i]
        if #p > 0 then try({ kind = "found", i = i, n = 1 }, { p[#p] }, #p) end
    end
    for i = 1, Model.COLS do
        local col = st.tab[i]
        for idx = 1, #col do
            if Model.valid_run(col, idx) then
                local run = {}
                for k = idx, #col do run[#run + 1] = col[k] end
                try({ kind = "tab", i = i, n = #col - idx + 1 }, run, idx)
            end
        end
    end
    return out
end

-- True when every tableau card is face-up (auto-finish is then safe).
function Model.can_auto_finish(st)
    for i = 1, Model.COLS do
        for _, c in ipairs(st.tab[i]) do
            if not c.up then return false end
        end
    end
    return not Model.is_won(st)
end

function Model.found_count(st)
    local n = 0
    for i = 1, Model.SUITS do n = n + #st.found[i] end
    return n
end

-- ───────────────────────── serialization (tests/debug) ─────────────────────────
-- "D<draw>;M<moves>;S:<cards>;W:<cards>;F1:..;F4:..;T1:..;T7:.." where cards are
-- comma separated <rank char><suit char><u|d>. History is NOT serialized.

local function enc_card(c)
    return Model.RANK_CHARS[c.r] .. Model.SUIT_CHARS[c.s] .. (c.up and "u" or "d")
end

local function enc_pile(p)
    local t = {}
    for i = 1, #p do t[i] = enc_card(p[i]) end
    return table.concat(t, ",")
end

function Model.serialize(st)
    local parts = { "D" .. st.draw, "M" .. st.moves, "S:" .. enc_pile(st.stock), "W:" .. enc_pile(st.waste) }
    for i = 1, Model.SUITS do parts[#parts + 1] = "F" .. i .. ":" .. enc_pile(st.found[i]) end
    for i = 1, Model.COLS do parts[#parts + 1] = "T" .. i .. ":" .. enc_pile(st.tab[i]) end
    return table.concat(parts, ";")
end

local RANK_IDX, SUIT_IDX = {}, {}
for i, ch in ipairs(Model.RANK_CHARS) do RANK_IDX[ch] = i end
for i, ch in ipairs(Model.SUIT_CHARS) do SUIT_IDX[ch] = i end

local function dec_pile(s)
    local p = {}
    for tok in s:gmatch("[^,]+") do
        local r, su, u = tok:match("^(%w)(%a)([ud])$")
        if not (r and RANK_IDX[r] and SUIT_IDX[su]) then return nil end
        p[#p + 1] = { r = RANK_IDX[r], s = SUIT_IDX[su], up = (u == "u") }
    end
    return p
end

function Model.deserialize(str)
    if type(str) ~= "string" then return nil, "not a string" end
    local st = { stock = {}, waste = {}, found = {}, tab = {}, history = {}, draw = 1, moves = 0 }
    local seen = 0
    for field in str:gmatch("[^;]+") do
        local key, body = field:match("^(%u%d?):(.*)$")
        if key then
            local pile = dec_pile(body)
            if not pile then return nil, "bad pile " .. key end
            if key == "S" then st.stock = pile
            elseif key == "W" then st.waste = pile
            elseif key:sub(1, 1) == "F" then st.found[tonumber(key:sub(2))] = pile
            elseif key:sub(1, 1) == "T" then st.tab[tonumber(key:sub(2))] = pile
            else return nil, "bad key " .. key end
            seen = seen + 1
        elseif field:sub(1, 1) == "D" then st.draw = (tonumber(field:sub(2)) == 3) and 3 or 1
        elseif field:sub(1, 1) == "M" then st.moves = tonumber(field:sub(2)) or 0
        else return nil, "bad field " .. field end
    end
    if seen ~= 2 + Model.SUITS + Model.COLS then return nil, "missing piles" end
    for i = 1, Model.SUITS do if not st.found[i] then return nil, "missing F" .. i end end
    for i = 1, Model.COLS do if not st.tab[i] then return nil, "missing T" .. i end end
    return st
end

return Model
