# Changelog

Notable changes for each release. The format follows [Keep a Changelog](https://keepachangelog.com),
and versions follow [Semantic Versioning](https://semver.org). A release's notes on GitHub are
taken from its section here.

## [Unreleased]

## [1.4.0] - 2026-12-23

### Added

- Home is one picture of your Mac: the answer in large type, what needs you, and a tide at the
  foot of the page that rises with how busy the Mac is.
- Terminal: tabs with the program's icon, activity and failure dots, dragging to reorder; a line
  with the folder, git branch, running time and exit code; marks on failed commands, jumping
  between commands and copying one's output; Find, links, a notification when a long command ends,
  and settings for the font, cursor and scrollback.
- Fleet: a wall of your servers with live charts, the ones with problems first.
- Maps of what takes the space, in Installed, Leftovers, Duplicates, Space lens and one app's
  files. Space lens fills in as it measures.
- Duplicates: thumbnails, rules for what to keep, and honest sizes for files APFS shares.
- Live: a new map that lights up the countries your Mac talks to, and pans and zooms.
- Install watch: two weeks at a glance, "To review", and each install's processes on a timeline.
- Command bar: a live copy on its page with Quick access you drag into order, and "Ask Instead"
  when nothing matches.
- System: a map of the chip's heat, watts for each app, and processes grouped by the app they
  belong to, under a strip that shows who is using the Mac.
- Toolchain: every package as a cell with the ones behind in amber, your PATH drawn as a map, and
  runtimes on a timeline of how long they are supported.
- Menu bar widgets are edited in place, on a copy of the menu bar.
- Menu bar manager: right-click the ‹ for its menu, choose where new icons go, and arrange
  everything on a live copy of your menu bar.

### Changed

- A new look across the app: calmer surfaces, one clear action per page, and far less text.
- The menu bar manager is rewritten for macOS 27. Hidden icons open in place, beside the others,
  and hide again when you click elsewhere. Nothing has to be corrected when you change app or
  plug in a display.
- Dictation starts recording in a twentieth of a second, falls back to another microphone when
  yours is missing, and gives its memory back after a few idle minutes (about 80 MB instead of
  1 GB). "Keep the microphone on" is off for new installs.
- In a terminal, ⇧⌘P is Privacy Mode as everywhere else; saved passwords are ⌥⌘F.
- Lighter: the live map, the overview, cleanup and following an install use a fraction of the
  processor time they did.

### Fixed

- Privacy Mode covers everything that should be private, everywhere: addresses, hosts, folders,
  commands, file names, dictation, questions to Ask, terminal text and floating panels.
- The bar under a selection reads in full at any width, "Uninstall" included.
- Dictation's messages are never cut off.
- Menu bar icons no longer come back, vanish or land in the wrong section.
- Cleanup counts honestly while it measures, simulators in use are never offered for removal, and
  the Docker panel appears.
- Fleet no longer crashes after some hours.
- Protection no longer flags reading a quarantine mark, or Homebrew's own downloads.
- CPU power is no longer 0 W or "Not reported" on chips that hide it, and a hot Mac is no longer
  called cool.
- Apps that were opened no longer show as "never opened".

## [1.3.0] - 2026-11-26

### Added

- Dictation's shortcut takes any key: the one above Tab, letters, digits, punctuation, and the
  arrows, with or without ⌘, ⌥ or ⌃. The row keeps a one-line note when a key gives up the
  character it types, and shows "Saved" once it's recorded.

### Fixed

- Dictation keeps working while another app holds Secure Input, as a focused password field
  does. macOS hides key presses from the shortcut's event tap then; the shortcut is now taken
  as a Carbon hotkey for as long as that lasts, so dictation still starts anywhere. The warning
  that used to say an app was blocking the shortcut is gone, since nothing is blocked.

## [1.2.0] - 2026-11-23

### Changed

- Calmer, more refined type: text on dark themes is a soft white like macOS's own instead of a
  near-pure white that read as bold, buttons use regular weight, the hint under each setting is
  11 pt, and page titles are 26 pt.
- Dictation's Parakeet models run on FluidAudio 0.18.3. The first load after updating takes a
  little longer while macOS prepares the model once.

## [1.1.1] - 2026-11-22

### Fixed

- Installing an update quits and reopens Lowtide by itself, instead of waiting until you quit
  it.

## [1.1.0] - 2026-11-22

### Added

- Lowtide updates itself: a daily check of its GitHub releases (Settings › General › Updates,
  or Lowtide › Check for Updates…), installed only when signed by the same developer and
  notarized.
- Menu bar manager on macOS 27: an always-hidden section, and Lowtide's bar of hidden icons
  under «, with a choice between it and macOS's own «.
- Lowtide is open source under the GPL-3.0, built and released in the open.

### Fixed

- Menu bar manager on macOS 27: hidden apps' names no longer stay stuck on screen after an
  icon moves, « sits beside the shown icons instead of across an empty gap, and the divider
  settles at once instead of in many steps.
- Menu bar widgets: the colour presets stay within the page at any window width.

## [1.0.0] - 2026-11-18

The first version of Lowtide, before the project was published.
