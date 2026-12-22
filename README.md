# Foyer · Jellyfin for Apple TV

Press Play to pick up a film where you left off. Tonight keeps six choices beside the artwork, with the time left on each film you’ve started. If someone else has the remote, find the next episode on your iPhone and send it to the TV.

![Tonight in Foyer, showing Charge, the time left and four films in progress](Docs/Screens/Home.jpg)

**[Try it on a Mac](#try-it-on-a-mac)** · **[Install on Apple TV](Docs/Install.md)** · **[How it works](Docs/Engineering.md)**

Foyer runs on tvOS 26 or later. You build it with Xcode and connect it to your own Jellyfin server over HTTPS. There’s no App Store download or bundled video service.

## Try it on a Mac

1. [Download the source](https://github.com/tzekid/foyer/archive/refs/heads/main.zip), unzip it and open **Foyer.xcodeproj** in Xcode. Give the first download of the playback libraries time to finish.
2. Choose **Foyer** next to the Run button. Pick an **Apple TV simulator**, then click **Run**. For a physical TV, follow the [pairing and signing guide](Docs/Install.md) first.
3. Enter your Jellyfin server address. Choose **Quick Connect**, then go to **Profile → Quick Connect** in a Jellyfin app where you’re signed in and enter the TV code. A username and password also work.

If you use a coding assistant, open the repository with it and ask *“Read Docs/Install.md, check my Xcode setup and run Foyer in the Apple TV simulator. Leave sign-in to me.”*

## With the remote in hand

| To… | Press… |
| --- | --- |
| See what’s next on Tonight | Down to enter the list, then Up or Down to browse |
| Start or resume the highlighted film | Play/Pause |
| Read about it or pick an episode | The centre button |
| Jump from Tonight to Find | Right, even halfway down the list |
| Browse all your movies | Open Library → Movies. Use all four directions to move between posters |
| Go back to the same poster | Back from the movie’s details |
| Change audio, subtitles or playback speed | Down during playback |
| Return to the top tabs | Back from a section’s main screen |

| Resume or start over | Browse the library |
| --- | --- |
| [![Charge with resume and start-over controls](Docs/Screens/Title.jpg)](Docs/Screens/Title.jpg) | [![Foyer’s Movies screen with seven films and sorting controls](Docs/Screens/Library.jpg)](Docs/Screens/Library.jpg) |

These are tvOS simulator captures of the running client. The demo library uses [Blender Open Movies](Docs/Screens/CREDITS.md) with sample watch progress.

## Bring your iPhone

Build **FoyerRemote** on an iPhone running iOS 26 or later. Sign into the same server, open Foyer on the TV, then select that TV on the phone. You can search, start playback, scrub, pause and change tracks while the film stays on screen. Tap skip several times to send the combined jump. [Set up the phone and pair a TV](Docs/Install.md#use-the-iphone-remote).

<details>
<summary>See the iPhone remote during playback</summary>

<img src="Docs/Screens/Remote.jpg" alt="Foyer Remote paused 21 seconds into the test video, with audio and subtitle choices under the playback controls" width="290">

Captured during the [two-device test](Docs/Engineering.md#run-the-workflows). The test generates its own video and cover art.

</details>

## Inside the project

The TV and phone are native Swift apps. Jellyfin handles sessions, permissions and watch history. [Engineering notes](Docs/Engineering.md) trace a remote press through the player, explain the C23 experiments, and show how to reproduce a two-device test with a disposable Jellyfin server.

A standard Jellyfin server supports browsing and playback. FileList, Downloads and Storage appear only on installations with the additional server integration. That service and its credentials are outside this repository.
