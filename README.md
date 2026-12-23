# Foyer for Apple TV

Find a film on your Jellyfin server, preview a scene and get back to the exact poster you picked. The film grid fits two rows of six posters. Press Back once to reach the sections, then move left or right.

![Foyer on Apple TV showing four films in Continue watching and the time left in Charge](Docs/Watch.jpg)

**Source preview for tvOS 26.** To try Foyer in the simulator, you need an Apple silicon Mac with Xcode and access to a Jellyfin server. There is no App Store download.

## Try it on your Mac

1. [Download the source](https://github.com/tzekid/foyer/archive/refs/heads/master.zip), unzip it and open `Foyer.xcodeproj`. Xcode downloads the player libraries on first use.
2. Select **Foyer** and an **Apple TV** simulator. Press **Run**. If the simulator is missing, install tvOS in **Xcode → Settings → Components**.
3. Enter your Jellyfin address. At home it might look like `192.168.1.10:8096`. If a code appears, open your profile in a signed-in Jellyfin app and choose **Quick Connect**. Enter the TV code there, or use your username and password on the TV.

[Install on Apple TV](Docs/Setup.md) · [What the preview can play](Docs/Setup.md#playback) · [How it works](Docs/Architecture.md) · [Development plan](PLAN.md)

## With the remote

| To | Press |
| --- | --- |
| See a film or show | Select its cover |
| Play or resume a video directly | Play/Pause on the cover |
| Change sections from deep in a list | Back, then Left or Right and Down |
| Browse episodes | Down on a show page. A season button appears only if you have a choice. |
| Find a scene | Pause, then swipe or press Left or Right. Select plays from the preview. Back cancels. |
| Choose a language | Down during playback when other tracks are available |

![The Films view showing twelve complete posters and the focused film’s title](Docs/Films.jpg)

![The preview and target time over the timeline in Big Buck Bunny](Docs/Preview.jpg)

These are screenshots of Foyer connected to a local Jellyfin test library. The collection contains open film artwork and test clips. The preview shows real playback of *Big Buck Bunny*. [Artwork and film credits](Docs/Credits.md).

## Before switching

This rewrite is an early build. It plays the original files without asking the server to convert them. Some formats or slow connections may fail. The previous iPhone remote, shuffle and personal server tools are outside this first preview. If you rely on them, keep your current installation. The [earlier source and instructions](https://github.com/tzekid/foyer/tree/a604fa1a3a797c836e17edd578afd67038b762ae) remain available.

Foyer is independent of Jellyfin. [Third-party notices](Licenses/Readme.txt) cover the included dependencies. No license has been granted for Foyer’s own source.
