// Entry point: a menu bar-only app.

import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let controller = MenuController()
app.run()
