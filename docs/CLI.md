# Command line and MCP server

`textfullscreen` is a command-line tool inside the TextFullScreen Mac app. It shows text, changes settings, loads saved slots and exports GIF, PNG, JPEG and SVG pictures and MP4 videos. It's also a [Model Context Protocol](https://modelcontextprotocol.io) (MCP) server, so AI agents such as Claude Code can do the same.

It works on the Mac only. The tool opens the app if it isn't running. Commands use the window that's already open, and are carried out one at a time in the order they arrive. Commands that show something open a window only if there's none.

## Install

The tool is at `TextFullScreen.app/Contents/Helpers/textfullscreen`. Move the app to Applications first, then link the tool into your path:

```sh
sudo ln -sf "/Applications/TextFullScreen.app/Contents/Helpers/textfullscreen" /usr/local/bin/textfullscreen
```

**Settings ▸ Advanced ▸ Command Line & Agents** has this command, with the right path for your copy, ready to copy.

If `/usr/local/bin` doesn't exist, make it first with `sudo mkdir -p /usr/local/bin`.

### Allow the tool

The first command makes the app ask whether the tool may control it. The question shows a six-digit code, and Terminal shows the same one. Check that they match and choose **Allow**. You're asked once; to do it ahead of time, run:

```sh
textfullscreen pair
```

## Commands

```
textfullscreen [--json] [--timeout <seconds>] <command> [options]
```

| Command | What it does |
| --- | --- |
| `show <text> [style options]` | Shows text full screen. Use `-`, or pipe text in, to read standard input. `--fullscreen` also puts the window into macOS full screen; `--no-fullscreen` takes it out. |
| `write` | Clears the text box and shows it, ready to type. |
| `last` | Shows the text shown last. |
| `hide` | Puts the text box away, leaving the text. |
| `clear` | Empties the text box. This also forgets the last text. |
| `status` | The text, whether it's shown, the main settings and the version. |
| `style [style options]` | Changes settings. `set` is the same. |
| `slots` | Lists the saved settings slots. |
| `slots load <1-3>` | Loads a slot. |
| `slots save <1-3> [--with-text]` | Saves the current settings into a slot, replacing what was there. |
| `export [-o <path>] [--size small\|medium\|large\|screen\|2k\|4k] [--format gif\|mp4\|png\|jpeg\|svg] [--fps <number>] [--codec h265\|h264]` | Saves what's shown. Text that moves, blinks or is animated can only be saved as a GIF or MP4, and still text only as PNG, JPEG or SVG. Without `--format`, the path's ending decides. The default is `./TextFullScreen.gif` for moving text and `./TextFullScreen.png` for still text. `--fps` is `10`, `15`, `24`, `30` or `50` (the default) for a GIF, and `24`, `30`, `50`, `60`, `100` or `120` for an MP4, where the default is the fastest the screen can show. `--codec` is for MP4: `h265` (the default, smaller files) or `h264` (plays on more devices). `--size` is the long side: 480, 720, 1080, 2560 or 3840 pixels, or with `screen` (the default) the exact pixels full screen fills (on a Mac with a notch, the area below it). A long GIF above `large` can be very big. `--size` makes no difference to an SVG, which stays sharp at any size. An existing file is replaced. |
| `pair` | Asks the app to allow the tool. |
| `mcp` | Runs the MCP server. |
| `help [style]` | Help, or the list of style options. |
| `--version` | The version of the app the tool belongs to. |

`--json` prints the answer as JSON. `--timeout` sets how long to wait for the app: 10 seconds by default, or 120 for `export` (900 above `large`). Both go before the command; `--json` may also go last. Put `--` before text that starts with a dash.

### Style options

These work with `show` and `style`. Only the settings you give change, and they stay changed.

| Option | Values |
| --- | --- |
| `--font` | `sfPro`, `sfProRounded`, `newYork`, `sfMono`, or an installed font family such as `"Avenir Next"` |
| `--weight` | `regular`, `medium`, `semibold`, `bold`, `heavy`, `black` |
| `--color` | `#RRGGBB` |
| `--gradient` | `on`, `off` |
| `--gradient-colors` | `#RRGGBB,#RRGGBB,…` |
| `--gradient-style` | `whole`, `perCharacter`, `perWord` |
| `--gradient-direction` | `blend`, `horizontal`, `vertical`, `diagonal` |
| `--background` | `#RRGGBB`, or `none` for the plain page |
| `--max-size` | `80` to `100`, in percent |
| `--moving` | `on`, `off` |
| `--motion` | `pan`, `rise` |
| `--direction` | `left`, `right` (pan), `up`, `down` (rise) |
| `--speed` | `0.25` to `4` |
| `--look` | `none`, `glow`, `neon`, `shadow`, `shadowText` |
| `--blink` | `none`, `blink`, `flash` |
| `--animation` | `none`, `pulse`, `wave`, `bounce`, `shake`, `reflection`, `rainbowTrail` |
| `--effect-color` | `#RRGGBB`, or `auto` to suit the text |
| `--effect-strength` | `0` to `1` |
| `--effect-speed` | `0.25` to `4` |
| `--appearance` | `auto`, `light`, `dark` |
| `--sharp-emoji` | `on`, `off` |

In `status`, `background` can also be `gradient`, `camera` or `wallpaper`. Those are chosen in the app.

### Examples

```sh
textfullscreen show "Back in 5 minutes" --color "#FF3B30" --look glow
textfullscreen show "On air" --fullscreen --blink blink
date +%H:%M | textfullscreen show
textfullscreen style --moving on --direction left --speed 1.5
textfullscreen --json status
textfullscreen export -o ~/Desktop/hello.png --size large
textfullscreen export -o ~/Desktop/hello.svg
textfullscreen export -o ~/Desktop/hello.gif --fps 30
textfullscreen export -o ~/Desktop/hello.mp4 --fps 60 --codec h264
```

### Exit status

| Status | Meaning |
| --- | --- |
| 0 | Done |
| 1 | The command was typed wrong |
| 2 | The app reported a problem, or didn't answer in time |

## MCP server

`textfullscreen mcp` is an MCP server over standard input and output. Run `textfullscreen pair` once before you set it up, so your agent doesn't have to wait for you to choose Allow.

### Claude Code

Install the [plugin](../plugins/textfullscreen/README.md). It finds the app by itself, and adds the `/textfullscreen:show` command:

```
/plugin marketplace add coconut-hkust/TextFullScreen
/plugin install textfullscreen@textfullscreen
```

Or add just the server, without the plugin (use one or the other, not both):

```sh
claude mcp add textfullscreen -- "/Applications/TextFullScreen.app/Contents/Helpers/textfullscreen" mcp
```

### Other clients

Most clients take a JSON entry like this one:

```json
{
  "mcpServers": {
    "textfullscreen": {
      "command": "/Applications/TextFullScreen.app/Contents/Helpers/textfullscreen",
      "args": ["mcp"]
    }
  }
}
```

### Tools

| Tool | Command |
| --- | --- |
| `show_text` | `show` |
| `open_text_box` | `write` |
| `show_last_text` | `last` |
| `hide_text_box` | `hide` |
| `clear_text` | `clear` |
| `get_status` | `status` |
| `set_style` | `style` |
| `list_slots`, `load_slot`, `save_slot` | `slots` |
| `export_image` | `export` |

Style settings have the same names as the options, in camel case: `--gradient-colors` is `gradientColors`, an array.

## Security

- **Commands need a token.** Any web page can open a `textfullscreen://` link, so the app ignores agent links that don't carry its secret 32-byte token. Ordinary `textfullscreen://show` links still ask before showing anything.
- **You decide who gets the token.** The app hands it over only after you choose Allow. Choose Don't Allow if the question appears and you didn't use the tool.
- **Answers stay on this Mac.** The tool waits for each answer on a temporary port of `127.0.0.1`, which other computers can't reach.
- **Where the token is kept.** The app's copy is in its sandbox container. The tool's copy is `~/Library/Application Support/textfullscreen-cli/token`, readable only by your account.
- **What this doesn't protect against.** Any program that runs as you and can read the tool's copy can control the app too.

To stop command-line control, turn off **Allow command-line control** in Settings ▸ Advanced. **Reset Token** there makes every tool ask again: run `textfullscreen pair` to allow yours.

## Problems

- **The app didn't answer.** Check that Allow command-line control is on. If the token was reset, run `textfullscreen pair`.
- **The question doesn't appear.** After Don't Allow, the app ignores new requests for 30 seconds.
- **`hide` or `clear` says no window is open.** They change what an open window shows, so they don't open one.
- **`export` says nothing is shown.** Show some text first; the app's window must be open.
