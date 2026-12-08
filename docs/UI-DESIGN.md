# UI design: Hey Genda Apple clients

No separate visual identity: the Mac takes the Windows design system (heygenda-windows `docs/UI-DESIGN.md`), the
iPhone takes Android's (`design/Theme.kt`). Tokens live in `HeyGendaKit/Sources/HeyGendaUI/Theme.swift`.

| Light (Mac) | Dark (Mac) |
| --- | --- |
| ![My Day, light](screenshots/macos/light/my-day.png) | ![My Day, dark](screenshots/macos/dark/my-day.png) |
| ![Notes, light](screenshots/macos/light/notes-editor-table-picture.png) | ![Calendar, dark](screenshots/macos/dark/calendar-month.png) |

## Tokens

| Token | Mac light | Mac dark | iPhone light | iPhone dark | Role |
| --- | --- | --- | --- | --- | --- |
| chrome | #F6F4FA | #16151F | #FBF9FE | #17151F | app base |
| panel | #FFFFFF | #1E1D2A | #FFFFFF | #201E2B | panels, task cards |
| raised | #FAF9FD | #252434 | #F0EEF8 | #262436 | composer, inputs, chips |
| line | #E2DFEE | #33324A | #E3DEF0 | #302E40 | borders |
| text | #2A2940 | #ECEBF5 | #27243E | #E8E6F0 | text |
| muted | #5F5E7A | #A4A3BE | #5B5870 | #A5A2BB | secondary text |
| accent | #55569E | #BEBFF2 | #55518F | #B9B6F2 | accent text, selected icons |
| brand | #6C6DB0 | #6C6DB0 | #55518F | #6C6DB0 | primary buttons |
| selected | #E7E5F6 | #302F54 | #DCD9F2 | #302F54 | selection, active navigation |
| star / overdue / event / task | #B07D00 / #B42318 / #3657D6 / #16803C | #FFD34F / #FF8A80 / #6E8BFF / #5FD08A | same as Mac light | same as Mac dark | meaning colors |

Tag colors are theme tokens (gray, red, orange, yellow, green, teal, blue, purple, pink) and the name is always shown.

Radii: Mac 8 chips, 10 controls, 12 cards, 16 panels (Windows `RadiusSm/Md/Lg/Xl`); iPhone 10 chips, 14 controls,
20 cards (Android `Radius`). Spacing on a 4-pt grid (4, 8, 12, 16, 20, 24); iPhone screen padding 20, card gap 10.
Type: 28 bold screen titles on iPhone, 22 bold pane titles on Mac, 16 medium task titles, 13 metadata. All text uses
Dynamic Type styles or sizes that scale with the system setting on iPhone.

Brand assets: the Hey Genda bird (D-027: the app icons, `docs/images` and the in-app bird are the generated assets of
heygenda-strategy `04-design/brand/generated`, pinned by `tools/test_brand_assets.py`). Compact chrome (the Mac header,
the iPhone toolbar) shows the two-tone text wordmark `Wordmark` only (D-029): "Hey" in `text`, "Genda" in `accent`
(the link token); the bird stays on the app icon, the welcome and About. Also the built-in
"Misty mountains" background from the Windows/Android gallery (original artwork of the project), shown faintly behind
panels and switchable in Settings → Appearance.

## Mac (follows Windows)

- **Header (56 pt):** native window controls, the two-tone "Hey Genda" wordmark + Dev badge, rounded module tabs (To-do, Calendar,
  Contacts, then Notes and Mail when turned on in Settings → Features; 36 pt high, 16 pt radius, selected = `selected` fill and `accent` text; no Chat), module search
  box (14 pt radius), sync dot with label, Plan for me, Settings.
- **Content:** 10 pt outer inset, 8 pt gaps; panels with 16 pt radius. To-do: lists sidebar · task list · details;
  Notes: views/folders · notes · editor; all resizable (`HSplitView`) with minimum widths. Calendar: month grid + day
  panel or agenda. Contacts: list · details.
- **Keyboard:** menu bar commands with shortcuts (see FEATURE-MAP SHELL-KEY-01), Esc clears search, Delete deletes the
  selected task. Context menus everywhere a Windows right-click exists; drag tasks onto lists.
- **Settings** is a native Settings window (⌘,) with a sidebar of pages. Features (Mac only) turns Notes and Mail on or off;
  the first-run welcome asks the same question, with both off by default.

## iPhone (follows Android)

- **Tabs:** My Day, Planned (List | Calendar), Lists, Notes. Toolbar: module switcher (wordmark menu: Mail, Calendar,
  Contacts), Plan for me, Search, Settings. Detail screens push in the tab's navigation stack; editors and pickers are
  sheets with detents. Safe areas respected; the composer sits above the keyboard (`safeAreaInset`), lists dismiss the
  keyboard interactively.
- **Touch:** controls are at least 44 × 44 pt; swipe and long-press context menus on tasks and notes.
- **Small and large phones:** layouts are single-column and scroll; screenshots cover iPhone SE (3rd generation) and
  iPhone 16 Pro Max.

## States

Every list has an empty state with a reason (My Day empty, nothing overdue, no matches, Trash empty, no contacts or no
permission). Loading is shown with progress indicators (sign-in, Plan for me, downloads). Errors appear as a toast or
inline text in plain words (never raw codes). Offline is the sync dot "Offline" plus the message under Settings →
Account & Cloud; editing always works offline. Mail shows an explicit "not available on this device yet" state.

## Accessibility

Every icon-only control has a spoken label and tooltip; task and note rows combine into one element with actions;
selected states use `isSelected`; colors meet WCAG AA in both themes (the tokens are the Windows/Android pairs that
their tests check). iPhone UI tests run Apple's accessibility audit for Dynamic Type and element descriptions at
Accessibility XL.
