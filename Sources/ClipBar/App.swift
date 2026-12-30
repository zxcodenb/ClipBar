import AppKit

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var store: ClipboardStore!
    private var popoverController: ClipboardPopoverController!

    func applicationDidFinishLaunching(_ notification: Notification) {
        store = ClipboardStore()
        popoverController = ClipboardPopoverController(store: store)
        popoverController.onSelection = { [weak self] in
            self?.popover.performClose(nil)
        }

        popover = NSPopover()
        popover.behavior = .transient
        popover.animates = true
        popover.contentSize = NSSize(width: 380, height: 540)
        popover.contentViewController = popoverController

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "doc.on.clipboard", accessibilityDescription: "剪贴板历史")
            button.toolTip = "剪贴板历史"
            button.target = self
            button.action = #selector(togglePopover(_:))
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        store?.stop()
    }

    @objc private func togglePopover(_ sender: Any?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }
}

@main
enum ClipBarMain {
    @MainActor
    static func main() {
        let app = NSApplication.shared
        app.setActivationPolicy(.accessory)
        let delegate = AppDelegate()
        app.delegate = delegate
        app.run()
    }
}
