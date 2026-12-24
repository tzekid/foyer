# Foyer

An Apple TV client for a Jellyfin library. This working revision opens a real server with Quick Connect or a password, restores the signed-in viewer, and shows unfinished films and episodes in Watch. Press Down to read about a film or follow an actor into their profile. Back returns to the person you chose.

Select an unfinished film to resume. Pause for the cast, or use Left and Right to look around without moving your place. Select to seek or press Back to cancel. A person’s name opens their profile and any additional photographs supplied by your server. Scene-specific names require exact timing data for your copy. Ordinary Jellyfin credits work without it.

Press Back from deep in a list to reach its section. Move left or right to switch sections. Films keeps your poster in place and shows the description beside it. Move up from the first row to sort, narrow the list or jump to a letter. Search by title, actor, year or genre. A person’s profile links to the films in your library.

## Running this revision

Open `Foyer.xcodeproj` on an Apple silicon Mac with Xcode 27.3. Choose the **Foyer** scheme, pick an Apple TV simulator running tvOS 26 or later, and press Run. Enter your Jellyfin address. Enter the TV’s code in Jellyfin’s Quick Connect settings on a second device. You can also choose **Use a password**.

A server address can include a folder. HTTPS is the default for public servers. A private IP address can use HTTP after you confirm the unencrypted connection. Keep that option for a trusted network.

## Work in progress

This is a working revision of the new TV client. The player, interruption recovery and scene timing format are in development. The full episode navigator and other Apple devices follow. Keep your current installation. The existing site and its screenshots describe the earlier build.

Shared Swift models live in [Core](Core) and the TV interface in [TV](TV). Run `Proof/check` with the pinned Lean toolchain to check the source rules and compare all generated decisions with Swift. [The Xcode project specification](project.yml) pins the video engine. Its [license notices](Licenses/Readme.txt) travel with the app.
