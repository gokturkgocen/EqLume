import AppKit
import ApplicationServices
import Foundation

/// Snapshot of what the user is listening to right now.
struct NowPlayingTrack: Equatable {
    var artist: String
    var title: String
    /// Some sources (Music.app) provide genre directly. nil means "look it up."
    var genre: String?
    /// Bundle ID of the source app, for debugging / status display.
    var sourceBundleID: String

    /// A simple equality key for deduplication (ignoring genre/source variations).
    var identity: String { "\(artist.lowercased())||\(title.lowercased())" }
}

/// Anything that can answer "what's playing in <app> right now?" — Spotify, Music, browsers.
protocol NowPlayingProvider: Sendable {
    var bundleID: String { get }
    func currentTrack() async -> NowPlayingTrack?
}

// MARK: - Spotify (AppleScript)

struct SpotifyProvider: NowPlayingProvider {
    let bundleID = "com.spotify.client"

    func currentTrack() async -> NowPlayingTrack? {
        let script = """
        tell application id "com.spotify.client"
            with timeout of 3 seconds
            if it is running then
                if player state is playing then
                    set t to name of current track
                    set a to artist of current track
                    return t & "‹|›" & a
                end if
            end if
            end timeout
            return ""
        end tell
        """
        guard let out = await AppleScriptRunner.runString(script), !out.isEmpty else { return nil }
        let parts = out.components(separatedBy: "‹|›")
        guard parts.count == 2 else { return nil }
        let title = parts[0].trimmingCharacters(in: .whitespaces)
        let artist = parts[1].trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        return NowPlayingTrack(artist: artist, title: title, genre: nil, sourceBundleID: bundleID)
    }
}

// MARK: - Apple Music (AppleScript — gives us genre directly)

struct MusicProvider: NowPlayingProvider {
    let bundleID = "com.apple.Music"

    func currentTrack() async -> NowPlayingTrack? {
        let script = """
        tell application id "com.apple.Music"
            with timeout of 3 seconds
            if it is running then
                if player state is playing then
                    set t to name of current track
                    set a to artist of current track
                    set g to genre of current track
                    return t & "‹|›" & a & "‹|›" & g
                end if
            end if
            end timeout
            return ""
        end tell
        """
        guard let out = await AppleScriptRunner.runString(script), !out.isEmpty else { return nil }
        let parts = out.components(separatedBy: "‹|›")
        guard parts.count == 3 else { return nil }
        let title  = parts[0].trimmingCharacters(in: .whitespaces)
        let artist = parts[1].trimmingCharacters(in: .whitespaces)
        let genre  = parts[2].trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        return NowPlayingTrack(
            artist: artist, title: title,
            genre: genre.isEmpty ? nil : genre,
            sourceBundleID: bundleID
        )
    }
}

// MARK: - Browser-based providers (YouTube, YouTube Music)

/// Reads any browser tab whose URL points at YouTube / YouTube Music,
/// returns the page title for parsing. Generic across Chrome-derivatives.
private func readBrowserTabTitle(bundleID: String, appName: String, useURLPredicate: Bool = true) async -> (url: String, title: String)? {
    // Chrome / Edge / Brave / Arc — all expose `URL` and `title` of `active tab` / `tabs`.
    // Prefer the ACTIVE tab when possible; fall back to scanning all tabs.
    let script: String
    if useURLPredicate {
        script = """
        tell application id "\(bundleID)"
            if it is not running then return ""
            try
                with timeout of 3 seconds
                set foundURL to ""
                set foundTitle to ""
                -- First try the active tab
                if (count of windows) > 0 then
                    set activeURL to URL of active tab of front window
                    set activeTitle to title of active tab of front window
                    if (activeURL contains "youtube.com" or activeURL contains "youtu.be") then
                        return activeURL & "‹|›" & activeTitle
                    end if
                end if
                -- Otherwise scan all tabs
                repeat with w in windows
                    repeat with t in tabs of w
                        set tabURL to URL of t
                        if (tabURL contains "youtube.com" or tabURL contains "youtu.be") then
                            return tabURL & "‹|›" & (title of t)
                        end if
                    end repeat
                end repeat
                end timeout
            on error
                return ""
            end try
            return ""
        end tell
        """
    } else {
        // Safari uses `name of current tab` instead of `title`, and `URL of current tab`.
        script = """
        tell application "\(appName)"
            if it is not running then return ""
            try
                with timeout of 3 seconds
                if (count of windows) > 0 then
                    set u to URL of current tab of front window
                    set n to name of current tab of front window
                    if (u contains "youtube.com" or u contains "youtu.be") then
                        return u & "‹|›" & n
                    end if
                end if
                repeat with w in windows
                    repeat with t in tabs of w
                        set u to URL of t
                        if (u contains "youtube.com" or u contains "youtu.be") then
                            return u & "‹|›" & (name of t)
                        end if
                    end repeat
                end repeat
                end timeout
            on error
                return ""
            end try
            return ""
        end tell
        """
    }

    guard let out = await AppleScriptRunner.runString(script), !out.isEmpty else { return nil }
    let parts = out.components(separatedBy: "‹|›")
    guard parts.count == 2 else { return nil }
    return (url: parts[0], title: parts[1])
}

struct ChromeProvider: NowPlayingProvider {
    let bundleID = "com.google.Chrome"
    func currentTrack() async -> NowPlayingTrack? {
        guard let (url, title) = await readBrowserTabTitle(bundleID: bundleID, appName: "Google Chrome") else { return nil }
        return parseYouTubeTitle(title: title, url: url, sourceBundle: bundleID)
    }
}

struct ArcProvider: NowPlayingProvider {
    let bundleID = "company.thebrowser.Browser"
    func currentTrack() async -> NowPlayingTrack? {
        guard let (url, title) = await readBrowserTabTitle(bundleID: bundleID, appName: "Arc") else { return nil }
        return parseYouTubeTitle(title: title, url: url, sourceBundle: bundleID)
    }
}

struct BraveProvider: NowPlayingProvider {
    let bundleID = "com.brave.Browser"
    func currentTrack() async -> NowPlayingTrack? {
        guard let (url, title) = await readBrowserTabTitle(bundleID: bundleID, appName: "Brave Browser") else { return nil }
        return parseYouTubeTitle(title: title, url: url, sourceBundle: bundleID)
    }
}

struct EdgeProvider: NowPlayingProvider {
    let bundleID = "com.microsoft.edgemac"
    func currentTrack() async -> NowPlayingTrack? {
        guard let (url, title) = await readBrowserTabTitle(bundleID: bundleID, appName: "Microsoft Edge") else { return nil }
        return parseYouTubeTitle(title: title, url: url, sourceBundle: bundleID)
    }
}

struct SafariProvider: NowPlayingProvider {
    let bundleID = "com.apple.Safari"
    func currentTrack() async -> NowPlayingTrack? {
        guard let (url, title) = await readBrowserTabTitle(bundleID: bundleID, appName: "Safari", useURLPredicate: false) else { return nil }
        return parseYouTubeTitle(title: title, url: url, sourceBundle: bundleID)
    }
}

// MARK: - Title cleaning (shared by all sources)

/// Strips marketing/format noise from a track title so catalog lookups match the
/// canonical recording. Removes any ( ) or [ ] group containing a known keyword
/// (official, video, audio, visualizer, lyric, remaster, remix, version, deluxe,
/// anniversary, live, explicit, HD/4K, etc.) plus a trailing " - Topic".
///
/// Critical for genre accuracy: iTunes often mis-tags specific remaster/remix entries
/// (e.g. Deep Purple "When a Blind Man Cries (2012 Remaster)" is tagged Pop, while the
/// clean title returns Hard Rock). Cleaning before lookup avoids those wrong hits.
func cleanMusicTitle(_ s: String) -> String {
    let noisePattern = #"\s*[\(\[][^\)\]]*\b(official|visualizer|visualiser|lyric|lyrics|audio|hd|hq|4k|8k|uhd|remaster(ed)?|remix|re-?master|mono|stereo|edit|version|deluxe|anniversary|reissue|demo|bonus|explicit|clean|mv|m/v|live|color\s*coded|full\s*(album|concert|version)|radio\s*edit|extended|slowed|sped\s*up|speed\s*up|nightcore|reverb|8d\s*audio|bass\s*boost(ed)?|looped|music\s*video|performance\s*video|video)\b[^\)\]]*[\)\]]"#
    var t = s.replacingOccurrences(of: noisePattern, with: "", options: [.regularExpression, .caseInsensitive])
    t = t.replacingOccurrences(of: #"\s*-\s*Topic$"#, with: "", options: [.regularExpression, .caseInsensitive])
    return t.trimmingCharacters(in: .whitespaces)
}

// MARK: - YouTube / YouTube Music title parser

/// YouTube tab titles aren't standardized. Common shapes:
///   "Artist - Title - YouTube"
///   "Artist - Title (Official Video) - YouTube"
///   "Title - Artist - YouTube Music"            ← YT Music reverses!
///   "(123) Artist - Title - YouTube"            ← (n) prefix when audio is playing in another tab
private func parseYouTubeTitle(title: String, url: String, sourceBundle: String) -> NowPlayingTrack? {
    var work = title

    // Strip leading "(123) " unread-count prefix
    work = work.replacingOccurrences(
        of: #"^\(\d+\)\s*"#,
        with: "",
        options: .regularExpression
    )

    // Determine which suffix marker is present and remove it. Order matters
    // because "- YouTube Music" must match BEFORE "- YouTube".
    let isYouTubeMusic = work.contains("- YouTube Music") || url.contains("music.youtube.com")
    // A Safari Web App's WINDOW title ends in " | YouTube Music", where a browser TAB title
    // ends in " - YouTube Music". Both forms have to be stripped.
    let suffixes = [" - YouTube Music", " - YouTube", " — YouTube Music", " — YouTube",
                    " | YouTube Music", " | YouTube"]
    for s in suffixes {
        if let range = work.range(of: s) {
            work = String(work[..<range.lowerBound])
            break
        }
    }

    work = cleanMusicTitle(work)
    guard !work.isEmpty else { return nil }

    // Split on " - " (en-dash, em-dash, hyphen surrounded by spaces)
    let separators = [" - ", " – ", " — "]
    var parts: [String] = [work]
    for sep in separators {
        if work.contains(sep) {
            parts = work.components(separatedBy: sep).map { $0.trimmingCharacters(in: .whitespaces) }
            break
        }
    }
    guard parts.count >= 2 else { return nil }

    // YouTube: "Artist - Title"
    // YouTube Music: "Title - Artist"
    let artist: String
    let songTitle: String
    if isYouTubeMusic {
        songTitle = parts[0]
        artist = parts[1]
    } else {
        artist = parts[0]
        songTitle = parts.dropFirst().joined(separator: " - ")
    }

    guard !artist.isEmpty, !songTitle.isEmpty else { return nil }
    return NowPlayingTrack(artist: artist, title: songTitle, genre: nil, sourceBundleID: sourceBundle)
}


#if !APP_STORE
/// Accessibility is the one permission macOS never asks for on its own — an app has to
/// request it, and without the request a feature built on it just silently does nothing,
/// which is indistinguishable from a bug. Asked once per launch, and only by a provider whose
/// app is actually running, so nobody who uses neither a web app nor ytm-rs sees the dialog.
enum AccessibilityAccess {
    private static let prompted = AtomicFlag()

    /// True when the permission is granted; otherwise raises the system prompt the first
    /// time it is asked this launch, and reports false either way.
    static func isTrustedAskingOnce() -> Bool {
        if AXIsProcessTrusted() { return true }
        if prompted.claim() {
            let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue()
            _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
        }
        return false
    }
}

final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    /// Returns true the first time only.
    func claim() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if value { return false }
        value = true
        return true
    }
}

/// Reads what is playing in a **Safari Web App** — a site the user added to the Dock, which
/// runs as its own app with bundle id `com.apple.Safari.WebApp.<uuid>`.
///
/// Why this needs its own provider: a web app has NO scripting dictionary. It does not answer
/// `do JavaScript`, and it does not even implement the standard suite's `windows` (both
/// verified: error -1728). So the DOM read that works for a Safari tab is unavailable, and
/// the only thing exposed is the window title, through the accessibility API.
///
/// What that costs, stated plainly: the window title is the TRACK TITLE plus " | YouTube
/// Music" — the artist is NOT in it. It lives in the player bar's byline, which is only
/// reachable by walking the accessibility tree several levels into YT Music's own DOM-derived
/// structure. That was measured as fast (~0.2 s per level) but it is selector-fragility of
/// the worst kind, so this reads the one property macOS itself guarantees. The consequence is
/// that the artist-based catalog path is weaker here than in a tab; the classical-work title
/// test, the "Artist - Title" split, pinning and the audio classifier all still work.
///
/// Requires **Accessibility** permission, which is why it is compiled out of the App Store
/// build: that flavour keeps its permission surface to the minimum Apple reviews.
struct SafariWebAppProvider: NowPlayingProvider {
    /// Window titles that name the site rather than anything playing in it.
    private static let bareServiceNames: Set<String> = [
        "youtube music", "youtube", "spotify", "soundcloud", "deezer",
        "apple music", "tidal", "bandcamp", "yandex music", "music",
    ]

    private static func isBareServiceName(_ s: String) -> Bool {
        bareServiceNames.contains(s.trimmingCharacters(in: .whitespaces).lowercased())
    }

    private static func webAppIsRunning() -> Bool {
        !NSWorkspace.shared.runningApplications.filter {
            ($0.bundleIdentifier ?? "").hasPrefix(bundlePrefix)
        }.isEmpty
    }

    /// Web app bundle ids carry a per-install UUID, so there is no fixed id to match on. The
    /// prefix is used for discovery instead; `tickAppleScript` falls back to trying every
    /// provider anyway, so this never being the "preferred" one costs nothing.
    static let bundlePrefix = "com.apple.Safari.WebApp"
    let bundleID = SafariWebAppProvider.bundlePrefix

    func currentTrack() async -> NowPlayingTrack? {
        guard Self.webAppIsRunning(), AccessibilityAccess.isTrustedAskingOnce() else { return nil }
        guard let r = await WebAppAccessibilityReader.read() else { return nil }

        // Best case: the player bar gave both, so there is nothing to guess.
        if !r.title.isEmpty, let artist = r.artist, !artist.isEmpty {
            return NowPlayingTrack(artist: artist, title: cleanMusicTitle(r.title),
                                   genre: nil, sourceBundleID: r.bundleID)
        }

        // Fallback: the window title only, and NO attempt to guess an artist out of it.
        // These are YouTube video uploads, so the order is whatever the uploader typed —
        // "Papatya Gibisin Beyaz ve İnce - Ayça Özefe" is Song - Artist while "Siyah Rakı -
        // Nasıl Kıydınız Bana" is Artist - Song, both seen minutes apart. Any fixed order is
        // wrong half the time, so the title goes through whole and `catalogPreset` tries both
        // readings against a catalog that can verify which one names a real artist.
        let cleaned = cleanMusicTitle(r.windowTitle
            .replacingOccurrences(of: " | YouTube Music", with: "")
            .replacingOccurrences(of: " | YouTube", with: ""))
        // …but a window title that is only the service's own name announces no track at all.
        // That is what a web app's window says whenever the player bar cannot be read, and
        // the common cause is mundane: with the display asleep WebKit stops updating the
        // accessibility tree, so the artist vanishes while the music keeps playing. Passing
        // the literal string "YouTube Music" on as a title means the catalog finds nothing
        // and the track is handed to the audio classifier — which, for Turkish material it
        // has no label for, is exactly the wrong answer arriving with full confidence. No
        // track is the honest reading, and it leaves the last correct preset in place.
        guard !cleaned.isEmpty, !Self.isBareServiceName(cleaned) else { return nil }
        return NowPlayingTrack(artist: "", title: cleaned, genre: nil, sourceBundleID: r.bundleID)
    }
}

/// Reads what is playing in **ytm-rs** (`io.github.grapedjuice.ytm-rs`), a native YouTube
/// Music client written in Rust. It plays through its own audio stack, so the process the
/// source monitor finds IS the app — no browser, no WebKit, no DOM to script.
///
/// Every richer channel was checked and is closed: it has no scripting dictionary; it does
/// publish to the system Now Playing centre, but macOS has refused that information to
/// third-party readers since 15.4 (MediaRemote answers empty here, measured); its
/// accessibility tree holds nothing but the window; and its WebSocket remote control is off
/// by default and is a control surface, not a feed. What it does keep current is the window
/// title, and the format is a contract in its own source, pinned by its own unit test —
/// `window_title` in `src/ui/integrations.rs`:
///
///     "{title} – {artists joined by ", "}"     a song with artists   ← the only form taken
///     "{title}"                                 a song with no artist
///     "YT Music"                                nothing loaded
///     "Picture in picture" (localised)          the mini player showing a video
///
/// Only the first form is accepted. The other three are indistinguishable from one another
/// without a list of every UI language, and passing "YT Music" or "Bild im Bild" on as a song
/// title is exactly the failure fixed for web apps above: the catalog finds nothing and the
/// audio classifier names a song it never heard. A track with no artist therefore goes
/// undetected, and the last correct preset stays.
///
/// The title is split at the LAST en dash, because a song title is far likelier to contain
/// " – " ("… – Live") than an artist name is. Several artists arrive as one "A, B" string,
/// which is shown as-is and looked up as-is.
struct YTMRsProvider: NowPlayingProvider {
    let bundleID = "io.github.grapedjuice.ytm-rs"

    /// U+2013 with a space either side, exactly as ytm-rs writes it.
    static let separator = " \u{2013} "

    func currentTrack() async -> NowPlayingTrack? {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first,
              AccessibilityAccess.isTrustedAskingOnce() else { return nil }
        let pid = app.processIdentifier
        let title = await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
            DispatchQueue.global(qos: .userInitiated).async {
                cont.resume(returning: Self.windowTitle(pid: pid))
            }
        }
        guard let title, let parsed = Self.parse(title) else { return nil }
        return NowPlayingTrack(artist: parsed.artist, title: cleanMusicTitle(parsed.title),
                               genre: nil, sourceBundleID: bundleID)
    }

    static func parse(_ windowTitle: String) -> (title: String, artist: String)? {
        guard let cut = windowTitle.range(of: separator, options: .backwards) else { return nil }
        let title = windowTitle[..<cut.lowerBound].trimmingCharacters(in: .whitespaces)
        let artist = windowTitle[cut.upperBound...].trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, !artist.isEmpty else { return nil }
        return (title, artist)
    }

    /// The main window's title, else the first window's. Bounded at one second: an app that
    /// is busy does not answer accessibility requests promptly, and the default wait would
    /// hold the whole poll behind it — the same wedge `with timeout` fixed for AppleScript.
    private static func windowTitle(pid: pid_t) -> String? {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 1.0)
        func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var v: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &v) == .success ? v : nil
        }
        let window: AXUIElement? = {
            if let w = value(app, kAXMainWindowAttribute), CFGetTypeID(w) == AXUIElementGetTypeID() {
                return (w as! AXUIElement)
            }
            return (value(app, kAXWindowsAttribute) as? [AXUIElement])?.first
        }()
        guard let window else { return nil }
        return value(window, kAXTitleAttribute) as? String
    }
}
#endif
