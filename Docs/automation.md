# Automation

OhMyShot can be driven three ways: the `ohmyshot://` URL scheme, Shortcuts (which also puts the actions in
Spotlight), and the Raycast extension in `Integrations/Raycast`. All three run what the menu and the keyboard
shortcuts run.

Debug builds answer `ohmyshot-dev://` instead, and show up in Shortcuts as "OhMyShot Dev".

## URL scheme

OhMyShot accepts [CleanShot X's command names and parameters](https://cleanshot.com/docs-api) under
`ohmyshot://`, and adds commands such as `run-preset`, `translate-area`, and `capture-formula`.
Unknown parameters are ignored.

The first time an app or a script sends a command, OhMyShot asks whether it may. Apps are approved one by one, by
bundle identifier. Identified command-line tools (including scripts that use `open` or `osascript`) share one
approval or refusal. OhMyShot identifies the sender when the event arrives, including on launch. If macOS
doesn’t supply a verifiable sender, for example because it has already exited, the command is refused; it doesn’t
inherit the command-line approval. Settings › Automation lists approvals and refusals and can turn URL commands off. A refusal lasts
until you remove it there or quit the app.

Approving a caller lets it take screenshots, open files, and upload captures to the storage you configured.
The URL can’t supply an upload destination. Commands that capture the screen open the permissions window when
Screen Recording is off. The [Share extension handoff](#the-share-extensions-url) is the only exception to
caller approval.

Developer diagnostics such as `ohmyshot-dev://debug/ping` exist only in Debug builds and use the same switch
and caller approval. Before running an unattended diagnostic script, start OhMyShot Dev and approve its
actual sender once. If a short-lived `open` exits too soon to identify, use `open -W -g 'ohmyshot-dev://debug/ping'`
in a separate terminal; `-W` keeps the sender alive and waits for the app to quit.

### Areas

`x`, `y`, `width`, and `height` come together or not at all. They are points on one display, measured from its
bottom-left corner. `display` numbers the displays from 1, the main display, in the order macOS lists them.
Without `display`, the area is on the display under the pointer. An area reaching past its display is cut to fit.
An area off its display, or a display that isn't attached, makes OhMyShot beep and do nothing.

### After a capture: `action`

`action` is one of `copy`, `save`, `annotate`, `upload`, or `pin`. It is done on top of what Settings says
should happen after a capture:

| `action`   | What happens                                                                                   |
|------------|------------------------------------------------------------------------------------------------|
| `copy`     | The capture is copied, even if Copy after capture is off.                                      |
| `save`     | A copy is saved to the export folder, even if Save after capture is off. It is written in the format Settings › Screenshots chooses, and never asks for a name. |
| `annotate` | The capture opens in the editor. No Quick Access card, nothing copied.                         |
| `upload`   | The capture goes to the default upload destination. With none set up, nothing is captured.    |
| `pin`      | The capture stays on screen as a pin where it was taken. No card, nothing copied.              |

### Commands

| Command | Parameters | What it does |
|---|---|---|
| `all-in-one` | area | Opens All-In-One. With an area, the area comes framed with All-In-One's bar, to adjust and then capture, copy, save, annotate, pin, upload, read, scroll, or record. |
| `run-preset` (or `custom-shortcut`) | exactly one of `id`, `name` | Runs a saved custom capture shortcut with its own capture and delivery settings. Pass its stable UUID or its exact display name. A missing or ambiguous name runs nothing; use the UUID if two presets share a name. |
| `capture-area` | area, `action` | Opens Capture Area. With an area, captures it at once without the overlay. That area is the next Capture Previous Area. |
| `capture-previous-area` | `action` | Captures the area chosen last again, as the screen shows it now. Beeps if no area was chosen since launch. |
| `capture-fullscreen` | `action` | Captures the display under the pointer. |
| `capture-window` | `action` | Opens Capture Window. |
| `self-timer` | `action` | Opens Capture Area. What you choose is captured once the Self-Timer delay is over. |
| `scrolling-capture` | area, `start`, `autoscroll` | Opens Scrolling Capture. With an area, the scrolling bar comes up around it. `start=true` starts the capture without the bar, at once when there is an area. `autoscroll=true` lets the app scroll (needs Accessibility). While a scrolling capture runs, finishes it. |
| `pin` | `filepath` | Pins the picture at `filepath`. Without one, asks for a file. |
| `record-screen` | area | Opens Record Screen. With an area, the recording bar comes up around it. While recording, stops. |
| `capture-text` | `filepath`, area, `linebreaks` | Opens Capture Text. With an area, reads that area at once. With `filepath`, reads the picture's text without showing it. The text is copied, each formula in it as LaTeX (`$…$`, or `$$…$$` on a line of its own) while the Math Formulas pack is installed, and each table and chart a row a line, cells apart by tabs, while the Tables and Charts pack is. `linebreaks=false` joins wrapped lines; `true` keeps detected line breaks. Omitted, it follows Settings › Text › Image line breaks. |
| `capture-formula` | `filepath`, area | Reads one formula from the area you select, the supplied area, or the picture at `filepath`. Needs the Math Formulas pack. Copies LaTeX using Settings › Text › Formula format. |
| `annotate-area` | area | Opens Annotate Area to mark up the selection in place. With coordinates, captures the area directly and opens it in the editor. |
| `translate-area` | area | Opens Translate Area, or translates the supplied area directly. Shows the translation over the original, rather than returning text. |
| `pick-color` | | Opens the screen color picker. |
| `measure` | | Opens the on-screen ruler. |
| `draw-on-screen` | | Starts drawing over the screen, or stops if already drawing. |
| `open-annotate` | `filepath` | Opens the picture or `.ohmyshot` project at `filepath` in the editor, or the MP4 or MOV in the recording window. Without one, asks for a file. Pictures and movies are added to Capture History first. |
| `open-from-clipboard` | | Opens the clipboard's picture in the editor. |
| `pin-from-clipboard` | | OhMyShot's own. Pins what the clipboard holds: a picture, then a color (or text that is exactly a color's value), then any other text. Beeps when there is nothing to pin. |
| `toggle-pins` | | OhMyShot's own. Hides every pin, or shows them again where they were. Does nothing while no pin is open. |
| `screen-guides` (or `guides`) | | OhMyShot's own. Shows or hides live alignment guides and layout grids over the screen. |
| `save-replay` | | Saves the last 15 seconds from the active Replay buffers (macOS 27 or later). Does not turn Replay on. |
| `toggle-desktop-icons`, `hide-desktop-icons`, `show-desktop-icons` | | Covers the desktop icons with a picture of the wallpaper, or removes the cover. See [Desktop icons](#desktop-icons). |
| `add-quick-access-overlay` | `filepath` (required) | Adds a copy of a picture, an MP4 or MOV, or a GIF to Capture History and shows its Quick Access card, whatever Settings says about cards. The file itself is left where it is. |
| `open-history` | | Opens Capture History. |
| `restore-recently-closed` | | Brings back the capture whose card closed last. |
| `open-settings` | `tab` | Opens Settings. Our tab names work, and so do CleanShot's: `wallpaper` and `screenshots` open Screenshots; `quickaccess` opens Quick Access; `annotate` opens Tools; `cloud` opens Sharing; `advanced` opens Automation. |

`filepath` must be an absolute path. A leading `~` is expanded. Percent-encode the path. A `+` is read as a plus
sign, not as a space.

```sh
open "ohmyshot://capture-area?x=0&y=0&width=800&height=600&display=1&action=save"
open "ohmyshot://capture-text?filepath=$HOME/Desktop/receipt.png&linebreaks=false"
open "ohmyshot://capture-formula?filepath=$HOME/Desktop/equation.png"
open "ohmyshot://run-preset?name=Window%20for%20Docs"
```

### Desktop icons

Hiding the desktop icons lays a picture of the wallpaper over them on every display. The picture sits just above
the icons, so every window stays above it, and Finder is never restarted. It is taken from the windows that draw
the wallpaper, so dynamic and photo wallpapers look as they do on screen. Without Screen Recording permission,
the picture is drawn from the wallpaper's file instead.

The picture is taken again when you switch Spaces, when the Mac wakes, and when Dark Mode turns on or off. In
between, a wallpaper that changes on its own stays as it was. While the icons are hidden, clicks on the desktop
do nothing: hidden icons can't be selected or opened by accident, but the desktop's menu isn't there either.
Screenshots show the desktop as it looks, without the icons. The choice is remembered when OhMyShot restarts.

The menu bar menu has Hide Desktop Icons too.

### The Share extension's URL

The `share` command is not part of CleanShot's API, and nothing else should send it: it is how OhMyShot's Share
extension (OhMyShot in other apps' Share menus) tells the app that pictures are waiting. It is answered without
approval, and works with the URL scheme turned off, because choosing OhMyShot in a Share menu is the approval.
It carries no path, only the name of a folder in the app's own Share Inbox (`~/Library/Application Support/<bundle
identifier>/Share Inbox`) and what to do with it (`action=annotate`, `pin`, or `recognize-text`). The app opens only the pictures it
finds directly in that folder, and removes the folder afterwards. If only some pictures could be staged, the
extension identifies the failed items and lets you send the available pictures or cancel before it opens the app.

## Shortcuts and Spotlight

These actions appear in the Shortcuts app under OhMyShot:

| Action | Input | Output |
|---|---|---|
| Run Custom Capture Shortcut | A saved preset from Settings › Shortcuts | Runs its capture and delivery settings; no returned file. Shortcuts refers to the preset by UUID, so renaming it doesn’t break the action. |
| All-In-One | None | Opens the interactive All-In-One overlay; no returned file. |
| Capture Area, Capture Window, Capture Fullscreen, Capture Previous Area, Self-Timer | After Capture (optional): Copy, Save, Annotate, Upload, Pin | The screenshot, as a file in the format Settings › Screenshots chooses (PNG, JPEG, or HEIC, at 1×, in sRGB, with a border, as set; a save a shortcut asks for never asks for a name), or nothing when the capture was cancelled. It is handed on whatever Keep Captures and Quick Access say; with Keep Captures at Never and Quick Access off, the capture is deleted once the shortcut has read it, unless the editor it opened in or its upload still holds it, and a pinned capture is left as Capture Area and Pin leaves it |
| Capture Text | Keep Line Breaks | The text copied, or nothing; formulas as LaTeX while the Math Formulas pack is installed, tables and charts a row a line while the Tables and Charts pack is |
| Recognize Text in Image | An image, Keep Line Breaks | The image's text, formulas as LaTeX while the Math Formulas pack is installed, tables and charts a row a line while the Tables and Charts pack is. Nothing is copied or shown. |
| Capture Formula | None | Returns raw LaTeX or nothing. The screen capture also copies LaTeX using the configured delimiters. |
| Recognize Formula in Image | An image | Returns raw LaTeX or nothing. Does not change the clipboard. |
| Pin Image | An image | |
| Annotate Image | An image | |
| Upload Image | An image | The uploaded image’s URL from your default storage destination. |
| Annotate Area | | Starts in-place annotation. No returned file. |
| Translate Area | | Shows the translation on screen. No returned text. |
| Pick Color | | Opens the picker; copies the chosen color to the clipboard. |
| Measure Screen | | Opens Measure. |
| Draw on Screen | | Starts or stops drawing. |
| Save Replay | | Saves the buffered clip for each active display (macOS 27 or later). No returned file. |
| Record Screen | | |
| Scrolling Capture | Auto-scroll | |
| Open Capture History | | |
| Guides & Layout | | |
| Hide or Show Desktop Icons | Hide, Show, or Toggle | |

Run Custom Capture Shortcut, All-In-One, Capture Area, Capture Window, Capture Fullscreen, Capture Text,
Record Screen, Scrolling Capture, Open Capture History, and Desktop Icons are also App Shortcuts. They work
in Spotlight and with Siri without making a shortcut first.

Shortcuts need no approval in Settings › Automation, because you built the shortcut yourself. The URL scheme
being off doesn't affect them. The capture actions wait until the capture is kept, so the next action gets the
picture. That is what CleanShot's URL API can't do. Actions that capture the screen fail with a message when
Screen Recording is off. The two formula actions are listed whether or not the Math Formulas pack is installed (an
action's list can't change); without it they fail with a message that says where to download it.

**Formula output:** both Formula intents pass the reader’s LaTeX to the next action without adding delimiters.
Only Capture Formula writes to the clipboard. It and the `capture-formula` URL (screen or file) use Settings ›
Text › Formula format: plain LaTeX by default, or `$…$`, `$$…$$`, or `\(…\)`. For example, with inline dollars,
Capture Formula returns `x^2` to the shortcut and puts `$x^2$` on the clipboard. Raycast uses the URL, so it
copies the formatted value and does not return raw text.

## Raycast

`Integrations/Raycast` sends URL commands and uses the same caller approval as a script. Depending on how
Raycast opens the URL, the prompt names Raycast or command-line tools.

| Commands | Input or behavior |
|---|---|
| Capture Area, Capture Previous Area, Capture Fullscreen, Capture Window, Self-Timer | Optional After Capture choice. |
| Run Custom Capture Shortcut | Enter a preset’s UUID or display name. A UUID is sent as `id`; other text as `name`. |
| All-In-One, Record Screen, Annotate Area, Translate Area | Open their interactive tools. Record Screen also stops an active recording. |
| Scrolling Capture | Choose manual or automatic scrolling. |
| Capture Text, Capture Formula | Select text or a formula on screen. Capture Text offers a line-break choice; Capture Formula uses the Math Formulas pack and the clipboard format above. |
| Recognize Text in Image, Pin Image, Annotate Image | Use the Finder selection. Recognize Text in Image requires one; the other two open a file picker if there is none. |
| Annotate Clipboard Image | Opens the clipboard image in the editor. |
| Pick Color, Measure, Draw on Screen, Guides & Layout | Open or toggle the corresponding screen tools. |
| Save Replay | Saves from the active Replay buffers on macOS 27 or later. |
| Toggle Desktop Icons, Open Capture History, Restore Recently Closed, Open OhMyShot Settings | Toggle desktop icons, show history, restore the last closed card, or open Settings. |

To try it, run `npm install && npm run dev` in `Integrations/Raycast`. Raycast then lists the commands. Its App
preference chooses between OhMyShot and OhMyShot Dev. Before publishing to the Raycast Store, set `author` in
`package.json` to your Raycast username. `ray lint` rejects any name Raycast doesn't know. The extension's own
files are MIT-licensed, as the Store requires.
