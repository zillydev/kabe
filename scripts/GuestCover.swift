import AppKit

// Only the disposable guest may place a window above the desktop.
var virtualized: Int32 = 0
var size = MemoryLayout.size(ofValue: virtualized)
guard sysctlbyname("kern.hv_vmm_present", &virtualized, &size, nil, 0) == 0, virtualized == 1,
  FileManager.default.fileExists(atPath: "/Volumes/My Shared Files/kabe/start")
else { exit(EX_USAGE) }

let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let screen = NSScreen.main!.frame
let window = NSWindow(
  contentRect: screen.insetBy(dx: screen.width * 0.02, dy: screen.height * 0.02),
  styleMask: .borderless, backing: .buffered, defer: false)
window.backgroundColor = NSColor(srgbRed: 0.12, green: 0.55, blue: 0.4, alpha: 1)
window.hasShadow = false
window.orderFrontRegardless()
app.run()
