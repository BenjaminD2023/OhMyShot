# Changelog

All notable changes to OhMyShot will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
The first fork release combines upstream history through [07c3fdf] with the local improvements preserved in [1897ae9]. Fork-specific behavior is retained during upstream synchronization.
Each entry links its implementation commits or merged pull request and credits verified contributors. Named coauthors follow explicit commit trailers.

## [Unreleased]

- Integrate macOS 15 compatibility, double-tap modifier shortcuts, unified All-In-One tools, video inspector and color filters, edge auto-hide and donation links.
- Fix horizontal scrolling capture overlap, compression and alignment.

- Integrate page straightening, PaddleOCR-VL-1.8 and model-pack update reminders.
- Repair overlays after Space changes, Quick Access placement and covered window edges.

- Integrate upstream Quick Access overflow hover picker while retaining editable hover previews and fork card timing preferences.
- Improve Liquid Glass window screenshots and recording lifecycle handling.
- Fix Guides & Layout popover placement, resizing and shared drawing input.
### Added

- **Delete captures immediately ([#92], [784d49a]).** Settings › General › Deleting can erase captures instead of moving them to the Trash. Quick Access cards, Capture History, and the File menu then say Delete, with a crossed bin, and Undo still brings a capture back for its few seconds. Off by default; requested by LISMSDXMT.
- **Capture Area remembers Area or Window ([#94], [784d49a]).** With Settings › Capture › Selecting › Capture Area remembers Area or Window on, Capture Area opens the way it was last left: dragging out an area, or pointing at windows. Screen is never remembered. Off by default; requested by LISMSDXMT.
- **Hide the menu bar and the Dock ([#91], [784d49a]).** Settings › Screenshots › Hide and Settings › Recording › Hide leave the menu bar or the Dock out of captures and recordings of an area or a display, with the wallpaper in their place, chosen apart for screenshots and recordings. Requested by LISMSDXMT.
- **Resize and move Quick Access cards ([#90], [eb6dd56]).** Drag a card's inner edge (the side away from the screen's edge) to make the cards any width from 180 to 400 points, and hold Option while dragging a card to put the whole column anywhere on the screen. Settings › Quick Access shows Custom for either, and choosing a position or a size there puts the cards back. Requested by LISMSDXMT.
- **Restoring a capture brings its area back ([ea62844]).** Restore in Capture History puts a capture of an area back in Quick Access and makes its area the one Capture Previous Area and the overlay's `L` take next, as long as its display hasn't moved. Captures of windows and whole displays, recordings, and captures taken before this version bring no area back. Requested in the community.
- **Photographs of pages are read straight ([d36acc8]).** When a picture holds a page that is turned, or photographed at an angle, Capture Text, the OCR panel, and the Recognize Text in Image shortcut turn it upright (or square the page up, when all of it is in view), read it again, and hand the lines, tables, and formulas back where they are in the picture. On drawn test pages turned 12° to 25°, waved, or cut out of such a page, the text comes out in order with 0–5% of its characters wrong, against 21–83% before. Screenshots read exactly as before.
- **Choose and order the menu bar tiles ([2e478fa]).** Settings › General › Menu bar › Customize Tiles… lists every tile of the menu bar panel: untick one to leave it out, or drag tiles into another order within Capture and Tools. A command left out keeps its shortcut and its place in the status menu, and Restore Defaults puts every tile back. Requested in the community.

### Changed

- **Tables and Charts reads with PaddleOCR-VL-1.8 ([92d4d16]).** The Tables and Charts pack moves from PaddleOCR-VL-1.6 to 1.8, released with PaddleOCR 3.8.0. On its own it reads the values on charts more often right (51 of 56 against 46 on the areas the app gives it); in recognized text, where a table or chart is taken only when it agrees with what macOS read, OhMyShot's checks find it as good as 1.6, no better: the same tables, and about as many charts. As fast, in the same memory. Those who have the pack are offered the update in Settings › Text (1.09 GB; the 35 MB the two versions share is kept); until it is installed, version 1 goes on reading tables and charts, and Settings › Text can remove it meanwhile.
- **Save to is in General ([#93], [784d49a]).** The save folder moves from Settings › Screenshots to Settings › General, since screenshots, recordings, and text all go there. Requested by LISMSDXMT.

### Integrated upstream 0.6.2 changes

### Quick Access overflow, redesigned

- **A folded stack you can read at a glance.** Captures beyond the five-card column now fold into sheets peeking out from behind the top card, with a `+N` count above them, instead of a small badge set apart from the cards. Rest the pointer on the top card or the count and **More Captures** opens beside the column, clear of every card. Each row shows the picture, when it was taken (with the date when it isn't today), and its size or recording length; rows highlight on hover and have their own close button.
- **Opens when you mean it, closes when you move on.** Passing over the stack no longer opens the list. It closes shortly after the pointer leaves, on a click anywhere else (other apps included), or with `Esc`, which closes the list before it hands the keys back to the app in front. A card folding away shrinks into the stack as the count nudges, and a card brought back drops out of it into the column.

### Shortcuts you can see, failures that say why

- **Clearer capturing, annotating, and drawing.** Labeled buttons on the capture overlay show their keys on hover; Record Screen, Annotate Area, Capture Text, and Scrolling Capture name their mode with `? Keys · Esc Cancel`; and unavailable keys or failed captures explain themselves beside the pointer instead of only beeping. With Click Through on, Draw on Screen and Guides & Layout say that clicks and keys go to the apps until you pick a tool again. Copy, save, pin, print, share, and upload failures are explained in words.
- **Capture Text and Translate Area polish.** Zoom works again (`⌘0` to fit, `⌘1` for actual size), a cloud API key that hasn't passed its test says it isn't saved yet, Open in Panel is now Open in Window, copy feedback appears on the row you copied, table cells open for editing with a double-click and show an Edited notice with Revert (`⌘Z` undoes it), and the message shown when nothing is found is no longer cut off.

### One set of keys across cards, History, Pins, and Studio

- **Consistent commands everywhere.** `⌘O` opens in the default app and `⌘E` in the editor across Quick Access cards, Capture History, and pins, and Save As is `⇧⌘S` everywhere. History's `⇧⌘S`, `⇧⌘P`, and `⌘E` now work, and its context menu matches the card's icons and order. Pins rotate with `⌘L`/`⌘R`, and their Transform submenu matches the card's. Draw on Screen has its own icon, the main menu gains Hide Others, Show All, and Bring All to Front, a custom mirror address no longer shows an error while you type, and shortcuts with nothing to act on say why.
- **Steadier Studio and recording.** Add Speed applies to the selected range; Cut and Keep Only are unavailable, with the reason, when they would leave nothing of the movie; the timeline zoom buttons read − and +; the selection bar sits on the ruler instead of covering the zoom bar; Revert to Original no longer defaults to the destructive button; and a camera that fills the frame shows a hint, with the bubble one click away in the menu bar. Chinese terms and punctuation are unified across Simplified and Traditional Chinese, and English, Spanish, and French gain their singular forms.

### Changed

- **Quick Access overflow ([3e80f3a]).** More Captures opens after a short rest on the top card or the `+N` count, closes when the pointer leaves or on a click elsewhere, and `Esc` closes it before handing the keys back.
- **Save As and pin shortcuts ([3e80f3a]).** Save As is `⇧⌘S` everywhere and Save a Copy as Project moves to `⌥⇧⌘S`. A pin's Lock moves from `⌘L` to `⇧⌘L`, so `⌘L`/`⌘R` rotate pins as they do cards and the editor.
- **Studio keys ([3e80f3a]).** Delete removes the selected edit only when no control has the keyboard, and a redaction's start nudges with `⌘←`/`⌘→` instead of `⌃←`/`⌃→`, which switch desktops.
- **Draw on Screen text ([3e80f3a]).** `Esc` while typing keeps the text, as it does in the editor.

### Fixed

- **UI consistency and clarity audit ([3e80f3a]).** Fixed the Quick Access overflow list covering the top card and listing only full dates; capture-overlay buttons that hid their keys; bare beeps for unavailable keys and failed captures; Guides & Layout units, context menu, Clear scope, and undo steps; a corner-radius control that looked like a second stroke width; Capture Text zoom, copy feedback, and its truncated not-found message; History shortcuts that did nothing; Add Speed ignoring the selection; Studio's selection bar covering the zoom bar; and inconsistent Chinese terms.

## [0.11.0] - 2026-12-02

- Add custom capture shortcuts and timed video redaction in Studio.
- Improve All-In-One window snapshots, previews, and transparent-pixel hit testing.
- Reuse lightweight OCR helpers while releasing heavy models after answers and discarding failed native contexts.
- Retain fork capture controls, editable previews, update security and saved preferences.

## [0.10.0] - 2026-11-29

### OCR code accuracy

- Preserve punctuation-only code rows dropped by Latin rereading. Retry small code blocks with a bounded enlarged crop and select whole native observations only when independent delimiter readings agree, preserving ordinary casing and mapped image coordinates.

### Guides & Layout

- Live screen alignment guides, column grids and layout overlays across displays, with optional inclusion in captures. Accessible from Tools, shortcuts and automation.

### Security hardening and safer edits

- **Hardened ShareX, Studio packages, and cloud settings.** Blocked XML external entity (XXE) expansion and negative regex group indexes in ShareX templates, rejected symlinks and reserved filenames in `.omsstudio` project packages, validated Amazon S3 regions and custom cloud endpoints, and required WebDAV passwords explicitly.
- **Safer closing, deleting, and relaunching.** Pending inline text and crop drafts now commit automatically before copying, saving, or closing the annotation editor; discarding an active recording asks for confirmation; and relaunching waits for unsaved-changes confirmation so cancelling never spawns a second app instance.

### Smoother annotation, recording, and Studio editing

- **Predictable copy shortcuts and cleaner rendering.** `⌘C` in the annotation editor now always copies the rendered screenshot while `⌥⌘C` (`Copy Marks`) copies selected marks across windows. Fixed Spotlight dimming over blurred/pixelated redactions, premultiplied-alpha eyedropper sampling, opaque-mark double-click protection, and overflow clamping in Image Size.
- **More reliable capture, recording, and Studio.** Fixed multi-display window cycling, temporary desktop icon restoration, Replay cancellation during startup, camera pause ordering, GIF frame-rate ceiling (50 fps) with concurrent export guards, narrow-window Studio toolbar layout, and empty-movie cut protection.

### Better OCR, History, Pins, Export, and updates

- **Sharper OCR and multi-image Share.** Formula formatting no longer alters currency prose (such as `$5 to $10`), Markdown/HTML table exports strip carriage returns, zero-height lines no longer break translation layouts, and sharing multiple images to Recognize Text opens cascaded OCR windows without overwriting earlier images.
- **Polished History, Quick Access, Pins, and Export.** Added LIFO multi-item Undo Trash and filter-aware selection cleanup in History, fixed top-corner Quick Access stack shifts and Quick Look sync, fixed short text pin zoom and stale rotated-pin drag caches, applied EXIF orientation across export/PDF/collage/thumbnails, preserved Retina DPI in clipboard TIFFs, preferred Display P3 fallback for wide-gamut exports, unified the global Escape hot key stack, and fixed Sparkle background update checks.

### Security

- Disabled external entity loading in ShareX XML template parsing and rejected negative regex group indexes.
- Rejected symlinks and reserved filenames (`project.json`, `movie.mp4`, `telemetry.json`, audio/camera sidecars) during `.omsstudio` package import and export.
- Validated Amazon S3 region strings and custom cloud OCR endpoints; WebDAV uploads now fail explicitly when the password secret is missing.

### Changed

- Annotation editor `⌘C` always copies the rendered capture even when a mark is selected; cross-editor mark copy is bound to `⌥⌘C` (`Edit › Copy Marks`).
- GIF export frame rate now clamps to the GIF specification ceiling of 50 fps.
- Multi-image batches shared to Recognize Text open separate cascaded OCR windows instead of replacing previous images.

### Fixed

- Fixed editor closing/saving without committing active inline text edits or uncommitted crop frames, and added confirmation before discarding an active recording.
- Fixed app relaunch bypassing the unsaved-changes gate and spawning duplicate instances when a save sheet was cancelled.
- Fixed Spotlight dimming over filtered redactions, premultiplied-alpha eyedropper colors, double-clicking text behind opaque redactions, and overflowing Image Size inputs.
- Fixed multi-display window cycling, Replay startup cancellation, CameraRecorder pause ordering, concurrent recording export actions, narrow Studio toolbars, and cuts that could leave a zero-length movie.
- Fixed formula delimiter formatting touching currency prose, carriage returns in Markdown/HTML tables, non-finite translation layouts on zero-height lines, and missing table/barcode detection when reusing OCR lines.
- Fixed Quick Access top-corner card shifts, independent `.sharing` hold tracking, Quick Look sync on dismiss/trash, History multi-item Undo Trash and stale hidden selections, and multi-recording clipboard hold tracking.
- Fixed short text pin scroll-to-zoom deadlock, stale drag-out caches after rotating/editing pins, missing EXIF orientation handling across export/PDF/collage/thumbnails, Retina TIFF DPI loss, extreme collage spacing overflow, and sRGB clamping on extended-range exports.
- Fixed Carbon Escape hot key conflicts across Self-Timer, Color Card, and Capture Text, Sparkle background update check stalls, `About OhMyShot` and `File › Move to Trash` menu bindings, ShareX legacy binary/schemeless URL/literal pipe imports, Custom HTTP optional template failures, and macOS < 27 Replay Shortcut handling.

### Smarter capture, screen recording, and Studio editing

- **Four-direction scrolling and flexible self-timer.** Scroll down, up, left, or right with adjustable speed in Scrolling Capture; change the self-timer delay right on screen (`D` or `1`–`5`) and cancel a running countdown with `Esc` or a click.
- **Better pre-recording and live controls.** Check live microphone input levels before recording, mute or unmute the mic live during a recording, pause or toggle Draw on Screen directly from the menu bar, and choose exact GIF frame rate and size presets from the Make GIF popover.
- **Studio waveform, master audio, crop, and portable packages.** See audio waveforms right on the timeline, shape overall volume with master mute/fade-in/fade-out and automatic cut micro-fades, crop recordings non-destructively, drag or resize speed stretches and cuts directly on the timeline, shuttle with `J`/`K`/`L`, pinch to zoom the timeline, and export or import standalone `.omsstudio` project packages.

### Richer annotation, OCR, and translation

- **Faster markup and copy workflows.** Double-click any tool to lock it, keep Redact in hand across repeated redactions, copy and paste annotations across editors, pick colors from the composited canvas, choose `Copy & Close` or `Copy Without Closing (⌘C)`, cancel Crop cleanly, adjust box corner radius and redaction strength, and run Recognize Text or Print directly from the editor.
- **Zoomable OCR panel, inline table editing, and instant lens language switching.** Zoom and pan images inside the OCR panel, edit recognized table cells inline and export RFC-4180 CSV or TSV, wrap captured formulas with configurable LaTeX delimiters (`$...$`, `$$...$$`, `\(...\)`), switch Translation Lens target languages right inside the lens, and copy, save, or pin translated overlays.
- **Configurable OCR languages and custom model mirrors.** Choose preferred Vision recognition languages, toggle installed model packs individually, and configure custom model-pack download mirrors in Settings.

### Capture History, Pins, Quick Access, and Automation

- **Power tools for History, Pins, and Quick Access.** Multi-select in History with `⇧+Arrow`, filter by date or app, see disk usage, undo Trash within 5 seconds, build reordered multi-column collages, place Quick Access cards in all four screen corners, auto-close cards after actions, and restore up to 5 recently closed pins with preserved flip/rotate transforms and visual overrides.
- **Expanded Shortcuts, URL scheme, Raycast, and Share extension.** Trigger `annotate-area`, `translate-area`, `pick-color`, `measure`, `draw-on-screen`, `save-replay`, and `Upload Image` from Shortcuts, URLs, or Raycast; recognize text directly from macOS Share; manage blocked automation callers and four new global shortcuts in Settings.

### Added

- **Studio advanced editing & packages.** Timeline audio waveform track, master volume/mute with fade-in/fade-out and 15 ms cut micro-fades, non-destructive video crop with aspect presets and centered/aimed zoom support, output resolution and frame-rate export presets, draggable/resizable speed stretches and cut edges with dual-edge snapping, `Keep Only` selection range action, `J`/`K`/`L` shuttle and `,`/`.` frame stepping, pinch / `⌘+` / `⌘-` / `⌘0` timeline zoom, click/key telemetry ticks, and standalone `.omsstudio` package export/import (`Config/Info.plist` document type).
- **Recording & Replay upgrades.** Immediate microphone permission request and live pre-recording microphone level meter in the recording bar, live microphone mute toggle (`RecordingWriter` + recording bar + global shortcut), menu bar pause/draw/stop/delete actions while recording, single-window Studio camera support, Draw on Screen capture during non-window Studio recordings, export progress percentage and cancellation, `Make GIF` popover with frame-rate and max-side presets, and explicit Replay HUD feedback with microphone-aware permission handling.
- **Capture & Self-Timer upgrades.** 4-direction Scrolling Capture with persisted speed control, interactive Self-Timer delay bar (`D`, `1`–`5`) and cancellable countdown (`Esc` / click), All-In-One multi-window recording and return-to-selection switching, temporary desktop icon hiding during capture/recording, `Tab` notation cycling in Pick Color, `L` recall fallback, and `Esc` / right-click revert in Area and Measure overlays.
- **Annotation & Draw on Screen upgrades.** Double-click tool locking, Redact staying active after manual strokes, `Copy & Close` vs `Copy Without Closing (⌘C)`, cross-editor annotation copy/paste (`AnnotationPasteboard`), box corner radius and redaction strength controls, spotlight medium dimming preset, `Revert to Original`, `⌘]` / `⌘[` mark ordering, live `W × H px` dimensions, composite/backdrop eyedropper, toolbar `Print…` and `Recognize Text`, cascading editor windows, continuous `NSColorPanel` undo coalescing, live `ImageSizeSheet` feedback, and seven Draw on Screen upgrades (including screen capture with sketches).
- **OCR, Translation, and Model Pack upgrades.** Configurable Vision OCR recognition languages (`Settings › Text`), configurable LaTeX formula delimiters, inline editable table cells with RFC-4180 CSV/TSV export, zoom/pan image inspection and drag/paste/rotate/subregion re-OCR in the OCR panel, asynchronous second-reading refinement, QR/barcode fallback in Capture Text, quick target-language switcher and copy/save/pin image actions in Translation Lens, custom model-pack download mirror URL, per-pack enable/disable toggles, and automatic VLM preparation on install.
- **History, Pins, Quick Access, and Export upgrades.** All 4 screen corners for Quick Access, optional auto-close after action, `Esc` keyboard release, multi-card Collage and PDF export, structured QR/barcode menus, History date/app filters, `windowTitle`/`fileName` search, batch action bar with `⇧+Arrow` range selection, 5-second Undo Trash, disk-usage footer, `Save As…` and `Translate…` on cards/History/Pins, reordered multi-column Collage builder with wide-gamut background color, 5-pin closed-pin restoration stack, persisted per-pin transforms and overrides, wide-gamut `PinColor` with HSL/OKLCH/Display P3 formats, and `Open in External App` copy isolation.
- **Ecosystem, Settings & Updates upgrades.** Six new automation URL/Shortcuts commands (`annotate-area`, `translate-area`, `pick-color`, `measure`, `draw-on-screen`, `save-replay`), `Upload Image` Shortcut returning the uploaded URL, localized `AppShortcuts.xcstrings` in 6 languages, 6 matching Raycast commands, Share extension `Recognize Text` action, `AutomationDeniedStore` management in Settings, four new global shortcuts (`Toggle Desktop Icons`, `Recognize Text from Clipboard`, `Pause/Resume Recording`, `Mute/Unmute Microphone`) plus `Reset to Defaults`, upload failure retry HUD, ShareX upload validation and destination reordering, watermark tone/opacity/size controls, file counter reset, and `Skip This Version` in Sparkle updates.

### Changed

- **Usage Data says more about how OhMyShot is used, and still nothing about you.** Each day's report now counts the features you use and whether you started them from a shortcut, the menu bar, or automation, and what came of them: uploads finished or failed, saves and copies that failed, and captures stopped for want of Screen Recording permission. It also gives the macOS minor version, chip, number of displays, app language, a few capture settings, roughly how long OhMyShot has been installed, and on how many of the past 28 days it was used. It still goes under a random ID that changes every UTC day and leaves out captures, recognized text, and file names; Settings › General › Usage Data turns it off.
- Window background shortcut now uses `Option` when clicking a window so `Shift` remains dedicated to multi-window selection in All-In-One.
- PNG exports now embed Retina `72 × scale` DPI metadata so screenshots appear at logical point size in Mail, Notes, Preview, and Keynote.
- Recording clipboard hold is now fully event-driven with zero idle polling timers.
- Fresh installs coordinate Onboarding and Release Notes so launch windows never stack on top of one another, and update reminders no longer steal focus immediately after a capture.

### Fixed

- Text copied from a picture of code leaves out the editor's line numbers beside a narrow gutter too, as Xcode, Vim with `number`, and compact themes draw it, where a number and its line were read as one ("12 let x = 1") and the whole listing kept its numbers and lost its indentation. A snippet of two lines loses its numbers as well, and code with Chinese or Japanese comments no longer reads them back in.
- A Chinese comment in a picture of code keeps its `//`. It was taken for an icon before the comment and left out.
- Trashing a recording in Capture History now also removes its sibling `.studio` project bundle, and orphaned recording draft sidecars are cleaned up automatically.
- Crash recovery for interrupted recordings no longer overwrites the clipboard or announces a normal stop, and displays a clear recovery notice instead.
- External `.ohmyshot` project files prompt to save before closing when modified, and cancelling live style changes properly restores clean/dirty state.
- Fixed pin lock badge inversion, stale Quick Access `savedURL` links, History multi-save batch coalescing, Crop cancel behavior, and duplicate offline update alerts.

### More ways to edit in Studio

- **Control speed, sound, and zoom.** Speed up or slow down a selected stretch from 0.5× to 4×, adjust system sound and microphone separately, and aim a zoom at a fixed spot instead of following the pointer.
- **Change what’s behind you.** Blur or remove the camera background, and put the recording on an image or a blurred copy of itself. What you see in the preview is what you export.
- **Work with more formats.** Export an edited Studio project as a GIF, or open an MP4 or MOV in OhMyShot’s recording window to trim it or make a GIF.

### Faster capture, annotation, and sharing

- **Magnifier and Erase.** Enlarge a detail up to 4× or cover it with colors from around it. Projects using these marks need OhMyShot 0.4.0 or later.
- **Pin and share without leaving your work.** Pin or upload from Annotate Area, and pin, share, or upload from the editor. Pins can come back after relaunch.
- **Do more from Capture History.** Keep favorites past the usual retention period, drag or share multiple captures at once, and copy text from History or Quick Access without opening the OCR panel.
- **Find the right shortcut.** Press ? while choosing an area or window to see its keys. Press B on a frozen screen to fit the frame to what’s inside it.

### Safer redactions and saves

- **Redactions stay on top.** Blur and Pixelate use the redactions already drawn beneath them, and blurred screenshot backgrounds use the redacted picture. The editor, exports, and shares follow the same order.
- **Keep your work if a save fails.** In-place annotations can still open in the editor if History can’t save them, and replay clips are kept even if History can’t add them.

### Added

- Studio can blur the room behind the person on camera or cut the person out, as a Background setting for the camera: Original, Blur, or Cutout. The person is found on this Mac, frame by frame, in every layout. Cut out, they sit right on the recording in picture in picture and on the movie's background side by side or filling the movie. Both show in the preview and the exported movie alike.
- Studio can play part of a recording faster or slower: choose a stretch on the clip, then pick 0.5×, 1.5×, 2×, 3×, or 4× from Speed beside Cut or in the inspector. The picture, both sounds (at their own pitch), the pointer, clicks, keys, zooms, and camera all keep in step, in the preview and the movie.
- Studio's inspector has an Audio section. A recording's system sound and microphone each have their own Mute and volume, heard as you set them and exported that way. Recordings made before this get one Sound row; one that recorded only the system sound or only the microphone gets a row for that one. The recording in Capture History still has both sounds mixed into one track, so it plays everywhere.
- Make GIF in Studio makes a GIF of the movie as you've edited it, with its zooms, cursor, clicks, keys, camera, cuts, and background, at the GIF frame rate set in Settings › Recording. It is kept as a capture of its own with a card; the project and the recording stay as they are.
- Annotate Area pins and uploads in place: Pin (⇧⌘P) and, once a destination is set up, Upload (⇧⌘U) stand between Save and Cancel. Pin lays the marked selection over the area it came from, a redaction drawn there included; Upload keeps and copies it as Copy does and sends it to the default destination.
- On a frozen screen, B fits a framed area to the edges of what it holds, as Measure fits a box, so a rough drag around a card, a button, or a picture lands on it. It works in All-In-One's framed area and in Capture Area's size control (Tab), and it keeps the shape the area keeps. Press B again, or Command-Z, to put the area back.
- Press ? while choosing an area or a window to see its keys beside the screen's edge; Escape or any other key puts them away. Every key OhMyShot answers, from the capture overlay to the editor, Quick Access, pins, and History, is listed in a new keyboard reference, linked from the foot of Settings › Shortcuts.
- Copy Text on Quick Access cards (⇧⌘C, under Recognize Text… in the card's menu, and in its VoiceOver actions) and in Capture History's menu copies a screenshot's text without opening the OCR panel. The picture is read on this Mac as Capture Text reads it, with Settings' line breaks, never by the cloud model; the card says "Copied 42 characters" or "No text found" and stays open, and History says it by the pointer. A reading that ends after something else was copied leaves the clipboard alone.
- Option-clicking a Quick Access card's Copy, or pressing ⌥⌘C while the card has the keyboard, copies the capture, says "Copied", and keeps the card open. A plain Copy still closes it.
- **Favorites in Capture History.** Add a capture to Favorites from its menu, with the period key, or with VoiceOver, and find it under Show › Favorites. A favorite stays in History until you take it out, however long Keep captures is.
- Settings' search finds a row by the words people type for it as well as by what the pane shows, in every language: "OCR" finds Capture Text, "hotkey" the Shortcuts pane, "retention" Keep captures, "delay" Self-Timer and Countdown, "JPG" Format, "webcam" Camera, "S3" Destinations. The words themselves are never listed; the row they found is, by its title, after the rows that show what was typed.
- Magnifier (Z), a mark in the editor and in Annotate Area: a round lens that shows part of the picture at 2×, 3×, or 4×, chosen in its capsule. Click to put it over a spot, or drag from the spot to where the lens should stand, and a thin line joins it to a ring around what it magnifies. It has the capture loupe's white ring and soft shadow, and it shows redactions as they are drawn, so it never reveals what one hides. Projects with a magnifier open only in this version or later.
- Erase, a redaction method beside Solid, Blur, and Pixelate in the Redact tool's capsule (and for Redact All): it fills the area from the picture just around it, in one color, an even gradient, or each side's colors blended in, so it disappears into an interface's surface. It reads nothing under the area and nothing under another redaction, so what it covers can't be recovered from the flattened picture. Projects with an erasure open only in this version or later.
- Press F while measuring to take the screen as a screenshot with the measurement on it: each line as a double-headed arrow with its length, or the box as a rectangle with its size, in points or pixels as shown. The marks stay editable in the editor, and the screenshot goes to your Quick Access card, clipboard, or folder as your After screenshot settings say. Return and ⌘C still copy the reading.
- Pins come back after OhMyShot quits, updates, or crashes: each where it was, at its zoom, opacity, and lock, stacked as they were, hidden if the pins were hidden, with its picture, text, or color. Turn it off in Settings › Tools › Pins (Bring pins back after relaunch), which is off by default when Keep captures is Never. Closing a pin removes what was kept of it.
- Pin from Clipboard, Hide or Show Pins, and Restore Recently Closed can each have a global shortcut, set in Settings › Shortcuts (none has keys until chosen), and are tiles in the menu bar launcher, which on a display too short to hold every tile stops above the Dock and scrolls. The URL scheme adds `pin-from-clipboard` and `toggle-pins`.
- The annotation editor pins, shares, and uploads the marked-up picture: Save Options (the chevron beside Save) holds Pin to Screen, Share…, and, once a destination is set up, Upload and Upload To, and the File menu has them with a card's keys (⇧⌘P pins, ⇧⌘U uploads). Each keeps the edits in the capture first, as Copy does, and the window stays open. A project opened from Finder pins, shares, and uploads too. With no card up, the upload shows by the pointer as an upload from Capture History does. A pin saves and drags the picture it shows after the editor keeps later edits in its capture, and a picture resized to fewer pixels than points pins at the size the editor shows it.
- Marks can be reached from the keyboard and with VoiceOver, in the editor and in place. Tab and Shift-Tab step through the marks in the order they were drawn, bring each into view, and move on from the canvas after the last. VoiceOver reads each mark by name, such as "Arrow, Red", "Text: Fix this", or "Counter 3", and can select or delete it. With a mark selected or a tool in hand, 1 to 9 choose the style capsule's colors and [ and ] step its sizes; the rail's right-click menu and the capsule's tooltips show these keys.
- Movies open in the recording window: an MP4 or MOV opened with OhMyShot from Finder's Open With, dropped on its Dock icon, or chosen in Open Image › Annotate… is copied into Capture History as a recording, to trim, make quieter or smaller, or make into a GIF. The file itself is left where it is, and a MOV stays a QuickTime movie when it is edited.
- A zoom in Studio can hold on a spot of its own instead of following the pointer: choose the zoom, then click or drag on the preview where it should look, or choose Fixed spot under Target in the inspector and move it with the arrow keys. The camera stays on that spot whatever the pointer does, never past the recording's edges, and frames the same spot in the preview and the exported movie whatever its shape, padding, or camera layout. Zooms in projects made before keep following the pointer.
- Studio can set a recording on a picture or on a blur of itself, as screenshots can be: Choose Image… under Background picks any picture, which is kept in the project so it goes wherever the project goes, and Blurred recording puts the recording behind itself, blurred until only its colors are left, as it plays. Both show in the preview and the exported movie alike.

### Changed

- The display stays awake while a screen recording runs, paused included, so a long recording no longer goes dark partway through. Replay's buffer still lets the display and the Mac sleep.
- In the editor, Escape in Crop leaves Crop when the frame and its shape are as they began, as Escape leaves Background; a frame that was changed is put back first, as before.
- A two-finger swipe closes a Quick Access card only toward the card's own edge of the screen; a swipe the other way puts it back.
- Dragging a selected capture out of Capture History takes every selected capture with it, as in Finder, and Share… on it shares them all. A capture outside the selection still goes alone. When one of their copies can't be made, none goes and the reason shows by the pointer.

### Fixed

- Text copied from a picture of code leaves out the editor's line numbers beside a narrow gutter too, as Xcode, Vim with `number`, and compact themes draw it, where a number and its line were read as one ("12 let x = 1") and the whole listing kept its numbers and lost its indentation. A snippet of two lines loses its numbers as well, and code with Chinese or Japanese comments no longer reads them back in.
- A Chinese comment in a picture of code keeps its `//`. It was taken for an icon before the comment and left out.

- Marking up in place, plugging in, taking away, or rearranging a display no longer throws the marks away. While the display holding the selection stays as it was, the annotation goes on; when that display goes or changes, the marked selection opens in the editor, kept in Capture History with its marks editable, as Open in Editor does.
- Marks drawn in place, and a capture on its way to the editor, are no longer lost when Capture History can't take the capture (on a full disk, say). It opens in the editor all the same, with its marks, and the reading by the pointer says it couldn't be added to History. Copy, Pin to Screen, and Save a Copy as Project… work there, every keep tries History again, and closing the window asks before the marks go.
- Pin to Screen in the editor, when the marks can't be kept in the capture (on a full disk, say), no longer pins a picture whose Save and drag hand over the capture's file without them, a redaction included. The pin is a picture of its own, and Save and a drag take what it shows.
- A copy in another format, made ahead of a drag as a card appears, can no longer arrive late and stand in for the picture as it is now: a drag, Share…, or upload after you mark up or redact a capture hands over the marked-up picture, never the one from before.
- Two projects with the same name from different folders, open at once, no longer share one picture: dragging out or saving a copy from either editor hands over its own.
- Copy Link on a capture's card or in Capture History no longer copies a link that has expired, or one whose upload was deleted from its storage. It copies the link of the capture's newest upload that still works, and when none does, Copy Link leaves the menu, as it already did in Settings › Sharing.
- A Shortcuts capture action hands its screenshot to the next action with Keep Captures at Never and Quick Access off, where the capture used to be deleted before the shortcut could read it. Nothing is kept once it has been handed on, but for a pinned capture, which is left as Capture Area and Pin leaves it.
- A GIF cancelled just as it was finishing is no longer kept.
- When the Math Formulas or VLM pack can't read a picture's formulas or tables, Copy Text and the Recognize Text in Image shortcut still give the text Vision read, instead of finding none.
- Settings' search finds Find QR codes and barcodes and Add a watermark by their names.
- Capture Text, Capture Formula, and Translate Area read only the windows picked with Shift, also when Option opens them in the OCR panel. What lies between or around the windows is no longer read, copied, or sent to a cloud model.
- A screenshot of several windows on displays with different scales keeps each window at its size, instead of drawing the one from the lower-scale display too small.
- A pin left on a display that was unplugged, or past the edge after the displays were rearranged, moves onto the nearest display.
- All-In-One's Area, Window, and Screen tooltips name their keys (A, W, and F), as Text, Scrolling, Record, and Measure do.
- Make GIF makes a movie shown turned or mirrored, such as a phone's held upright, as it is shown; it used to come out on its side or the wrong way round.
- A file opened with OhMyShot that it can't open now beeps and says so by the pointer, where it used to be passed over without a word.
- Self-Timer with several Shift-clicked windows captures those windows, each on its own and put together as without the timer, instead of the rectangle around them with whatever lay between or behind them. A chosen window closed during the countdown is no longer replaced by the screen where it was: nothing is captured, and a beep and the reading by where it was say so.
- A save that fails says why instead of only beeping. A Quick Access card shows the reason in its badge ("Couldn’t save: the disk is full", "Couldn’t save: the folder isn’t available") and stays until a copy is saved or you close it, so it can't close by itself and take an unsaved capture with it. The editor, pins, Capture History, the recording window, Studio, and saving after a capture with Quick Access off show the same sentence by the pointer. VoiceOver reads it.
- Save As… for a recording on a Quick Access card keeps the movie it replaces until the new copy is complete. Choosing the capture's own file in Capture History, for a recording or a screenshot, leaves it as it is and says the copy couldn't be saved, instead of closing the card as saved, which with History off could delete it.
- When Settings ask for a watermark, another format, 1×, sRGB, or a border and that copy can't be made, a drag, Share…, Send by Email, an upload, or Capture History's Copy sends nothing, instead of the capture without them, and says why ("Couldn’t prepare the picture: the disk is full") on the card or by the pointer.
- A capture whose Capture History record can't be written (on a full disk, say) no longer leaves its file behind in the history folder, where nothing showed it and Keep captures never removed it. A recording goes back where it was.
- A clip from Save Last 15 Seconds whose Capture History record can't be written is no longer deleted. It is saved to your export folder under the name it would have had, as Save would save it, and OhMyShot says it was saved there but couldn't be added to History. One that can't be moved there either stays where it was made.
- The system log no longer shows the names of captures and files, where they are kept, the text of errors about them, or the server a cloud reading goes to, so a file name made from a window's title or typed in Save As no longer turns up in a log collected for a bug report. Most errors still show their domain and code, so the log still says what went wrong; a failed Studio save or History text reading only says that it failed.
- A pin outlives its capture's place in Capture History, and now hands over what it shows as any capture leaves the app. Once the capture is gone (Keep captures ran out or is Never, or you deleted it) or has been marked up since it was pinned, the pin's Save, Save As…, and Option-drag take its own picture, or the capture as Capture History kept it when the pin leaves out its background (Capture Area and Pin lays the capture over its area without it), in the format Settings choose, with the watermark, 1×, sRGB, and border. Save used to drop the background and a drag ignored the format. When that copy can't be made, nothing goes and the reason shows by the pointer.
- Capture Area and Pin across displays of different resolutions lays the pin over the area at its size rather than larger, and the pin's Save and drag at 1× scale it down as they should.
- A converted copy dragged out again days after it was made is no longer taken away by the cleanup that follows the drag, before the app it went to has read it.
- A pin brought back after a relaunch remembers when it was pinned, so a capture marked up after its pin was made, before OhMyShot quit, no longer passes for the pin's picture: an Option-drag hands over the picture the pin shows, not the newer capture. Pins kept by an earlier version hand over their own pictures.
- A blur or pixelation drawn over another redaction now blurs or pixelates that redaction as it is drawn, not the picture under it. A Blur over a Solid redaction keeps the solid's color instead of bringing back a blurred copy of what the Solid hides. The editor, Annotate Area, and every copy, save, upload, and pin show the same.
- A Blurred Capture background is made from the picture with its redactions on it, so it no longer carries a blurred trace of what a redaction covers.
- With Save and Close on, a Quick Access card no longer saves another copy of a capture you already saved from Capture History, the editor, the recording window, or Studio, including a copy saved from Capture History before you brought the card back. The card shows it saved, and its Save shows that copy in Finder. Marking up the capture or editing the recording afterwards makes the card offer Save again, so Save and Close saves your edits instead of closing on the older copy, which with Keep captures at Never would have taken the edits with it. A copy from the recording window or Studio that finishes saving after you edited the recording doesn't count, and one saved over the copy the card showed saved makes it offer Save again.
- A Quick Access card's Move to Trash takes only the copy the card itself saved, never one you saved from the editor, the recording window, Studio, or Capture History, even one saved over the card's own file.

## [0.3.0] - 2026-11-21

### Choose a window, or measure, in All-In-One

- **Click a window to capture it.** All-In-One highlights the window under the pointer, and a click frames it for any kind of capture. A drag still chooses a free area.
- **Measure from the bar.** Press M to measure on the frozen screen without starting over.
- **A clean start.** All-In-One opens with nothing chosen, and L brings back the last area.

### Screenshots that look finished

- **Rounded corners and a soft shadow**, as iShot gives every screenshot. Turn them on in Settings › Screenshots › Background.

### Text read the way it looks

- **Rows stay whole.** Capture Text reads a terminal listing, a settings list, or a table row as one line, and keeps braces in code as braces.
- **Ultrawide screens read cleanly.** A dense ultrawide screen no longer loses or repeats lines.

### Your work, kept safe

- **Nothing lost when something fails.** A capture that can't go to the Trash stays in Capture History, replacing a recording keeps the old one until the new one is in place, and the editor stays open until its edits are saved.
- **Recordings that stop cleanly.** When the disk fills or the file can't be written, a recording stops at once and says up to when it was kept. Studio keeps a recording's draft until everything in it is saved.
- **Stronger redactions.** Blur and Pixelate are stronger on larger areas.

### Added

- Rounded Corners and Shadow, as iShot gives every screenshot: Settings › Screenshots › Background (or the editor's Background Presets) rounds an area's or a display's corners by 15 pt and lays a soft shadow evenly around it on clear room just wide enough to hold it. It needs no preset saved first; a window screenshot keeps its own corners and shadow, and JPEG fills the clear room with white.
- All-In-One highlights the window under the pointer until something is chosen, and a click frames it, cut to the display it was clicked on, to take every way an area is taken (or as the area for Text, Scrolling, or Record chosen first), named after that window rather than the app in front. A drag still chooses a free area. (by [@fzlzjerry])
- All-In-One's bar has Measure after Record (M): the overlay turns into Measure in place, on the screen as it was frozen, without closing and opening again. (by [@fzlzjerry])

### Changed

- All-In-One opens with nothing chosen instead of framing the area it last took, which read as reusing it: Settings › Capture › Selecting › All-In-One remembers the last area is off by default now, and L brings back the last area taken since OhMyShot opened, whatever it was for. Turning it on brings the old behavior back, and a choice already made there is kept. (by [@fzlzjerry])
- The one-time invitation that comes after using OhMyShot for a while now also asks for a star on GitHub: Star on GitHub, the default, opens OhMyShot's repository, beside Join Discord. Anyone who already saw the Discord-only invitation is asked once more.

### Fixed

- A small capture on a Transparent background no longer has its shadow cut off in a gray box at the picture's edge: the clear room around it now reaches as far as the shadow does. A background's shadow also lines up with its card exactly, where it used to fall a few pixels short of it on one side.
- Capture Text reads a row of separate pieces (a terminal's `ls -l`, a settings list, a table's row) as one line; braces in code read as `1`, `子`, or `J` come back as braces; a dense ultrawide screen read in bands no longer drops or repeats lines; the explanations around a few lines of code are translated; and the words beside a formula stay when reading them again comes back empty.
- A capture that can't be moved to the Trash is no longer deleted for good instead: it stays in Capture History and Quick Access with its original, marks, and text, and the card or History says why.
- Replacing a recording with an edit, or with a movie exported from Studio, keeps the last one until the new one is in place, so a replacement that fails loses nothing.
- With Keep Captures set to Never, a card pushed out of Quick Access by newer ones can still be brought back with Restore Recently Closed; only a card you close yourself is deleted at once.
- The editor stays open until its edits are saved. When saving fails it offers Retry, Save a Copy as Project…, and Discard Edits, and quitting waits for the same choice. A capture open in the editor can't be moved to the Trash from its card or from History.
- Marking up in place, Escape with marks drawn asks for a second Escape before throwing them away.
- Blur and Pixelate are stronger on larger areas. For anything that must stay secret, use a solid fill and share the flattened image, not the editable project. If a redaction can't be rendered, its area is covered in solid black. If saved marks can't be read, the editor offers a flattened copy rather than the unmarked original.
- Copying a recording no longer starts a clipboard check every 3 seconds unless Keep Captures is Never, and Capture Text no longer holds on to the last picture it read.
- A recording whose file stops being written (a full disk, an encoder error) stops at once and says up to when it was kept. Recording doesn't start with less than 500 MB free and stops early when space runs low.
- Studio keeps a recording's draft until its pointer, clicks, keys, and camera are all saved, and says which were not. A recording recovered after a crash or a forced quit opens in Studio with them.
- Studio's automatic zooms: shortcuts no longer count as typing, and typing with no click near it places no zoom; a zoom placed by hand no longer removes the automatic zooms on either side of it; a drag too wide to frame places none; the camera no longer leaves a place before its last click there; and two zooms on the same place hand over without pulling back to the whole recording.
- Auto-scroll stops at the end of a page at every speed and view height.
- In Measure and Pick Color, Command-C, Return, and C now act where the crosshair is after it moves onto another display without a click; they used to read the display the session began on, and copied nothing. (by [@fzlzjerry])


### Added

- Optional daily usage counts, disabled by default, with a setting to opt in or clear queued reports.

- Draw on Screen now supports Redo (Shift-Command-Z) and updates its canvases when displays are connected or rearranged. Its toolbar uses glass chips with tool names and keyboard hints.

### Fixed

- Draw on Screen handles keypad tool shortcuts and Forward Delete, redraws laser trails efficiently, and receives clicks on its transparent canvas.
- Quick Access confirms a successful copy before dismissing its card.

## [0.9.0] - 2026-11-16

Fork release: `v0.9.0-fork.11`, build 12.

### Added

- While an edge or corner of a selection is dragged on a frozen screen (marking up in place, All-In-One, or a typed size), the magnifier shows the pixel just inside it, so the edge can be placed to the pixel.
- Marking up in place, a right-click away from the marks backs out one step: a text being typed is finished, then the tool in hand is put down, then the selected marks are let go, and a selection with nothing drawn on it is cancelled. With marks drawn it stops there; Escape still cancels.
- The scroll wheel over a selected counter steps its number up or down, never below the first; one gesture is one undo step.
- QR codes and barcodes are found where a selection stays on a frozen screen (marking up in place, All-In-One's frame): a chip stands on each code, and opens a card with what it says, to copy, or to open when it is a web page (not once marks are drawn, as that would end the capture). Q goes through the cards from the keyboard. A screenshot's Quick Access card menu offers the same for the codes in it. Settings › Capture › Find QR codes and barcodes turns it off.
- Translations drawn over the original are laid out more like the page: list items stay apart (a bullet read as text comes back in front of its translation), centered and right-aligned text keeps its alignment, a translation into English or another language of words runs on into the clear room beside and under it before shrinking, and nothing is shrunk below a readable 12 pt (13 pt for Chinese, Japanese, and Korean) unless the whole page is small print. Joining wrapped lines in Capture Text keeps list items apart too.
- Text has a Speech Bubble style: a label with a tail whose tip can be dragged to what it points at. A counter can point too: drag the handle on its edge out to draw a pointer, and back onto the disc to take it away. Projects with either are written in format 3, and a project from a newer version is now refused as newer even when its marks are of a kind this version doesn't know.
- Watermarks: Background › Adjust can tile a line of text faintly across a picture, over its marks, dark or light, at the opacity and size you choose. Settings › Screenshots › Add a watermark puts one on every copy that leaves the app (saved, dragged, uploaded, copied); the history keeps the capture as taken, and printing prints it so.
- Choosing a window (Space, or Capture Window), the scroll wheel turned toward you goes into the part of the window under the pointer, one level at a time (a panel, a list, a button), and turned away comes back out; a click captures that part. It reads the window through Accessibility, only when the wheel turns, and says how to allow it when it is off. Apps that share nothing (Chrome, Electron) offer only the whole window.
- Draw on Screen (Tools, or a shortcut you set) draws over the live screen: a laser pointer whose trail fades as you draw (after SnowAir's), the pen, arrows, rectangles, ellipses, and counters, in five colors, with Undo and Clear. Click Through (T) hands the pointer and keys to the apps underneath while the marks stay. The marks show in screenshots and in recordings, also when drawing starts after the recording did; not in a window recorded on its own or in Studio, which film the screen without what lies over it. Escape or Done takes it all away.
- With several marks selected, a box around them all has corners that resize them together from the opposite corner, Shift keeping its shape: shapes, strokes, redactions, and images stretch with it, lines keep their width, and text and counters keep their size and move with the rest. One drag is one undo step.
- Rectangles, ellipses, text (speech bubbles too), and combined images turn: a selected one has a knob above it to drag round, Shift taking 15° steps and a quarter turn catching the pointer as it passes. A turned mark keeps its handles on its own sides, is caught where it is drawn, and keeps a bubble pointing where it pointed; turning the picture turns boxes, ellipses, and images with it, while text keeps its angle, as it stays upright now. Straighten in its menu stands it upright again. Text being typed stands upright while it is typed. Projects with a turned mark are written in format 3.
- Capture History can combine two or more selected screenshots into a collage (File › Combine into Collage…, or a card's menu): side by side, one under another, in a grid, or one beside the rest, at the width, spacing, margin, corners, and background you choose, previewed as you go. The collage joins the history as a new capture and opens in the editor. Export as PDF… writes the selected screenshots as one PDF, a page each in the order History shows them, each page the screenshot's size or A4 or US Letter; every page is written as Settings › Screenshots writes any copy, its watermark included.
- A mark drawn, moved, or changed past the picture's edge in the editor grows the canvas to hold it, with 20 pt of room around it in the edge's most common color (up to 6,000 pt a side), and the canvas shrinks back once nothing reaches past. A crop, Lock Canvas, and marking up in place keep the canvas as it is. ([4b4d6ed]; by [@bobbyhuang-dev])
- Settings › General › Usage Data, off by default, sends each day's counts of screenshots, recordings, and text recognitions to www.ohmyshot.org, with the app's version, the macOS version, and a random ID that changes every day. No captures, recognized text, file or window names, or lasting identifiers are sent, and turning it off stops sending and deletes the unsent counts. ([ae00fad]; by [@bobbyhuang-dev]; coauthored by Claude Opus 5.5)

### Changed

- Resizing a selection by its frame keeps the edge where the pointer took hold of it, instead of jumping it to the pointer.
- A Quick Access card closes once its Copy, Save, Save As…, Pin, or Print has worked, a copy showing Copied first; one that fails leaves the card in place to try again, and Save All closes only the cards it saved. ([e341378], [f5d8041]; by [@bobbyhuang-dev], [@fzlzjerry])

### Fixed

- Allow QR code and barcode detection to finish its first native initialization instead of cancelling a successful cold read after two seconds.
- Keep a replacement collage window alive when the previous window finishes closing.

## [0.8.0] - 2026-11-12

Fork release: `v0.8.0-fork.10`, build 11.

### Added

- The editor canvas expands to hold marks drawn, moved or resized beyond its edges, using a matching edge color, and shrinks when the marks move back. Lock Canvas and in-place annotation retain their fixed bounds. ([4b4d6ed])

### Fixed

- The editor’s top-right Copy button closes the window after copying the edited picture. A failed clipboard write leaves the editor open instead of reporting success; ⌘C still copies without closing.
- Quick Access cards dismiss after successful Copy, Save, Pin and Print actions; failed or cancelled actions leave the card available. ([e341378])
- Center the editor’s Picture menu icon. ([01e3313])

## [0.7.0] - 2026-11-10

Fork release: `v0.7.0-fork.9`, build 10.

### Added

- A click on the menu bar icon opens a capture launcher: every command that takes a shortcut is a tile, whose keys (or Set Shortcut, while it has none) open Settings › Shortcuts on its row; every other command of the status menu (Images & Pins, Getting Started, Join Discord, Keyboard Shortcuts…, Debug, Quit) is a row, those with more choices opening a menu in place. A right-click still opens the status menu. ([6bda14e]; by [@bobbyhuang-dev]; coauthored by Codex and Claude Opus 5.5)

### Improved

- Refine the window chooser layout and bring the one-time community invitation to the active Space.
- Add offline public-distribution verification tests for upstream releases; the fork retains its signed GitHub feed and saved automatic-update preferences.

## [0.6.0] - 2026-11-09

Fork release: `v0.6.0-fork.8`, build 9.

### Updates and release notes

- Keep available updates visible with a menu bar badge and a reminder that can wait until tomorrow. This fork continues to check its signed GitHub feed and retains saved automatic-check and download preferences.
- Read release notes offline in the new What’s New window, opened after updating and available from the status menu.

### Added

- Window opens a chooser that previews every app's windows on any display or Space, full-screen games included, without bringing the app forward or leaving its Space; Capture Window opens it directly. ([0946850]; by [@fzlzjerry])
- A getting-started guide for new installations walks through allowing Screen Recording, freeing the screenshot keys macOS still takes, and a real first capture, whose Quick Access card gets a hint naming its Copy, Save, and Annotate buttons. The status menu and Settings › General replay it. ([bf3ce5e]; by [@fzlzjerry])

### Fixed

- Escape stops Capture Text, Capture Formula, and Translate Area while the selection is still highlighted, so a reading the system holds up (the first after a macOS update can take over 30 seconds) no longer has to be waited out. ([7cfd445]; by [@fzlzjerry])
- Studio's Plain color is a tile beside the gradients that opens the Colors panel, every time reads to the hundredth in one format, saving is reported under the window's title, and Fit and Fit Selection look like buttons. ([7502f44], [0b20def], [9514883]; by [@fzlzjerry])
- The editor sets kept colors apart from the inks with a divider and no longer offers to keep a color that is indistinguishable from an ink; Other Color… no longer changes the window that last used the Colors panel, and opening an editor no longer logs broken layout constraints. ([4353a67], [bae605a], [5fb5917]; by [@fzlzjerry])
- Scrolling capture's Auto button uses Auto-scroll's arrow instead of a triangle that looked like a pop-up menu. ([be0a7ed]; by [@fzlzjerry])
- Settings' pop-up choices use sentence case throughout, and each model pack has its own symbol. ([2323913], [5203022]; by [@fzlzjerry])
- The editor's Picture menu and a Quick Access card's Transform menu use a rotate symbol instead of a crop symbol. ([4601011]; by [@fzlzjerry])
- The editor's eyedropper tooltip, a locked pin's Unlock button, and the overlay's window count are translated. ([4c48f7e]; by [@fzlzjerry])
- To reduce cold-start recognition delays after a cleaner empties `~/Library/Caches` or macOS updates, the app attempts to compile Vision's text models again in the background as soon as they are gone. ([81a46de]; by [@fzlzjerry])
- To allow a first reading to compile Vision's models (about 37 s), Capture Text, Translate Area, and the Recognized Text window wait up to 60 seconds instead of 30, and Escape still stops them. ([7304cae]; by [@fzlzjerry])


### Maintenance

- Integrated upstream repository migration and release documentation through [bb863c0](https://github.com/MMFoundation/OhMyShot/commit/bb863c0), retaining this fork’s update feed, signing configuration and published versions. Upstream’s separate [0.1.0 release notes](https://github.com/MMFoundation/OhMyShot/releases/tag/v0.1.0) describe its release history.

## [0.5.0-fork.7] - 2026-11-01

### Added

- Save As offers PNG, JPEG and HEIC format, quality and picture options. (upstream [22b7027](https://github.com/MMFoundation/OhMyShot/commit/22b7027))
- Reset settings explicitly from General after confirmation, retaining capture records, the history retention period and external updater preferences. Fork loupe magnification and color-copy choices reset consistently. (upstream [3e00641](https://github.com/MMFoundation/OhMyShot/commit/3e00641))
- Cycle overlapping windows with Tab, select several with Shift-click, recall the last area with L, and reset an active selection drag with Backspace or right-click. Mixed-display window composition preserves source scales and output metadata. (upstream [26a3deb](https://github.com/MMFoundation/OhMyShot/commit/26a3deb))
- Open the captured image from the text-result card in the recognition panel; drag image pins to other apps. (upstream [26a3deb](https://github.com/MMFoundation/OhMyShot/commit/26a3deb))

### Changed

- Standard windows participate in Command-Tab; Settings loads login-item state lazily. Group menu actions into submenus and name symbol controls with hover tags. (upstream [6981fa7](https://github.com/MMFoundation/OhMyShot/commit/6981fa7), [e72e500](https://github.com/MMFoundation/OhMyShot/commit/e72e500), [1ba5e94](https://github.com/MMFoundation/OhMyShot/commit/1ba5e94))
- Add source, community and organization links, a one-time community invitation after sufficient use, permission help, and a Chinese README. (upstream [4757b46](https://github.com/MMFoundation/OhMyShot/commit/4757b46), [be25671](https://github.com/MMFoundation/OhMyShot/commit/be25671), [84a4fa5](https://github.com/MMFoundation/OhMyShot/commit/84a4fa5))

### Fixed

- Widen the compact editable preview enough to fit the updated style controls with saved colors.
- Prevent Quick Access hover flicker and outline colored annotation text for contrast, including while editing. (upstream [75e384d](https://github.com/MMFoundation/OhMyShot/commit/75e384d), [6647d69](https://github.com/MMFoundation/OhMyShot/commit/6647d69))

## [0.4.0-fork.6] - 2026-10-31

### Added

- Edit screenshot filenames with a draggable token tray in Settings. (upstream [3c09290](https://github.com/MMFoundation/OhMyShot/commit/3c0929043350efed6ae093bd3adad5b5e766b52b))
- Studio plans zoom framing from the complete pointer path, keeping clicks and drags in view, and records pointer events at their original times, including releases and drag paths. (upstream [8f329e8](https://github.com/MMFoundation/OhMyShot/commit/8f329e86357870199f9a2728c6a110ed987dafd2), [468526b](https://github.com/MMFoundation/OhMyShot/commit/468526b))

### Changed

- Studio composes frames asynchronously, reuses unchanged frames and avoids encoding held frames again, reducing export work while retaining the movie's duration. (upstream [84ecfd2](https://github.com/MMFoundation/OhMyShot/commit/84ecfd2), [7294035](https://github.com/MMFoundation/OhMyShot/commit/7294035))
- Center capture and editor chips and fit size fields to their digits, while preserving the fork's draggable toolbar. (upstream [e81313e](https://github.com/MMFoundation/OhMyShot/commit/e81313e))

### Fixed

- Prepare idle OCR recovery readers when Capture Text is requested, retaining a separately prepared fallback without adding background polling. Native OCR can still require a fresh-process retry; this is a latency mitigation, not a guarantee against native timeouts. ([a40bf55](https://github.com/BenjaminD2023/OhMyShot/commit/a40bf555b9c63f49c5fc5dac03c4def36244645e))
- Clear Finder information from the Share extension before signing builds. (upstream [b824e1a](https://github.com/MMFoundation/OhMyShot/commit/b824e1a))

## [0.3.1-fork.5] - 2026-10-28

### Added

- Studio timeline supports detailed navigation, filmstrip previews and editable time ranges. (upstream [49e3114](https://github.com/MMFoundation/OhMyShot/commit/49e3114ea72c4c61169fbef674d614de7084dae3))

### Fixed

- Space preview copies the edited picture and closes after copying. Copy and Save apply a pending crop before exporting; active text edits are included. ([48bbbe2](https://github.com/BenjaminD2023/OhMyShot/commit/48bbbe29c649461255429096da0220fc5d1e6619))
- Replace the Space preview's Edit button with Save, using the existing export location and filename preferences. ([48bbbe2](https://github.com/BenjaminD2023/OhMyShot/commit/48bbbe29c649461255429096da0220fc5d1e6619))
- Dismiss a capture's Quick Access popup once its editor opens successfully, retaining the capture until the editor closes even when History is off. ([48bbbe2](https://github.com/BenjaminD2023/OhMyShot/commit/48bbbe29c649461255429096da0220fc5d1e6619))
- Integrate upstream Studio project saving, preview/export cancellation, scrolling stitching, asynchronous History search, OCR reading order and long GIF delays. Preserve fork capture controls, OCR workers and saved preferences. (upstream [49e3114](https://github.com/MMFoundation/OhMyShot/commit/49e3114ea72c4c61169fbef674d614de7084dae3))
- Keep completed optional OCR codes/tables when the other reader times out, and allow element readers two seconds to return completed work after their reading budget. (upstream [ed6610f](https://github.com/MMFoundation/OhMyShot/commit/ed6610faf5e6859b86126a5b7a05c479353aa48c))

## [0.3.0-fork.4] - 2026-10-24

### Upstream integration

- The capture overlay shows one pointer at a time even before macOS activates OhMyShot, restores the transparent canvas cursor on each move, and starts Capture Text with its crosshair. Fork picker, toolbar and drag cursors are retained. ([43a1529], [7fc5a39], [1134e64]; by [@fzlzjerry])

- Capture History selects several captures as Finder does (⌘-click, ⇧-click, ⌘A) to copy, save, restore, or move them to the Trash together, and ⌘O (File › Open in Editor) opens the selection in the editor. ([6523646]; by [@fzlzjerry])
- A right-click on the editor's tool rail lists every tool with its key. ([656bbcb]; by [@fzlzjerry])
- Quick Access: Delete alone no longer moves a card to the Trash (⌘Delete does); a card moved to the Trash waits five seconds under Undo (also ⌘Z and Restore Recently Closed) before its capture goes; side buttons keep fixed places; and a copy made from the keyboard says Copied on the card. ([4000b7c]; by [@fzlzjerry])
- Recording's Delete and Restart, and Scrolling Capture's Cancel once something is stitched, ask for a second click before throwing the recording or picture away. ([b67e465]; by [@fzlzjerry])
- Return in the annotation editor copies the picture and closes the window; Background has a rail symbol of its own; Marker Yellow leads the highlighter's colors in place of Yellow; size chips name their sizes. ([656bbcb], [733fd08]; by [@fzlzjerry])
- All-In-One leaves out its Copy chip while every capture is copied anyway, and Annotate has one symbol everywhere. ([e43c395]; by [@fzlzjerry])
- Settings search finds more rows and opens a pane on the row it found, its title lit for a moment. ([6523646], [78c83f6]; by [@fzlzjerry])
- Studio shows the chosen zoom's controls first in the inspector, says how to choose a stretch to cut, and dims Add Zoom where it has no room. ([97f9d2c]; by [@fzlzjerry])
- Simplified Chinese tells the Capture pane from Screenshots and counts captures as items. ([77b18cb]; by [@fzlzjerry])
- Settings has a Text pane for Capture Text's card, line breaks, text from apps, translation, model packs, and cloud reading, leaving Tools to colors, Measure, and pins; a search lists a pane it names first. ([892e562]; by [@fzlzjerry])
- Settings explains each group of rows behind one help button, its popover taking the rows in order, in place of a help button or a long tooltip beside every control. ([6481709], [53de98a]; by [@fzlzjerry])
- The recording bar's microphone and camera chips name the device they record in their tooltip and to VoiceOver. ([1d31f21]; by [@fzlzjerry])
- A paused recording shows a pause symbol for the red dot, pulses its time, and lights Resume. ([55956a4]; by [@fzlzjerry])
- The recording bar no longer opens in Studio after a Studio take; it opens with the last of Video and GIF. ([22e8288]; by [@fzlzjerry])
- Capture History's Move All to Trash acts on what the window shows, states the count, and no longer says captures can be put back from the Trash. ([6523646]; by [@fzlzjerry])
- Recording shows when the microphone was left out because access to it is off, the microphone chip shows that before recording, and a recording that can't start says so on screen. ([b67e465]; by [@fzlzjerry])
- A scrolling capture whose Auto-scroll needs Accessibility keeps its framed area for the next try, and its warnings stand apart from its progress. ([b67e465]; by [@fzlzjerry])
- The editor's style capsule no longer covers the next line of text under a highlight drawn freely. ([656bbcb]; by [@fzlzjerry])
- VoiceOver names the app a History card was taken in and the action of each shortcut recorder in Settings. ([e45b631]; by [@fzlzjerry])
- The Settings window opened on General is titled General, not "Untitled". ([8ea9c06]; by [@fzlzjerry])

### Fixed

- Small Capture Text selections reuse prepared signed text/layout readers and preserve a successful native context across idle periods. Cold recovery preparation can finish instead of restarting at the first selection; cancellation and whole-request deadlines remain enforced. On the tested M4, nine ready reads took 0.51–0.78 seconds and the first after 147 seconds idle took 0.67 seconds; immediate cold startup can still take seconds. ([0b3ebe3](https://github.com/BenjaminD2023/OhMyShot/commit/0b3ebe34560cd2ce8cc9c1caa6d6b8326ad33d97), [54b76f7](https://github.com/BenjaminD2023/OhMyShot/commit/54b76f74957d3d8067a431b5b37a8e5e3fc0501d))
- Short horizontal Capture Text selections retry a stalled native recognizer in a fresh signed helper using a compatible accurate model for supported languages. Later eligible selections reuse this recovery path, retain line-break and spacing preferences, and stop waiting when cancelled. Removed selection-time warmups that could block useful recognition; failures now show a result card. ([39f2a55](https://github.com/BenjaminD2023/OhMyShot/commit/39f2a55d21b14aa81ec29ed6ad734e93fdfaea57))

## [0.2.2-fork.3] - 2026-10-22

### Added

- Settings › About includes Check for Updates…, using the same signed fork updater as General settings and the app menu. ([01aae9c]; by [@BenjaminD2023])

### Fixed

- Scrolling Capture uses the normal screenshot’s centered area picker, saved size and magnification, and cursor/first-press behavior while the screen stays live. ([8ee6b09]; by [@BenjaminD2023])
- Capture Text avoids duplicate model warmups and cancels obsolete shortcut readings. Whole-image recognition and model-helper deadlines keep stalled native work from leaving the caller waiting indefinitely. Saved line-break, wrapping and result-card preferences are preserved. ([125a334]; by [@BenjaminD2023])

## [0.2.1-fork.2] - 2026-10-21

- Integrate upstream through 87e25df, including Settings › About acknowledgments and update status. Preserve the fork feed, signing key, saved automatic update preferences and capture guards.

- Updates for release builds with Sparkle: about once a day (Settings › General › Updates, on by default), from signed appcasts on this repository's GitHub releases; a version found in the background waits in the menu bar menu and in Settings rather than in a window, while this fork retains its saved automatic download and installation preference. ([d69ff9c]; by [@fzlzjerry])
- Settings › About › Acknowledgments…, with the licenses of OhMyShot and of the software it is built with. ([42c6bfa]; by [@fzlzjerry])

## [0.2.0-fork.1] - 2026-10-20

### Added

- Optional cloud OCR using a configured model and the user's own API key, including Read with in the OCR window and fallback to the Mac's reading. ([34f042b], [0f80678]; by [@fzlzjerry])
- Optional text supplied by the source app to refine recognized characters in Capture Text and the OCR window. ([9b5aa53]; by [@fzlzjerry])
- An optional VLM model pack for reading tables and charts within recognized text. ([1971598]; by [@fzlzjerry])
- Signed automatic updates from this fork, with manual checks and saved automatic-check/download controls. Both the feed and update archive require Ed25519 verification. (by [@BenjaminD2023])
- Release packaging for Apple silicon: a DMG with an Applications shortcut, a ZIP for updates, matching GPL source, signatures and SHA-256 checksums. (by [@BenjaminD2023])
- Centered screenshot pixel grids with independent size and 1×/2×/4×/8× magnification, adaptive target borders, and fixed-size center locator ticks. ([1897ae9]; by [@BenjaminD2023])
- Configurable Option-left-click color copying before area selection, keeping the overlay open and pointer tracking active. ([1897ae9]; by [@BenjaminD2023])
- Draggable and hideable capture toolbars; hovering over screenshot cards and pressing Space opens an editable preview with Copy and Edit actions. ([1897ae9]; by [@BenjaminD2023])
- OCR image-line-break preferences, temporary result controls, independent popup placement/delay options, and mixed-language spacing/timeout fixes. ([1897ae9]; by [@BenjaminD2023])

- Area, window, and full-display screenshots, Quick Access cards, and Capture History with configurable retention; selections can cross displays and use a self-timer. ([c999cc0], [47460d9], [4fba5e2]; by [@fzlzjerry])
- An annotation editor with drawing, shapes, text, blur, pixelation, and counters; backgrounds, combined images, and editable project files. ([82a1188], [72d434f]; by [@fzlzjerry])
- Annotation directly on the frozen selection, plus image resizing, rotation, flipping, highlight boxes, ratio crops, and saved colors in the editor. ([3301d5f], [6945ecb]; by [@fzlzjerry])
- Always-on-top pins for pictures, clipboard text, and colors, with Live Text in picture pins. ([c74adf4], [f8ecfb2], [fea8757]; by [@fzlzjerry])
- A screen color picker and pixel ruler for measuring distances and areas. ([f973024]; by [@fzlzjerry])
- OCR-based redaction suggestions and a highlighter that snaps to recognized text. ([e69955f], [b2c60ff]; by [@fzlzjerry])
- Capture Text copies recognized text from a selection; the Recognized Text window shows the image beside editable text, line-break controls, tables, and detected links and codes. ([c6b6b58], [8df4f3f]; by [@fzlzjerry])
- Translation in the OCR window and an in-place Translate Area overlay. ([0d924fd]; by [@fzlzjerry])
- Text search across Capture History, with recognition performed by a background helper. ([b9474f8]; by [@fzlzjerry])
- Optional downloadable on-device OCR model packs, with a second reading alongside Vision in the OCR window and History search. ([18059d3], [70711ac]; by [@fzlzjerry])
- Capture Formula and an optional formula pack; recognized formulas are inserted as LaTeX in Capture Text, the OCR window, and image-recognition automation. ([0897744], [cfbe3ac]; by [@fzlzjerry])
- Screen and window recording, GIF export, microphone and system audio, camera overlays, and displayed keystrokes. ([3e37cd6], [8ddb274]; by [@fzlzjerry])
- Studio editing for recordings, including automatic zooms, camera layout, motion blur, cursor and click effects, and adding keystrokes after recording. ([dd88b79], [195f1df], [131e96f]; by [@fzlzjerry])
- Scrolling Capture with manual scrolling and Auto-scroll to assemble a long image. ([fcdb351]; by [@fzlzjerry])
- All-In-One area setup with adjustable selection bounds, pixel-by-pixel arrow-key control, typed dimensions, and optional cursor capture. ([c174fbe], [d3f931c]; by [@fzlzjerry])
- Optional capture-selection snapping to text blocks, lists, code, and tables on a frozen screen. ([a941ced]; by [@fzlzjerry])
- PNG, JPEG, and HEIC output options, 1× scaling, sRGB, borders, and filename patterns; window screenshots can omit shadows or use the desktop wallpaper. ([4199e2c], [ce5cf5b]; by [@fzlzjerry])
- Printing from cards, History, pins, and the editor, including multi-page long captures; Share-menu import, Finder Open With, and Send by Email. ([b17e518], [528bbea]; by [@fzlzjerry])
- Uploads to user-owned storage with copied links, saved upload records, automatic upload options, and multipart transfers for large files. ([a1602ec], [c11532a]; by [@fzlzjerry])
- CleanShot-compatible URL commands, Apple Shortcuts capture actions, desktop-icon hiding, and dedicated copy, save, and annotate shortcuts. ([5b5abf6], [fb86ac4]; by [@fzlzjerry])
- Simplified and Traditional Chinese, Japanese, Spanish, and French interface translations. ([1c86bc4]; by [@bobbyhuang-dev]; coauthored by Claude Opus 5.5)
- Per-window OCR text wrapping, a saved default for new windows, and horizontal scrolling when wrapping is off. ([#6]; by [@BenjaminD2023], [@fzlzjerry])
- Measurement snapping preferences and edge tolerance, with keyboard adjustments during measurement. ([#3]; by [@BenjaminD2023], [@fzlzjerry])
- Independent screenshot/recording and OCR popup delays. This fork defaults screenshot/recording cards to three seconds and OCR results to one second; saved choices are preserved. ([1897ae9]; by [@BenjaminD2023])


### Changed

- Screenshot selection freezes the screen by default and retains the frozen image for the capture. ([1a44474]; by [@fzlzjerry])
- Quick Access supports automatic closing, either screen corner, three card sizes, keyboard operation, and picture transformations. ([d65a655]; by [@fzlzjerry])
- Settings split capture and tool options out of General, then gained a searchable sidebar, dedicated panes, and Back and Forward navigation. ([#1], [af0aa70], [d43258a]; by [@bobbyhuang-dev]; coauthored by Claude Opus 5.5)
- This fork uses the centered, translucent screenshot and annotation picker by default; its picker, color reading and drawn crosshair clear after the first area press. The normal Pick Color loupe retains its original geometry. ([1897ae9]; by [@BenjaminD2023])
- Large measurement selections are analyzed in the background to keep the overlay responsive. ([#3]; by [@BenjaminD2023], [@fzlzjerry])
- Recording and Studio expose quality controls and estimated movie size; recording areas can be dimmed or framed, and automatic zooms better follow sustained activity. ([8cf6555], [202dc77], [a2f2527]; by [@fzlzjerry])
- Large and tall OCR images are read in bands, then assembled in image order to limit memory use. ([a8b2131], [14fdf15]; by [@fzlzjerry])
- Model-pack updates download only changed files instead of fetching the whole pack again. ([5a1dcd2]; by [@fzlzjerry])

### Fixed

- Unwrapped OCR windows no longer open with the first characters scrolled out of view. ([33cd6bf]; by [@fzlzjerry])
- The native arrow appears over capture toolbar controls, and cursor visibility is restored correctly when returning to the canvas, cancelling, or entering another capture setup. ([#7]; by [@BenjaminD2023], [@fzlzjerry])
- Shortcut recorders support Use Anyway for menu conflicts, including Command-Shift-S; assigning a shortcut to another OhMyShot action clears the previous assignment. ([#2]; by [@BenjaminD2023], [@fzlzjerry])
- Measurement snapping better handles faint outlines and thin details, retaining the drawn rectangle when no credible boundary is found. ([#3]; by [@BenjaminD2023], [@fzlzjerry])
- Editor copies keep the annotation document that produced the copied image, and failed saves or drags no longer silently discard unkept edits. Quick Access holds captures while their editor loads and tracks hover after cards move. ([#5]; by [@BenjaminD2023], [@fzlzjerry])
- Editor Undo and styled counter numbering behave consistently. ([4558f10]; by [@fzlzjerry])
- Pin zooming preserves the picture's proportions, and text pins allow selecting part of their text. ([b9c8e30], [9d53b01]; by [@fzlzjerry])
- Onboarding avoids duplicate Screen Recording permission prompts and actually reopens the app after Quit & Reopen. ([6ec2f1d]; by [@bobbyhuang-dev]; coauthored by Claude Opus 5.5)
- Launch at login toggles the login item on and off again. ([3c49e89]; by [@fzlzjerry])
- Quick Access repositions cards when displays are disconnected; cards and pins place their More menus beside them where they fit. ([bb75542], [460c047], [3750631]; by [@bobbyhuang-dev]; coauthored by Claude Opus 5.5)
- Scrolling captures reduce repeated fixed buttons, sticky-sidebar seams, and gaps around rounded window corners. ([e3e5215], [c7ea72a], [e895346], [2ebd715]; by [@fzlzjerry])
- Scrolling captures incorporate images that load after scrolling starts and keep continuously changing content together as a frame instead of a patchwork. ([6c56a00], [c319bdb], [309c84b]; by [@fzlzjerry])
- Scrolling and Auto-scroll continue through long blank stretches, and repeated table cells retain the correct row numbers. ([0d32c35], [b65fad1], [35c03e9]; by [@fzlzjerry])
- Recording warns when a microphone stops delivering audio instead of leaving a disconnected microphone silently recording. ([450f4a6]; by [@fzlzjerry])
- Closing History and editors releases more memory, clipboard TIFFs use compression, and GIF frame buffers return their memory when freed. ([cff3ddb], [0182817], [6d3b0af]; by [@fzlzjerry])

[Unreleased]: https://github.com/BenjaminD2023/OhMyShot/compare/v0.5.0-fork.7...main
[0.5.0-fork.7]: https://github.com/BenjaminD2023/OhMyShot/compare/v0.4.0-fork.6...v0.5.0-fork.7
[0.4.0-fork.6]: https://github.com/BenjaminD2023/OhMyShot/releases/tag/v0.4.0-fork.6
[0.3.1-fork.5]: https://github.com/BenjaminD2023/OhMyShot/releases/tag/v0.3.1-fork.5
[0.3.0-fork.4]: https://github.com/BenjaminD2023/OhMyShot/releases/tag/v0.3.0-fork.4
[0.2.2-fork.3]: https://github.com/BenjaminD2023/OhMyShot/releases/tag/v0.2.2-fork.3
[0.2.1-fork.2]: https://github.com/BenjaminD2023/OhMyShot/releases/tag/v0.2.1-fork.2
[125a334]: https://github.com/BenjaminD2023/OhMyShot/commit/125a33471bf12769504876167288d165320a895b
[01aae9c]: https://github.com/BenjaminD2023/OhMyShot/commit/01aae9cdf548ee43fae76ba41542cba444600423
[8ee6b09]: https://github.com/BenjaminD2023/OhMyShot/commit/8ee6b09733cf337bb0765f8747ff04318bb1f577
[0.2.0-fork.1]: https://github.com/BenjaminD2023/OhMyShot/releases/tag/v0.2.0-fork.1
[8c038d1]: https://github.com/BenjaminD2023/OhMyShot/commit/8c038d1f61a7cafb8057b0da04cf70501bbe1748
[1897ae9]: https://github.com/BenjaminD2023/OhMyShot/commit/1897ae9
[Unreleased]: https://github.com/MMFoundation/OhMyShot/compare/v0.1.0...HEAD

[Unreleased]: https://github.com/MMFoundation/OhMyShot/compare/v0.4.0...HEAD
[0.4.0]: https://github.com/MMFoundation/OhMyShot/releases/tag/v0.4.0
[0.1.0]: https://github.com/MMFoundation/OhMyShot/releases/tag/v0.1.0
[7502f44]: https://github.com/MMFoundation/OhMyShot/commit/7502f44fe7ed357d46b451e2b9d772e1727fa5d7
[0b20def]: https://github.com/MMFoundation/OhMyShot/commit/0b20defc0f9585a62237ab9f6901a838127f1217
[9514883]: https://github.com/MMFoundation/OhMyShot/commit/95148832a84d2d7ad60dce740149819dc5eac6fe
[4353a67]: https://github.com/MMFoundation/OhMyShot/commit/4353a67ea68d2a46ab00078dc793ff0ce79cf4bb
[bae605a]: https://github.com/MMFoundation/OhMyShot/commit/bae605a0af68f7c37070e0bff6dfee1ed8dc7de9
[5fb5917]: https://github.com/MMFoundation/OhMyShot/commit/5fb5917f81d15f3cf269d2ab1ef26899ac05ddae
[be0a7ed]: https://github.com/MMFoundation/OhMyShot/commit/be0a7ed26e5c4738bb8231f34f95d7a5e9107430
[2323913]: https://github.com/MMFoundation/OhMyShot/commit/232391325a1f3b514299cfc6c8799e8e329ebd9c
[5203022]: https://github.com/MMFoundation/OhMyShot/commit/5203022dd97c8ff760a76dc33455434e5b861c6e
[4601011]: https://github.com/MMFoundation/OhMyShot/commit/4601011d5b85125b335a3ed0adf27af096a4ea97
[4c48f7e]: https://github.com/MMFoundation/OhMyShot/commit/4c48f7e1851c1139fcc267161808ee636a623983
[7cfd445]: https://github.com/MMFoundation/OhMyShot/commit/7cfd445909e8298f04e098f4343f364ecab7c920
[81a46de]: https://github.com/MMFoundation/OhMyShot/commit/81a46defc0b498eba30e6ebd086116ff06ffadb7
[7304cae]: https://github.com/MMFoundation/OhMyShot/commit/7304cae0a7e7330c69022d49f463d610aedf63a2
[0946850]: https://github.com/MMFoundation/OhMyShot/commit/0946850a6bc20896c0d6646526d7a3a08735e0be
[bf3ce5e]: https://github.com/MMFoundation/OhMyShot/commit/bf3ce5ed6403c19a926a5d48e1fc6a68c576f362
[6bda14e]: https://github.com/MMFoundation/OhMyShot/commit/6bda14ecb7bf955eb70bb4a81c6bd9f443010b07
[c999cc0]: https://github.com/MMFoundation/OhMyShot/commit/c999cc03ce4ca38c5596a17b13265ddebd1cc54d
[47460d9]: https://github.com/MMFoundation/OhMyShot/commit/47460d9161fd9a2526b7964ce00a5727a34b688d
[4fba5e2]: https://github.com/MMFoundation/OhMyShot/commit/4fba5e228a53a7d7bf18be4495663cd7c89c4287
[82a1188]: https://github.com/MMFoundation/OhMyShot/commit/82a11888819ad0d40fb218aa36d131aa68adc58d
[72d434f]: https://github.com/MMFoundation/OhMyShot/commit/72d434f62e04cd4b33fadf846b962b1bac3e1ca0
[3301d5f]: https://github.com/MMFoundation/OhMyShot/commit/3301d5f1b386f9fa69ab6075c44bf2c8940a2da9
[6945ecb]: https://github.com/MMFoundation/OhMyShot/commit/6945ecbac64adce3019999530804d00407c290fb
[c74adf4]: https://github.com/MMFoundation/OhMyShot/commit/c74adf4e724c95c7dbf888afa45a542142b4d209
[f8ecfb2]: https://github.com/MMFoundation/OhMyShot/commit/f8ecfb256574cc5552fbb8e61ced67d6c02db0da
[fea8757]: https://github.com/MMFoundation/OhMyShot/commit/fea875732b2595616c5b7d16545bce2e2c496e36
[f973024]: https://github.com/MMFoundation/OhMyShot/commit/f973024fcb9bf539d9cf28dd803250222f5be2aa
[e69955f]: https://github.com/MMFoundation/OhMyShot/commit/e69955f2031770af0abb78d3464eff3e95966dd5
[b2c60ff]: https://github.com/MMFoundation/OhMyShot/commit/b2c60ff12b4fc33cbc2fa0aad013ddb73c279402
[c6b6b58]: https://github.com/MMFoundation/OhMyShot/commit/c6b6b58d9feb626a5c935e339a04c77f588503e7
[8df4f3f]: https://github.com/MMFoundation/OhMyShot/commit/8df4f3f8d2aad82dd5a05456ba5d8370f5ba0421
[0d924fd]: https://github.com/MMFoundation/OhMyShot/commit/0d924fd533ac5d9dc7d2d9e11307f597d883a9e2
[b9474f8]: https://github.com/MMFoundation/OhMyShot/commit/b9474f842e72f1728c9d2f442f77c8d626ee9901
[18059d3]: https://github.com/MMFoundation/OhMyShot/commit/18059d3891ba14edc1ec4a8522ea910edcee3fb9
[70711ac]: https://github.com/MMFoundation/OhMyShot/commit/70711acddc0091474e5f1571bff0df77fe8116c0
[0897744]: https://github.com/MMFoundation/OhMyShot/commit/0897744a2786821f516641d646e7989f78d5f0b2
[cfbe3ac]: https://github.com/MMFoundation/OhMyShot/commit/cfbe3ac01fe669db99e6192732f6e6d0a71d5471
[34f042b]: https://github.com/MMFoundation/OhMyShot/commit/34f042b51c3dac788b8fdfcd48772b5e2dc56ea8
[0f80678]: https://github.com/MMFoundation/OhMyShot/commit/0f806785933230e3a409195b9d654d2ded7a6aeb
[9b5aa53]: https://github.com/MMFoundation/OhMyShot/commit/9b5aa530a82bc7c0477183980f206de80d86bdb1
[1971598]: https://github.com/MMFoundation/OhMyShot/commit/19715982bdbc99afadb76beca65135f0449aab57
[3e37cd6]: https://github.com/MMFoundation/OhMyShot/commit/3e37cd6e1d7c58679695b09abef607f55b9f4fc8
[8ddb274]: https://github.com/MMFoundation/OhMyShot/commit/8ddb274d5db440bb2100d028b61e5460d0ab2917
[dd88b79]: https://github.com/MMFoundation/OhMyShot/commit/dd88b79ccf00c521232ef02415fcea3f1c92525b
[195f1df]: https://github.com/MMFoundation/OhMyShot/commit/195f1df86d253790bcf108089082b333cff2c035
[131e96f]: https://github.com/MMFoundation/OhMyShot/commit/131e96fa5a3f9f4c9076a6c4d260112e0a33381f
[fcdb351]: https://github.com/MMFoundation/OhMyShot/commit/fcdb351c46f9fea7dce8dd2d6ae7c62771bbb59e
[c174fbe]: https://github.com/MMFoundation/OhMyShot/commit/c174fbe4fc0e4b3410ab708953c84fae67e80e78
[d3f931c]: https://github.com/MMFoundation/OhMyShot/commit/d3f931ccb2083822e154b57ae34e2a22c96a4df9
[a941ced]: https://github.com/MMFoundation/OhMyShot/commit/a941cedfeea506b39642bf2b29d09c530deb192b
[4199e2c]: https://github.com/MMFoundation/OhMyShot/commit/4199e2c517bedf30925318b44cd5fee24512df84
[ce5cf5b]: https://github.com/MMFoundation/OhMyShot/commit/ce5cf5bdd0c9ba422de3fb37305b99cd52b196d9
[b17e518]: https://github.com/MMFoundation/OhMyShot/commit/b17e518fae244c2b4e3a78d84cccb1bb478ca230
[528bbea]: https://github.com/MMFoundation/OhMyShot/commit/528bbeaeefe3af7122e3065fe33812f6fea66b24
[a1602ec]: https://github.com/MMFoundation/OhMyShot/commit/a1602ec028369cad8f6cc9310ab0747f2d1b745d
[c11532a]: https://github.com/MMFoundation/OhMyShot/commit/c11532a4a679d86660bb43913b6b830133eb3234
[5b5abf6]: https://github.com/MMFoundation/OhMyShot/commit/5b5abf6c41df6b7fb30802ff6ad4b28f04f72722
[fb86ac4]: https://github.com/MMFoundation/OhMyShot/commit/fb86ac4001e980ed2f34a06ff7662a7a2ccea256
[1c86bc4]: https://github.com/MMFoundation/OhMyShot/commit/1c86bc4768690cfb88c5ca805cffb7e800b60128
[#6]: https://github.com/MMFoundation/OhMyShot/pull/6
[#3]: https://github.com/MMFoundation/OhMyShot/pull/3
[#5]: https://github.com/MMFoundation/OhMyShot/pull/5
[1a44474]: https://github.com/MMFoundation/OhMyShot/commit/1a444742c501ebab637a097fa38b13d3ef4905f6
[d65a655]: https://github.com/MMFoundation/OhMyShot/commit/d65a655463baf3b3494f76e7d9fcdc1f54db5b76
[#1]: https://github.com/MMFoundation/OhMyShot/pull/1
[af0aa70]: https://github.com/MMFoundation/OhMyShot/commit/af0aa70b6ac1466d1cc704d586854c48dfc8fbc8
[d43258a]: https://github.com/MMFoundation/OhMyShot/commit/d43258a2f8e382e07537e54f5a946b89fa2f19f9
[#4]: https://github.com/MMFoundation/OhMyShot/pull/4
[8cf6555]: https://github.com/MMFoundation/OhMyShot/commit/8cf6555894ed714a157a5bd0a26ca080f340ce58
[202dc77]: https://github.com/MMFoundation/OhMyShot/commit/202dc77659b133db41357fc3fec47001100970f2
[a2f2527]: https://github.com/MMFoundation/OhMyShot/commit/a2f25279207fdc5673f9abbef7f369fd849817b1
[a8b2131]: https://github.com/MMFoundation/OhMyShot/commit/a8b2131897ec0d0306825f11b01c2488fa2b8de8
[14fdf15]: https://github.com/MMFoundation/OhMyShot/commit/14fdf152fbc4a8cd3350422f13678026562e83a5
[5a1dcd2]: https://github.com/MMFoundation/OhMyShot/commit/5a1dcd217dafe7daa2f6b1ae3e3a4d6fa5c933fc
[#7]: https://github.com/MMFoundation/OhMyShot/pull/7
[#2]: https://github.com/MMFoundation/OhMyShot/pull/2
[33cd6bf]: https://github.com/MMFoundation/OhMyShot/commit/33cd6bf3b697c6cad2acebb474b847577cf1634c
[4558f10]: https://github.com/MMFoundation/OhMyShot/commit/4558f101adaede630f73711178dbca08e5f45208
[b9c8e30]: https://github.com/MMFoundation/OhMyShot/commit/b9c8e307af33415680b785a27a092d53af506a60
[9d53b01]: https://github.com/MMFoundation/OhMyShot/commit/9d53b0155c23bca79440eeac136df4d7bccefc09
[6ec2f1d]: https://github.com/MMFoundation/OhMyShot/commit/6ec2f1d81545ea65b6e599544dd1ae1fc8a29ccb
[3c49e89]: https://github.com/MMFoundation/OhMyShot/commit/3c49e89eac218d01d1b97df2392d4e86e79808dc
[bb75542]: https://github.com/MMFoundation/OhMyShot/commit/bb75542e8236a7ecee19a393fd4c891e3c1ea49c
[460c047]: https://github.com/MMFoundation/OhMyShot/commit/460c047f5e3c314186779bb6a54bac9314bcb260
[3750631]: https://github.com/MMFoundation/OhMyShot/commit/37506310b3704d145008e84a7abe6c7c9391d8b9
[e3e5215]: https://github.com/MMFoundation/OhMyShot/commit/e3e5215b31f9aafe6fd5ed0a1b0c6c3fa890e2cd
[c7ea72a]: https://github.com/MMFoundation/OhMyShot/commit/c7ea72a7cfe9a4a579672ca0f793867372f8fa0b
[e895346]: https://github.com/MMFoundation/OhMyShot/commit/e895346ace94a9891a54877883ab7911daf51bd0
[2ebd715]: https://github.com/MMFoundation/OhMyShot/commit/2ebd715ba48e2c558f7007219e0c18d05d13ec25
[6c56a00]: https://github.com/MMFoundation/OhMyShot/commit/6c56a0024f0ca74696aabf71ee3b6f7c384445db
[c319bdb]: https://github.com/MMFoundation/OhMyShot/commit/c319bdbc7803dd7da371d6e9c60588dc247943e6
[309c84b]: https://github.com/MMFoundation/OhMyShot/commit/309c84ba8543170b6b07e0a2416482813e03ab84
[0d32c35]: https://github.com/MMFoundation/OhMyShot/commit/0d32c35d4540741598eedff0c9e2afe023a1fcd4
[b65fad1]: https://github.com/MMFoundation/OhMyShot/commit/b65fad1cf114765b718daa53c904b5f1744231ee
[35c03e9]: https://github.com/MMFoundation/OhMyShot/commit/35c03e9f0a13696c466250f48b477c226fd568dd
[450f4a6]: https://github.com/MMFoundation/OhMyShot/commit/450f4a6c60a5247daf0028ead3b7c58128018980
[cff3ddb]: https://github.com/MMFoundation/OhMyShot/commit/cff3ddb3ca3bd762ed203a21b32a04443e27eaec
[0182817]: https://github.com/MMFoundation/OhMyShot/commit/01828172073f4816c9dba6054957f27d631abee8
[6d3b0af]: https://github.com/MMFoundation/OhMyShot/commit/6d3b0af34efe0b65102e02e829c53f5f31f5b203
[0983549]: https://github.com/MMFoundation/OhMyShot/commit/0983549dea37cb19593358ada4bfcb00755e838f

[#12]: https://github.com/MMFoundation/OhMyShot/pull/12
[#8]: https://github.com/MMFoundation/OhMyShot/pull/8
[#11]: https://github.com/MMFoundation/OhMyShot/pull/11
[42c6bfa]: https://github.com/MMFoundation/OhMyShot/commit/42c6bfada8d898892676d32b2b0daa0bdcc878b6
[b3ee8ce]: https://github.com/MMFoundation/OhMyShot/commit/b3ee8ce17153c308b1247a9eb28f487af92dca85
[745e2f4]: https://github.com/MMFoundation/OhMyShot/commit/745e2f4e76a8be01f02ca25c84a8e4dc6d08ffef
[d69ff9c]: https://github.com/MMFoundation/OhMyShot/commit/d69ff9c7a0c3b71e9eb6a7146d831af4fcb36f6c
[@BenjaminD2023]: https://github.com/BenjaminD2023
[@bobbyhuang-dev]: https://github.com/bobbyhuang-dev
[@fzlzjerry]: https://github.com/fzlzjerry

[07c3fdf]: https://github.com/MMFoundation/OhMyShot/commit/07c3fdf6be30c55bc3e55b70343141080efc7ddd

[77b18cb]: https://github.com/MMFoundation/OhMyShot/commit/77b18cbdac714a39f5338e7cbafde8a72ff22454
[4000b7c]: https://github.com/MMFoundation/OhMyShot/commit/4000b7cc3febbcddda7133414a339d38457342dc
[6523646]: https://github.com/MMFoundation/OhMyShot/commit/6523646dc6302412d56d33eafa1c8bc070f638b1
[b67e465]: https://github.com/MMFoundation/OhMyShot/commit/b67e465792577aff675d28115c1089db4be74eba
[e43c395]: https://github.com/MMFoundation/OhMyShot/commit/e43c3955b5bf52e841f9786d0caeafca3ca3c9cf
[656bbcb]: https://github.com/MMFoundation/OhMyShot/commit/656bbcba7b3bf9cfe0764069f8f37bbbfdd204be
[97f9d2c]: https://github.com/MMFoundation/OhMyShot/commit/97f9d2cdc702585b8aa3710c7d5207ba07ff9f69
[733fd08]: https://github.com/MMFoundation/OhMyShot/commit/733fd0888bc8ca99ce1e47779f825d0ceaf65a74
[78c83f6]: https://github.com/MMFoundation/OhMyShot/commit/78c83f6af6e5f4430afc4cd31a48a6fd8d3659e1
[892e562]: https://github.com/MMFoundation/OhMyShot/commit/892e56289c3bd28239e252f4b281990d0c53c297
[6481709]: https://github.com/MMFoundation/OhMyShot/commit/648170986ddcf368b463765beebbe7e2da24beeb
[1d31f21]: https://github.com/MMFoundation/OhMyShot/commit/1d31f2128dc52cca7858222220a64170840128f7
[55956a4]: https://github.com/MMFoundation/OhMyShot/commit/55956a475a12b5a240a724e0b883c37f6349dd05
[22e8288]: https://github.com/MMFoundation/OhMyShot/commit/22e82886573cf4f32ba53e585bc2ee721005cd6f
[e45b631]: https://github.com/MMFoundation/OhMyShot/commit/e45b631339ca0660b6a8ebdf72df23c1266282c3
[53de98a]: https://github.com/MMFoundation/OhMyShot/commit/53de98a3004745d40add007ab82b620de21365ba
[8ea9c06]: https://github.com/MMFoundation/OhMyShot/commit/8ea9c0654dce1dc928ceafeed629c892178219de

[43a1529]: https://github.com/MMFoundation/OhMyShot/commit/43a15294271a0090ffb0da5f84a4cedf97301019

[7fc5a39]: https://github.com/MMFoundation/OhMyShot/commit/7fc5a392938eb0df2f07ee4e2c238fd569a4070d

[1134e64]: https://github.com/MMFoundation/OhMyShot/commit/1134e6464c53f5dae261be1fa041c64098684c69
[49e3114]: https://github.com/MMFoundation/OhMyShot/commit/49e3114ea72c4c61169fbef674d614de7084dae3
[#16]: https://github.com/MMFoundation/OhMyShot/pull/16
[3c09290]: https://github.com/MMFoundation/OhMyShot/commit/3c0929043350efed6ae093bd3adad5b5e766b52b
[8f329e8]: https://github.com/MMFoundation/OhMyShot/commit/8f329e86357870199f9a2728c6a110ed987dafd2
[468526b]: https://github.com/MMFoundation/OhMyShot/commit/468526b0eb3b619704976f436ae632fa53b79294
[84ecfd2]: https://github.com/MMFoundation/OhMyShot/commit/84ecfd2a7157df02b5558b1928b7ddd6e5a516c6
[7294035]: https://github.com/MMFoundation/OhMyShot/commit/729403523ac656e3d3242e10e07254c4607a3869
[a99c1cd]: https://github.com/MMFoundation/OhMyShot/commit/a99c1cdd0ab5d1b8fde6e12b85ea5b0146fc90b9
[49aef5a]: https://github.com/MMFoundation/OhMyShot/commit/49aef5a6ae17b0bb7ed6f8b92a747a12bd7ed599
[be25671]: https://github.com/MMFoundation/OhMyShot/commit/be25671439829b15c7a509d38e7abf5b2a7c5ddc
[#17]: https://github.com/MMFoundation/OhMyShot/pull/17
[c021411]: https://github.com/MMFoundation/OhMyShot/commit/c021411ea6d5fdaecf4783b6af6ab1bea49e2eed
[#18]: https://github.com/MMFoundation/OhMyShot/pull/18
[fb22898]: https://github.com/MMFoundation/OhMyShot/commit/fb22898cf4eb25f2a53ee31455dc348efb335ad5
[3e00641]: https://github.com/MMFoundation/OhMyShot/commit/3e00641d32cec093843f2aec694a236e1f09b6c9
[497086d]: https://github.com/MMFoundation/OhMyShot/commit/497086d06d49faba91739c4dd3691cb76c0894e2
[1ba5e94]: https://github.com/MMFoundation/OhMyShot/commit/1ba5e947392fdb40bda150e231cba02d4809c483
[26a3deb]: https://github.com/MMFoundation/OhMyShot/commit/26a3deb80e544e2ef5bfb0e6e724568638ad23a7
[6981fa7]: https://github.com/MMFoundation/OhMyShot/commit/6981fa7362be29e22f6c779aad94c17cce5d659f
[#20]: https://github.com/MMFoundation/OhMyShot/pull/20
[75e384d]: https://github.com/MMFoundation/OhMyShot/commit/75e384d18c9b8090e9674a2c5f5d51bf04fa8ebf
[6647d69]: https://github.com/MMFoundation/OhMyShot/commit/6647d69da7f67c9f16a20a38834068a6faabb3dc
[542fbb2]: https://github.com/MMFoundation/OhMyShot/commit/542fbb2b1dad55fe4ecb1ac1c9353c0f9940f386
[896502f]: https://github.com/MMFoundation/OhMyShot/commit/896502fecc4335d59b6405283bffc500e67c0585
[ec080f7]: https://github.com/MMFoundation/OhMyShot/commit/ec080f7ab7fac2a0833a0b7abc6b782e0f9ad333
[4b4d6ed]: https://github.com/MMFoundation/OhMyShot/commit/4b4d6ed206864a781717f54683e41b9811186017
[ae00fad]: https://github.com/MMFoundation/OhMyShot/commit/ae00fadb2d85d3e718000777a3b27756c3d9a77c
[e341378]: https://github.com/MMFoundation/OhMyShot/commit/e341378add13414af968dd62d89b902c57338c89
[f5d8041]: https://github.com/MMFoundation/OhMyShot/commit/f5d8041653d6e7f274d016e6c365989df1869584
[#86]: https://github.com/MMFoundation/OhMyShot/pull/86
[#90]: https://github.com/MMFoundation/OhMyShot/issues/90
[#91]: https://github.com/MMFoundation/OhMyShot/issues/91
[#92]: https://github.com/MMFoundation/OhMyShot/issues/92
[#93]: https://github.com/MMFoundation/OhMyShot/issues/93
[#94]: https://github.com/MMFoundation/OhMyShot/issues/94
[784d49a]: https://github.com/MMFoundation/OhMyShot/commit/784d49a5e96a0fef158eddb2eeaba4ecb258f719
[eb6dd56]: https://github.com/MMFoundation/OhMyShot/commit/eb6dd5641ec72f060fc4eb2cc55cfadcb6622547
[ea62844]: https://github.com/MMFoundation/OhMyShot/commit/ea62844ecf6652a53f4fe9df4f295af8bbac6657
[2e478fa]: https://github.com/MMFoundation/OhMyShot/commit/2e478fadf1a0d34127a458aa7dd0e83cdd923930
[92d4d16]: https://github.com/MMFoundation/OhMyShot/commit/92d4d16dbd037169d195edbdb287699d4885075d
[d36acc8]: https://github.com/MMFoundation/OhMyShot/commit/d36acc8068499535f56bcb34db07a615b8ca891e
[e7bdb59]: https://github.com/MMFoundation/OhMyShot/commit/e7bdb59d4aabd9529e21c91a5f4bfd1cc3c6d41d
[#88]: https://github.com/MMFoundation/OhMyShot/pull/88
[#89]: https://github.com/MMFoundation/OhMyShot/pull/89
[#95]: https://github.com/MMFoundation/OhMyShot/pull/95
[#96]: https://github.com/MMFoundation/OhMyShot/pull/96
[3e80f3a]: https://github.com/MMFoundation/OhMyShot/commit/3e80f3ad3b8359ba899d127cedab9bd7dc1f766b
[@BenjaminD2023]: https://github.com/BenjaminD2023
[@bobbyhuang-dev]: https://github.com/bobbyhuang-dev
[@fzlzjerry]: https://github.com/fzlzjerry
[@zhangraytk]: https://github.com/zhangraytk
