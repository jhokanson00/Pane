# Pane

A private Mac screen recorder for making tutorial videos. Record your screen with your
camera in a corner, and Pane finds and blurs emails, phone numbers, passwords and keys
for you before you share. A teleprompter follows your voice as you read your script,
and the sentences you say again are cut for you. Pointer highlights, click sounds, zoom
toward clicks, keyboard shortcut badges and captions are all added at export, so they
can be changed after you record, and your voice is evened out to sound clear and steady. Native Swift, runs entirely on your Mac, free and open
source.

## Download

**[Download the latest Pane](https://github.com/jhokanson00/Pane/releases/latest)**:
open the `.dmg` and drag Pane to Applications. Pane checks for updates once a day after
asking you, or choose **Pane ▸ Check for Updates…**.

- macOS 15 or later; captions need macOS 26. Apple silicon and Intel.
- Signed with Developer ID and notarized by Apple.

New to Pane? [HOWTO.md](HOWTO.md) is a short guide. The same guide opens in the app from
**Help ▸ Pane Help** (⌘?).

## Privacy

Everything happens on your Mac: recording, reading text on screen, blurring and
captions all use Apple's on-device frameworks, and voice polish is Pane's own code
running on your Mac. Pane never uploads your recordings and
has no accounts, analytics or tracking. Its only network request is the update check,
which downloads a small file from this repo's GitHub releases (and the first time you
make captions, macOS may download its speech model). Recordings are saved to
`~/Movies/Pane`, one folder per video.

**Permissions.** On first use macOS asks for **Screen & System Audio Recording**,
**Camera** and **Microphone**. After granting Screen Recording, quit and reopen Pane.
Captions ask for **Speech Recognition**, and keyboard shortcut badges for **Input
Monitoring**, only when you turn them on.

## Security

**Updates can't be swapped.** Pane updates with [Sparkle](https://sparkle-project.org)
over HTTPS. Every update is signed with an EdDSA key that isn't on GitHub, and Pane
checks it against the public key it shipped with before installing; from 1.1 the update
feed is signed too, and Pane accepts nothing else. Pane never installs an older version.
Downloads are signed with Developer ID (team `DHGK36B2V9`) and notarized by Apple; each
release lists its `.dmg`'s SHA-256. To check a download:

```bash
spctl --assess --type open --context context:primary-signature -v Pane-1.1.0.dmg
shasum -a 256 Pane-1.1.0.dmg
```

**What Pane can do.** It runs with Apple's hardened runtime and asks for nothing beyond
the camera and microphone in its signature; Screen Recording, Speech Recognition and
Input Monitoring are the macOS permissions above. It runs no helper programs or scripts
(apart from reopening itself after a permission change) and loads no plug-ins.

**Share the edited copy.** The original recording is unblurred, and it carries Pane's
notes in its extended attributes: where the pointer went, the shortcuts you pressed, the
teleprompter script, and the blur layers (with the text they cover). They go with the
file when it's copied, zipped or AirDropped. The "(Edited)" copy and the Final Cut
screen file are new files without them, and with only their export date as metadata.

**What a blur can and can't do.** A blur averages what's under it into tiles about a
letter wide and evens them out toward one color, so the letters themselves can't be
read, and Pane keeps it on the text as it moves. Faint smudges still show where the
words are, and someone with the same font could compare guesses against them, so a
short, guessable item (a name, an email, a phone number) is less safe under a blur than
a long random key. Auto-blur finds text by reading the screen, so it can miss some (tiny
or unusual type, text the pointer covers for a long time, an email or number still being
typed); always watch the preview before you share, and drag a blur's ends or draw a box
where needed. A blur's width hints at how long the text is, so if a password or key ever
showed on screen, change it anyway. In Final Cut the camera is its
own, unblurred layer; with Auto-blur on, the screen behind it is scanned too (see below).

Found a security problem? See [SECURITY.md](SECURITY.md).

## Report a bug

Choose **Help ▸ Report a Bug…** in Pane. It opens a GitHub issue with your Pane and macOS
versions filled in. Or [open an issue](https://github.com/jhokanson00/Pane/issues/new/choose)
directly. Please don't attach recordings that show private information.

## Recording

- Record any display to MP4 (H.264, up to 4K, 30 fps), or just one window. A window
  recording keeps capturing that window even when other windows pass in front of it.
- Camera circle drawn into a chosen corner of the video: three sizes, mirror, colored
  border, and a background replacement (blur, solid color or your own image) using
  on-device person detection
- A matching bubble on screen while recording so you can see yourself. It's never
  captured, and clicks pass through it.
- The camera gets out of the way: when the pointer moves over the circle, the camera
  fades out in the video and the bubble, so the screen under it and the pointer show. It
  comes back a moment after the pointer leaves. On by default; turn off "Hide camera
  under the pointer" in the Camera settings. The timing is `PaneKit/CameraAutoHide.swift`.
- Microphone and optional system audio
- 3-2-1 countdown
- **Never record** list: windows from chosen apps (1Password, Messages, etc.) are left
  out of the recording. Open them before you start: one opened mid-recording can show
  for its first few frames (see below). Pane's own windows are always excluded.

**No distractions in full-screen recordings.** Notification banners are always left out,
including ones that pop up mid-recording; desktop widgets stay. Turn on "Hide desktop
icons" in the Record settings to leave the icons on your desktop out too: they stay on
your real desktop, and Finder windows and the wallpaper are still recorded. While
recording, Pane rebuilds what it leaves out every half second, and within about a tenth
of a second when a left-out app opens a window. So a "Never record" app opened after
recording starts is now left out too, after its first few frames
(`DistractionGuard`, rules in `PaneKit/CaptureExclusion.swift`). Window
recordings only ever show their one window, so they need neither.

## Recordings

Each video gets its own folder in `~/Movies/Pane`, named after it and the day it was
made: type a **Name** above Start Recording (or start a teleprompter script with a line
like `# Share a Project`), and the recording is saved as
`Share a Project 2026-10-05/Share a Project 2026-10-05.mp4`. Another recording with the
same name that day becomes "Take 2". Without a name it's "Untitled 2026-10-05 09.19".
The edited copy, its captions, the Final Cut folder and the separate screen and camera
clips ("Clips for Final Cut (not blurred)") all go in the same folder, so moving one folder to the
Trash removes everything that belongs to a video.

**Recording Management** (a link in the main window and in Review, or Window ▸ Recording
Management, ⇧⌘L) lists every video
newest first with a thumbnail, its date, length and size, what it has (edited copy,
captions, Final Cut, camera clips) and the total. **Review** opens it again, with the
blur layers it had, without scanning; **Rename…** renames its folder and files (an open Review window follows, and
Review has a Name field that does the same); **Move to Trash…** and **Keep Only the
Edited Copy…** use the Trash, so they can be undone until it's emptied; tick several
(or **Select All**) and **Move Selected to Trash…** to clear them at once. Each goes with
everything that belongs to it; an older recording's "(Final Cut)" folder is its own row,
so it goes only if it's ticked too. **Organize Older Recordings…**
moves recordings from before folders into folders of their own, with their clips from
Application Support; Final Cut folders stay where they are, since projects already in
Final Cut point to them. The logic is in `PaneKit/VideoLibrary.swift`;
`pane-tool library` lists what Recording Management shows.

## Auto-blur

When a recording stops, Pane reads its on-screen text about 3 times a second (Apple's
Vision framework, on-device) and finds emails, phone numbers, keys, tokens and passwords,
card and ID numbers, and words from your own list. It then follows each one on every
frame, so the blur stays on the text as you scroll, including just before it was first
read and as it leaves the screen. The blur snaps to the real edges of the text so
neighboring words stay readable, and gives it a frosted-glass look in which the letters
can't be read. The review window previews exactly what the export will look like.

The review window shows every item as a **blur layer** you can turn on or off. You can
add your own layers: **Blur Text** (click any word to blur it everywhere it appears) or
**Draw Box** (blur any area for the whole video, or narrow it by dragging its ends in the timeline). **Export
Video** saves an edited copy, with the blur and pointer effects, next to the original.
The layers are kept with the recording, so reviewing it again later starts with them,
and scanning again replaces only what the earlier scan found.

To review any existing video, use "Blur an Existing Video…" in the main window, drop the
file on Pane's Dock icon, or choose Open With → Pane in Finder.

## Pointer effects

While recording, Pane logs where the pointer goes, its shape, and every click. It
draws nothing on the recording itself, so the effects can be changed later. The log is
stored inside the video file's extended attributes, so it moves with the file. On export
(and in the review window's preview):

- A soft circle follows the pointer while it moves and fades out about a second after
  it stops.
- Over a link or button (whenever the pointer is the pointing hand), the circle tightens
  and its edge strengthens, so viewers see you're about to click.
- Every click sends out a ring. Clicks on links get a bolder ring, and right-clicks get
  two.
- Nothing is drawn behind the camera circle, where the real pointer is hidden. While the
  camera was hidden under the pointer, the circle is open screen, so click rings,
  zooms, captions and shortcut badges use that spot as usual.

The **Pointer** tab in the review window sets the color and size, turns each effect on
or off, and lists every click so stray ones can be hidden. The style is remembered for
the next recording. Pointer effects need no extra macOS permission. Clicks on Pane
itself, like the Stop button, aren't logged.

**Zoom toward clicks** (Off, Subtle 1.4×, Strong 1.8×; off until you choose a level)
moves in closer starting just before each click, follows the pointer calmly while
zoomed, and eases back out shortly after the last click. Clicks less than 2.5 seconds
apart share one zoom. The zoom never shows past the edge of the video, the blurs and
pointer effects grow with it, and the camera circle stays where it is at its normal
size. Hidden clicks and clicks outside the video aren't zoomed toward.

**Click sounds** (off by default, in the Pointer tab) add a crisp mouse click at every click
shown in the click list, a little lower for right-clicks. The sound is made in code, so
there's no audio file to ship. Exports mix it into the first audio track (the
microphone), since most web players only play that one, at exactly the click's moment;
the rest of the audio and its timing stay the same. A recording without sound gets a
track with just the clicks. Send to Final Cut doesn't mix them in: each click becomes
its own clip under the screen with the "effects" role, so they can be turned down,
moved or deleted. The review window's preview doesn't play them.

## Pause and resume

While recording, the menu bar panel has **Pause** next to Stop (⌘P while the panel is
open). While paused, the menu bar and the panel say "Paused" and the time stops counting.
Nothing is saved while paused: no screen, camera, microphone, system audio or pointer,
and nothing in the separate Final Cut clips. **Resume** continues the same file with no
gap, so the pointer effects and click times still line up. The camera bubble stays on
screen while paused, and stopping while paused saves the recording as usual. The timing
logic is `PaneKit/RecordingPauses.swift`.

## Teleprompter

Write your script in Pane (**Write Script…** in the main window's Teleprompter section,
or open a .txt or .md file), and while you record it shows at the top of the screen,
just under your Mac's camera: three rows of large text in a narrow strip, so your eyes
barely move as you read. It moves as you speak, with no auto-scroll to keep up with:
Pane listens to the microphone it's already recording and follows your words through
the script with Apple's on-device speech recognition (macOS 26 or later). Words you've
said dim, and the row you're on stays at the top.

- Put stage directions in square brackets, like `[Click Settings]`. They show in orange
  and tick off when you click.
- Skip ahead, ad-lib or go back: the teleprompter finds its place again. Say a sentence
  over and it goes back with you.
- **Control-Option-↑** starts the sentence over, **Control-Option-↓** skips to the next
  one. They work in any app, need no permission, and are never shown as shortcut badges.
- The strip is one of Pane's windows, so it's never recorded. Clicks pass through it,
  and it fades while the pointer is over it.
- **Rehearse** shows it and follows your voice without recording. Text sizes: Small,
  Medium, Large. With the microphone off, it shows the script and the keys move it.

## Keyboard shortcuts

With **Show keyboard shortcuts** on (Pointer settings, off by default), Pane logs the
shortcuts you press while recording and shows each one in exports as a dark badge near
the bottom, such as "⇧ ⌘ R" or "⌥ ←". A new shortcut replaces the badge at once, and
pressing the same one again counts up ("⌘ Z ×3"). Only key presses made with Command or
Control held, and keys that never type (Esc, Return, Tab, Delete, arrows, F-keys), are
logged; ordinary typing, Shift+letter and Option+letter never are, so passwords and
messages stay out of the log. Shortcuts pressed in Pane itself (like ⌘P) or while paused
aren't logged either. It needs macOS's Input Monitoring access, asked for when
you turn the setting on; without it, Pane records without shortcuts and says so. The log
is stored with the video like the pointer's (`com.jacobhokanson.pane.keys`), and the
review window's Pointer tab turns the badges on or off. Try it with
`swift run pane-tool shortcuts-demo build/test/keys.mp4 [--camera]`; `pane-tool shortcuts
<recording>` lists what a recording logged.

## Send to Final Cut

With the camera on, Pane also keeps the screen and the camera circle (on a transparent
background) as separate clips. **Send to Final Cut** in the review window exports the
screen with its blurs and pointer effects, puts it next to the camera clip in a
"(Final Cut)" folder beside the recording, and opens a project in Final Cut Pro: the
screen on the timeline, the camera on its own layer above it, and a marker at every
click. Turn off "Keep the camera as its own clip for Final Cut" in the Camera settings
to save disk space; the screen then goes over with the camera already in it.

The camera clip Final Cut gets is cropped to the circle (with its border and shadow) and
placed back where it was, so it stays small, and it's written with the tags Final Cut
needs to see its transparent background. Where the camera hid under the pointer while
recording, the camera layer gets opacity keyframes that fade it out and back in at the
same moments, which you can change in Final Cut.

The scan reads the recording with the camera drawn in, so it can't see the screen behind
the camera circle. With Auto-blur on, Send to Final Cut also reads the screen clip and
blurs, on the screen layer, what it finds that's at least partly behind the circle (with
the same kinds and word list), so it stays blurred if the camera is moved or hidden in
Final Cut. Those blurs go only to Final Cut and don't appear in the review window. The
camera clip itself isn't blurred. If that reading fails, nothing is sent.

## Timeline and trim

Under the player in the review window, a timeline shows the whole recording: the video,
each blur layer, the clicks and the captions, with the playhead running through them.
Click anywhere on it to jump there. Drag either end of the **Video** bar to cut off the
start or end; **Clear Trim** keeps the whole video again, and the text beside it says
what's kept (for example "Keeping 0:03–1:12"). Drag the ends of any blur to change when
it shows, for example a blur the scan found a moment late; outside the times it followed
the text, a blur stays where it first or last was. **Export Video** saves only that part, with the sound in step and
blurs and pointer effects where they were. **Send to Final Cut** keeps the whole files
and trims the clips in the project instead, so the cut parts can be brought back by
dragging a clip's ends; clicks outside the kept part get no marker. The trim lasts while
the review window is open.

## Retakes

A recording made with the teleprompter keeps its script with the video (in the
`com.jacobhokanson.pane.script` extended attribute). When it opens in the review window,
Pane hears the narration (once; captions reuse it) and follows it through the script the
way the teleprompter did. Wherever you went back and said words again, the first try is
cut: from where it started to where the retake starts, so anything said in between
("sorry, let me redo that") goes too.

Speech recognition times words up to a tenth of a second off, so the cut's edges are
placed by the sound itself (`PaneKit/CutEdges.swift`): the cut starts just before the
flubbed try's first sound, keeping all the quiet before it (the screen may be busy
then), and ends a little before the retake's first sound, keeping some of the quiet
before it as a lead-in. **Pause before retakes** sets how much: Short (0.1 s), Medium
(0.25 s) or Long (0.5 s); only quiet that's there is kept, never added. Where the kept
parts meet, the sound fades out and back in over 10 ms, so a join never clicks.

The timeline's **Retakes** lane shows each cut in red, and the Video bar is shaded
there. Click one to keep it (an outline), and again to cut it; **Keep All Retakes** and
**Cut All Retakes** change them all. The preview plays the kept parts one after
another, with the same fades, so it sounds like the export. **Export
Video** leaves them out with the sound in step, and the .srt and burned-in captions
leave out what was said in them. **Send to Final Cut** puts one screen clip on the
timeline per kept part, so a cut can be brought back by dragging a clip's end. Cuts
work together with the trim.

Retakes you keep are put on a layer of their own in Final Cut, to decide on there: the
main timeline has a gap where the first try was, with its screen (lane 1) and camera
(lane 2) connected above it in the **Retakes** roles (`video.Retakes`,
`dialogue.Retakes`), along with its click sounds, captions and click markers. Select the
gap and press Delete to drop the retake and close up the timeline; select the retake and
choose Overwrite to Primary Storyline to use it. The roles turn every retake off or on at
once in the timeline index.

## Captions

**Make Captions** in the review window turns your narration (the microphone track) into
captions with Apple's speech recognition, entirely on your Mac (macOS 26 or later; the
speech model downloads once if needed). It takes about a second per minute of audio.
Captions are cut into short cues of up to two 42-character lines, one to six seconds
each, broken at sentence ends, commas or pauses, and "um" and "uh" are left out. What
Auto-blur hides on screen is hidden in the captions too: words from your word list,
emails and numbers you say aloud are written as "•••". Export
Video then also saves "<name> (Edited).srt" next to the video; **Burn captions into the
video** draws them as white text on a dark box near the bottom, moved clear of the camera
circle (shortcut badges then sit just above them); and Send to Final Cut adds them to the
project as editable captions. With a trim, the .srt and the Final Cut captions match the
kept part.

## Voice polish

**Polish voice** in the review window (on by default, next to Export Video) makes the
narration sound even and clear in the exported video, so a voice recorded from across a
desk in an ordinary room sounds closer to one recorded in a studio. The original recording
never changes. It works on the microphone only; system audio stays as it was, and click
sounds are added after it. Export Video, Send to Final Cut and the "(Edited)" copy Pane
saves when a recording stops all use it.

Pane listens to the whole voice first (or the trimmed part), on your Mac:

- It compares your speech's tone with a typical voice and corrects up to 6 dB in a few
  broad bands: boom around 125 Hz, body at 250 to 500 Hz, honk at 1 to 2.5 kHz, and
  harshness from 3 kHz up, with a little extra around 6 kHz where "s" sounds sit.
- It cuts rumble below 80 Hz, softens "s" sounds only while they're too strong (5 to
  9 kHz), and evens out loud and soft words with a gentle compressor.
- It sets the loudness to -16 LUFS, the usual level for spoken video online, and keeps
  peaks under -1 dB true peak so nothing clips after encoding.

It doesn't remove background noise. It's built for one voice on the microphone;
recordings without the microphone (system audio only) are left alone. The code is in
`PaneKit/VoicePolish.swift`; check it on a recording with `pane-tool polish`.

## Building from source

```bash
make run
```

This builds `build/Pane.app`, installs it to /Applications and launches it. You need
Xcode 26 or later (accept its license once with `sudo xcodebuild -license accept`).

`./scripts/create-signing-cert.sh` (optional, once) creates a free local signing identity
so macOS remembers Pane's permissions between rebuilds. Without it, macOS asks for Screen
Recording access again after every build. Builds you make this way are never signed with
the Developer ID, even if it's in your keychain: only `release.sh` uses it, so a build
of whatever happens to be checked out can't pass as a real Pane.

### Releasing

Write what's new in `docs/releases/<version>.md` (Markdown) and commit it, then:

```bash
scripts/release.sh 1.1.0             # build, notarize, make the .dmg and a signed appcast.xml
scripts/release.sh 1.1.0 --publish   # tag, push main and publish the GitHub release
```

The script sets the version in `Resources/Info.plist` with a build number above the live
one (committed when the tree is clean), builds a universal app with the Developer ID
certificate in the keychain and the hardened runtime, notarizes and staples the app and
the `.dmg`, and signs the `.dmg` for Sparkle with the EdDSA key in the keychain
(`generate_keys --account Pane`). The notes go inside `appcast.xml`, which is then
signed with the same key: Pane only accepts a signed feed. Each release carries its own
`appcast.xml`, which the app reads from `releases/latest/download/appcast.xml`.

Before anything goes out, the script checks it the way users will get it: both
signatures against the public key pinned in `scripts/sparkle-public-key.txt` (also
`SUPublicEDKey`), without the keychain (`scripts/verify-signature.swift`); the feed's
XML; and the app inside the `.dmg`: team, hardened runtime, camera and microphone as
its only entitlements, no library paths outside the app, the feed URL and update
settings, notarization. Changing the key needs a new `SUFeedURL` as well, since a feed
carries one signature and copies of Pane with the old key would stop updating.

The release keys can be kept out of the login keychain, where anything running as you
can use them. `scripts/setup-release-keychain.sh <backup file>` (once) saves a backup of
the EdDSA key to a file you keep offline, then moves the Developer ID and the EdDSA key
into `pane-release.keychain-db`, which stays locked (it locks itself after 5 minutes or
on sleep). `release.sh` asks for its password and locks it again when it finishes.

`--publish` needs a clean `main` that includes `origin/main`, and reuses the build in
`build/release` if it was made from the same commit. It tags that commit, pushes, uploads
a draft release, checks that GitHub holds exactly the files built, then publishes it.
Without a Developer ID it makes a test `.dmg` only, signed for nothing, and won't
publish. Notarizing needs a stored profile, made once:

```bash
xcrun notarytool store-credentials pane-notary --apple-id <your Apple ID> --team-id <team ID>
```

### Developer tool

Test the pipeline without the app:

```bash
swift run pane-tool sample build/test/sample.mp4
swift run pane-tool scan build/test/sample.mp4
swift run pane-tool export build/test/sample.mp4 build/test/out.mp4
swift run pane-tool check                      # how closely blurs follow scrolling text
swift run pane-tool pointer-demo build/test/pointer.mp4
swift run pane-tool pointer-frames "<recording>.mp4" build/test/pointer-frames
swift run pane-tool zoom-export "<recording>.mp4" build/test/zoom.mp4 strong  # pointer effects plus zoom toward clicks
swift run pane-tool audit "<recording>.mp4"      # sensitive text the blurs miss, on frames the scan didn't check
swift run pane-tool readings "<recording>.mp4" 30 40  # what the scan read between 30 s and 40 s
swift run pane-tool readable "<recording> (Edited).mp4"  # sensitive text still readable in an export
swift run pane-tool finalcut "<recording>.mp4" build/test/fcp  # what Send to Final Cut writes
swift run pane-tool behind-camera "<recording>.mp4"  # text behind the camera that Send to Final Cut adds blurs for
swift run pane-tool trim "<recording>.mp4" build/test/trim.mp4 3 72  # export only 3–72 s
swift run pane-tool click-demo build/test/clicks.mp4 [--narration]  # the sample with click sounds
swift run pane-tool click-check "<recording>.mp4" "<export>.mp4"  # click timing, narration level, durations
swift run pane-tool captions "<recording>.mp4" [burned.mp4]   # captions as SRT; optionally burned into a copy
swift run pane-tool library                    # what Recording Management lists, with sizes
swift run pane-tool follow "<recording>.mp4" script.txt  # how far behind the speaker the teleprompter stays
swift run pane-tool retakes "<recording>.mp4" script.txt [out.mp4] [--pause long]  # the retakes Review would cut, and a copy without them
swift run pane-tool polish "<recording>.mp4" build/test/voice.m4a  # voice polish only: loudness, peak and tone before and after
swift run pane-tool polish-export "<recording>.mp4" build/test/polished.mp4 [3 72]  # Export Video with the voice polished, checked
swift test
```

### Project layout

| File | What it does |
|---|---|
| `Sources/Pane/ScreenRecorder.swift` | Screen capture, camera compositing, MP4 writing |
| `Sources/Pane/CameraEngine.swift` | Camera capture, square crop, background replacement |
| `Sources/Pane/CameraStyle.swift` | Camera circle settings and corner layout math |
| `Sources/Pane/RecorderModel.swift` | App state, start/stop flow, settings |
| `Sources/Pane/MainView.swift` | The main window: preview and settings |
| `Sources/Pane/MenuView.swift` | The menu bar panel (start/stop) |
| `Sources/Pane/CameraBubble.swift` | On-screen camera bubble while recording |
| `Sources/Pane/HiddenAppsView.swift` | "Never record these apps" window |
| `Sources/Pane/CountdownOverlay.swift` | 3-2-1 before recording |
| `Sources/Pane/PointerRecorder.swift` | Logs the pointer and clicks while recording |
| `Sources/Pane/ReviewView.swift` | The review window: blur layers, pointer effects, export |
| `Sources/PaneKit/MotionTracker.swift` | Follows sensitive text on every frame |
| `Sources/PaneKit/RedactionExporter.swift` | The frosted blur and the export |
| `Sources/PaneKit/PointerTrack.swift` | The pointer log, saved with the video |
| `Sources/PaneKit/PointerEffects.swift` | Draws the pointer highlight and click rings |
| `Sources/Pane/Prompter.swift` | The teleprompter strip, its keys and audio |
| `Sources/PaneKit/ScriptFollower.swift` | Follows spoken words through the script |
| `Sources/PaneKit/RetakeFinder.swift` | Finds sentences said again |
| `Sources/PaneKit/CutEdges.swift` | Places cuts in the quiet between words; fades at joins |
| `Sources/PaneKit/VideoLibrary.swift` | One folder per video: names, listing, renaming, organizing |
| `Sources/Pane/RecordingsView.swift` | The Recording Management window |
| `Sources/PaneKit/VideoEdit.swift` | Trim plus cuts: what's kept, and time in the export |
| `Sources/PaneKit/VoicePolish.swift` | Voice polish: analysis, EQ, de-esser, compressor, loudness, limiter |
| `Sources/PaneKit/VoicePolishAudio.swift` | Voice polish on a recording's microphone track during export |

You can also open `Package.swift` in Xcode to browse and edit the code.


## Author

Made by [Jacob Hokanson](https://jlh.ca), who builds web and Mac software in Victoria, BC. More of his apps and tools are at [jlh.ca/tools](https://jlh.ca/tools).

## License

MIT. See [LICENSE](LICENSE).
