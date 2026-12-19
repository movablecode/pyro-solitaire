# pyro-solitaire

**Klondike solitaire inside the editor — a 30-second break that opens as a tab, plays with mouse or keyboard, and never leaves the character grid.**

pyro-solitaire is a lazy-load plugin for [pyro](https://github.com/movablecode/pyro). `solitaire:open` opens a Workarea TUI tab with a complete Klondike game: 52-card deal, draw-1 or draw-3, full undo, drag & drop of whole stacks, double-click to send a card to its foundation. The rules are a pure Lua module (`src/model.lua`) with its own test suite; the tab is only a thin renderer on top.

## Features

- Complete Klondike: 7 tableau columns, stock, waste, 4 foundations, alternating-colour descending stacks, kings only on empty columns
- **Draw-1** (endless recycle) and **draw-3** (standard cycle), switchable any time with `1` / `3` or the `solitaire:draw-one` / `solitaire:draw-three` commands
- Mouse: click-click moves, drag & drop (valid runs move as a whole stack), double-click to foundation
- Keyboard-complete: arrows + Enter work without a mouse, and the plugin falls back to keys-only on pyro without `pyro.term.on_mouse`
- Full undo back to the deal, auto-finish, win banner
- Status bar: moves, stock remaining, draw mode
- No permissions needed (`net`, `fs`, `process`, `ffi` all off); closing the tab keeps the game, reopening resumes it

## Commands

| Command | What it does |
| --- | --- |
| `solitaire:open` | Open the game tab (or bring the open one forward) |
| `solitaire:draw-one` | Switch to draw-1 (opens the tab if needed) |
| `solitaire:draw-three` | Switch to draw-3 (opens the tab if needed) |

## Controls

| Input | Action |
| --- | --- |
| Click stock / `Space` | Draw (empty stock recycles the waste) |
| Click card, click target | Select, then move (a selected stack moves whole) |
| Click selected card again | Deselect |
| Drag card or stack, drop on a column / foundation | Move |
| Double-click a card | Send it to its foundation if it fits |
| `n` | New game (new shuffle, keeps the draw mode) |
| `u` | Undo (unlimited, back to the deal) |
| `1` / `3` | Draw-1 / draw-3 |
| `f` | Auto-finish to the foundations (when every tableau card is face-up) |
| Arrow keys, `Enter` | Keyboard cursor: Enter selects, Enter on the target moves |
| `Esc` | Clear selection / cursor |
| `q` or `Tab` | Close the tab (the game is kept) |

## Cell graphics, not sprites

The benchmark is the clean flat-card [fangednewt.com/solitaire](https://fangednewt.com/solitaire/). pyro-solitaire draws cards as 7×7 box-drawing frames (`┌─┐│└┘`) with rank and suit in the corners and a big suit in the middle — red suits in red — so it uses the editor's own font, scales with it, and needs no image assets.
Columns are 8 cells wide (7-wide card + 1 gap); a narrow tab simply clips on the right.

![screenshot placeholder](docs/screenshot.png)

## Install

Requires **pyro ≥ 0.8.0** (mouse routing needs ≥ 0.7.0). Once the plugin is listed in the `movablecode` plugin index
(`https://raw.githubusercontent.com/movablecode/pyro-plugin-index/main/index.json`, a default channel), install it from pyro's plugin manager
and run `solitaire:open`. To try it before that, clone this repo into `plugins/installed/solitaire` next to the pyro executable.

## Layout

| File | Role |
| --- | --- |
| `pyro-plugin.moon` | manifest (lazy, `on_command`) |
| `init.lua` | host glue: tab, commands, input decoding |
| `src/model.lua` | pure rules: `new_game`, `apply`, `legal_moves`, `is_won`, `serialize` |
| `src/ui.lua` | layout, hit-testing, rendering, mouse/keyboard controller |
| `tests/` | `test_model.lua`, `test_ui.lua`, `shot_solitaire.moon` (pyro `--shot` E2E) |

## Running tests

```bash
luajit tests/test_model.lua
luajit tests/test_ui.lua
```

## License

MIT — see [LICENSE](LICENSE).
