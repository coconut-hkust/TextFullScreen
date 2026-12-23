# TextFullScreen for Claude Code

Lets Claude show text as big as your Mac's screen allows, change how it looks, and export it as a PNG, JPEG, SVG, GIF or MP4.

You need a Mac with the [TextFullScreen](https://github.com/coconut-hkust/TextFullScreen) app, version 1.015 or later.

## Install

In Claude Code:

```
/plugin marketplace add coconut-hkust/TextFullScreen
/plugin install textfullscreen@textfullscreen
```

The first time Claude uses it, TextFullScreen asks whether to allow the command-line tool. Choose **Allow**. You're asked once.

## Use

Ask in your own words, or use the `/textfullscreen:show` command. For example:

- `/textfullscreen:show Back in 5 minutes, in red with a glow`
- "Show *On air* full screen, blinking."
- "Make the text scroll left, and save it to my Desktop as an MP4."
- "Put *Happy birthday* on a dark blue background, and export it as a 4K PNG."

It works in Claude Code, and in Cowork sessions that run on your Mac. Regular chats and cloud sessions can't start the server.

## What's in it

- **An MCP server**, `textfullscreen`: the one inside the app, with 11 tools. They're listed in [docs/CLI.md](https://github.com/coconut-hkust/TextFullScreen/blob/main/docs/CLI.md#tools).
- **A skill**, `show`: tells Claude how to use the tools well.

## What it runs, and your privacy

- **What it runs:** `scripts/start-mcp.sh`, a short shell script that finds the app and starts the `textfullscreen` tool inside it. It downloads and installs nothing.
- **What it can do:** show and clear text, change the app's text settings, replace a saved slot, and write a picture or video to the path Claude gives. An existing file at that path is replaced. Claude Code asks before it uses a tool, unless you've allowed it.
- **What it sends:** nothing over the internet. The tool talks to the app on your Mac only. Claude sees what the tools answer, such as the text on screen and your style settings, as part of your conversation.
- **What it stores:** one access token, in `~/Library/Application Support/textfullscreen-cli`, readable only by your account. **Reset Token** in the app's Settings ▸ Advanced makes it useless.

## Which copy of the app it uses

The one in Applications. If there's none there, it uses the newest copy Spotlight finds, such as one you built in Xcode. To choose one yourself, set `TEXTFULLSCREEN_APP` to the app's full path before you start Claude Code.

If the server doesn't start, `/mcp` shows its state, and running `scripts/start-mcp.sh` in this folder says why.

## Help

Report a problem or ask a question in [GitHub Issues](https://github.com/coconut-hkust/TextFullScreen/issues). More about the tools, security and common problems is in [docs/CLI.md](https://github.com/coconut-hkust/TextFullScreen/blob/main/docs/CLI.md).

## License

[PolyForm Noncommercial 1.0.0](https://github.com/coconut-hkust/TextFullScreen/blob/main/LICENSE.md)
