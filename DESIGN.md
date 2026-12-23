# Lowtide design system

A native Mac workspace where one developer keeps their Mac, toolchain and servers in order.
Feeling: calm, quick, confident. Native chrome (sidebar, toolbar, menus, Settings follow macOS
exactly); the content has the product's own voice.

Every screen answers: Where am I? What can I do? Where can I go?

This is Lowtide's Tideline look: a deep, quiet canvas; each space lit by its own hue, like
light on water at night; edges that catch that light; glass only for what floats. The custom
parts (glyphs, hero art, radar, map, rail) are the identity: keep them.

Tideline in five rules:
1. **One light.** Light comes from above. Every raised thing has the same edge: brighter on top,
   almost gone below (`palette.edge`). Never a flat grey border, never an invented shadow.
2. **Hue says where, brand says act.** The space's hue lights the wash, the rail, the source
   list, hero and empty states (`palette.place(hue)`). The brand colour is for actions,
   selection of content, focus and links. Amber and red are for state only.
3. **Capsules act, rounded rectangles hold.** Buttons, segments, search fields, badges and
   floating bars are capsules or near it; cards, rows and fields are continuous rectangles.
4. **Glass floats.** Selection bars, toasts, ⌘K, controls over the map. Never a row or a card,
   never glass on glass.
5. **Say less.** One sentence per hero, a few words per hint, no line that explains what the
   control already says. If a sentence can go and nobody would miss it, it goes.

## Shell

- Icon rail (72 pt) on the window's sidebar material: the logo, search (⌘K), each space as its own
  glyph over its name, the current one solid in its space's hue on a lit capsule that glides to
  the next space; Privacy (lit in the brand colour while on) and Settings at the bottom. ⌘1–⌘8.
- Source list (224 pt) for the space: its name as the title, 30 pt rows with 16 pt glyphs
  (filled when current), group headings 11 pt semibold, a hue-tinted selection that glides, count
  capsules (quiet, amber when they ask for action). It slides shut for Home and Network.
- Content: an opaque card inset 8 pt from the frame, corner 18, hairline, no shadow. No
  titlebar row: the page starts at the card's top. Search is the rail's magnifier and ⌘K, Ask is
  in the command bar (⌘J), Privacy sits above Settings in the rail, Quick connect and New
  terminal live in the terminal's tab strip and on ⇧⌘K and ⌘T. Network alone keeps a slim 44 pt
  row for its tabs. The window's top 8 pt, the card's top 12 pt (`TopEdge`), the sidebar header
  and the rail's top drag the window; a double-click there does what Desktop & Dock says
  (`TitlebarArea`). ⌃⌘S or the toggle in the sidebar header hides the source list; clicking the
  current space in the rail brings it back.
- The page on the `bg` canvas under `SpaceWash`: a pool of the space's hue behind the hero, a
  neighbouring hue from the far corner, and a grain too fine to see (it stops banding).
- Bottom status line (only when it has something): live facts and running jobs.

## Spaces (hue)

Home 195 · Apps 245 · Cleanup 165 · Protection 290 · Network 215 · System 35 · Developer 265 ·
Extensions 320. Each space's hero object (`HeroArt`) is rim-lit in its hue.

## The mark

A moon setting into a calm sea: a warm moon on the horizon and three lines of light below it, each
shorter than the last, the way the tide goes out and shows what was underneath. The app icon
(`Icon/AppIcon.icon`: moon and tide layers on a night-ocean gradient, glass by the system), the
rail logo (`Resources/logo.svg`) and the menu bar template (`Resources/menubar.svg`) are the same
drawing. Nothing else in the app uses it.

## Glyphs and art

Lowtide's own glyph set (`NavIcon`, 24 grid, 1.5 stroke, outline and filled-when-selected) for
every space, page, action and Settings pane; SF Symbols only for utility glyphs. One meaning per
glyph; no decorative icons next to text. Hero objects (`HeroArt`) are graphite glass slabs with
the space's mark embossed.

## Page anatomy

1. Hero: `HeroGlyph` (the space's object, rim-lit in its hue) + one sentence that answers the
   question ("35 apps online, all behaving"), one line of detail, one primary action.
2. A `PageToolbar` row when the page has views or filters (`Segmented`, `FilterField`).
3. Groups as `Pane`s / `.card()`s, lists inside them, 20 pt between groups, page margins 28 pt.

Instrument pages (the live map, Packets, DNS, Localhost, Processes, the terminal) give the room
to the instrument. The live map is one flat plane with the page: drawn on the canvas, its grid
fading out at the edges, the summary (sentence, numbers, action) at its top left and its views
and tools at the top right with no cards under them; the side column is a flush pane behind a
hairline and hides with ⌥⌘0. Small controls over a canvas use `.flatSurface()`. List pages use the one-row `PageHeader(compact: true)`.
Full screen on the terminal or the map is immersive: no rail, sidebar, tabs row or status line.
4. Every state designed: loading (`ScanningState`), empty (`EmptyState` with the one thing to do),
   error (`ErrorState` with retry), partial (what's known so far, with progress).

## Colour

Roles from the theme (`palette`): `bg` canvas · `panel` chrome · `surface` raised groups ·
`overlay` popovers/sheets/toasts · `fill` inputs and quiet capsules · `hover` / `selected` /
`selectedBrand` · `line` / `lineStrong` hairlines · `ink`…`ink4` text (ink4 only placeholder or
disabled) · `brand` primary action, selection, focus, links · `ok` healthy · `warn` act (amber) ·
`bad` broken or destructive (red, never decoration) · `terminal`.
A state colour always comes with a word or an icon. Themes: Automatic (Situation dark / Paper light)
plus Graphite, Arctic, Amber, Crimson, Phosphor and imported theme files (the format of `Resources/themes`).

## Type (SF, macOS sizes)

11 counts/kbd · 12 meta/labels · 13 body · 14 command bar rows · 15 row titles · 17 sheet/pane titles · 22 page titles ·
26 a hero's sentence · 36 big hero numbers. SF Mono only for code, paths, hosts, versions, numbers in
columns. Figures that line up: `.monospacedDigit()`.

Calm, not loud: on dark themes the main text is about 91% light (macOS's own #E4E5E5), never pure
white, which glows and reads as bold on a dark ground; secondary text a step below. Buttons and
links are regular weight, a selected segment medium; semibold only for headings and titles. A
setting's hint is 11 pt under its 13 pt label.

## The command bar

One fixed frame, 750 × 474 (680 × 440 as ⌘K in the window): the field (56, 17 pt text, "Ask ⌘J"
on the right), the views as chips, the list filling the rest, the footer (where you are, ↵ and ⌘K).
Typing never resizes it. Corners 16 continuous; rows 40 with 8 pt corners inside an 8 pt inset, so
the shapes nest; 24 pt icons. A frosted backdrop with the theme's panel colour over it (the Glass
setting thins it) and a hairline edge, lighter at the top. It appears at once: no opening motion.

## Shape and depth

Radius 6 chips · 9 rows and fields · 16 cards, lists, panes · 18 content card · 22 floating bars and
sheets, always `.continuous`. `.card()`: a face a hair lighter at the top and the lit edge, no
shadow. A card that is a button uses `.buttonStyle(.card)`: it lifts 1 pt and its edge takes the
space's hue. Primary buttons: solid brand capsule, lit edge, a little of their own glow.
`.overlaySurface()` (glass, one shadow) for what floats over the page; `.flatSurface()` for small
controls on a canvas. Never invent a shadow.

## Loading and empty

Rows being read are `SkeletonRows` at the size they will have, never a lone spinner in a big
empty page. `EmptyState(title, art:)` or `(title, symbol:)`: one picture, never two; a line of
why; the one action. If a detail pane would be empty, use the room: show the overview.

## Privacy mode

Everything on screen obeys it (`Design/Privacy.swift`). Text that may carry an address, a host,
the account's or the Mac's name: `Text(x.masked)`, and `.help(x.masked)`; shared components
(`ListRow`, `KeyValueRow`, `PageHero`, `PageHeader`, `Pane`, `Badge`, `EmptyState`, toasts, the
status line) already do it. Content that is personal as a whole (file names, commands,
transcripts, clipboard entries, project names): `.privacyBlur()`. A hostname or address alone:
`Sensitive(text:)`. Copying and opening keep the real value.

## Motion

Spring (response 0.3, bounce 0.15) for things that move to a new place (the rail's tile, segmented thumb, sheets);
ease-out 140/220/360 ms for fades; a page change fades in and rises 4 pt in 180 ms. Under Reduce
Motion movement goes, fades stay. Live data animates its numbers (`.contentTransition(.numericText())`).

## Words

Sentence case. Name the thing and the number ("3 updates waiting", "Clear 3.7 GB"). Buttons are
verbs. No "Error:" prefixes; say what happened and what to do. Amber = act, red = broken.
