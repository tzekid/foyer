# Run Foyer

You need your own Jellyfin server address and viewer account. Sign in once in a browser to check that you have the right address and can see the titles you expect. A server could look like `https://movies.example.org`, `nas:8096` or `https://example.org/jellyfin`. Leave off the web player’s `/web/index.html` and everything after it.

Foyer is currently distributed as source. This setup uses an Apple silicon Mac, Xcode 27.3 and the platform support for the device you want to use. The project targets macOS 15, iOS 18 and tvOS 26 or newer. The earliest supported OS versions haven’t all been tested.

## Prepare the player once

1. Open Xcode to let it finish installing its tools. Get any missing runtimes under **Xcode → Settings → Components**.
2. [Download the ZIP](https://github.com/tzekid/foyer/archive/refs/heads/master.zip), unzip it and find the folder that contains `Foyer.xcodeproj`. In Terminal type `cd ` followed by a space. Drag the folder from Finder into Terminal and press Return.
3. Run `bash Tools/prepare`. The script downloads the pinned AetherEngine source and restricts its local streaming listener to this device. Wait until it says the engine is ready.
4. Run `open Foyer.xcodeproj`. Give Xcode time to fetch the remaining packages. You don’t need XcodeGen, Lean or a second media server to run the app.

If you prefer Git, use these commands instead.

```sh
git clone https://github.com/tzekid/foyer.git
cd foyer
bash Tools/prepare
open Foyer.xcodeproj
```

| Where to watch | Scheme in Xcode | Choose this destination |
| --- | --- | --- |
| Mac | **Foyer Mac** | My Mac |
| Apple TV | **Foyer** | Your Apple TV or an Apple TV simulator |
| iPhone | **Foyer iPhone** | Your iPhone or an iPhone simulator |

For **My Mac** or a simulator, choose the scheme and press **⌘R**. A local Mac build may only keep the current session. If the sign-in screen offers to remember you, it stores the sign-in in Keychain. Simulator builds are intentionally silent.

### Stay signed in on Mac

If you want Foyer to remember you, select the **FoyerMac** target. Choose your team under **Signing & Capabilities** and set a unique bundle identifier. In **Build Settings** for that target, set **Code Signing Entitlements** to `Tools/MacKeychain.entitlements`. Run again. Choose **Stay signed in** when you connect. Foyer saves the Jellyfin session in its own Keychain group. It never saves your password.

Local builds work without this step. Leave **Code Signing Entitlements** empty for an unsigned local build.

## On a TV or iPhone

You can leave an earlier Foyer installed. Use a different bundle identifier for this preview. Keep that new identifier for later updates so the system can find your saved settings.

1. In **Xcode → Settings → Accounts**, sign in to your Apple Account. Under **Xcode → Open Developer Tool**, open [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub).
2. **Apple TV** — Put the Mac and TV on the same local network. On the TV open **Settings → Remotes and Devices → Remote App and Devices**. In Device Hub choose **+ → Pair Nearby Device**, select the TV and enter its code. Skip pairing if the TV is already listed.
3. **iPhone** — Connect the phone with a cable, unlock it and choose **Trust** if prompted. For either device, follow Xcode’s prompts for [Developer Mode](https://developer.apple.com/documentation/xcode/enabling-developer-mode-on-a-device).
4. Select the blue Foyer project. Under **Targets** select **Foyer** for the TV or **FoyerPhone** for the phone. Under **Signing & Capabilities** select your team and turn on automatic signing. Change the example bundle identifier to a unique one such as `net.yourname.foyer.cinema` or `net.yourname.foyer.phone`. Use a different identifier per platform.
5. Choose the matching scheme and the device. Press **⌘R** when you’re ready for Xcode to open the app on that screen. Look for **Foyer Cinema** on the Home Screen.

A free [Personal Team](https://developer.apple.com/support/compare-memberships/) has short-lived signing profiles. Expect to rebuild and reinstall after seven days. Apple also limits how many devices and apps you can sign this way.

## Connect to Jellyfin

Enter your server address in Foyer. If asked, allow access to the local network. Use HTTPS when possible. Foyer asks before an unencrypted connection. Use that option only on a trusted local network. `localhost` means the device running the app. A TV or phone needs a name or address it can reach.

Open **Settings → Quick Connect** in a Jellyfin client where you’re already signed in. Enter the code displayed in Foyer and authorize it. The library should appear on the new device. If [Quick Connect](https://jellyfin.org/docs/general/server/quick-connect/) is disabled or unavailable, choose **Use a password** in Foyer.

For a first check, start a film, pause it somewhere in the middle and leave playback. Open the same viewer’s library on your other device. Pick the film in Watch and check where it starts. Jellyfin can discard a position very close to the start or end.

## Watch offline

On iPhone or Mac, leave **Stay signed in** on when you connect. Your Jellyfin profile needs playback and download permission without viewing hours.

1. Open a movie or episode and choose **Download to iPhone** or **Download to Mac**. Select the version first. Foyer saves the original quality and audio tracks, so a film can take several gigabytes.
2. For a series, choose **Download episodes**. Pick a season, then take the next few unwatched episodes, select individual ones or choose **All**. The total size appears when Jellyfin provides reliable file sizes. Existing downloads stay as they are.
3. On **Watch**, open the down arrow. **On this iPhone** or **On this Mac** shows the queue. Stay on Wi-Fi. Keep Foyer open unless the iPhone says you can leave. Pausing keeps completed parts if the server can confirm the file is unchanged. Reopen Foyer to recover an interrupted queue. A deliberate pause waits for **Continue**.
4. Look for **Play** or **Resume** before leaving. If the server can’t be reached on launch, your saved videos appear after a brief connection check. When an episode ends, Foyer offers the next saved episode in that season. It stops at gaps.
5. After reconnecting, use **Update Jellyfin** or **Mark watched on Jellyfin** on the download card. Compare the positions and choose which one to keep. Removing a download also removes the progress stored with that file.

Use the card’s **…** menu to remove a download. Your server keeps the original. Signing out, changing viewers or connecting to a different server address clears downloads on this device. If a session expires, sign in again with **Stay signed in** at the same address with the same account. Downloads reappear when Jellyfin confirms access.

Foyer includes embedded subtitles and tries to save supported external tracks. The card tells you if a subtitle file couldn’t be saved. Some servers require a download to restart after an interruption.

Files still arriving on the server, live streams and unverified external links aren’t available for offline viewing. Apple TV streams from Jellyfin. Its server downloads live on the server.

## Pick up a film on iPhone

On **Watch**, tap a card to read about it without starting the video. Swipe across the smaller cards to see more choices. A blue outline marks the film or show in the preview. At larger accessibility text sizes, scroll down instead. Tap **About** for the full page or **Play** or **Resume** to watch. If you hid a title by mistake, tap **Undo** above the tabs.

During playback, tap **Full screen** to ask iOS to turn the picture sideways. Tap **Exit full screen** to turn it back. You can tap the ten-second buttons repeatedly. Closing **Sound and subtitles** continues a film that was playing when you opened the panel. If you paused it first, it stays paused.

## Watch on Mac

On **Watch**, use ← and → to preview another title, or ↑ and ↓ to change rows. Return opens the selected title. From a film’s page, press Return to play or resume. In a series, use ↑ and ↓ to pick an episode, ← and → to change seasons and Return to play the selected episode.

Press ⌘F to search and ↓ to move into results. From the first result, ↑ takes you back to the search field. Use Esc or ⌘[ to return to the previous page.

| During playback | Key |
| --- | --- |
| Pause or resume | Space |
| Skip ten seconds | ← or → |
| Adjust the player’s volume | ↑ or ↓ |
| Mute or unmute Foyer | M |
| Enter or leave full screen | F |
| Close the open panel, leave full screen or return to the title, in that order | Esc |

## Find a title or a person

Try a title, a year or a genre. Use the filter beside the results to narrow the list to a kind of title, a genre or titles you haven’t watched. You can combine them. On Apple TV, pick the genre in the row under Search and use **Filters** for the other choices. Choose **Show results** to apply them. Clearing the filters keeps the words you typed.

For names, choose **People** and then **Actors**, **Directors** or **All people**. Type part of a name, filter by first letter or scroll to the next page. Open a person to see their credits. On Apple TV, choose **In your library** and keep moving down for more. On Mac and iPhone, choose **More credits** at the bottom of the list. Expand a show’s episode list to see individual appearances.

On Apple TV, press Up from the filters to edit the search, then Up again to return to the tabs. On a film or episode, use **Options** to change its watched status or add it to your favorites.

## Use your iPhone as a remote

1. On Apple TV open **Settings → TV remote** in Foyer Cinema. Choose **Playback only** to control a video you start on the TV. Choose **Start and control** to also let another device start a title while the TV is on **Watch**. Other devices signed in as this viewer can use the permission. The default is **Off**.
2. On iPhone, sign in to the same Jellyfin server as the same viewer. For a video already playing, open **Watch** and tap the remote beside Settings. If several TVs are playing, choose one.
3. Check the title, then play, pause, jump ten seconds or drag the timeline to seek. If the TV hasn’t reported a position yet, wait for the jump controls to become available. The timeline also needs the length of the video. Tap **Cast** to look up the people in the title. **Done** closes the remote and leaves the TV playing. **Stop on TV** asks before ending playback.

## Start a title from your phone or Mac

Leave Foyer open on **Watch** on Apple TV with **Start and control** selected. Open a movie or episode on your other device. For an episode, use **About** on the episode you want. Choose the version if there’s more than one, select **Play on TV**, then choose the TV. Foyer opens its copy from Jellyfin at the TV’s saved place.

The iPhone becomes a remote once the TV reports the selected video. If the screen says it hasn’t heard back, look at the TV before trying again. Foyer won’t replace a playing video with a new request. To change titles, stop the first one and return to Watch.

<img src="Remote.jpg" alt="The iPhone remote shows Tears of Steel paused on Apple TV with playback controls and the remaining time." width="260">

If the TV doesn’t appear, check the viewer, the permission and the screen on the TV. Choose **Check again** on the other device. Jellyfin needs a working WebSocket connection. To disable remote control, choose **Off** in **Settings → TV remote**.

## Choose a cut or skip an intro

If a film has two playable versions, open **Versions** on Apple TV or choose a version above Play on iPhone or Mac. Check the name and runtime. A longer cut can have a different resume point.

On Apple TV, press **Down** when the skip prompt appears, then **Select**. On iPhone or Mac, tap or click the prompt. Leave it alone to keep watching. For a different scene, open **Chapters** in the TV playback controls, or scroll to the chapters on the film or episode page on iPhone or Mac.

A skip appears only if Jellyfin supplies timing or an opening chapter has a clear name and a following chapter. [How Jellyfin gets these markers](https://jellyfin.org/docs/general/server/metadata/media-segments/)

## If something goes wrong

| What you see | What to try |
| --- | --- |
| Xcode can’t access AetherEngine | Close the project, run `bash Tools/prepare` in the folder with `Foyer.xcodeproj` and reopen it. The script leaves a different local copy intact. Move it aside first if you intend to use this version. |
| A scheme or device is missing | Check the scheme against the table, install the matching platform in Xcode and check Device Hub. |
| Signing failed | Check your team and bundle identifier on the app target for that device. A simulator can run without a device profile. |
| The server doesn’t answer | Try the exact address in a browser, including port and proxy folder. If it redirects, enter the final Jellyfin server address. Check the certificate and Local Network permission. |
| No films or shows appear | Confirm the same viewer can see a video library in Jellyfin. Check that viewing hours permit access and try again. |
| A title won’t open | Check whether Jellyfin can read the original file and its running time. For a `.strm` entry, the server must be able to read the link. If the file is still arriving, wait for it to finish. Foyer doesn’t request a server transcode. |
| Two resume positions appear | Check both times. Choose the position on this device or the one saved on the server. Foyer asks when an interrupted save and later viewing disagree. |

For a useful problem report, include the app build, device, OS, the buttons you pressed and what happened. Remove private media names, server addresses, file paths, account details and sign-in codes.

[Back to Foyer](../README.md) · [How it works](Architecture.md)
