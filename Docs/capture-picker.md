# Capture magnifier and window selection

Settings → Capture → Magnifier chooses what screenshots (All-In-One and the Self-Timer's choosing too) and Annotate Area show at the pointer before an area is chosen:

- **Magnified** (the default): the 120 pt loupe below and right of the pointer, 15 captured pixels across at 8 pt each, with a faint grid, the accent center cell, and the crosshair at the pointer. It follows the pointer through the drag, so an edge can be put on the exact pixel.
- **Actual Size**: a lens centered on the pointer, Small (75 pt, the default), Medium (90 pt), or Large (120 pt), showing the screen at its own scale with no grid. The picture in it is 75% opaque over a clear backing, so the area under the pointer shows undimmed; Reduce Transparency makes it opaque. Its center cell is the target, in place of the crosshair, stroked white or black against the pixel under it over an outline of the other; the color reading under it is what C copies. Near a display's edge the lens runs off the edge rather than move off its target, and the reading stays on screen.

With Actual Size, the first press puts the lens and its reading away on every display, and the crosshair marks the pointer through the drag. A click with no drag leaves no selection, so the lens comes back: the overlay hides the system pointer, and without it nothing would show where the pointer is.

Pick Color, Capture Text, recording, and scrolling keep the magnified loupe whatever the setting. Sampled and copied colors are the captured pixels, unchanged.

Unit coverage (`OverlayLoupeTests`) includes 1×/2× geometry, display edges, the first press across displays, a click with no drag, late frames, reused sessions and sizes, saturated colors, appearance changes, and the default magnified loupe.

## Windows on other displays and Spaces

**Window** or **W** opens the app preview chooser in Capture Area, Record Screen, and All-In-One. With Text or Scrolling active in All-In-One, both switch to choosing a window on screen. Capture Window opens the chooser directly. When a focus-sensitive window is visible, it can take an early snapshot of that window and the display needed for a fallback. In All-In-One, **Space** switches between Auto and Area Only while choosing an area. It returns to the previous area mode from on-screen window selection. **A** selects Area Only and clears the selected purpose. In Capture Area and Record Screen, **Space** switches between area and on-screen window selection.

The chooser starts with the app that was in front. It shows one actual window preview and a horizontally scrollable strip of app icons. Click another app to preview its window. Only when that app has multiple windows does a window switcher appear; it remembers the last chosen window of each app. Capture / Record acts on the displayed target. The search button (or Command-F) reveals app/window search when needed. Left/Right switches apps. Return captures or records. Escape closes search first, then goes back to selection (or cancels a direct Capture Window); Back provides the same way out with the pointer.

A window recording shows computer audio, microphone, Options, Record, and Cancel. Format (Video / GIF / Studio), clicks, and supported keystrokes live in Options. Popup menus use area recording. Unsupported camera controls are absent. Microphone selection and permission behavior stay the same as area recording.

The chooser includes eligible windows from regular apps across displays and Spaces, including off-screen windows. It also includes eligible visible windows from helper processes, such as Finder Quick Look previews, menu-bar popovers, and accessory panels. The chooser filters utility surfaces using window traits and window levels. Visible windows retain their stacking order. Full-screen game surfaces at elevated levels are eligible too.

Applications are grouped before they reach the interface, so an app with twenty windows is still one app choice. Only the selected window gets a bounded preview; there is no thumbnail capture of every window, no continuous preview stream, and no idle polling. A changed selection clears the old image immediately; a late result cannot replace the new target. Capture / Record stays unavailable until that target's preview succeeds. An unavailable target has an inline retry; Command-R refreshes the catalog.

For screenshots, the chooser uses the preview snapshot for the export even if the window changes or closes before confirmation. With cursor capture enabled, the chooser includes the pointer when it is over the target if the native snapshot captures it; frozen-display fallbacks may omit it. All-In-One refreshes a live window when you select it. Screenshot confirmation uses those selected pixels. Copy Text uses selected window pixels when you select windows before choosing Copy Text; choosing Copy Text first reads the selected screen region. With Freeze Screen on, All-In-One starts the display freeze and prefetches up to three unobscured window candidates on the starting display, within an estimated 12 million pixel budget and with one window capture in flight. Selection reuses a startup frame when available and obtains other windows on demand. ScreenCaptureKit can return the display and independent windows from different moments. A window selected in All-In-One exports its whole native snapshot, including parts that extend beyond the display where it was selected. Combined screenshots retain the windows’ stacking order. The first window you selected determines the file name and History app.

When native selection capture fails, OhMyShot can use a crop from the frozen desktop if the catalog provides a reliable window rectangle fully contained on one display, the window remains unobscured, and its bounds match before and after freezing. A frozen crop records composited screen pixels. Cross-display and off-screen window content comes from the native capture. Menu-bar popovers and other focus-sensitive windows get a bounded capture attempt before the picker takes keyboard focus. The picker keeps the resulting snapshot for its preview and export. Padded menus use native alpha to identify their content bounds.

During Auto hover, the overlay keeps the selected window recognizable and softens only the part covered by an unselected foreground window. The confirmed stage shows the captured window picture and draws the outline at the window bounds, with portions on each intersecting display. The confirmed size readout describes the exported pixels. The edge-adjustment magnifier marks the target pixel with a crosshair.

The chooser and overlay take key focus through nonactivating panels. Neither brings the target app forward, moves it, nor exits its full-screen Space. Window recording resolves the target when recording starts. The target's own display supplies display metadata, and its owning app supplies the recording's name. Scrolling and in-place annotation continue to work on visible screen regions. Apps that stop rendering in the background still require testing with that app.

On-screen window selection uses a session snapshot of each window's alpha, sampled as needed. A clear pixel lets the pointer reach the next window in stacking order. Partially opaque pixels count as hits. The hit snapshot excludes the shadow and cursor and may be sampled at a different moment from the frozen display. While the snapshot is pending or unavailable, elevated windows that cover a display wait for pixel evidence. Padded menus need verified content bounds. Other windows use their bounds. The window chooser and keyboard cycling can still reach eligible windows. Dragging an area continues to capture the composited screen.

`WindowPickerTests` and `OverlayKeyTests` cover grouping and defaults, remembered window choices, hidden-window search, one-preview-at-a-time behavior, late async results, unavailable targets, nonactivating panel configuration, compact controls, keyboard entry, and light/dark layout. `OMS_WINDOW_PICKER_SNAPSHOTS` exports fixture-only review images when running these tests.

Manual checks on macOS:

1. Invoke Capture Window while a game is full screen; verify it previews that app and Escape returns input without leaving full screen.
2. From another display or Space, click Window, choose the game's icon, verify its preview, and capture it. Check that the resulting image belongs to the game.
3. Record that window with audio, return to the game's Space, and stop with the recording shortcut. Check the movie and app name.
4. Switch apps quickly, change windows within one app, search and clear search, and go Back. Verify the displayed preview always matches the capture target.
5. Close a chosen window or disconnect its display. Verify an unavailable preview cannot start recording, and a display-topology change cancels selection safely.

To run the opt-in Codex overlay regression, show the floating mascot over another app window and run `OMS_TEST_CODEX_OVERLAY=1 swift test --package-path Packages/OhMyShotKit --filter liveCodexOverlayOnDesktop` from a process with Screen Recording permission.
