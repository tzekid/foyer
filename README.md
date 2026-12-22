# Foyer · Jellyfin for Apple TV

Foyer is a native Apple TV player for your Jellyfin library, with an optional iPhone remote. **Tonight** keeps six choices beside the artwork. See how much time is left, then press Play to pick up where you stopped.

![Tonight showing Charge and six films from the demo library](Docs/Screens/Home.jpg)

**[Try it on a Mac](#try-it-on-a-mac)** · **[Install on Apple TV](Docs/Install.md)** · **[Connect an iPhone](Docs/Install.md#use-the-iphone-remote)** · **[How it works](Docs/Engineering.md)**

You build Foyer in Xcode. You’ll need a Mac, tvOS 26 or later and your own Jellyfin server with an HTTPS address. For a physical TV, check [signing and app capabilities](Docs/Install.md#prepare-a-copy-for-your-devices) first.

## With the remote in hand

| Resume or start over | Browse your library |
| --- | --- |
| [![Charge with Resume and Start Over controls](Docs/Screens/Title.jpg)](Docs/Screens/Title.jpg) | [![Seven Blender films in the Movies grid](Docs/Screens/Library.jpg)](Docs/Screens/Library.jpg) |

- **Find a title.** Press Right anywhere in Tonight to search. Choose **Episodes** when you remember an episode name. Movie and series matches get their own list.
- **Keep your place.** Open a movie and press Back to return to the same poster. Long seasons open at the episode you can resume.
- **Adjust playback.** Press Down to switch tracks, change subtitles or choose streaming quality. On servers with Trickplay images, the preview follows the time you’re seeking to.
- **Shuffle a show.** Choose Shuffle on a series or season. During an episode, open **Down → Up Next** to change the order without restarting it.

![The playback menu open during Big Buck Bunny](Docs/Screens/Player.jpg)

These TV screenshots come from the tvOS simulator running Foyer with [Blender Open Movies](Docs/Screens/CREDITS.md) and sample watch progress.

## Try it on a Mac

1. [Download the source](https://github.com/tzekid/foyer/archive/refs/heads/main.zip), unzip it and open **Foyer.xcodeproj**. Let Xcode finish downloading the playback libraries.
2. Choose **Foyer** next to the Run button. Pick an **Apple TV simulator** and click **Run**.
3. Enter your server address. Choose **Quick Connect**, then enter the TV code under **Profile → Quick Connect** in a Jellyfin app where you’re already signed in. Your username and password also work.

For a real TV, follow the [pairing and installation guide](Docs/Install.md). The project has been tested with Xcode 27.3 and Jellyfin 12.3.0.

<details>
<summary>Using Git or a coding assistant?</summary>

```sh
git clone https://github.com/tzekid/foyer.git
cd foyer
open Foyer.xcodeproj
```

You can ask a coding assistant to *“Read Docs/Install.md, check my Xcode setup and run Foyer in the Apple TV simulator. Leave sign-in to me.”*

</details>

## Bring your iPhone

[Install Foyer Remote](Docs/Install.md#use-the-iphone-remote) on an iPhone running iOS 26 or later. You can scan the TV’s Quick Connect code to approve sign-in. Choose the TV on the phone to search, start the next episode, pause or change tracks. Several quick taps on skip send one combined jump.

<details>
<summary>See the phone during playback</summary>

<img src="Docs/Screens/Remote.jpg" alt="Foyer Remote paused 21 seconds into the test video, with audio and subtitle choices below the playback controls" width="290">

Captured during the [two-device test](Docs/Engineering.md#run-the-workflows), which generates its own video and cover art.

</details>

## How it works

The Swift 6 apps use SwiftUI for most screens. UIKit keeps a stable selection as long lists grow. The TV uses mpv to play formats including MKV, MP4 and AVI. Jellyfin manages profiles, permissions and watch history.

A standard Jellyfin server is enough to watch your library. To [request a movie or season](Docs/Install.md#request-a-movie-or-season), connect a Seerr account. FileList, Downloads, Storage and Archived use a [private server integration](Docs/Engineering.md#service-boundary) that isn’t included here.

[Engineering notes](Docs/Engineering.md) trace a seek from the remote to the server, explain the C23 experiments and show how to run the silent test suite with a disposable Jellyfin server.
