#if !APP_STORE
import AppKit
import ApplicationServices

/// Reads the now-playing track out of a Safari Web App through the accessibility API.
///
/// A web app has no scripting dictionary — no `do JavaScript`, not even the standard suite's
/// `windows` — so the DOM read that serves a browser tab is unavailable. Its window title
/// carries the track name and nothing else; the artist lives in the player bar, and the
/// accessibility tree is the only way to reach it.
///
/// ## Why this is anchored on the clock, not on structure
///
/// Walking to "the sixth child of the fourth group" would be the same class of fragility as a
/// CSS selector, and this project has been bitten by exactly that. The AX tree does contain a
/// far better anchor: the player bar's progress readout, which is always of the shape
/// `M:SS / M:SS`. Immediately after it come the title and then the artist, as observed live:
///
///     [StaticText] 0:19 / 2:05     ← anchor
///     [StaticText] Pink            ← title
///     [Link]       Two Feet        ← artist
///     [StaticText]  •
///     [Link]       Pink            ← album
///     [StaticText] 2020
///
/// A time format is a shape, not a name, so it survives a redesign that renames every class.
/// If the anchor is ever missing the caller simply falls back to the window title.
///
/// Not reachable, and checked rather than assumed: the artwork. `AXWebArea`'s `AXURL` reports
/// only `https://music.youtube.com/` — a single-page app never puts the video id in the
/// document URL — and no `AXImage` in the tree exposes a URL or alt text (941 elements
/// examined). So YouTube's own thumbnail cannot be had here; cover art comes from the catalog.
enum WebAppAccessibilityReader {
    static let bundlePrefix = "com.apple.Safari.WebApp"

    struct Reading {
        var title: String
        var artist: String?
        var windowTitle: String
        var bundleID: String
    }

    /// AX calls are synchronous and this walks a few hundred elements (measured at ~0.10 s),
    /// so it runs off the main thread.
    static func read() async -> Reading? {
        await withCheckedContinuation { (cont: CheckedContinuation<Reading?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: readSync())
            }
        }
    }

    private static func readSync() -> Reading? {
        guard AXIsProcessTrusted() else { return nil }
        guard let app = NSWorkspace.shared.runningApplications.first(where: {
            ($0.bundleIdentifier ?? "").hasPrefix(bundlePrefix)
        }), let bundleID = app.bundleIdentifier else { return nil }

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        guard let windows = attribute(axApp, kAXWindowsAttribute) as? [AXUIElement],
              let window = windows.first else { return nil }
        let windowTitle = (attribute(window, kAXTitleAttribute) as? String) ?? ""

        var texts: [String] = []
        collectText(window, depth: 0, into: &texts)

        // The clock anchor, then title, then artist.
        if let i = texts.lastIndex(where: { isProgressReadout($0) }) {
            let after = texts[(i + 1)...].filter { !isSeparator($0) }
            if let title = after.first, !title.isEmpty {
                // The artist repeats (a link and its own label), so the next DISTINCT value.
                let artist = after.dropFirst().first { $0 != title }
                return Reading(title: title, artist: artist, windowTitle: windowTitle, bundleID: bundleID)
            }
        }
        guard !windowTitle.isEmpty else { return nil }
        return Reading(title: "", artist: nil, windowTitle: windowTitle, bundleID: bundleID)
    }

    /// `M:SS / M:SS`, or with hours.
    private static func isProgressReadout(_ s: String) -> Bool {
        s.range(of: #"^\s*\d+:\d{2}(:\d{2})?\s*/\s*\d+:\d{2}(:\d{2})?\s*$"#,
                options: .regularExpression) != nil
    }

    private static func isSeparator(_ s: String) -> Bool {
        let t = s.trimmingCharacters(in: .whitespaces)
        return t.isEmpty || t == "•" || t == "," || t == "ve" || t == "and"
    }

    private static func collectText(_ el: AXUIElement, depth: Int, into out: inout [String]) {
        guard depth <= 16, out.count < 2000 else { return }
        let role = (attribute(el, kAXRoleAttribute) as? String) ?? ""
        if role == "AXStaticText" || role == "AXLink" {
            for name in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                if let s = attribute(el, name) as? String,
                   !s.trimmingCharacters(in: .whitespaces).isEmpty {
                    out.append(s.trimmingCharacters(in: .whitespaces))
                    break
                }
            }
        }
        for child in (attribute(el, kAXChildrenAttribute) as? [AXUIElement]) ?? [] {
            collectText(child, depth: depth + 1, into: &out)
        }
    }

    private static func attribute(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var value: CFTypeRef?
        return AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success ? value : nil
    }
}
#endif
