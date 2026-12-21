# Foyer

Watch your Jellyfin library on Apple TV. Press Play on a film to resume, open a series to pick an episode, or use your iPhone to find something while the TV keeps playing.

Foyer is a personal project you build from source. You need a Mac with Xcode, an Apple TV running tvOS 26 or later, and a Jellyfin server you can reach over HTTPS. The iPhone remote is optional.

## Get it on your TV

1. Download [the source](https://github.com/tzekid/foyer/archive/refs/heads/main.zip), unzip it and open `Foyer.xcodeproj`. Let Xcode finish fetching the packages.
2. Select **Foyer** and an Apple TV simulator. Press **Run**. Enter your server address and sign in. With Quick Connect, enter the code from the TV in the Jellyfin app where you’re already signed in.
3. For a real TV, open **Settings → Remotes and Devices → Remote App and Devices** on Apple TV. On the same network, open **Window → Devices and Simulators** in Xcode and pair the TV.
4. Sign Foyer and its Top Shelf extension with your own Apple development team. Use a unique bundle identifier and the same App Group in both targets. The full build uses App Groups, HomeKit and Group Activities, so check that your team supports them. Select your Apple TV as the destination and press **Run**.

For the phone, select **FoyerRemote**, sign it with your team, and run it on an iPhone with iOS 26 or later. Sign into the same server and choose the TV.

## Working on Foyer

SwiftUI handles browsing. The playback surface uses MPVUI, Jellyfin negotiates the stream, and the phone communicates through Jellyfin sessions. [Markers](Markers) matches recurring audio segments. [Pilot](Pilot) is a separate C23 and FFmpeg playback experiment.

Use `Tools/test-local.sh` for the disposable Jellyfin lab and `Tools/test-local.sh --handoff` to include the iPhone. The lab needs Podman, Python 3, FFmpeg and the Xcode simulator runtimes. See [the script](Tools/test-local.sh) for version and connection overrides.

The public client works with a regular Jellyfin server. The optional download and storage controls require an additional same-origin service. The private server installation is separate.
