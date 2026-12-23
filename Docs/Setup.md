# Install the TV preview

You need a Mac with Xcode, an Apple TV with tvOS 26 or later and your own Jellyfin login. The simulator build requires an Apple silicon Mac. Ask whoever manages the server for its web address. The preview was built with Xcode 27.3 and exercised in the tvOS 26.4 simulator with Jellyfin 12.3. Physical TV playback is still unverified.

**Already using Foyer?** Keep the earlier app if you use episode shuffle, the iPhone remote, Top Shelf or personal server tools. Give this preview a different bundle identifier in step 3. To reinstall the earlier app, [use the earlier source and instructions](../README.md#before-switching).

## On an Apple TV

1. Download the [ZIP](https://github.com/tzekid/foyer/archive/refs/heads/master.zip), unzip it, open `Foyer.xcodeproj` and let Xcode resolve packages.
2. On Apple TV, open **Settings → Remotes and Devices → Remote App and Devices**. Keep this screen open. On the Mac, open [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub) in Xcode. Earlier Xcode versions call this **Devices and Simulators**. Select the TV and follow the pairing instructions. Both devices should be on the same local network.
3. Sign in under **Xcode → Settings → Accounts** if needed. Select the blue **Foyer** project and the **Foyer** app target. Under **Signing & Capabilities** select your team, enable automatic signing and replace the example bundle identifier with a unique one. Use a new identifier if you want to keep an earlier installation. Follow any Developer Mode prompt on the TV.
4. Choose the **Foyer** scheme and the TV as the destination, then Run. Xcode starts the app.

With a free [Personal Team](https://developer.apple.com/help/account/basics/about-your-developer-account/), the installation expires after seven days. Use the same team and bundle identifier and run the project again to renew it.

## Connect

Use the server’s base address, including any path prefix. For instance, enter `https://media.example.org/jellyfin` if that is where the web interface starts. Use the final address because Foyer declines redirects for account and library requests. The player can follow media redirects. Prefer HTTPS with a trusted certificate. At home, enter the server’s numeric private IPv4 address and port, for example `192.168.1.10:8096`. Foyer asks before connecting over HTTP. For a secure server on a custom port, include `https://` explicitly. Local hostnames need HTTPS. Unencrypted connections can expose your credentials and viewing activity. Do not send them over untrusted networks.

[Quick Connect](https://jellyfin.org/docs/general/server/quick-connect/) requires a second device already signed in to the server. If it is disabled or the code expires, choose **Use name and password**. Back returns to the server address. The profile button opens saved sign-ins. Before deleting Foyer or giving someone else access to your TV, select the exit icon beside your name, then **Sign out**. That removes the saved sign-in and asks Jellyfin to end the session. In the simulator, deleting and reinstalling the app alone kept the sign-in.

Foyer keeps sign-in tokens in Keychain and remembers pending progress locally. It requests metadata, artwork, media and playback updates from the server you enter. Foyer adds no analytics service. The server and its operator can see activity. Use a separate test profile if you want to avoid changing watch history. Two installations signed into the same profile share history.

## Playback

Foyer asks Jellyfin for an original video file. It does not request server conversion in this preview. A connection that cannot sustain the file’s bitrate may stall. A file without reliable duration or seek information can play with jumping disabled. Audio and subtitle choices depend on the source.

If a video stops early, try again from the last confirmed position. After an interruption the TV and Jellyfin may have saved different positions. If Foyer offers both, choose where to resume. Foyer won’t send an old position to Jellyfin just because the TV reconnects. When a video ends while the server is unreachable, Jellyfin may still show it as unfinished. You can mark it watched in Jellyfin.

Use **Search** for a series, film or episode title. **Sort & filter** in Films and Shows offers recent additions, release year and favorites. Press Select on a result for details or Play/Pause for direct playback.

## If something goes wrong

- **Can’t find the server** — Open the same address in a browser on the local network. Check the port, the reverse proxy path and the server certificate.
- **No titles** — Check that this Jellyfin user can see at least one video library in the web client. Try Refresh after a scan.
- **Build or signing failed** — Check the selected team, bundle identifier, Xcode platform downloads and the first error in the build log. A simulator can build without a device profile.

When reporting a problem, include the app build, platform, remote actions and what happened. Remove the server address, account details, paths, codes and media names from logs or screenshots before posting.
