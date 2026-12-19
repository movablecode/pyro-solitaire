-- tests/test_model.lua — pure-rules tests for src/model.lua (run: luajit tests/test_model.lua)
package.path = "./?.lua;" .. package.path
local Model = require("src.model")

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

-- Build a state from a partial spec of serialized piles; everything else empty.
local function mk(spec)
    local parts = { "D" .. (spec.D or 1), "M0",
        "S:" .. (spec.S or ""), "W:" .. (spec.W or "") }
    for i = 1, 4 do parts[#parts + 1] = "F" .. i .. ":" .. (spec["F" .. i] or "") end
    for i = 1, 7 do parts[#parts + 1] = "T" .. i .. ":" .. (spec["T" .. i] or "") end
    local st, err = Model.deserialize(table.concat(parts, ";"))
    assert(st, err)
    return st
end
local function tab(i, n) return { kind = "tab", i = i, n = n or 1 } end

t("deal: 52 unique cards, 7 columns of 1..7, last face-up, 24 in stock", function()
    local st = Model.new_game(Model.lcg(42), 1)
    local seen, count = {}, 0
    local function add(p) for _, c in ipairs(p) do
        local k = c.s * 100 + c.r
        assert(not seen[k], "duplicate card")
        seen[k] = true; count = count + 1
    end end
    add(st.stock); add(st.waste)
    for i = 1, 4 do add(st.found[i]) end
    for i = 1, 7 do
        add(st.tab[i])
        eq(#st.tab[i], i, "column " .. i .. " size")
        for k, c in ipairs(st.tab[i]) do eq(c.up, k == i, "face-up only on top") end
    end
    eq(count, 52)
    eq(#st.stock, 24)
    for _, c in ipairs(st.stock) do eq(c.up, false) end
end)

t("same seed -> same deal, different seed -> different deal", function()
    local a = Model.serialize(Model.new_game(Model.lcg(7), 1))
    local b = Model.serialize(Model.new_game(Model.lcg(7), 1))
    local c = Model.serialize(Model.new_game(Model.lcg(8), 1))
    eq(a, b); truthy(a ~= c)
end)

t("tableau: red 6 on black 7 ok, same colour / wrong rank refused", function()
    local st = mk{ T1 = "7Su", T2 = "6Hu", T3 = "6Cu", T4 = "5Hu" }
    local s2, ok = Model.apply(st, { t = "move", from = tab(2), to = tab(1) })
    truthy(ok); eq(#s2.tab[1], 2); eq(#s2.tab[2], 0)
    local _, bad1 = Model.apply(st, { t = "move", from = tab(3), to = tab(2) }) -- black 6 on red 6
    eq(bad1, false)
    local _, bad2 = Model.apply(st, { t = "move", from = tab(4), to = tab(1) }) -- 5 on 7
    eq(bad2, false)
end)

t("empty column accepts only a king", function()
    local st = mk{ T1 = "KDu", T2 = "QSu" }
    local _, okq = Model.apply(st, { t = "move", from = tab(2), to = tab(3) })
    eq(okq, false)
    local s2, okk = Model.apply(st, { t = "move", from = tab(1), to = tab(3) })
    truthy(okk); eq(#s2.tab[3], 1); eq(s2.tab[3][1].r, 13)
end)

t("foundation: ace first, then same suit ascending only", function()
    local st = mk{ T1 = "2Hu", T2 = "AHu", T3 = "AS" .. "u", T4 = "3Hu" }
    local _, no2 = Model.apply(st, { t = "to_found", from = tab(1) })
    eq(no2, false, "2 before ace")
    local s1, okA = Model.apply(st, { t = "to_found", from = tab(2) })
    truthy(okA); eq(#s1.found[2], 1)
    local s2, ok2 = Model.apply(s1, { t = "to_found", from = tab(1) })
    truthy(ok2); eq(#s2.found[2], 2)
    local _, no3 = Model.apply(s2, { t = "to_found", from = tab(4) }) -- 3H needs 3 after 2: ok
    eq(no3, true)
    -- wrong-suit onto a pile: explicit move of AS onto the hearts pile is refused
    local _, wrong = Model.apply(st, { t = "move", from = tab(3), to = { kind = "found", i = 2 } })
    eq(wrong, false)
end)

t("moving a tableau card flips the newly exposed face-down card", function()
    local st = mk{ T1 = "9Cd,5Hu", T2 = "6Su" }
    local s2, ok = Model.apply(st, { t = "move", from = tab(1), to = tab(2) })
    truthy(ok)
    eq(#s2.tab[1], 1); eq(s2.tab[1][1].up, true)
end)

t("stack move: valid run moves whole, broken run refused", function()
    local st = mk{ T1 = "9Su,8Hu,7Cu", T2 = "TDu", T3 = "9Sd,8Hu,7Hu", T4 = "9Du" }
    local s2, ok = Model.apply(st, { t = "move", from = tab(1, 3), to = tab(2) })
    truthy(ok); eq(#s2.tab[2], 4); eq(#s2.tab[1], 0)
    eq(s2.tab[2][2].r, 9); eq(s2.tab[2][4].r, 7)
    local _, partial = Model.apply(st, { t = "move", from = tab(1, 2), to = tab(4) }) -- 8H,7C on 9D? 8H red on red
    eq(partial, false)
    local _, broken = Model.apply(st, { t = "move", from = tab(3, 3), to = tab(2) }) -- includes face-down 9S
    eq(broken, false)
    local _, notrun = Model.apply(st, { t = "move", from = tab(3, 2), to = tab(2) }) -- 8H,7H same colour
    eq(notrun, false)
end)

t("only a lone card can go to a foundation", function()
    local st2 = mk{ T1 = "3Cu,2Hu", F2 = "AH" .. "u" }
    local _, ok = Model.apply(st2, { t = "move", from = tab(1, 2), to = { kind = "found", i = 2 } })
    eq(ok, false)
    local _, ok1 = Model.apply(st2, { t = "move", from = tab(1, 1), to = { kind = "found", i = 2 } })
    eq(ok1, true)
end)

t("waste: top card moves to tableau and to foundation", function()
    local st = mk{ W = "9Su,AHu,8Hu", T1 = "9Cu", F2 = "" }
    local s1, ok1 = Model.apply(st, { t = "move", from = { kind = "waste", i = 1, n = 1 }, to = tab(1) })
    truthy(ok1); eq(#s1.waste, 2); eq(#s1.tab[1], 2)
    local s2, ok2 = Model.apply(s1, { t = "to_found", from = { kind = "waste", i = 1, n = 1 } })
    truthy(ok2); eq(#s2.found[2], 1); eq(#s2.waste, 1)
    -- 9S is now the top of the waste; it is not an ace
    local _, ok3 = Model.apply(s2, { t = "to_found", from = { kind = "waste", i = 1, n = 1 } })
    eq(ok3, false)
end)

t("foundation card can come back down onto the tableau", function()
    local st = mk{ F1 = "ASu,2Su", T1 = "3Hu" }
    local s2, ok = Model.apply(st, { t = "move", from = { kind = "found", i = 1, n = 1 }, to = tab(1) })
    truthy(ok); eq(#s2.found[1], 1); eq(s2.tab[1][2].r, 2)
end)

t("draw-1: one card per draw, waste top is the drawn card; recycle restores order", function()
    local st = mk{ D = 1, S = "3Sd,2Sd,ASd" } -- stock top = ASd
    local s1 = Model.apply(st, { t = "draw" })
    eq(#s1.stock, 2); eq(#s1.waste, 1); eq(s1.waste[1].r, 1); eq(s1.waste[1].up, true)
    local s2 = Model.apply(s1, { t = "draw" })
    local s3 = Model.apply(s2, { t = "draw" })
    eq(#s3.stock, 0); eq(#s3.waste, 3)
    local s4, ok = Model.apply(s3, { t = "draw" }) -- recycle
    truthy(ok); eq(#s4.stock, 3); eq(#s4.waste, 0)
    for _, c in ipairs(s4.stock) do eq(c.up, false) end
    local s5 = Model.apply(s4, { t = "draw" })
    eq(s5.waste[1].r, 1, "same first card again after recycle")
end)

t("draw-3: three at a time, last drawn is on top, partial final draw, full cycle", function()
    local cards = {}
    for r = 8, 1, -1 do cards[#cards + 1] = Model.RANK_CHARS[r] .. "Sd" end -- stock top = A
    local st = mk{ D = 3, S = table.concat(cards, ",") }
    local s1 = Model.apply(st, { t = "draw" })
    eq(#s1.waste, 3); eq(#s1.stock, 5); eq(s1.waste[3].r, 3, "top of waste is the 3rd card")
    local s2 = Model.apply(s1, { t = "draw" })
    eq(#s2.waste, 6); eq(s2.waste[6].r, 6)
    local s3 = Model.apply(s2, { t = "draw" })
    eq(#s3.waste, 8); eq(#s3.stock, 0) -- only 2 left
    local s4 = Model.apply(s3, { t = "draw" })
    eq(#s4.stock, 8); eq(#s4.waste, 0)
    local s5 = Model.apply(s4, { t = "draw" })
    eq(s5.waste[3].r, 3, "cycle repeats identically")
end)

t("draw on an empty stock + empty waste is refused", function()
    local _, ok = Model.apply(mk{}, { t = "draw" })
    eq(ok, false)
end)

t("set_draw switches 1 <-> 3 and is a no-op when unchanged", function()
    local st = mk{ D = 1 }
    local s3, ok = Model.apply(st, { t = "set_draw", n = 3 })
    truthy(ok); eq(s3.draw, 3)
    local _, same = Model.apply(s3, { t = "set_draw", n = 3 })
    eq(same, false)
end)

t("undo round-trip: every move is reversible back to the deal", function()
    local st0 = Model.new_game(Model.lcg(2024), 1)
    local base = Model.serialize(st0)
    local st = st0
    local n = 0
    for _ = 1, 60 do
        local legal = Model.legal_moves(st)
        if #legal == 0 then break end
        local a = legal[(n % #legal) + 1]
        local s2, ok = Model.apply(st, a)
        truthy(ok, "legal move must apply")
        st = s2; n = n + 1
    end
    truthy(n > 5, "random walk made progress")
    for _ = 1, n do
        local s2, ok = Model.apply(st, { t = "undo" })
        truthy(ok); st = s2
    end
    eq(Model.serialize(st), base, "full undo restores the deal")
    local _, ok = Model.apply(st, { t = "undo" })
    eq(ok, false, "nothing left to undo")
end)

t("undo restores a flipped card and the moves counter", function()
    local st = mk{ T1 = "9Cd,5Hu", T2 = "6Su" }
    local s2 = Model.apply(st, { t = "move", from = tab(1), to = tab(2) })
    eq(s2.moves, 1); eq(s2.tab[1][1].up, true)
    local s3 = Model.apply(s2, { t = "undo" })
    eq(s3.moves, 0); eq(s3.tab[1][1].up, false); eq(#s3.tab[1], 2)
end)

t("apply never mutates its input state", function()
    local st = Model.new_game(Model.lcg(5), 3)
    local before = Model.serialize(st)
    for _, a in ipairs(Model.legal_moves(st)) do Model.apply(st, a) end
    eq(Model.serialize(st), before)
end)

t("legal_moves: every move applies ok; pointless king shuffles are skipped", function()
    local st = Model.new_game(Model.lcg(11), 1)
    for _, a in ipairs(Model.legal_moves(st)) do
        local _, ok = Model.apply(st, a)
        truthy(ok, "listed move applies")
    end
    local kst = mk{ T1 = "KSu,QHu" }
    local ms = Model.legal_moves(kst)
    for _, a in ipairs(ms) do
        if a.t == "move" and a.from.kind == "tab" then
            truthy(a.from.n ~= 2 or a.to.kind ~= "tab" or false, "no K-run to an empty column")
        end
    end
    eq(#ms, 0, "a lone king column has nothing useful to do")
end)

t("is_won: false mid-game, true with 52 on the foundations", function()
    eq(Model.is_won(Model.new_game(Model.lcg(1), 1)), false)
    local spec = {}
    for s = 1, 4 do
        local cs = {}
        for r = 1, 13 do cs[#cs + 1] = Model.RANK_CHARS[r] .. Model.SUIT_CHARS[s] .. "u" end
        spec["F" .. s] = table.concat(cs, ",")
    end
    local st = mk(spec)
    eq(Model.is_won(st), true)
    eq(Model.found_count(st), 52)
end)

t("auto_finish sweeps a solved-in-principle layout to a win (single undo)", function()
    local spec = {}
    local cols = { {}, {}, {}, {} }
    for s = 1, 4 do
        for r = 13, 1, -1 do cols[s][#cols[s] + 1] = Model.RANK_CHARS[r] .. Model.SUIT_CHARS[s] .. "u" end
        spec["T" .. s] = table.concat(cols[s], ",") -- K..A: A on top
    end
    local st = mk(spec)
    truthy(Model.can_auto_finish(st))
    local s2, ok = Model.apply(st, { t = "auto_finish" })
    truthy(ok); truthy(Model.is_won(s2))
    local s3 = Model.apply(s2, { t = "undo" })
    eq(Model.found_count(s3), 0, "one undo reverts the whole sweep")
end)

t("can_auto_finish is false while face-down cards remain", function()
    eq(Model.can_auto_finish(mk{ T1 = "9Cd,5Hu" }), false)
end)

t("serialize/deserialize round-trip", function()
    local st = Model.new_game(Model.lcg(99), 3)
    st = Model.apply(st, { t = "draw" })
    local s = Model.serialize(st)
    local back, err = Model.deserialize(s)
    truthy(back, err)
    eq(Model.serialize(back), s)
    local bad = Model.deserialize("garbage")
    eq(bad, nil)
end)

t("a full random playout keeps 52 cards and never errors", function()
    local st = Model.new_game(Model.lcg(31337), 3)
    local rng = Model.lcg(3)
    for _ = 1, 400 do
        local legal = Model.legal_moves(st)
        if #legal == 0 then break end
        st = Model.apply(st, legal[rng(#legal)])
    end
    local n = #st.stock + #st.waste + Model.found_count(st)
    for i = 1, 7 do n = n + #st.tab[i] end
    eq(n, 52)
end)

print(string.format("\n%d tests, %d failed", total, fails))
os.exit(fails == 0 and 0 or 1)
