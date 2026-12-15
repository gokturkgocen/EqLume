import AppKit
import CoreAudio
import Darwin
import Foundation

/// Inspects Core Audio's process object list to determine which user-facing apps
/// are currently producing audio output. Used by AutoPresetSelector to decide
/// which Now-Playing provider (Spotify / Music / browser) to query.
enum AudioSourceMonitor {

    /// Returns the bundle identifier of an app currently producing audio output,
    /// preferring known media apps (Spotify, Music, browsers) over background noise
    /// (notification sounds, system effects, our own process).
    static func currentSourceBundleID() -> String? {
        currentSourceCandidates().first?.bundle
    }

    /// Every app currently producing audio, best candidate first.
    static func currentSourceCandidates() -> [(bundle: String, priority: Int)] {
        let pids = activeAudioOutputPIDs()
        guard !pids.isEmpty else { return [] }

        let myPID = ProcessInfo.processInfo.processIdentifier
        var candidates: [(bundle: String, priority: Int)] = []

        for pid in pids where pid != myPID {
            // Chrome / Safari / Spotify route audio through helper/renderer sub-processes
            // whose own bundle id is "*.helper" or nil. Walk up the parent chain until
            // we find an ancestor that NSRunningApplication recognises as a user-facing app.
            guard let bundle = resolveUserFacingBundleID(startingAt: pid) else { continue }
            candidates.append((bundle, priority(for: bundle)))
        }

        candidates.sort { ($0.priority, $1.bundle) > ($1.priority, $0.bundle) }
        // One entry per app: a browser spreads its audio over several helper processes.
        var seen = Set<String>()
        return candidates.filter { seen.insert($0.bundle).inserted }
    }

    /// Returns the names of all currently-audio-producing apps for diagnostics.
    static func diagnosticReport() -> [String] {
        let pids = activeAudioOutputPIDs()
        if pids.isEmpty { return ["(hiç ses kaynağı bulunamadı — Core Audio process listesi boş)"] }
        var lines: [String] = []
        for pid in pids {
            var info = "PID \(pid)"
            if let app = NSRunningApplication(processIdentifier: pid) {
                info += " — \(app.localizedName ?? "?") (\(app.bundleIdentifier ?? "no bundle"))"
            }
            if let resolved = resolveUserFacingBundleID(startingAt: pid), resolved != NSRunningApplication(processIdentifier: pid)?.bundleIdentifier {
                info += " → ancestor: \(resolved)"
            }
            lines.append(info)
        }
        return lines
    }

    /// Walks up the parent process chain looking for the first ancestor that
    /// `NSRunningApplication` recognises (i.e. has a `bundleIdentifier`).
    /// Caps the search at 6 hops to avoid edge-case loops.
    private static func resolveUserFacingBundleID(startingAt pid: pid_t) -> String? {
        // The parent chain does not reach Safari, and no number of hops will fix that.
        // Chromium browsers spawn their renderers as child processes, so walking up from the
        // process that is playing audio arrives at Chrome. WebKit does not work that way:
        // `com.apple.WebKit.WebContent` is started by launchd over XPC, so its parent is PID 1
        // — and so is Safari's own. Detection therefore never identified Safari as the source
        // and the whole chain never started for it, which looked exactly like a broken
        // permission and was not one.
        if let bundle = webKitContentOwner(of: pid) { return bundle }

        var current = pid
        for _ in 0..<6 {
            if let app = NSRunningApplication(processIdentifier: current),
               let bundle = app.bundleIdentifier,
               // Helpers often have a bundle id but no activation policy → skip them.
               app.activationPolicy != .prohibited {
                return bundle
            }
            guard let parent = parentPID(of: current), parent > 1, parent != current else { return nil }
            current = parent
        }
        return nil
    }

    /// Attributes a WebKit content/GPU process to the browser it is rendering for.
    ///
    /// Identified by executable path rather than by asking the system who is responsible for
    /// the process: the API that answers that question directly is private, and this binary
    /// also ships on the App Store. WebKit's own frameworks host the process, so the path is
    /// the same whichever app is driving it — which is why this only claims the process when
    /// exactly one WebKit browser is actually running. With Safari open it is Safari; with
    /// none open the process is not attributed at all rather than guessed at.
    private static func webKitContentOwner(of pid: pid_t) -> String? {
        guard let path = executablePath(of: pid),
              path.contains("WebKit.framework"),
              path.contains("WebContent") || path.contains("WebKit.GPU")
        else { return nil }

        let webKitBrowsers = ["com.apple.Safari", "org.webkit.MiniBrowser"]
        let running = webKitBrowsers.filter {
            !NSRunningApplication.runningApplications(withBundleIdentifier: $0).isEmpty
        }
        return running.count == 1 ? running[0] : nil
    }

    /// `proc_pidpath` — public libproc, so it is safe in a sandboxed App Store build.
    private static func executablePath(of pid: pid_t) -> String? {
        var buf = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        let n = proc_pidpath(pid, &buf, UInt32(MAXPATHLEN))
        guard n > 0 else { return nil }
        return String(cString: buf)
    }

    /// POSIX sysctl call to fetch the parent PID of an arbitrary process.
    private static func parentPID(of pid: pid_t) -> pid_t? {
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        let result = mib.withUnsafeMutableBufferPointer { ptr -> Int32 in
            sysctl(ptr.baseAddress, UInt32(ptr.count), &info, &size, nil, 0)
        }
        guard result == 0 else { return nil }
        return info.kp_eproc.e_ppid
    }

    /// Process priority. Higher = more likely the user is intentionally listening.
    /// Negative priorities are filtered out (system sounds, our own helpers).
    private static func priority(for bundle: String) -> Int {
        switch bundle {
        case "com.spotify.client":                     return 100
        case "com.apple.Music":                        return 95
        // A dedicated music player, like the two above. It used to fall into "unknown" (10),
        // below every browser, and a browser holds its audio device for several seconds after
        // a video is paused (measured: ~8 s) — so a paused YouTube tab outranked the player
        // that was actually playing.
        case "io.github.grapedjuice.ytm-rs":           return 90
        case "com.google.Chrome",
             "company.thebrowser.Browser",        // Arc
             "com.brave.Browser",
             "com.microsoft.edgemac":                  return 80
        case "com.apple.Safari":                       return 75
        case "org.mozilla.firefox":                    return 70
        case "us.zoom.xos",
             "com.microsoft.teams",
             "com.tinyspeck.slackmacgap",
             "com.apple.FaceTime",
             "com.hnc.Discord",
             "net.whatsapp.WhatsApp":                  return 60
        case "org.videolan.vlc",
             "io.mpv",
             "com.apple.QuickTimePlayerX",
             "com.netflix.Netflix":                    return 50
        case "com.apple.coreaudiod",
             "com.apple.systemuiserver",
             "com.apple.notificationcenterui":         return -1
        default:                                       return 10  // unknown but plausible
        }
    }

    /// Queries Core Audio for processes producing OUTPUT audio right now.
    private static func activeAudioOutputPIDs() -> [pid_t] {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyProcessObjectList,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size
        ) == noErr, size > 0 else { return [] }

        let count = Int(size) / MemoryLayout<AudioObjectID>.size
        var objects = [AudioObjectID](repeating: 0, count: count)
        guard AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &objects
        ) == noErr else { return [] }

        var pids: [pid_t] = []
        for object in objects {
            guard isRunningOutput(object) else { continue }
            if let pid = pid(for: object) {
                pids.append(pid)
            }
        }
        return pids
    }

    private static func isRunningOutput(_ object: AudioObjectID) -> Bool {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyIsRunningOutput,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var running: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &running)
        return status == noErr && running != 0
    }

    private static func pid(for object: AudioObjectID) -> pid_t? {
        var addr = AudioObjectPropertyAddress(
            mSelector: kAudioProcessPropertyPID,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        var pid: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        let status = AudioObjectGetPropertyData(object, &addr, 0, nil, &size, &pid)
        return status == noErr ? pid : nil
    }
}
