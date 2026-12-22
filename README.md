# Foyer · Jellyfin for Apple TV

Foyer is a native Apple TV player for your Jellyfin library. Press Play to resume a film, or search for an episode by name when you’ve forgotten the season.

[**See the TV screens**](https://foyer.plosca.ru/) · [Try it on a Mac](#try-it-on-a-mac) · [Install on Apple TV](Docs/Install.md) · [Engineering notes](Docs/Engineering.md)

![Tonight shows six films and the time left in Charge](Docs/Screens/Home.jpg)

You build Foyer from source in Xcode. You’ll need a Mac and a Jellyfin account on a server you can reach over HTTPS.

| Device | What you need |
| --- | --- |
| [Apple TV simulator](#try-it-on-a-mac) | Xcode with the tvOS 26 simulator or later. No physical TV required. |
| [Apple TV](Docs/Install.md#prepare-a-copy-for-your-devices) | tvOS 26 or later and an Apple Developer team with App Groups, HomeKit, Group Activities and user management. Sign Foyer and FoyerShelf. |
| [Optional iPhone remote](Docs/Install.md#use-the-iphone-remote) | iOS 26 or later. Build the **FoyerRemote** scheme and sign in to the same server. |

## Try it on a Mac

1. [Download the source ZIP](https://github.com/tzekid/foyer/archive/refs/heads/main.zip), unzip it and open **Foyer.xcodeproj**. Let Xcode download the playback libraries.
2. Choose the **Foyer** scheme, pick an **Apple TV simulator** and click **Run**. Missing the simulator? In Xcode, open **Settings → Components** and install tvOS support.
3. Enter your server address. Choose **Quick Connect**, then enter the TV code under **Profile → Quick Connect** in a Jellyfin app where you’re already signed in. Your username and password also work.

For a real TV, [set up signing and pair the device](Docs/Install.md). The project has been tested with Xcode 27.3 and Jellyfin 12.3.0.

<details>
<summary>Using Git or a coding assistant?</summary>

```sh
git clone https://github.com/tzekid/foyer.git
cd foyer
open Foyer.xcodeproj
```

You can ask a coding assistant to *“Read Docs/Install.md, check my Xcode setup and run Foyer in the Apple TV simulator. Leave sign-in to me.”*

</details>

## Find a scene without losing your place

When your server provides Trickplay images, the preview and time move together. Press Select to jump or Back to stay where you were. Here the film is paused at 0:02 and the preview shows 0:21.

![Foyer on Apple TV previewing Big Buck Bunny at 21 seconds while playback stays at two seconds](Docs/Screens/Seek.jpg)

- **Tonight** shows six choices at once. Press Right to go to Find, even from deep in the list.
- **[Library](Docs/Screens/Library.jpg)** keeps two full rows of posters in view. Press Back after opening a movie to return to its poster.
- **During playback**, press Down to change tracks, adjust subtitle timing or set a sleep timer.
- **Shuffle episodes** sits one press to the right of Play or Resume on a show. Choose **Shuffle Season 2** beside the season picker to stay in that season. During playback, open **Down → Up Next** to see the order or switch shuffle off without restarting.

## Use your iPhone as a remote

[Set up Foyer Remote](Docs/Install.md#use-the-iphone-remote) to search your library, pause a film or change tracks while the picture stays on the TV. Scan the Quick Connect code to approve a new TV sign-in. Choose the Apple TV in the phone app. Jellyfin controls which sessions your profile can operate.

<img width="218" src="Docs/Screens/Remote.jpg" alt="Foyer Remote paused during the two-device test, with audio and subtitle choices beneath the playback controls">

The phone shows the sample video from the [two-device test](Docs/Engineering.md#run-the-workflows).

## How it works

The TV and phone apps use Swift 6. The TV uses SwiftUI for most screens and UIKit for long lists. Foyer uses libmpv to play formats including MKV, MP4 and AVI. The [C23 and FFmpeg player experiment](Pilot/RESULTS.md) runs separately.

| What to look for | Where to start |
| --- | --- |
| Return to the same poster as more titles load | [UIKit focus and item identity](App/PosterGrid.swift) · [Remote navigation tests](UITests/DownloadsJourney.swift) |
| Preview a seek without changing watch history | [Remote controls](App/TheatrePlayerState.swift) · [Playback state](Core/Session.swift) · [Progress reporting](Core/Service.swift) |
| Match Jellyfin tracks to player streams when IDs differ | [C23 track selection](Core/Tracks.c) |
| Find recurring intros across episodes | [Audio fingerprints in Swift and C23](Markers/) |
| Exercise playback and phone handoff in isolation | [Disposable Jellyfin lab](Tools/test-local.sh) · [Run the workflows](Docs/Engineering.md#run-the-workflows) |

Standard Jellyfin is enough to watch your library. [Requests](Docs/Install.md#request-a-movie-or-season) use a separate Seerr account. FileList, Downloads, Storage and Archived depend on a [private server integration](Docs/Engineering.md#service-boundary) that isn’t included here.

The TV screenshots use [Blender Open Movies](Docs/Screens/CREDITS.md) and sample watch progress.
