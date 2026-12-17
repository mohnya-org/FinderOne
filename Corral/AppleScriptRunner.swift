import AppKit
import ApplicationServices

struct AppleScriptRunner {
    enum MergeResult {
        case merged(Int)
        case skipped(String)
    }

    enum ScriptError: LocalizedError {
        case compileFailure
        case executionFailure(String)
        case malformedResult

        var errorDescription: String? {
            switch self {
            case .compileFailure:
                return "Failed to compile AppleScript."
            case .executionFailure(let message):
                return message
            case .malformedResult:
                return "AppleScript returned an unexpected value."
            }
        }
    }

    func mergeFinderWindows(
        allowActivation: Bool = false,
        destination: AXUIElement? = nil,
        preferredTabTitle: String? = nil,
        preferredTargetPath: String? = nil,
        preferredDocumentToken: String? = nil
    ) throws -> MergeResult {
        var sourceTitle = preferredTabTitle
        var sourcePath = preferredTargetPath
        var sourceDocument = preferredDocumentToken
        var sourceID: Int?
        var canTransferFolder = false
        var destinationFullScreen = false
        if let destination {
            guard let state = FinderWindowMonitor.fullScreenState(destination) else { return .skipped("Destination window is unavailable.") }
            destinationFullScreen = state
            guard let finder = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.finder").first,
                  allowActivation || finder.isActive else { return .skipped("Finder is not frontmost.") }
            let frontPath = frontFinderWindowTargetPath()
            let frontDocument = frontFinderWindowDocumentToken()
            let frontTitle = frontFinderWindowTitle()
            if sourceTitle == nil && sourcePath == nil && sourceDocument == nil {
                sourceTitle = frontTitle
                sourcePath = frontPath
                sourceDocument = frontDocument
            }
            let samePath: Bool
            if let sourcePath, let frontPath {
                samePath = URL(fileURLWithPath: sourcePath).resolvingSymlinksInPath().standardizedFileURL.path
                    == URL(fileURLWithPath: frontPath).resolvingSymlinksInPath().standardizedFileURL.path
            } else {
                samePath = false
            }
            if (sourceDocument != nil && sourceDocument == frontDocument)
                || samePath
                || (sourcePath == nil && sourceDocument == nil && sourceTitle == frontTitle) {
                sourceID = executeOptionalStringScript("tell application \"Finder\" to return (id of front Finder window) as text").flatMap(Int.init)
            }
            if allowActivation && !finder.isActive { finder.activate() }
            let app = AXUIElementCreateApplication(finder.processIdentifier)
            guard finder.isActive else { return .skipped("Finder is not frontmost.") }
            var originalWindow: CFTypeRef?
            if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &originalWindow) == .success,
               let originalWindow, !CFEqual(originalWindow, destination),
               sourceID != nil, let frontPath {
                canTransferFolder = true
                sourcePath = frontPath
            }
            if canTransferFolder {
                // Choosing a Window menu entry also switches Spaces. AXRaise
                // alone can set AXFocusedWindow before the Space is visible.
                var title: CFTypeRef?
                if AXUIElementCopyAttributeValue(destination, kAXTitleAttribute as CFString, &title) == .success,
                   let title = title as? String {
                    _ = executeOptionalStringScript("""
                    tell application "System Events" to tell process "Finder"
                        repeat with menuName in {"Window", "ウインドウ", "ウィンドウ"}
                            try
                                if not frontmost then return ""
                                set entries to menu items of menu 1 of menu bar item (contents of menuName) of menu bar 1
                                -- Window entries follow the last separator, after the commands.
                                repeat with entry in reverse of entries
                                    set entryTitle to name of entry
                                    if entryTitle is missing value or entryTitle is "" then exit repeat
                                    if entryTitle is \(appleScriptStringLiteral(title)) then
                                        click entry
                                        return "selected"
                                    end if
                                end repeat
                            end try
                        end repeat
                    end tell
                    """)
                }
            }
            guard finder.isActive else { return .skipped("Finder is not frontmost.") }
            AXUIElementSetAttributeValue(destination, kAXMainAttribute as CFString, kCFBooleanTrue)
            AXUIElementPerformAction(destination, kAXRaiseAction as CFString)
            var focused = false
            for _ in 0..<30 {
                guard finder.isActive else { return .skipped("Finder is not frontmost.") }
                var window: CFTypeRef?
                if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success,
                   let window, CFEqual(window, destination) {
                    focused = true
                    break
                }
                Thread.sleep(forTimeInterval: 0.05)
            }
            guard focused else { return .skipped("Waiting for the destination Finder window to receive focus.") }
        }
        let preferredTabTitleLiteral = appleScriptStringLiteral(sourceTitle)
        let preferredTargetPathLiteral = appleScriptStringLiteral(sourcePath)
        let preferredDocumentTokenLiteral = appleScriptStringLiteral(sourceDocument)
        let script = """
        set mergeMenuNames to {"Merge All Windows", "すべてのウインドウを結合", "すべてのウィンドウを結合"}
        set windowMenuNames to {"Window", "ウインドウ", "ウィンドウ"}
        set preferredTabTitle to \(preferredTabTitleLiteral)
        set preferredTargetPath to \(preferredTargetPathLiteral)
        set preferredDocumentToken to \(preferredDocumentTokenLiteral)

        on finderFrontWindowTitle()
            tell application "Finder"
                try
                    return name of front Finder window
                on error
                    return missing value
                end try
            end tell
        end finderFrontWindowTitle

        on finderFrontWindowTargetPath()
            tell application "Finder"
                try
                    return POSIX path of (target of front Finder window as alias)
                on error
                    return missing value
                end try
            end tell
        end finderFrontWindowTargetPath

        on finderFrontWindowDocumentToken()
            tell application "System Events"
                tell process "Finder"
                    try
                        return value of attribute "AXDocument" of front window
                    on error
                        return missing value
                    end try
                end tell
            end tell
        end finderFrontWindowDocumentToken

        on destinationModeMatches()
            tell application "System Events" to tell process "Finder"
                try
                    set focusedWindow to value of attribute "AXFocusedWindow"
                    return (value of attribute "AXFullScreen" of focusedWindow) is \(destinationFullScreen ? "true" : "false")
                on error
                    return false
                end try
            end tell
        end destinationModeMatches

        on standardFinderWindowCount()
            tell application "System Events"
                tell process "Finder"
                    -- Read the same AX attribute used by the Swift monitor explicitly.
                    -- Do not rely on System Events' whose-filter evaluation.
                    set standardCount to 0
                    repeat with candidateWindow in windows
                        if value of attribute "AXSubrole" of candidateWindow is "AXStandardWindow" then
                            set standardCount to standardCount + 1
                        end if
                    end repeat
                    return standardCount
                end tell
            end tell
        end standardFinderWindowCount

        on matchesTarget(targetPath, documentToken, tabTitle)
            if documentToken is not missing value then
                if my finderFrontWindowDocumentToken() is documentToken then return true
            end if
            if targetPath is not missing value then
                set currentPath to my finderFrontWindowTargetPath()
                if currentPath is targetPath or currentPath is (targetPath & "/") then return true
            end if
            if targetPath is missing value and documentToken is missing value then
                if tabTitle is not missing value then return my finderFrontWindowTitle() is tabTitle
            end if
            return false
        end matchesTarget

        on selectedTabMatches(tabID, targetPath, documentToken, tabTitle)
            if tabID is not missing value then
                tell application "Finder" to return (id of front Finder window) is tabID
            end if
            return my matchesTarget(targetPath, documentToken, tabTitle)
        end selectedTabMatches

        on restorePreferredTab(tabID, targetPath, documentToken, tabTitle)
            if my selectedTabMatches(tabID, targetPath, documentToken, tabTitle) then return true
            tell application "System Events" to tell process "Finder"
                set nextTabCommand to missing value
                repeat 12 times
                    if not frontmost then return false
                    repeat with menuName in {"Window", "ウインドウ", "ウィンドウ"}
                        try
                            set windowMenu to menu 1 of menu bar item (contents of menuName) of menu bar 1
                            repeat with commandName in {"Show Next Tab", "次のタブを表示"}
                                set candidate to menu item (contents of commandName) of windowMenu
                                if exists candidate then
                                    if enabled of candidate then set nextTabCommand to candidate
                                end if
                            end repeat
                        end try
                        if nextTabCommand is not missing value then exit repeat
                    end repeat
                    if nextTabCommand is not missing value then exit repeat
                    delay 0.05
                end repeat
                if nextTabCommand is missing value then return false
                tell application "Finder" to set maxSteps to count of Finder windows
                -- Finder exposes individual tabs as Finder windows in its scripting dictionary.
                repeat with stepIndex from 1 to (maxSteps + 1)
                    if not frontmost then return false
                    click nextTabCommand
                    repeat 5 times
                        delay 0.05
                        if my selectedTabMatches(tabID, targetPath, documentToken, tabTitle) then return true
                    end repeat
                end repeat
                return false
            end tell
        end restorePreferredTab

        tell application "Finder"
            if not running then
                return "skip|Finder is not running."
            end if

            -- Polling and manual merges have no creation event to identify the target.
            if preferredTabTitle is missing value and preferredDocumentToken is missing value and preferredTargetPath is missing value then
                set preferredTabTitle to my finderFrontWindowTitle()
                set preferredTargetPath to my finderFrontWindowTargetPath()
                set preferredDocumentToken to my finderFrontWindowDocumentToken()
            end if
            set preferredTabID to \(sourceID.map(String.init) ?? "missing value")
            if preferredTabID is missing value and my matchesTarget(preferredTargetPath, preferredDocumentToken, preferredTabTitle) then
                try
                    set preferredTabID to id of front Finder window
                end try
            end if
        end tell

        -- The monitor already detected multiple windows. Let Finder's enabled menu
        -- command decide whether merging is possible, even if AX counts disagree.
        set finderWindowCount to my standardFinderWindowCount()
        tell application "System Events"
            set finderProcess to process "Finder"
            tell finderProcess
                -- Automatic retries must never steal focus from another app.
                if not frontmost and not \(allowActivation ? "true" : "false") then
                    return "skip|Finder is not frontmost."
                end if
                set hadToolbar to false
                set savedSidebarWidth to 0
                if \(destination != nil ? "true" : "false") then
                    repeat 40 times
                        if not frontmost then return "skip|Finder is not frontmost."
                        if my destinationModeMatches() then exit repeat
                        delay 0.05
                    end repeat
                    if not my destinationModeMatches() then return "skip|Waiting for destination window."
                    -- Capture the focused host before the incoming tab can change its layout.
                    tell application "Finder"
                        try
                            set hadToolbar to toolbar visible of front Finder window
                            if hadToolbar then set savedSidebarWidth to sidebar width of front Finder window
                        end try
                    end tell
                end if
                set totalWindowCount to count of windows
                set didMerge to false

                if not \(canTransferFolder ? "true" : "false") then
                    repeat with windowMenuName in windowMenuNames
                        if exists menu bar item (contents of windowMenuName) of menu bar 1 then
                            tell menu bar item (contents of windowMenuName) of menu bar 1
                                tell menu 1
                                    repeat with mergeMenuName in mergeMenuNames
                                        if exists menu item (contents of mergeMenuName) then
                                            if not enabled of menu item (contents of mergeMenuName) then exit repeat
                                            if \(allowActivation ? "true" : "false") then
                                                tell application "Finder" to activate
                                            else
                                                if not frontmost of finderProcess then return "skip|Finder is not frontmost."
                                            end if
                                            if \(destination != nil ? "true" : "false") then
                                                if not my destinationModeMatches() then return "skip|Destination window lost focus."
                                            end if
                                            click menu item (contents of mergeMenuName)
                                            set didMerge to true
                                            exit repeat
                                        end if
                                    end repeat
                                end tell
                            end tell
                        end if

                        if didMerge then
                            exit repeat
                        end if
                    end repeat

                end if

                -- Finder can disable Merge All Windows between Spaces. Transfer
                -- the folder into a new tab of the destination window in that case.
                if not didMerge and \(canTransferFolder ? "true" : "false") then
                    if not frontmost then return "skip|Finder is not frontmost."
                    if not my destinationModeMatches() then return "skip|Destination window lost focus."
                    tell application "Finder"
                        set previousIDs to id of every Finder window
                        set hostID to id of front Finder window
                        if hostID is preferredTabID then return "skip|Waiting for the destination Space."
                        set sourceFolder to target of Finder window id preferredTabID as alias
                    end tell
                    set newTabCommand to missing value
                    repeat with fileName in {"File", "ファイル"}
                        repeat with tabName in {"New Tab", "新規タブ"}
                            try
                                set cmd to menu item (contents of tabName) of menu 1 of menu bar item (contents of fileName) of menu bar 1
                                if enabled of cmd then set newTabCommand to cmd
                            end try
                        end repeat
                    end repeat
                    if newTabCommand is missing value then return "skip|New Tab is unavailable."
                    if not frontmost then return "skip|Finder is not frontmost."
                    click newTabCommand
                    repeat 20 times
                        tell application "Finder" to set newID to id of front Finder window
                        if previousIDs does not contain newID then exit repeat
                        delay 0.05
                    end repeat
                    if previousIDs contains newID then return "skip|New tab unconfirmed."
                    if not frontmost or not my destinationModeMatches() then return "skip|New tab lost destination focus."
                    tell application "Finder" to set target of Finder window id newID to sourceFolder
                    repeat 20 times
                        tell application "Finder" to set targetMatches to (target of Finder window id newID as alias) is sourceFolder
                        if targetMatches then exit repeat
                        delay 0.05
                    end repeat
                    if not targetMatches then return "skip|Transferred folder unconfirmed."
                    if not frontmost then return "skip|Finder is not frontmost."
                    tell application "Finder"
                        if id of front Finder window is not newID then return "skip|New tab lost focus."
                        if (target of Finder window id preferredTabID as alias) is not sourceFolder then return "skip|Source folder changed."
                        close Finder window id preferredTabID
                        repeat 20 times
                            if not (exists Finder window id preferredTabID) then exit repeat
                            delay 0.05
                        end repeat
                        if exists Finder window id preferredTabID then return "skip|Original window is still open."
                    end tell
                    set preferredTabID to newID
                    set didMerge to true
                end if
                if not didMerge then
                    return "skip|Merge All Windows unavailable or disabled (AX standard=" & finderWindowCount & ", total=" & totalWindowCount & ")."
                end if
            end tell
        end tell

        -- Wait for the actual window merge, rather than assuming 200 ms is enough.
        repeat 30 times
            if \(canTransferFolder ? "true" : "false") or my standardFinderWindowCount() is 1 then exit repeat
            delay 0.1
        end repeat
        set remainingWindowCount to my standardFinderWindowCount()
        if not \(canTransferFolder ? "true" : "false") and remainingWindowCount is not 1 then
            return "skip|Merge was requested but completion is unconfirmed (AX standard=" & remainingWindowCount & "); will retry."
        end if

        if not my restorePreferredTab(preferredTabID, preferredTargetPath, preferredDocumentToken, preferredTabTitle) then
            return "skip|Windows merged but the requested tab could not be selected."
        end if
        if \(destination != nil ? "true" : "false") then
            tell application "System Events" to tell process "Finder"
                if not frontmost then return "skip|Finder is not frontmost."
                set mergedWindow to value of attribute "AXFocusedWindow"
                if not my destinationModeMatches() then
                    set value of attribute "AXFullScreen" of mergedWindow to \(destinationFullScreen ? "true" : "false")
                end if
                perform action "AXRaise" of mergedWindow
                repeat 30 times
                    if not frontmost then return "skip|Finder is not frontmost."
                    if my destinationModeMatches() then exit repeat
                    delay 0.05
                end repeat
                if not my destinationModeMatches() then return "skip|Destination display mode unconfirmed."
                if hadToolbar and frontmost then
                    if my selectedTabMatches(preferredTabID, preferredTargetPath, preferredDocumentToken, preferredTabTitle) then
                        tell application "Finder"
                            try
                                set mergedTab to front Finder window
                                if not (toolbar visible of mergedTab) then set toolbar visible of mergedTab to true
                                if savedSidebarWidth > 0 and (sidebar width of mergedTab) is 0 then
                                    set sidebar width of mergedTab to savedSidebarWidth
                                end if
                            end try
                        end tell
                    end if
                end if
            end tell
        end if
        return "merged|" & remainingWindowCount
        """

        var errorInfo: NSDictionary?
        guard let appleScript = NSAppleScript(source: script) else {
            throw ScriptError.compileFailure
        }

        let resultDescriptor = appleScript.executeAndReturnError(&errorInfo)
        if let errorInfo {
            let message = errorInfo[NSAppleScript.errorMessage] as? String ?? "Unknown AppleScript error."
            let code = (errorInfo[NSAppleScript.errorNumber] as? NSNumber)?.intValue
            if code == -1743 {
                throw ScriptError.executionFailure(
                    "Apple Events access was denied (-1743). Allow FinderOne to control Finder and System Events in System Settings > Privacy & Security > Automation. The app must also be signed with the Apple Events entitlement."
                )
            }
            throw ScriptError.executionFailure(code.map { "\(message) (\($0))" } ?? message)
        }

        guard let output = resultDescriptor.stringValue else {
            throw ScriptError.malformedResult
        }

        if output.hasPrefix("skip|") {
            return .skipped(String(output.dropFirst(5)))
        }

        if output.hasPrefix("merged|"), let count = Int(output.split(separator: "|").last ?? "") {
            return .merged(count)
        }

        throw ScriptError.malformedResult
    }

    func frontFinderWindowTitle() -> String? {
        executeOptionalStringScript("""
        tell application "Finder"
            if not running then
                return ""
            end if

            try
                return name of front Finder window
            on error
                return ""
            end try
        end tell
        """)
    }

    func frontFinderWindowTargetPath() -> String? {
        executeOptionalStringScript("""
        tell application "Finder"
            if not running then
                return ""
            end if

            try
                return POSIX path of (target of front Finder window as alias)
            on error
                return ""
            end try
        end tell
        """)
    }

    func frontFinderWindowDocumentToken() -> String? {
        executeOptionalStringScript("""
        tell application "System Events"
            if not (exists process "Finder") then
                return ""
            end if

            tell process "Finder"
                try
                    return value of attribute "AXDocument" of front window
                on error
                    return ""
                end try
            end tell
        end tell
        """)
    }

    private func appleScriptStringLiteral(_ value: String?) -> String {
        guard let value, !value.isEmpty else {
            return "missing value"
        }

        let escapedValue = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")

        return "\"\(escapedValue)\""
    }

    private func executeOptionalStringScript(_ source: String) -> String? {
        var errorInfo: NSDictionary?
        guard let appleScript = NSAppleScript(source: source) else {
            return nil
        }

        let resultDescriptor = appleScript.executeAndReturnError(&errorInfo)
        if errorInfo != nil {
            return nil
        }

        guard let value = resultDescriptor.stringValue, !value.isEmpty else {
            return nil
        }

        return value
    }
}
