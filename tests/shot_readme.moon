-- tests/shot_readme.moon — reproducible mid-game README screenshot for pyro-solitaire.
--
-- Usage:
--   mkdir -p /tmp/sol-readme/project && git -C /tmp/sol-readme init -q
--   echo "notes" > /tmp/sol-readme/project/notes.txt
--   git -C /tmp/sol-readme add -A && git -C /tmp/sol-readme commit -q -m "init"
--   cd /tmp/sol-readme && timeout 180 /tmp/mgr/ascii/pyro/target/debug/pyro --shot /tmp/mgr/m3_solitaire/pyro-solitaire/tests/shot_readme.moon

shot.init({ width: 600, height: 680, scale: 1, project: "/tmp/sol-readme/project", file: "/tmp/sol-readme/project/notes.txt" })
shot.wait_ms(4000)

ESC = "\27"
ENTER = "\r"
LEFT, RIGHT = ESC .. "[D", ESC .. "[C"

get_moves = ->
  t = shot.term_text() or ""
  tonumber(t\match("Moves:(%d+)")) or 0

-- Count foundations that hold at least one card (row 2 cols 25..55 contain ┌─────┐ instead of ┌ ┐)
count_foundations = ->
  t = shot.term_text() or ""
  lines = {}
  for ln in (t .. "\n")\gmatch "([^\n]*)\n"
    table.insert lines, ln
  top_ln = lines[2] or ""
  -- Foundations sit after stock + waste; count solid card tops '┌─────┐' after col 20 (UTF-8 chars)
  n = 0
  for _ in top_ln\gmatch "┌─────┐"
    n += 1
  -- Stock + waste can contribute up to 2 solid '┌─────┐' (in draw-3 waste shows 1 full top + 2 strips)
  math.max(0, n - 2)

goto_slot = (target) ->
  shot.term_input(ESC)
  shot.term_input(RIGHT) -- lands on slot 7 (tableau col 1)
  if target < 7
    for _ = 1, 7 - target
      shot.term_input(LEFT)
  elseif target > 7
    for _ = 1, target - 7
      shot.term_input(RIGHT)

step_slots = (from_s, to_s) ->
  if to_s > from_s
    for _ = 1, to_s - from_s
      shot.term_input(RIGHT)
  elseif to_s < from_s
    for _ = 1, from_s - to_s
      shot.term_input(LEFT)

try_to_found = (slot) ->
  before = get_moves!
  goto_slot slot
  shot.term_input(ENTER)
  shot.wait_ms(30)
  shot.term_input(ENTER)
  get_moves! > before

try_move = (from_s, to_s) ->
  before = get_moves!
  goto_slot from_s
  shot.term_input(ENTER)
  step_slots from_s, to_s
  shot.term_input(ENTER)
  get_moves! > before

shot.command("solitaire:open")
shot.wait_ms(600)

-- Use Draw-3 mode so the waste pile fans up to 3 cards visibly
shot.term_input("3")
shot.wait_ms(100)

-- Play real keyboard moves until we have a rich mid-game board (foundations + tableau moves + fanned waste)
best_found = 0
for attempt = 1, 3
  shot.term_input("n") if attempt > 1
  shot.wait_ms(100)
  shot.term_input(" ") -- initial draw-3 so waste has 3 fanned cards
  tab_moves = 0
  found_moves = 0
  for round = 1, 10
    -- 1. Collect any available Aces/2s/3s to foundations
    for _ = 1, 4
      moved = false
      if try_to_found(2)
        found_moves += 1
        moved = true
      for col = 7, 13
        if try_to_found(col)
          found_moves += 1
          moved = true
      break unless moved

    -- 2. Try moving waste card onto tableau
    for col = 7, 13
      if try_move(2, col)
        tab_moves += 1
        break

    -- 3. Try 1-2 tableau-to-tableau moves (different columns)
    if tab_moves < 4
      did_tab = false
      for c1 = 7, 13
        for c2 = 7, 13
          continue if c1 == c2
          if try_move(c1, c2)
            tab_moves += 1
            did_tab = true
            break
        break if did_tab

    -- 4. Draw again so waste stays visibly fanned
    shot.term_input(" ")
    break if found_moves >= 2 and tab_moves >= 2 and get_moves! >= 7

  best_found = found_moves
  break if found_moves >= 1 and tab_moves >= 1

-- Leave cursor cleanly on tableau column 4 with a clean status bar (no "Illegal move")
goto_slot 10
shot.wait_ms(300)

shot.capture_png("/tmp/sol-readme/shot-readme.png")
print("SOL_README_SHOT_DONE moves=" .. tostring(get_moves!) .. " found=" .. tostring(best_found))
