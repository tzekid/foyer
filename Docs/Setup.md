# Install the TV preview

You need a Mac with Xcode, an Apple TV with tvOS 26 or later and your own Jellyfin login. Ask whoever manages the server for its web address. The preview was built with Xcode 27.3 and exercised in the tvOS 26.4 simulator with Jellyfin 12.3. Physical TV playback is still unverified.

## On an Apple TV

1. Download the [ZIP](https://github.com/tzekid/foyer/archive/refs/heads/master.zip), unzip it, open `Foyer.xcodeproj` and let Xcode resolve packages.
2. On Apple TV, open **Settings → Remotes and Devices → Remote App and Devices**. Keep this screen open. On the Mac, open **Window → Devices and Simulators** in Xcode. Select the TV and follow the pairing instructions. Both devices should be on the same local network.
3. Sign in under **Xcode → Settings → Accounts** if needed. Select the blue **Foyer** project and the **Foyer** app target. Under **Signing & Capabilities** select your team, enable automatic signing and replace the example bundle identifier with a unique one. Use a new identifier if you want to keep an earlier installation. Follow any Developer Mode prompt on the TV.
4. Choose the **Foyer** scheme and the TV as the destination, then Run. Xcode starts the app. A development installation may need to be signed again when its provisioning profile expires.

## Connect

Use the server’s base address, including any path prefix. For instance, enter `https://media.example.org/jellyfin` if that is where the web interface starts. Foyer refuses redirects, so use the final address. HTTPS with a trusted certificate is preferable. A private IPv4 address with explicit HTTP requires a warning and confirmation. Unencrypted connections can expose your credentials and viewing activity. Do not send them over untrusted networks.

Quick Connect requires a second device already signed in to the server. If it is disabled or the code expires, choose **Use name and password**. Back returns to the server address. The profile button opens saved sign-ins. Sign out removes the sign-in from this TV and asks Jellyfin to end the session.

Foyer keeps sign-in tokens in Keychain and remembers pending progress locally. It requests metadata, artwork, media and playback updates from the server you enter. Foyer adds no analytics service. The server and its operator can see activity. Use a separate test profile if you want to avoid changing watch history. Two installations signed into the same profile share history.

## Playback

Foyer asks Jellyfin for an original video file. It does not request server conversion in this preview. A connection that cannot sustain the file’s bitrate may stall. A file without reliable duration or seek information can play with jumping disabled. Audio and subtitle choices depend on the source.

If a video stops early, try again from the last confirmed position. A backed-up server position can differ from a checkpoint on the TV after an interruption. If Foyer offers two positions, choose the one you want. It will not silently replay a stale position on reconnect.

Use **Search** for a series, film or episode title. **Sort & filter** in Films and Shows offers recent additions, release year and favorites. Press Select on a result for details or Play/Pause for direct playback.

## If something goes wrong

- **Can’t find the server** — Open the same address in a browser on the local network. Check the port, the reverse proxy path and the server certificate.
- **No titles** — Check that this Jellyfin user can see at least one video library in the web client. Try Refresh after a scan.
- **Build or signing failed** — Check the selected team, bundle identifier, Xcode platform downloads and the first error in the build log. A simulator can build without a device profile.

When reporting a problem, include the app build, platform, remote actions and what happened. Remove the server address, account details, paths, codes and media names from logs or screenshots before posting.
