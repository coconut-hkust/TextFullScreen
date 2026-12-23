---
name: show
description: Shows text as big as the screen allows on the user's Mac with the TextFullScreen app, styles or animates it, and exports it as a PNG, JPEG, SVG, GIF or MP4. Use when the user wants text, a message, a sign, a countdown number or a note shown full screen, or wants big text saved as a picture or video.
argument-hint: "[text to show, and how it should look]"
---

Use the tools of this plugin's `textfullscreen` MCP server.

If the user gave a request with this command, it is: $ARGUMENTS

## Showing text

- Call `show_text` with the user's words exactly as given, plus only the style settings they asked for.
- Style settings stay changed in the user's app afterwards. If a look is only for this once, call `get_status` first and put the old values back with `set_style` when the user is done.
- `show_text` replaces what's on screen. If someone may be relying on what's shown now, check `get_status` first.
- `save_slot` replaces what was in the slot. Call `list_slots` first, and ask before replacing a slot that isn't empty.

## Exporting

- Show the text first; `export_image` saves what's on screen.
- Text that moves, blinks or is animated can only be GIF or MP4. Still text can only be PNG, JPEG or SVG. To get the other kind, change `moving`, `blink` and `animation` with `set_style`.
- Prefer MP4 to GIF for anything big: it's much smaller and can go above 50 fps. Use the `h264` codec if it has to play on older devices.
- The path must be absolute, and an existing file is replaced, so check for one first.

## If it doesn't work

- **First use:** the app asks the user whether to allow the command-line tool, and the call waits up to a minute. Tell the user to choose Allow in TextFullScreen before you make the first call. Only the user should answer that question.
- **The tools are missing:** the server runs only on the user's own Mac, in Claude Code or a Cowork session on that Mac, not in regular chats or cloud sessions. There, the app must be version 1.015 or later, and `/mcp` in Claude Code shows the server's state. Tell the user which of these applies.
- **The app didn't answer:** ask the user to check Settings ▸ Advanced ▸ Allow command-line control.
