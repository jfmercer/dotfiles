import AppKit
import OSLog

// Only window metadata. A running authentication service can outlive its UI.
let owners: Set<String> = [
    "com.apple.LocalAuthentication.UIAgent",
    "com.apple.LocalAuthenticationRemoteService",
]
let logger = Logger(subsystem: "com.jfmercer.touch-id-alert", category: "monitor")

struct Reminder {
    private var due: TimeInterval?

    mutating func update(visible: Bool, now: TimeInterval) -> Bool {
        guard visible else {
            due = nil
            return false
        }
        if let due, now < due { return false }
        due = now + 15
        return true
    }
}

// 1Password 8 hosts its own floating sheet. Ignore its normal windows
// and allow height to vary with the action and available approval methods.
func isPrompt(owner: String, layer: Int, width: Double, height: Double) -> Bool {
    owners.contains(owner) || (owner == "com.1password.1password" &&
        layer == 101 && width == 400 && (250...600).contains(height))
}

func promptVisible() -> Bool? {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
    guard session[kCGSessionOnConsoleKey as String] as? Bool == true,
          session[kCGSessionLoginDoneKey as String] as? Bool == true,
          session["CGSSessionScreenIsLocked"] as? Bool != true else { return false }
    guard let windows = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements],
                                                  kCGNullWindowID) as? [[String: Any]] else { return nil }
    var visible = false
    var identifiers = [pid_t: String]()
    for window in windows {
        guard let pid = window[kCGWindowOwnerPID as String] as? pid_t,
              (window[kCGWindowAlpha as String] as? Double ?? 1) > 0,
              let id = identifiers[pid] ?? NSRunningApplication(processIdentifier: pid)?.bundleIdentifier else { continue }
        identifiers[pid] = id
        if id == "com.apple.ScreenSaver.Engine" || id == "com.apple.ScreenSaver.Engine.legacyScreenSaver" {
            return false
        }
        let bounds = window[kCGWindowBounds as String] as? [String: Double]
        if isPrompt(owner: id, layer: window[kCGWindowLayer as String] as? Int ?? 0,
                    width: bounds?["Width"] ?? 0, height: bounds?["Height"] ?? 0) {
            visible = true
        }
    }
    return visible
}

var reminder = Reminder()
if CommandLine.arguments.contains("--self-test") {
    let app = "com.1password.1password"
    precondition(isPrompt(owner: app, layer: 101, width: 400, height: 325))
    precondition(!isPrompt(owner: app, layer: 0, width: 400, height: 325))
    precondition(!isPrompt(owner: "other", layer: 101, width: 400, height: 325))
    for (time, visible, ping) in [(0.0,true,true), (1,true,false), (14.9,true,false),
                                  (15,true,true), (30,true,true), (31,false,false),
                                  (32,true,true), (33,false,false), (60,false,false)] {
        precondition(reminder.update(visible: visible, now: time) == ping)
    }
    print("Reminder checks passed")
    exit(0)
}

let probe = CommandLine.arguments.contains("--probe")
var previous: Bool?
var failed = false
let sound = NSSound(contentsOfFile: "/System/Library/Sounds/Ping.aiff", byReference: true)
func sample() {
    let visible = promptVisible()
    if visible == nil && !failed {
        logger.error("Window or session metadata unavailable")
        if probe { print("Metadata unavailable") }
    }
    failed = visible == nil
    if probe && previous != visible {
        print(visible == true ? "Prompt detected" : "Idle")
    }
    previous = visible
    if reminder.update(visible: visible == true, now: ProcessInfo.processInfo.systemUptime) {
        if probe { print("Ping") }
        if sound?.play() != true { logger.error("Could not play Ping") }
    }
}
sample()
Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in sample() }
RunLoop.main.run()
