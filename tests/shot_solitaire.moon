-- tests/shot_solitaire.moon — E2E scenario for `pyro --shot` (the owner runs it).
--
-- Setup (same layout as the ascii-drawer E2E):
--   /tmp/sol-e2e/plugins/installed/solitaire  -> this repo (or a copy)
--   /tmp/sol-e2e/project/notes.txt            -> any file
--   cargo run --features shot -- --shot tests/shot_solitaire.moon
-- Prints PASS/FAIL lines and `E2E_RESULT pass=N fail=M`, saves two PNGs.

pass = 0
fail = 0
ok = (name, cond) ->
  if cond
    pass += 1
    print "PASS: " .. name
  else
    fail += 1
    print "FAIL: " .. name

has = (text, needle) -> text != nil and string.find(text, needle, 1, true) != nil

shot.init({ width: 1600, height: 1000, scale: 1, project: "/tmp/sol-e2e/project", file: "/tmp/sol-e2e/project/notes.txt" })
shot.wait_ms(4000)

shot.command("solitaire:open")
shot.wait_ms(600)
t = shot.term_text()
ok "tab opened (title row)", has(t, "Klondike")
ok "status bar shows Moves:0", has(t, "Moves:0")
ok "stock holds 24", has(t, "Stock:24")
ok "card frames drawn", has(t, "┌─────┐")
shot.capture_png("/tmp/sol-e2e/shot-deal.png")

shot.term_input(" ")
t = shot.term_text()
ok "space draws one card", has(t, "Moves:1") and has(t, "Stock:23")

shot.term_input("u")
t = shot.term_text()
ok "u undoes the draw", has(t, "Moves:0") and has(t, "Stock:24")

shot.term_input("3")
t = shot.term_text()
ok "3 switches to draw-3", has(t, "Draw:3")
shot.term_input(" ")
t = shot.term_text()
ok "draw-3 takes three", has(t, "Stock:21")

shot.term_input("1")
t = shot.term_text()
ok "1 switches back to draw-1", has(t, "Draw:1")

-- keyboard cursor + Enter must not crash the tab
shot.term_input("\27[C")
shot.term_input("\27[C")
shot.term_input("\r")
ok "cursor keys keep the game alive", has(shot.term_text(), "Moves:")

shot.term_input("n")
t = shot.term_text()
ok "n deals a fresh game", has(t, "Moves:0") and has(t, "Stock:24")
shot.capture_png("/tmp/sol-e2e/shot-newgame.png")

shot.term_input("q")
shot.wait_ms(300)
shot.command("solitaire:open")
shot.wait_ms(400)
ok "reopen resumes the session", has(shot.term_text(), "Klondike")

print "E2E_RESULT pass=" .. pass .. " fail=" .. fail
