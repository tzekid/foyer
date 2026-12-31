# Foyer

**Watch your Jellyfin library on Apple TV, iPhone and Mac.** Start a film on the sofa, pick it up on your phone, or follow a familiar face to their other films on your server.

[Build Foyer](#build-foyer) · [See the app](https://foyer.plosca.ru/) · [How playback works](Docs/Architecture.md)

![Foyer on Apple TV. Thirteen favorite films, with Tears of Steel selected and its story beside the posters.](Docs/Films.jpg)

On Apple TV, press **Back** from deep in a list to reach the sections. Move left or right, then come back to the poster you left. During a film, hold an arrow to scan. The picture and time move together. **Select** takes you there. **Back** keeps your place.

Open a show and choose **Shuffle episodes**. See the first pick and what comes next before you press Play. Episodes already in progress and an established next episode stay out of the mix. Your usual place in the series stays on this device.

## Build Foyer

This is a **source preview**. You need a Mac with Xcode, a Jellyfin server and a login. There’s no App Store download yet. The easiest first run is on the Mac itself.

1. [Download the source](https://github.com/tzekid/foyer/archive/refs/heads/master.zip) and unzip it. Open Terminal, type `cd ` with a space, drag the unzipped folder into the window and press Return.
2. Run these two lines. The first prepares the video engine. Let it finish before opening Xcode.

```sh
bash Tools/prepare
open Foyer.xcodeproj
```

3. In Xcode choose **Foyer Mac → My Mac**, **Foyer → Apple TV**, or **Foyer iPhone → iPhone**. You can also choose a simulator. For a physical phone or TV, [pair the device and choose your signing team](Docs/Setup.md#on-a-tv-or-iphone). Press **⌘R**.
4. Open **Foyer Cinema**, enter the address you use for Jellyfin and confirm the code on a signed-in device under **Settings → Quick Connect**. You can also choose **Use a password**.

[Setup, system requirements and troubleshooting](Docs/Setup.md)

<details>
<summary>Want a coding assistant to set it up?</summary>

> Open https://github.com/tzekid/foyer and follow Docs/Setup.md. Check my Mac and Xcode, prepare the player and run the Foyer Mac scheme first. Show me where to enter my own Jellyfin address. Leave passwords and pairing codes to me.

</details>

**Going offline?** [Save a film, the next few episodes or a whole season](Docs/Setup.md#watch-offline) on iPhone or Mac. The down arrow on Watch shows what’s ready to play without a connection.

## A closer look

![Foyer on Mac. Open a film to read the story, see its cast and choose how to play it.](Docs/Watch.jpg)

**On Mac**, use the arrow keys to preview titles on Watch. Press Return for details or ⌘[ to go back. Type ⌘F to search, then press ↓ to move into the results. During playback, use [the keyboard](Docs/Setup.md#watch-on-mac) to skip, mute or go full screen.

**On iPhone**, swipe through the cards under the current film. Tap a title to expand it on Watch and see the story and time left. Tap **Play** or **Resume** when you’re ready. Choose a season, jump to an episode or read about it before playing. Tap a cast member to see their other films on your server. Or use [TV Remote](Docs/Setup.md#use-your-iphone-as-a-remote) to pause, skip, seek or stop a video on Apple TV. Open Cast on the phone to look up an actor while the film keeps playing.

| Apple TV | iPhone |
| --- | --- |
| ![Hold Right for a row of preview frames and a timestamp above the timeline.](Docs/Scrub.jpg) | <img src="Docs/Preview.jpg" width="205" alt="Looking up a cast member while the film is paused on an iPhone."> |

These are native app captures from a local Jellyfin demo library. The iPhone example uses hand-timed credits for one cut of *Tears of Steel*.

[Film and artwork credits](Docs/Credits.md)

## Before switching

Foyer plays the original file, including an HTTP link in a `.strm` entry when Jellyfin can serve it directly. If a title needs server conversion, keep another player handy. It uses ordinary Jellyfin credits. Identifying people at a particular second requires a [timing sheet in that exact cut](Docs/SceneCredits.md).

Narrow your search to unwatched films in a genre, or switch to **People** to find [actors and directors in your library](Docs/Setup.md#find-a-title-or-a-person).

The standard build uses Jellyfin alone. If you already run a compatible server extension, a [private build can also search FileList, queue downloads and manage storage](Docs/Household.md).

[Start a title from your phone or Mac](Docs/Setup.md#start-a-title-from-your-phone-or-mac) by turning on **Start and control** in the TV app. The default is Off.

To try this alongside the [earlier household app](https://github.com/tzekid/foyer/tree/a604fa1a3a797c836e17edd578afd67038b762ae) or the [previous TV preview](https://github.com/tzekid/foyer/tree/1ab07b4ea45b5667af0dd1d06904147bece8d668), use a separate bundle identifier.

## Inside the app

UIKit handles remote focus on tvOS. SwiftUI handles touch and keyboard input. All three use a shared Swift 6 playback path with AetherEngine and FFmpeg. The player waits for a new picture after a seek before it writes a new position to Jellyfin. Small playback decisions are proved in Lean and emitted as Swift.

[Architecture and tradeoffs](Docs/Architecture.md) · [Playback decisions](Proof/Decisions.lean) · [Third-party notices](Licenses/Readme.txt)
