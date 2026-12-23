# Install the TV preview

You need a Mac with Xcode, an Apple TV with tvOS 26 or later and your own Jellyfin login. The simulator build requires an Apple silicon Mac. Ask whoever manages the server for its web address. The preview was built with Xcode 27.3 and exercised in the tvOS 26.4 simulator with Jellyfin 12.3. Physical TV playback is still unverified.

**Already using Foyer?** Keep the earlier app if you use episode shuffle, the iPhone remote, Top Shelf or personal server tools. Give this preview a different bundle identifier in step 3. To reinstall the earlier app, [use the earlier source and instructions](../README.md#before-switching).

## On an Apple TV

1. Download the [ZIP](https://github.com/tzekid/foyer/archive/refs/heads/master.zip), unzip it, open `Foyer.xcodeproj` and let Xcode resolve packages.
2. Put the Mac and Apple TV on the same local network with IPv6 enabled. On the TV, open **Settings → Remotes and Devices → Remote App and Devices** and leave it open. On the Mac, choose **Xcode → Open Developer Tool → [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub)**. Click **+ → Pair Nearby Device…**, choose Apple TV and follow the code prompt. If the TV is already paired, skip this step.
3. Sign in under **Xcode → Settings → Accounts** if needed. Select the blue **Foyer** project and the **Foyer** app target. Under **Signing & Capabilities** select your team, enable automatic signing and replace the example bundle identifier with a unique one. Keep that identifier for future updates.
4. Choose the **Foyer** scheme and the TV as the destination, then Run. Xcode starts the app. On the TV’s Home Screen, look for **Foyer Preview**.

With a free [Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account/), the app needs to be reinstalled every seven days. Run the project again with the same team and bundle identifier. A Personal Team can install up to three apps on each device.

## Connect

Use the server’s base address, including any path prefix. For instance, enter `https://media.example.org/jellyfin` if that is where the web interface starts. Use the final address because Foyer declines redirects for account and library requests. The player can follow media redirects. Prefer HTTPS with a trusted certificate. At home, enter the server’s numeric private IPv4 address and port, for example `192.168.1.10:8096`. Foyer asks before connecting over HTTP. For a secure server on a custom port, include `https://` explicitly. Local hostnames need HTTPS. Unencrypted connections can expose your credentials and viewing activity. Do not send them over untrusted networks.

[Quick Connect](https://jellyfin.org/docs/general/server/quick-connect/) requires a second device already signed in to the server. If it is disabled or the code expires, choose **Use name and password**. Back returns to the server address.

Before deleting Foyer or giving someone else access to your TV, open your profile. Move to the sign-out control beside your name and confirm **Sign out**. This removes the saved login and asks Jellyfin to end the session. Deleting and reinstalling the app alone kept the login in our simulator.

Foyer keeps sign-in tokens in Keychain and remembers pending progress locally. It requests metadata, artwork, media and playback updates from the server you enter. Foyer adds no analytics service. The server and its operator can see activity. Use a separate test profile if you want to avoid changing watch history. Two installations signed into the same profile share history.

## Playback

Foyer asks Jellyfin for an original video file. It does not request server conversion in this preview. A connection that cannot sustain the file’s bitrate may stall. A file without reliable duration or seek information can play with jumping disabled. Audio and subtitle choices depend on the source.

If a video stops early, try again from the last confirmed position. If Foyer asks where to continue, choose **This TV** for the place you reached here. The other option is **Jellyfin** for the place on the server, or **Start over** if the server has no saved time. Even a few seconds’ difference can trigger the question in this preview.

Jellyfin may start a video from the beginning if you left near the start, during the credits or partway through a short clip. A film you finished offline may still appear unfinished. You can mark it watched in Jellyfin.

Use **Search** for a series, film or episode title. **Sort & filter** in Films and Shows offers recent additions, release year and favorites. Press Select on a result for details or Play/Pause for direct playback.

## If something goes wrong

- **Can’t find the server** — Open the same address in a browser on the local network. Check the port, the reverse proxy path and the server certificate.
- **No titles** — Check that this Jellyfin user can see at least one video library in the web client. Try Refresh after a scan.
- **Build or signing failed** — Check the selected team, bundle identifier, Xcode platform downloads and the first error in the build log. A simulator can build without a device profile.

When reporting a problem, include the app build, platform, remote actions and what happened. Remove the server address, account details, paths, codes and media names from logs or screenshots before posting.
