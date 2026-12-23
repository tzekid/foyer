# Foyer for Apple TV

Find a film on your Jellyfin server, preview a scene and get back to the exact poster you picked. Foyer keeps two rows of six films in view as you browse. Press Back once to reach the sections, then move left or right.

![Foyer on Apple TV showing four films in Continue watching and the time left in Charge](Docs/Watch.jpg)

**Source preview for tvOS 26.** You need a Mac with Xcode and access to a Jellyfin server. You can try Foyer in a simulator. There is no App Store download yet.

## Try it on your Mac

1. [Download the source](https://github.com/tzekid/foyer/archive/refs/heads/master.zip), unzip it and open `Foyer.xcodeproj`. Xcode downloads the player libraries on first use.
2. Select **Foyer** and an **Apple TV** simulator. Press **Run**. If the simulator is missing, install tvOS in **Xcode → Settings → Components**.
3. Enter the web address of your Jellyfin server. Open your profile in a signed-in Jellyfin app, choose **Quick Connect** and enter the code shown on the TV. You can also use your username and password.

[Install on Apple TV](Docs/Setup.md) · [What the preview can play](Docs/Setup.md#playback) · [How it works](Docs/Architecture.md) · [Development plan](PLAN.md)

## With the remote

| To | Press |
| --- | --- |
| See a film or show | Select its cover |
| Play or resume a video directly | Play/Pause on the cover |
| Change sections from deep in a list | Back, then Left or Right and Down |
| Browse episodes | Down on the show page. A show with one season opens its episodes directly. |
| Find a scene | Pause, then swipe or press Left or Right. Select jumps to the preview. Back cancels. |
| Choose a language | Down during playback when other tracks are available |

![The Films view showing twelve complete posters and the focused film’s title](Docs/Films.jpg)

![The preview and target time over the timeline in Big Buck Bunny](Docs/Preview.jpg)

These are screenshots of Foyer connected to a local Jellyfin test library. The collection contains open film artwork and test clips. The preview shows real playback of *Big Buck Bunny*. [Artwork and film credits](Docs/Credits.md).

## Before switching

This rewrite is an early build. It plays video files directly. The previous iPhone remote, shuffle and personal server tools are outside this first preview. If you rely on them, keep your current installation. The [earlier source and instructions](https://github.com/tzekid/foyer/tree/a604fa1a3a797c836e17edd578afd67038b762ae) remain available.

Foyer is independent of Jellyfin. [Third-party notices](Licenses/Readme.txt) cover the included dependencies. No license has been granted for Foyer’s own source.
