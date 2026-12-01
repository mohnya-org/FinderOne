import Foundation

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
        preferredTabTitle: String? = nil,
        preferredTargetPath: String? = nil,
        preferredDocumentToken: String? = nil
    ) throws -> MergeResult {
        let preferredTabTitleLiteral = appleScriptStringLiteral(preferredTabTitle)
        let preferredTargetPathLiteral = appleScriptStringLiteral(preferredTargetPath)
        let preferredDocumentTokenLiteral = appleScriptStringLiteral(preferredDocumentToken)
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
            set preferredTabID to missing value
            if my matchesTarget(preferredTargetPath, preferredDocumentToken, preferredTabTitle) then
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
                set totalWindowCount to count of windows
                set didMerge to false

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

                if not didMerge then
                    return "skip|Merge All Windows unavailable or disabled (AX standard=" & finderWindowCount & ", total=" & totalWindowCount & ")."
                end if
            end tell
        end tell

        -- Wait for the actual window merge, rather than assuming 200 ms is enough.
        repeat 30 times
            if my standardFinderWindowCount() is 1 then exit repeat
            delay 0.1
        end repeat
        set remainingWindowCount to my standardFinderWindowCount()
        if remainingWindowCount is not 1 then
            return "skip|Merge was requested but completion is unconfirmed (AX standard=" & remainingWindowCount & "); will retry."
        end if

        if not my restorePreferredTab(preferredTabID, preferredTargetPath, preferredDocumentToken, preferredTabTitle) then
            return "skip|Windows merged but the requested tab could not be selected."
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
