# Foyer

An Apple TV client for a Jellyfin library. This working revision opens a real server with Quick Connect or a password, restores the signed-in viewer, and shows unfinished films and episodes in Watch. Press Down to read about a film or follow an actor into their profile. Back returns to the person you chose.

## Running this revision

Open `Foyer.xcodeproj` on an Apple silicon Mac with Xcode 27.3. Choose the **Foyer** scheme, pick an Apple TV simulator running tvOS 26 or later, and press Run. Enter your Jellyfin address. On the TV, enter the code in Jellyfin’s Quick Connect settings on a second device. You can also choose **Use a password**.

A server address can include a folder. HTTPS is the default for public servers. A private IP address can use HTTP after you confirm the unencrypted connection. Keep that option for a trusted network.

## Work in progress

This is the first navigation milestone of a fresh implementation. Opening a title currently goes to its information page. Playback, browsing the full library and the other Apple devices follow. Keep your current installation. The existing site and its screenshots describe the earlier build.

Shared Swift models live in [Core](Core) and the TV interface in [TV](TV). [The generated Xcode project](project.yml) pins the video engine. Its [license notices](Licenses/Readme.txt) travel with the app.
