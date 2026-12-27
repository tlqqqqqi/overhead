# Overhead - design system

The design source of truth for every screen; new screens are checked against it. The final look
is judged on the real SwiftUI build (real Liquid Glass and SF Symbols). Numbers marked *tune* are
starting points settled on real hardware.

## Tone

**Quiet hardware.** The notch is a physical object that grows: black like the camera housing,
calm when idle, alive only when something is live. Content is read at a glance; colour appears
only when it means something (state, accent, artwork). Apple-native, not a widget board.

Principles:

| Area | Choice | Why |
|---|---|---|
| Body material | Solid black body, Liquid Glass only on the section pill and floating controls | The notch and the panel read as one object; glass on black shows nothing; avoids glass everywhere |
| Accent | System accent colour for selection; a hue per feature for content (Feature hues) | Native selection; colourful content |
| Motion | A slight bounce on open and resize only; presets switchable in Settings (module 9) | NotchNook's full bounce was too much, none at all was too flat |
| Density | Glance first, detail on demand | Complete system stats without turning the notch into a spreadsheet |

## References: what to borrow, what to avoid

- **NotchNook Pro**. Borrow: the black body growing out of the
  notch with concave top ears; a slight overshoot on open and resize only; content
  reveal by opacity + blur + scale; open 0.12 s hover timing (close shortened to 0.3 s). Avoid: its custom
  private-API glass, its tile-grid widget look, anything of its name or branding.
- **iStat Menus dropdowns**. Borrow: completeness (per-core,
  pressure, top processes, per-app network), value and unit alignment, small sparklines,
  right-aligned tabular numbers. Avoid: 10 pt dense type at the first level; many colours per
  graph.
- **The navigation sketch.** Borrow: the glass pill with a sliding lens,
  SF Pro Rounded tabular numerals, the label hierarchy. Change: no gradient-filled tiles (the
  weather and artwork-glow tiles), fewer and flatter groups instead of a card per widget.

## Appearance

The panel always uses the dark appearance (`NSAppearance(named: .darkAqua)` on the panel), in
light and dark system mode alike, because the body is black. The desktop shows only through the
glass pill.

## Colour roles

SwiftUI semantic styles first; raw values only where the hardware demands them.

| Role | Value | Use |
|---|---|---|
| `body` | `Color.black`, exactly #000 | Notch, shoulders, island, open body. Must match the camera housing |
| `label` | `.primary` | Titles, values |
| `label2` | `.secondary` | Captions, artist, units |
| `label3` | `.tertiary` | Timestamps, disabled, detail-layer minor text |
| `surface` | `.fill.quinary` | A group of content inside the body |
| `surfaceHover` | `.fill.quaternary` | Hovered row or icon button |
| `separator` | `Color(nsColor: .separatorColor)` | Hairlines in detail lists only |
| `accent` | `Color.accentColor` (system) | Selected pill icon, toggles, progress, sparklines with no status |
| `ok` | `.green` | Healthy, connected |
| `warning` | `.orange` | Needs attention soon (high CPU, meeting soon) |
| `critical` | `.red` | Something broke (VPN dropped). Not for an agent waiting: that is `accent` blue, calm |
| `contentTint` | Derived from artwork | Music only: visualizer and progress fill; clamped to at least 4.5:1 on black, else `label` |

### Feature hues

Every module and metric has its own hue (`Overhead/Modules/Core/Palette.swift`): the first
builds were all system-accent blue and read as one flat thing; the app is meant to be
colourful, as iStat Menus and NotchNook are. The hue colours the feature's value, graph,
ring, dial and its one prominent button (hue text on a 22% hue fill); labels and secondary text
stay gray; the body stays black.

| Feature | Hue |
|---|---|
| Timer, stopwatch | orange |
| Music | the artwork's tint, pink without artwork |
| Calendar | red |
| Shelf / download | cyan / blue |
| VPN | teal |
| Agents: Claude / Codex / approval | orange / blue / calm blue |
| Agents: omp / OpenCode / Devin / Antigravity / Copilot | pink / yellow / green / cyan / purple |
| CPU / memory / GPU | green / yellow / purple |
| Network / disk / battery / temperature | cyan / indigo / mint / pink |

A load value turns `warning` from 75% and `critical` from 90%, whatever its hue. `accent` (the
system accent) is now only for selection in the pill and system controls.

No gradients on surfaces, text or buttons.

## Type

SF Pro for text, SF Pro Rounded (`.fontDesign(.rounded)`) for numbers only, always
`.monospacedDigit()` for anything that changes. Line height is the system default.

| Role | Size / weight | Design | Use |
|---|---|---|---|
| `display` | 28 semibold | Rounded, tabular | The one glance value of a group (CPU %, temperature, timer) |
| `title` | 15 semibold | SF Pro | Track title, agent name |
| `body` | 13 regular | SF Pro | Rows, descriptions, agent command |
| `peek` | 13 medium, `label2` | SF Pro | Peek text: pale gray, so a peek informs without pulling the eye |
| `secondary` | 12 regular, `label2` | SF Pro | Artist, worktree, subtitle |
| `shoulder` | 12 semibold | Rounded, tabular | Values in the shoulders and island (fits the 32 pt notch height) |
| `caption` | 11 semibold, `label2` | SF Pro | Group headers, metric captions, pill selected name |
| `micro` | 10 medium, `label3` | Rounded, tabular | Units, times, detail layer only; never at the glance level |
| `code` | 12 regular | SF Mono | Agent commands and paths, on a `surface` block, radius 8 |

Truncate with a tail ellipsis on one line; no marquees. Long agent commands get two lines, then
an ellipsis, with the full text on hover.

## Icons

SF Symbols only, `.symbolRenderingMode(.hierarchical)`, weight matched to the neighbouring text.
13 pt in shoulders, 15 pt in the pill, 17 pt for primary transport controls. State changes use a
symbol content transition (check the API in Apple's documentation at build time).

## Spacing

4 pt base: **2, 4, 8, 12, 16, 20, 24**.

- Open body: 16 pt side and bottom padding; content starts 8 pt below the notch height.
- Between groups: 12. Inside a group: 12 padding, 8 between rows of glance items.
- Pill: 8 pt below the body.
- Island: 6 pt right of the notch.

## Size

| Element | Size | |
|---|---|---|
| Idle notch | Exactly the hardware notch (179 x 32 pt on a 13-inch MacBook Air) | From `NotchGeometry` |
| Shoulder | Up to 64 pt wide each side, notch height | *tune* (NotchNook uses 54 / 60 / 78) |
| Island | 36 x 24 pt capsule, one symbol, centred in the menu bar height | A notch-tall island with a value was too massive |
| Peek | Up to 360 pt wide, notch height + 44 pt | *tune* |
| Open body | 600 x 200 pt default, 1040 x 380 pt max (`ShellLook.openMaxSize`) | *tune*; the max body, pill and overshoot must fit the panel frame |
| Pill | 36 pt high | |

## Radius

Concentric, not one radius everywhere: inner radius = outer radius - padding. All rounded
rectangles use `.continuous` corners.

| Element | Radius |
|---|---|
| Closed notch bottom corners | 11 (NotchNook's constant; matches the hardware) |
| Top ears (concave) | about 14 *tune* |
| Open body bottom corners | 32 *tune* |
| Group (`surface`) | 16 (32 - 16 padding) |
| Artwork, thumbnails | 10 (large artwork 14) |
| Rows, icon-button hover | 8 |
| Pill, lens, island, small buttons | Capsule |

## Elevation

- Closed and peek: no shadow; the notch is part of the hardware.
- Open: one shadow under the body, black at 50%, radius 30, y 12, to lift it off the desktop.
- Glass pill: the system glass only, no added shadow.
- Nothing inside the body has a shadow or a border.

## Motion

Springs only (`Animation.spring(response:dampingFraction:)`). Presets are data (`MotionPreset`), so Settings can
switch them; hover timing (open 0.12 s, close 0.3 s, shorter than NotchNook's 0.6 s) is not part of a preset.

| Preset | Shape open | Shape change (peek, shoulders) | Shape close | Content |
|---|---|---|---|---|
| **Lively** (default) | 0.45 / 0.75 | 0.45 / 0.8 | 0.35 / 1.0 | 0.25 / 1.0 |
| Calm | 0.5 / 0.85 | 0.5 / 0.9 | 0.45 / 1.0 | 0.3 / 1.0 |
| Snappy | 0.32 / 0.78 | 0.32 / 0.82 | 0.28 / 1.0 | 0.2 / 1.0 |

(response s / damping fraction)

Like NotchNook, only opening and resizing bounce, and only slightly: at most 3% of the travel
(about 5 pt on a full open). Closing and content are critically damped and never bounce.
NotchNook's own 0.62 open overshoots about 8%, which was tried and found too much.

- **Open:** the shape grows; the content reveals 0.06 s later: opacity 0 -> 1, blur 8 -> 0,
  scale 0.96 -> 1, with the content spring.
- **Close:** content fades out first (0.15 s ease-out), then the shape closes. Content is clipped
  to the shape at all times, so nothing spills outside it mid-transition.
- **Section switch:** the new section slides 24 pt in from the side of its pill position, with
  opacity, on the content spring; the old one slides out the other way.
- A NotchNook-style blur cross-fade with a rolling tab name was tried and rejected:
  the slide stays.
- **Pill lens:** one lens (white 14% capsule) slides between tabs with `matchedGeometryEffect`,
  spring 0.35 / 1.0. Not per-tab glass morphing: tabs then grew from zero on every switch.
- **Shoulders and island:** a feature moving from the island into a freed shoulder morphs
  (`matchedGeometryEffect`) on the shape-change spring.
- **Reduce Motion** (`accessibilityReduceMotion`): every spring becomes a 0.2 s ease-in-out
  cross-fade; no scale, no blur, no slide; the shape changes size behind the fade.

## Components

### Notch shape
Black, concave top ears, bottom radius 11 closed and 32 open. States: **idle** (exactly the
hardware, invisible), **live** (shoulders and maybe the island), **peek** (wider and taller with
a message), **open** (body + pill), plus mid-transition, which must stay click-through outside
the drawn shape.

### Shoulder item
A 13 pt symbol or a 20 pt artwork (radius 5) plus one `shoulder` value. Music owning both
shoulders: artwork left, live sound bars right, no time (NotchNook's layout); sharing,
music shows the artwork only. One live feature owns
both sides (e.g. artwork left, visualizer right); two features take one side each.
- **Alert dot:** 6 pt circle, `warning` or `critical`, at the outer top of the shoulder.
- **Hover action:** the shoulder content cross-fades (0.3 s) to one bare symbol, no backing circle, in place; music shows the pause symbol whether playing or paused, never a play triangle (music:
  play/pause); one click fires once; no keyboard focus taken.
- **Empty:** the shoulder does not exist; the shape is the idle notch.

### Island
A small black capsule right of the notch, one symbol only (the item's lead).

### Peek
The shape widens and drops: a 15 pt symbol in the item's colour (orange triangle for an alert,
blue for an agent) before the pale `peek` text.
Default duration 3 s; urgent peeks (tier 1-2) stay until the pointer has entered and left.
Queued peeks follow each other with no gap; open wins over peek.

### Section pill
A clear Liquid Glass capsule (`.glassEffect(.clear, in: .capsule)`, chosen over the
frosted `.regular`) under the open body. One 15 pt
symbol per section; the selected one also shows its name in `caption` and an `accent` icon, on a
neutral glass lens. Hover: the icon goes from `label2` to `label`.
- **Every open starts on the first section**, with any detail layer closed: the selection and
  the detail reset while the panel is hidden, with no animation.
- **Reduce Transparency:** the pill becomes `surfaceHover` on black.
- **One section only:** no pill.

### Group
`surface` fill, radius 16, 12 padding, no border, no gradient. Optional `caption` header. Use a
group only when content needs separating; a section with one subject needs none.

### Metric (glance)
`caption` above, `display` value, unit in 13 `label2`, an optional 24 pt sparkline (1.5 pt line,
`accent` or the status colour, 15% area fill). The detail layer (rows, per-core bars, process
lists) opens one hover or click deeper.

### List row (detail layer)
28 pt high, `body` text, value right-aligned and tabular, hover `surfaceHover` radius 8,
hairline `separator` only between long lists.

### Buttons
- **Icon button:** 28 pt circular hit area (at least 24 pt), hover `surfaceHover`, press scale
  0.94 on the content spring.
- **Primary** (Allow, Connect): accent-filled capsule, 13 semibold, at most one per view.
- **Secondary** (Deny, Cancel): `surfaceHover` capsule. Destructive text in `critical` only when
  it destroys data.
- **Update** (beside the gear, every tab): a 22 pt accent capsule, 12 semibold, only while a newer
  release waits; a `surfaceHover` capsule with the percentage while it downloads. An arrow alone
  where the word has no room beside the camera.
- **Keep awake** (beside the gear, Home only): a 13 pt bolt, outlined while off, filled in
  `Palette.keepAwake` while on, orange when the Mac is not held as asked. Its menu is the gear menu's
  panel; Manual opens a second panel to its left. Beside the narrowest Home the Update button moves to
  the camera's left.
- **Floating controls outside the body:** `.buttonStyle(.glass)`.

### Progress
- **Bar:** 4 pt capsule, track `surfaceHover`, fill `label` (music: `contentTint`) or `accent`.
- **Ring:** 3 pt stroke, round caps; in a shoulder it is 18 pt.
- **Indeterminate:** a segment sweeps along the bar; a ring becomes a rotating arc (`ProgressRing` with nil).

### Toggles and controls
System `Toggle` with the switch style; system pickers. No custom replacements, with one exception: a segmented choice inside a module (Calendar's Event/Task, Day/No date, date shortcuts) is a sliding pill in the module's colour, never the system accent blue (the Calendar interface is red and white).
An icon button that toggles a mode (music shuffle) shows on as `label` (white) with a 4 pt dot
under the symbol, off as `label2`; no tint.

### Edit mode (panel)
- **Start:** a long press (about 0.5 s) on the section pill, or "Edit Tabs and Home..." in the
  gear menu (top right of the open panel, hidden while editing). A long press never switches
  tabs; a move over 6 pt is not a click.
- **Look:** tabs, and Home widgets while Home shows, wobble for the whole session. Hovering one
  shows an (x) at its top right, as on shelf files. A + at the end of the pill and of Home lists
  what is hidden; a click restores it to its old place. A Done button ends the session.
- **Reduce Motion:** no wobble; a still outline marks edit mode.
- **Order:** drag to reorder; Move Earlier, Move Later and Remove as accessibility actions.
  Home cannot be removed; hiding the selected tab selects Home.
- **End:** Done, Esc, a click outside the pill and widgets, or the panel closing. The panel stays
  open while editing.

### Pocket
- **What:** a small floating panel (about 300 x 210 pt) that a sideways shake during a file drag
  opens under the pointer, on whatever display the pointer is on.
- **Look:** the panel's glass on a dark base, a grab handle at the top centre, (_) collapse
  and (x) close buttons at the top corners - (x) forgets the held files, nothing goes to the
  Shelf; a dashed "Drop files here" area tinted with the Shelf
  hue, marked with its own badge (`square.on.square.dashed`, never the Shelf's tray) and holding small
  thumbnails with names; below it the Shelf's three drop tiles with the same `DropTileFace`,
  the first titled "Shelf" (where the files go) instead of Files Tray.
- **Collapsed:** a small pill with the pocket badge and the count; it is the handle: drag it to
  move the pocket anywhere (it comes to rest fully on a screen), click to expand (the open
  pocket opens where the pill was, fully on that screen); it still takes drops.
- **Removing items:** the Shelf's round (x) badge on an item's corner on hover (always on a
  failed one), and Delete or Forward Delete on a selection once the pocket has the keyboard;
  only the pocket forgets them, the files stay.
- **States:** empty (the dashed prompt), holding, pending (a spinner on items going to the
  Shelf), failed (a red mark, Retry and Remove).
- **Motion:** contents spring in with the shell's spring; the window frame never animates, so
  its drop areas are where they look. Reduce Motion: a fade.
- **Stays:** above normal windows on every Space and over full-screen apps; only (x) or Esc
  (once clicked) closes it.

### Settings window
- **Layout:** like System Settings: a black sidebar (General, Home & Tabs, Notch & Notices, one
  row per module, Permissions) and grouped forms on a dark window. Cmd-, opens it, Cmd-W closes.
- **Sidebar:** each row an SF Symbol on a rounded square in its module's hue (Feature hues).
- **Header:** the icon's violet and orange glow (the `SettingsBackdrop` asset) behind the app
  icon and name, on General only.
- **Controls:** native switches, checkboxes, segmented controls and menu pickers, tinted with
  the icon's violet (`SettingsLook.violet`, #8a5cf6 as a starting value) - the one place the
  violet is the accent.
- **Motion preview:** a small notch looping the chosen preset on the group's own plain surface,
  so the black notch shows.
- **Notice demos:** every row in Notch & Notices has a small looping mini notch built from the
  real shoulder, peek and level views at 0.42 scale; dimmed and still when its switch is off,
  still under Reduce Motion.
- **Module pages:** small values and a "Not in use" mark; a "Manage <module> notices..." link
  jumps to its Notch & Notices group.
- **Permissions:** status, what it is for, Open to the pane; "Last seen" with its age where no
  passive check exists; Retry on a failed check.

## States (every section designs all of them)

| State | Pattern |
|---|---|
| Empty | One `secondary` line saying what is missing ("Nothing playing") and at most one action |
| Loading | `.redacted(reason: .placeholder)` on the real layout; nothing for the first 0.3 s |
| Error | `warning` symbol, one-line reason, one retry action; no stack traces |
| Permission needed / first run | One sentence on why, one button that opens the right System Settings pane |
| Long content | One-line tail truncation, full text on hover; lists scroll inside the body, never grow it past the max |
| Stale data | Values dim to `label3` with "updated 2 min ago" in `micro` |

## Accessibility

- Contrast at least 4.5:1 on black for text (`label2` passes; `label3` only for non-essential text).
- Reduce Motion, Reduce Transparency and Increase Contrast are honoured as above.
- Every symbol-only button has an accessibility label; shoulders expose their value.
- Pointer targets at least 24 pt; the shell never takes keyboard focus on hover.

## Slop list for this project

Rejected on sight: gradient tiles or text, coloured glows (the artwork glow included), cards for
everything, the same radius everywhere, glass inside the black body, borders on groups, bouncing
content, spinners in the notch, emoji, marquee text, more than one primary button per view.
