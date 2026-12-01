import AppKit
import CoreGraphics
setbuf(stdout, nil)
// A bare RunLoop does not pump AppKit's screen-change events. Run a background
// NSApplication so reconnects and resolution changes update its screen state.
let application = NSApplication.shared
application.setActivationPolicy(.prohibited)
// Prints one line per app event for wsbar.py:
//   activate\t<app name>   an app became the frontmost one (to notice when a click on the Dock / Cmd+Tab
//                          activates an app but AeroSpace then sends the focus somewhere else)
//   terminate\t<app name>  an app quit (AeroSpace has no event for closed windows, so the bar would
//                          only find out at its next periodic check)
//   displays              display topology settled, or the system woke up
// Reuse this resident process instead of polling monitors or spawning another watcher.
var displayRefresh: DispatchWorkItem?
var previousDisplays: String?
var forceDisplayRefresh = false

func scheduleDisplayRefresh(force: Bool = false) {
    // Called on the main queue: dock displays often arrive as a burst of callbacks.
    forceDisplayRefresh = forceDisplayRefresh || force
    displayRefresh?.cancel()
    let work = DispatchWorkItem {
        var ids = [CGDirectDisplayID](repeating: 0, count: 32)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(UInt32(ids.count), &ids, &count) == .success,
              count > 0 else { return }
        let signature = ids.prefix(Int(count)).sorted().map { id in
            let b = CGDisplayBounds(id)
            return "\(id):\(b.origin.x),\(b.origin.y),\(b.width),\(b.height):\(CGDisplayPixelsWide(id)),\(CGDisplayPixelsHigh(id))"
        }.joined(separator: ";")
        if forceDisplayRefresh || signature != previousDisplays {
            previousDisplays = signature
            print("displays")
        }
        forceDisplayRefresh = false
    }
    displayRefresh = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
}

let displayCallback: CGDisplayReconfigurationCallBack = { _, flags, _ in
    // Begin callbacks precede the new geometry; only consume completed changes.
    guard !flags.contains(.beginConfigurationFlag) else { return }
    DispatchQueue.main.async { scheduleDisplayRefresh() }
}
if CGDisplayRegisterReconfigurationCallback(displayCallback, nil) != .success {
    fputs("appwatch: could not subscribe to display changes\n", stderr)
}
NotificationCenter.default.addObserver(
    forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { _ in
    scheduleDisplayRefresh()
}
NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { _ in
    scheduleDisplayRefresh(force: true)
}
scheduleDisplayRefresh()

NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil) { n in
    let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    print("activate\t\(app?.localizedName ?? "?")")
}
NSWorkspace.shared.notificationCenter.addObserver(
    forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: nil) { n in
    let app = n.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
    print("terminate\t\(app?.localizedName ?? "?")")
}
application.run()
