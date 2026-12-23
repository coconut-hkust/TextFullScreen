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

Ask in your own words, or use the command:

```
/textfullscreen:show Back in 5 minutes, in red with a glow
```

- "Show *On air* full screen, blinking."
- "Make the text scroll left, and save it to my Desktop as an MP4."

## What's in it

- **An MCP server**, `textfullscreen`: the one inside the app, with 11 tools. They're listed in [docs/CLI.md](https://github.com/coconut-hkust/TextFullScreen/blob/main/docs/CLI.md#tools).
- **A skill**, `show`: tells Claude how to use the tools well.

Nothing leaves your Mac except what you and Claude say to each other, which includes what the tools answer.

## Which copy of the app it uses

The one in Applications. If there's none there, it uses the newest copy Spotlight finds, such as one you built in Xcode. To choose one yourself, set `TEXTFULLSCREEN_APP` to the app's full path before you start Claude Code.

If the server doesn't start, `/mcp` shows its state, and running `scripts/start-mcp.sh` in this folder says why.
