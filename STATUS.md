# Status

Current state, open decisions and measurements. `CLAUDE.md` holds only the stable rules; this
file holds what changes week to week. The reasoning behind each fix is in its commit message.

Last updated: 2026-09-11 (at `b9d2981`).

## Waiting on the user

1. **What the measurement file may keep.** `~/Library/Application Support/Eqlume/spectrum-measurements.json`
   now holds **300 artists and 636 track titles** alongside the averaged spectra. No audio, nothing
   leaves the machine, but it is a list of what he has played and he was not told that when the
   module was written. Three options were put to him and none chosen yet: leave it as is, stop
   writing titles (spectrum only — costs the ability to tell which recording a curve belongs to),
   or delete the file and switch the measurement off.
2. **Bozlak / folk curve.** Still **zero** bozlak material collected, so `turkishFolk` remains
   pure judgment; he has to actually play it, headphones in the jack, and quiet is fine because
   the algorithm is level-invariant. The ARABESK half is now done and measured (2026-09-11): 80
   minutes across 7 artists against 909 minutes of the rest of the library gave a −4.3 dB deficit
   at 150 Hz, a +1.55 dB excess peaking at 2032 Hz and a −3 dB deficit at 5 kHz, each direction
   holding for all 7 artists individually. `EQPreset.arabesk` documents the whole derivation.
   Worth noting the old curve BOOSTED 1.8 kHz, i.e. the wrong sign on the one band that mattered.
   Note this is a different tool from `AdaptiveCorrection`: that one hunts narrow per-recording
   anomalies within one artist, this was a genre-vs-library shape comparison done offline in
   numpy. Neither is wired to audio.
3. **Sansui system source.** See `~/.claude/` memory note for the chain. EQ was recommended in
   software on the feeding computer; which OS that is was asked and not answered, and the answer
   decides the tool (Equalizer APO on Windows, a speaker profile in this app on a Mac).

## Open gaps

- **"Ses kaynağı yok" stuck while a song plays — root cause found 2026-12-15; the fix is
  UNVERIFIED end to end.** The detection log, added that morning, caught it:
  `answered=ytm-rs status=noSource` — the provider read the track fine and the status never came
  back. The "nothing readable" branches wiped the name and status but left `lastTrackIdentity`,
  the dedup key, so the SAME song returning (pause past the player's idle timeout — ytm-rs lets go
  of the device after 30 s — then play) was dropped as "unchanged": no name, no status, no
  measurement until the next song. They now clear it. Not seen end to end: a media-key pause
  could not be steered at ytm-rs. Along the way: Chrome keeps the output device ~8 s after a
  video is paused, so a paused tab briefly outranked the player; ytm-rs now ranks 90 beside
  Spotify/Music, reads are bounded at 4 s, and the fallback order tries reads that cannot hang
  first. Reading the log (`~/Library/Application Support/Eqlume/detection.log`, UTC, bundle ids and
  statuses only): `answered=<app> status=noSource` for more than a tick is this bug again;
  `source=nil` with `answered=none` means the player really is idle or its window unreadable.
- **Loudness compensation's level estimate is a model, not a measurement.** Listening level =
  Chu II 119 dB/Vrms + Air jack 1.25 Vrms + streamed programme at −14 LUFS + system volume (driver
  dB) + this EQ at 1 kHz. Every term is a published figure; together they can be several dB off at
  the eardrum. Settling it needs an SPL reading from an ear simulator, or the user's ear telling
  us the bass blooms too early or too late as the volume falls. UNVERIFIED in the running app: the
  volume listener re-applying the EQ (the popover cannot be captured to watch it).

- **`AdaptiveCorrection` is not wired to audio.** Validated on synthetic spectra only; it has never
  run on a real measurement. Read the JSON, review the proposals, then wire it.
- **Safari Web App has no queue pre-fetch**, so the curve settles a second or two after a track
  change instead of instantly. The queue lives in a DOM a web app does not expose.
- **A sleeping display blinds the web app reader.** With the session locked, WebKit stops updating
  the accessibility tree: the player bar returns nothing while the music keeps playing, and the
  window title falls back to the bare site name. Measured live. Detection now returns "no track"
  there and holds the last correct preset; there is no known way to read a window that is not
  being rendered, so this is a limit rather than a bug to fix.
- **`desktopSpeakerBaseline` has never had its ear-tuning pass.**
- **`SpotifyOAuthServer` carries 8 strict-concurrency warnings** (non-Sendable captures in Network
  callbacks). Deliberately untouched: `!APP_STORE`, only runs during OAuth setup.
- **Two genre mappers disagree on one input**: `mapGenreToPreset` checks EDM before pop, so
  "Dance Pop" → EDM, while `genreKeywordRules` deliberately checks pop first → pop. Harmless so far.

## Measurements taken

- **Loudness compensation (2026-12-15).** ISO 226:2023 Table 1 matched row by row against the
  standard's own text (29/29); Formula (1) exact at 1 kHz, round-trips through Formula (2) to
  1e-13 phon, and agrees with pierreaubert/autoeq to 0.01 dB. AVAudioUnitEQ plain shelves measured
  to ignore bandwidth (always Q 0.707). The full resolved chain at −40 dB rendered through a real
  AVAudioUnitEQ matches the drawn curve to 0.14 dB. Built-in output volume: the driver reports
  −21.5 dB at 7/16, its scalar-to-dB translation claims −35.7 — the translation is wrong. Closed
  loop (boost ↔ preamp ↔ level) simulated over the volume range: off at the user's usual −21.5 dB
  (~84 phon); bass +1.8 dB at −30, +4 at −35, capped +6 below ~−38; the preamp it costs is at
  most 3 dB beyond the baseline's own. The combined-peak preamp rule changed no existing preset.

- Track change → name on screen **2.25 s**, → curve applied **4.66 s** (poll interval + browser
  read, then the catalog lookup). Before the fix both waited for the second number.
- Safari Web App accessibility read, full tree walk included: **0.174 s**. 941 elements in 0.09 s.
- EqLume CPU: **~1.4 % of one core** over 11.5 h; within its own Swift frames the poll loop
  dominates and the measurement FFTs do not register at all.
- Catalog resolution for an uncached artist: ~2.5 s, up to ~4.4 s when the album lookup also runs
  (four requests through a 1 req/s throttle).

## Rejected, with the reason

- **Adaptive poll back-off (1 → 3 s).** Built and measured: saved 0.8 % of one core, cost up to 3 s
  of extra latency at a track boundary. Reverted. The profile had shown the poll dominating *our own
  code*, not the process — most of the CPU is CoreAudio's IOProc and is inherent.
- **Pooling an artist's release-group genres when the artist itself carries no votes.** It looked
  like the fix for Turkish artists MusicBrainz barely tags, and it is measurably worse. Surveyed 16
  artists from his own library: album-level votes are overwhelmingly `pop`, because that is what
  gets tagged on a release. Yıldız Tilbe is `arabesk 2 / fantezi` at artist level but `pop 20 /
  europop 4` across her albums; Kibariye is `arabesk 1` against `ballad / europop / pop`; Murat
  Göğebakan, an arabesk singer, would come out `folk rock 4 / rock 4` → ROCK. It would trade
  several currently-correct answers for one. Names go in the local lists instead.
- **YouTube's own artwork inside a Safari Web App.** Three routes, all closed by measurement: no DOM
  to read; `AXWebArea`'s `AXURL` reports only `https://music.youtube.com/` because a single-page app
  never puts the video id in the document URL; no `AXImage` in the tree carries a URL or alt text.
- **Reading a web app through AppleScript.** `do JavaScript` and even the standard suite's `windows`
  both fail with -1728 — a web app ships no scripting dictionary.
- **Reading `AXURL` through System Events.** The attribute is listed but the value cannot be
  coerced ("AppleEvent handler failed"). Native `AXUIElementCopyAttributeValue` works.
- **Walking the AX tree by structural position** ("nth child of nth group") in favour of anchoring on
  the player bar's `M:SS / M:SS` progress readout: a shape survives a redesign, a path does not.

## Incidents worth not repeating

- **Ten days of measurement destroyed** by resetting on a sample-rate change. The reasoning was
  sound, the consequence was not, and the test suite had frozen the behaviour in as if it were a
  feature. Storage is on a hertz axis now.
- **Detection silently off for four days** after one tap on the only preset chip in the UI, which
  disables auto and persists it. Auto is now forced on at every launch.
- **The web app's window-title fallback turned the site's own name into a track.** With the
  player bar unreadable the title is just "YouTube Music", which the fallback passed on as a
  song; the catalog naturally found nothing and the track went to the audio classifier. Proof it
  really happened, not a theory: the measurement store holds an ARTIST called `youtube music`
  (title `iPhone'unuzdan`, preset Pop). Bare service names are now rejected. Those two junk
  entries were left in place — both are far under the 2000-frame floor, so they cannot reach a
  correction, and the file is the user's to decide on (see above).
- **A genre label no rule matched went to the audio classifier, which cannot name Turkish
  material at all.** iTunes files Türk sanat müziği as the bare word "Sanat" and MusicBrainz
  votes it "turkish classical"; the first matched nothing and the second was swallowed by the
  Western classical rule, so Bülent Ersoy reached the classifier and came back Hip-Hop/Rap.
  Both mappers now claim the Turkish art-music labels ahead of `.classical`. The classifier
  is still the weak link for this repertoire and a blanket "never trust it on Turkish text"
  guard is NOT the answer — it would break Turkish rap, which it names correctly today. A pin
  (★) is the instant override.
- **`defaults` was reading a stale sandbox container** left by the App Store build (July), so writes
  went to a file the local build never reads. Container deleted; verify with
  `plutil -p ~/Library/Preferences/com.gokturkgocen.Eqlume.plist` if it ever looks wrong again.
