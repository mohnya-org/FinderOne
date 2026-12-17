import AppKit
import ApplicationServices

@MainActor
final class FinderWindowMonitor {
    private let permissionManager: AccessibilityPermissionManager
    private let onMultipleWindowsDetected: (Bool) -> Void
    private let onWindowSnapshot: (Int) -> Void
    private let onPermissionChanged: (Bool) -> Void
    private let onLog: (String) -> Void

    private var observer: AXObserver?
    private var observedPID: pid_t?
    private(set) var createdWindow: AXUIElement?
    private var lastDestination: AXUIElement?
    private var timer: Timer?

    // Finder can omit windows on other Spaces. Include the previous host if it
    // is still a standard window, and never count the incoming window as a host.
    func mergeDestination() -> AXUIElement? {
        guard let pid = observedPID else { return nil }
        let app = AXUIElementCreateApplication(pid)
        let windows: [AXUIElement] = Self.attribute(app, kAXWindowsAttribute) ?? []
        return chooseDestination(from: windows)
    }

    private func chooseDestination(from windows: [AXUIElement]) -> AXUIElement? {
        var candidates = windows
        if let lastDestination {
            candidates.removeAll { CFEqual($0, lastDestination) }
            candidates.insert(lastDestination, at: 0)
        }
        var best: AXUIElement?
        var bestCount = 0
        var bestHasToolbar = false
        for window in candidates {
            if let createdWindow, CFEqual(window, createdWindow) { continue }
            guard Self.attribute(window, kAXSubroleAttribute) as String? == kAXStandardWindowSubrole else { continue }
            let count = Self.tabCount(window)
            guard count >= bestCount else { continue }
            // A bare DMG installer can be first in AX order on startup or a manual merge.
            let children: [AXUIElement] = Self.attribute(window, kAXChildrenAttribute) ?? []
            let hasToolbar = children.contains { Self.attribute($0, kAXRoleAttribute) as String? == kAXToolbarRole }
            if count > bestCount || (hasToolbar && !bestHasToolbar) {
                bestHasToolbar = hasToolbar
                best = window
                bestCount = count
            }
        }
        lastDestination = best
        return best
    }

    private static func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var result: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &result) == .success else { return nil }
        return result as? T
    }

    private static func tabCount(_ window: AXUIElement) -> Int {
        func count(in element: AXUIElement, depth: Int) -> Int {
            if let tabs: [AXUIElement] = attribute(element, kAXTabsAttribute), !tabs.isEmpty { return tabs.count }
            guard depth < 4, let children: [AXUIElement] = attribute(element, kAXChildrenAttribute) else { return 1 }
            if attribute(element, kAXRoleAttribute) as String? == kAXTabGroupRole {
                return max(1, children.filter { attribute($0, kAXRoleAttribute) as String? == kAXRadioButtonRole }.count)
            }
            var largest = 1
            for child in children {
                let role: String? = attribute(child, kAXRoleAttribute)
                if role == kAXTabGroupRole || role == kAXGroupRole || role == kAXSplitGroupRole {
                    largest = max(largest, count(in: child, depth: depth + 1))
                }
            }
            return largest
        }
        return count(in: window, depth: 0)
    }

    nonisolated static func fullScreenState(_ window: AXUIElement) -> Bool? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(window, "AXFullScreen" as CFString, &value) == .success else { return nil }
        return value as? Bool
    }

    func clearCreatedWindow() {
        createdWindow = nil
    }

    func createdWindowAttribute(_ key: String) -> String? {
        guard let createdWindow else { return nil }
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(createdWindow, key as CFString, &value) == .success else { return nil }
        return value as? String
    }

    private func stopObserving() {
        if let observer {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        }
        lastDestination = nil
        observer = nil
        observedPID = nil
        createdWindow = nil
    }

    private func observeCreation(pid: pid_t) {
        guard observedPID != pid else { return }
        stopObserving()
        var newObserver: AXObserver?
        let result = AXObserverCreate(pid, { _, element, _, context in
            guard let context else { return }
            // This observer is installed exclusively on the main run loop.
            MainActor.assumeIsolated {
                let monitor = Unmanaged<FinderWindowMonitor>.fromOpaque(context).takeUnretainedValue()
                var role: CFTypeRef?
                guard AXUIElementCopyAttributeValue(element, kAXSubroleAttribute as CFString, &role) == .success,
                      role as? String == kAXStandardWindowSubrole else { return }
                monitor.createdWindow = element
                monitor.onMultipleWindowsDetected(true)
            }
        }, &newObserver)
        guard result == .success, let newObserver,
              AXObserverAddNotification(newObserver, AXUIElementCreateApplication(pid),
                                        kAXWindowCreatedNotification as CFString,
                                        Unmanaged.passUnretained(self).toOpaque()) == .success else { return }
        observer = newObserver
        observedPID = pid
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(newObserver), .commonModes)
    }
    private var lastKnownWindowCount = 0
    private var lastDetectionDiagnostic: String?

    init(
        permissionManager: AccessibilityPermissionManager,
        onMultipleWindowsDetected: @escaping (Bool) -> Void,
        onWindowSnapshot: @escaping (Int) -> Void,
        onPermissionChanged: @escaping (Bool) -> Void,
        onLog: @escaping (String) -> Void
    ) {
        self.permissionManager = permissionManager
        self.onMultipleWindowsDetected = onMultipleWindowsDetected
        self.onWindowSnapshot = onWindowSnapshot
        self.onPermissionChanged = onPermissionChanged
        self.onLog = onLog
    }

    func start() {
        guard timer == nil else { return }

        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.pollFinderWindows()
            }
        }
        RunLoop.main.add(timer!, forMode: .common)
        pollFinderWindows()
    }

    func stop() {
        stopObserving()
        timer?.invalidate()
        timer = nil
        lastKnownWindowCount = 0
        lastDetectionDiagnostic = nil
        onWindowSnapshot(0)
    }

    func refreshNow() {
        pollFinderWindows()
    }

    private func pollFinderWindows() {
        let granted = permissionManager.refresh(prompt: false)
        onPermissionChanged(granted)
        guard granted else {
            lastKnownWindowCount = 0
            onWindowSnapshot(0)
            return
        }

        guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first else {
            if lastKnownWindowCount != 0 {
                onLog("Finder is not running.")
            }
            lastKnownWindowCount = 0
            onWindowSnapshot(0)
            return
        }

        observeCreation(pid: finder.processIdentifier)
        let currentWindowCount = windowCount(for: finder.processIdentifier)
        onWindowSnapshot(currentWindowCount)

        if currentWindowCount > 1 {
            if currentWindowCount > lastKnownWindowCount {
                onLog("Detected \(currentWindowCount) Finder windows for automatic merge.")
            }
            // Retry even when the previous merge failed without changing the count.
            onMultipleWindowsDetected(false)
        }
        lastKnownWindowCount = currentWindowCount
    }

    private func windowCount(for pid: pid_t) -> Int {
        let appElement = AXUIElementCreateApplication(pid)
        var value: CFTypeRef?
        let result = AXUIElementCopyAttributeValue(appElement, kAXWindowsAttribute as CFString, &value)

        let windows = result == .success ? (value as? [AXUIElement] ?? []) : []
        _ = chooseDestination(from: windows)
        let standardCount = windows.filter { window in
            var subrole: CFTypeRef?
            guard AXUIElementCopyAttributeValue(window, kAXSubroleAttribute as CFString, &subrole) == .success else {
                return false
            }
            return subrole as? String == kAXStandardWindowSubrole
        }.count

        // AX can omit newly created windows or expose a different subrole.
        // Use visible WindowServer windows as a second signal; the enabled Finder
        // merge menu remains the authority on whether these can actually merge.
        let visibleWindows = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] ?? []
        let visibleCount = Self.visibleFinderWindowCount(visibleWindows, pid: pid)
        let diagnostic = "Finder detection: AX standard=\(standardCount), AX total=\(windows.count), visible=\(visibleCount), AX error=\(result.rawValue)."
        if diagnostic != lastDetectionDiagnostic {
            onLog(diagnostic)
            lastDetectionDiagnostic = diagnostic
        }
        return max(standardCount, visibleCount)
    }

    nonisolated static func visibleFinderWindowCount(_ windows: [[String: Any]], pid: pid_t) -> Int {
        windows.filter { window in
            guard (window[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == pid,
                  (window[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let bounds = window[kCGWindowBounds as String] as? [String: Any],
                  let width = bounds["Width"] as? NSNumber,
                  let height = bounds["Height"] as? NSNumber else { return false }
            return width.doubleValue > 0 && height.doubleValue > 0
        }.count
    }
}
