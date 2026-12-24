{
  name: "solitaire"
  version: "0.1.0"
  description: "Klondike solitaire in a Workarea TUI tab (mouse drag & drop + keyboard)"
  author: "movablecode"
  min_pyro: "0.8.0"
  entry: "init.lua"
  vm: "main"
  standalone: true

  activation: {
    on_command: {
      "solitaire:open"
      "solitaire:draw-one"
      "solitaire:draw-three"
    }
  }

  commands: {
    { id: "solitaire:open",       desc: "Solitaire: Open / Focus Game" }
    { id: "solitaire:draw-one",   desc: "Solitaire: Draw-1 Mode" }
    { id: "solitaire:draw-three", desc: "Solitaire: Draw-3 Mode" }
  }

  permissions: {
    net: false
    fs: false
    process: false
    ffi: false
  }
}
