# TextFullScreen

Type a word or a few rows of text and the app shows it as big as your screen allows. It's useful as a sign, a message held up across a room, or a moving banner.

Runs on **iPhone, iPad, Mac and Apple Watch** from one Xcode project.

## Features

- **Fills the screen.** Text is sized by its drawn glyphs, so it uses as much of the screen as possible. A *Maximum size* setting (80–100%) leaves a margin.
- **Moving.** Text can move across the screen like a banner instead of being fitted, with its own maximum size if you want one. With a gradient, the text can stay still while the gradient flows through it.
- **Fonts.** Pick from Apple fonts, classic fonts or all installed fonts, and choose a weight.
- **Colours and gradients.** The app has its own colour pad, a grid of saved colours, and gradient text with direction, style and repeat options.
- **Wallpaper.** Put a photo, a plain colour or a gradient behind the text. Photos are cropped and zoomed to your screen's shape; colours and gradients can be saved as tiles and downloaded as screen-sized pictures.
- **Drop or paste text.** Drag text or a text file from another app onto the window to show it. Markdown can be turned into plain text automatically. Wallpaper, dropped text and the features below live on the Advanced page of Settings.
- **Text effects.** Glow, Neon, Shadow and Shadow Text, plus Blink and Flash (never faster than three flashes a second). They work on emoji too.
- **Animations.** Pulse, Wave, Bounce, Shake, Reflection (a rippling mirror image) and Rainbow Trail (each word in its own color, with a trail shading into the next word's), on still or moving text.
- **Mirror.** Use the camera as the wallpaper, like a mirror, and pinch to zoom. Camera access is only asked for when you choose it.
- **Export.** Save the text with its background and effects as an animated GIF that loops, or as a still PNG, JPEG or SVG. SVG text is real vector shapes, so it stays sharp at any size.
- **Apple Watch.** Type, scribble, dictate or pick an emoji on the watch (or type on the iPhone when it offers), and it fills the watch's screen in the look set on your iPhone. *Send to Watch* on the iPhone's Advanced page sends the text you have there.
- **iPhone Duo.** The layout follows whichever screen is in use. Stood half open, the text sits above the fold (iOS 27.1 or later).
- **Join Devices.** Line up several iPhones, iPads and Macs to show one long banner, moving across all the screens in sync, with letters the same real size on each. No internet needed. Devices join by matching a 6-digit code or with a device name and password, and everything they send each other is encrypted.
- **Shortcuts.** Open the app ready to type, or showing a message, from a Lock Screen or Control Center control, a widget, the app icon's menu, the Action button, Siri or Spotlight. In Spotlight, search for "Show Text", choose it and type your message.
- **Sharp emoji.** Emoji are drawn with a vector emoji font (Twemoji), so they stay crisp at full-screen size. Switch it off in Settings for Apple's emoji.
- **Dark Mode.** A black page with white text, following the system or set to Light or Dark in Settings.
- **Command line and AI agents (Mac).** The `textfullscreen` command shows text, changes the look and exports pictures from Terminal, and its MCP server lets agents such as Claude Code do the same. The app asks you before a tool can control it. See [docs/CLI.md](docs/CLI.md).
- **Saved settings.** Three slots store a full look (font, colours, sizes), plus a Default Settings row.
- **Settings files.** Save your settings to a file. Keep it in iCloud Drive to use on your other devices, or share it by AirDrop. Passwords and device names are never included.
- **Liquid Glass app icon.**

## Download for Mac

Needs macOS 26.1 or later and a Mac with Apple silicon. On an Intel Mac, use [version 1.004](https://github.com/coconut-hkust/TextFullScreen/releases/tag/v1.004), the last release that runs on Intel.

1. Download the **TextFullScreen-v.1.xxx.zip** file (for example `TextFullScreen-v.1.000.zip`) from the [latest release](https://github.com/coconut-hkust/TextFullScreen/releases/latest) and double-click it to unzip.
2. Drag **TextFullScreen** into your **Applications** folder.
3. Open it. macOS says it can't verify the developer, because the app isn't notarized by Apple. Click **Done**.
4. Go to **System Settings → Privacy & Security**, scroll down, and click **Open Anyway** next to TextFullScreen. Enter your Mac password if asked.

You only need to do this once. After that the app opens normally.

On iPhone and iPad, the app isn't on the App Store yet. For now you can build it yourself (see below).

## Requirements for building

- Xcode 27.1 or later
- iOS / iPadOS 26.1 or later, or macOS 26.1 or later. The Apple Watch app needs watchOS 26 or later

## Building it yourself

1. Clone the repo and open `TextFullScreen.xcodeproj` in Xcode.
2. Select the **TextFullScreen** target and open **Signing & Capabilities**.
3. Change **Team** to your own Apple ID or team, and change the **Bundle Identifier** to something unique, for example `com.yourname.TextFullScreen`. Do the same for the **TextFullScreenWidgets** and **TextFullScreenWatch** targets, keeping their endings (`.Widgets` and `.watchkitapp`), and set **WKCompanionAppBundleIdentifier** in the watch target's build settings to the app's new identifier.
4. Pick a run destination (*My Mac*, a simulator, or your connected iPhone or iPad) and press **⌘R**.

With a free Apple ID (Personal Team), apps on an iPhone or iPad stop working after 7 days and need to be run from Xcode again.

## Feedback

Ideas, problems or things you'd like added? Fill in the short [feedback form](https://docs.google.com/forms/d/e/1FAIpQLSedmBLQH6dR3TXbgIk9d6yJqk8UNzXldvfZYBfv9NcqmSQ2CA/viewform). No account needed. You can also open it from the app: **Settings → About → Credits → Send Feedback or Ideas**, or **Help → Send Feedback** on the Mac.

To report a bug with details or screenshots, you can also [open an issue](https://github.com/coconut-hkust/TextFullScreen/issues) on GitHub.

## Licence

[PolyForm Noncommercial 1.0.0](LICENSE.md). You may use, change and share this software for any **noncommercial** purpose. Commercial use is not allowed without separate permission from the author.

The app bundles the Twemoji Mozilla emoji font for sharp emoji. Emoji graphics by [Twemoji](https://github.com/twitter/twemoji) (Twitter), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); font by Mozilla, Apache 2.0. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
