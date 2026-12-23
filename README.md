# TextFullScreen

Type a word or a few rows of text and the app shows it as big as your screen allows. It's useful as a sign, a message held up across a room, or a moving banner.

Runs on **iPhone, iPad and Mac** from one Xcode project.

## Features

- **Fills the screen.** Text is sized by its drawn glyphs, so it uses as much of the screen as possible. A *Maximum size* setting (80–100%) leaves a margin.
- **Animations.** Pulse, Wave, Bounce, Shake, Reflection (a rippling mirror image) and Rainbow Trail (each word in its own color, with a trail shading into the next word's), on still or moving text.
- **Join Devices.** Line up several iPhones, iPads and Macs to show one long banner, moving across all the screens in sync, with letters the same real size on each. No internet needed. Devices join by matching a 6-digit code or with a device name and password, and everything they send each other is encrypted.

There's plenty more to discover in the app. To control it from Terminal or an AI agent on the Mac, see [docs/CLI.md](docs/CLI.md) or the [Claude Code plugin](plugins/textfullscreen/README.md).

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
- iOS / iPadOS 26.1 or later, or macOS 26.1 or later

## Building it yourself

1. Clone the repo and open `TextFullScreen.xcodeproj` in Xcode.
2. Select the **TextFullScreen** target and open **Signing & Capabilities**.
3. Change **Team** to your own Apple ID or team, and change the **Bundle Identifier** to something unique, for example `com.yourname.TextFullScreen`. Do the same for the **TextFullScreenWidgets** target, keeping its `.Widgets` ending.
4. Pick a run destination (*My Mac*, a simulator, or your connected iPhone or iPad) and press **⌘R**.

With a free Apple ID (Personal Team), apps on an iPhone or iPad stop working after 7 days and need to be run from Xcode again.

## Feedback

Ideas, problems or things you'd like added? Fill in the short [feedback form](https://docs.google.com/forms/d/e/1FAIpQLSedmBLQH6dR3TXbgIk9d6yJqk8UNzXldvfZYBfv9NcqmSQ2CA/viewform). No account needed. You can also open it from the app: **Settings → About → Credits → Send Feedback or Ideas**, or **Help → Send Feedback** on the Mac.

To report a bug with details or screenshots, you can also [open an issue](https://github.com/coconut-hkust/TextFullScreen/issues) on GitHub.

## Licence

[PolyForm Noncommercial 1.0.0](LICENSE.md). You may use, change and share this software for any **noncommercial** purpose. Commercial use is not allowed without separate permission from the author.

The app bundles the Twemoji Mozilla emoji font for sharp emoji. Emoji graphics by [Twemoji](https://github.com/twitter/twemoji) (Twitter), [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/); font by Mozilla, Apache 2.0. See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
