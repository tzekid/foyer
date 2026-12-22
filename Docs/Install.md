# Put Foyer on an Apple TV

You need a Mac with Xcode, an Apple TV running tvOS 26 or later and the HTTPS address of a Jellyfin server you can already sign into. The phone app is optional.

If you just want to try the interface, [start with the simulator](../README.md#try-it-on-a-mac). This project was built with Xcode 27.3. In **Xcode → Settings → Components**, install tvOS support if you can’t choose an Apple TV as a destination.

## Prepare a copy for your devices

Apple needs an app identifier unique to your signing team. The TV app and the small extension that shows titles on the Apple TV Home Screen use a shared App Group. The following command updates both, along with the iPhone app and the project settings.

1. [Download and unzip Foyer](https://github.com/tzekid/foyer/archive/refs/heads/main.zip). In Finder, select the unzipped folder. Use **Services → New Terminal at Folder** from the context menu.
2. In the command below, replace `yourname` with a unique name using letters and numbers. Run it once in the new copy. Keep the same name when updating so your devices recognise the app.

```sh
python3 Tools/set-identity.py me.yourname.foyer
open Foyer.xcodeproj
```

3. Sign into Xcode under **Settings → Accounts**. Choose the blue Foyer project, select each of **Foyer** and **FoyerShelf**, and open **Signing & Capabilities**. Turn on automatic signing and choose the same team for both targets. Check that the App Group shown in both is `group.me.yourname.foyer` with your chosen name.
4. The full TV build uses App Groups, HomeKit, Group Activities and user management. Check [Apple’s tvOS capability table](https://developer.apple.com/help/account/reference/supported-capabilities-tvos) for your membership. If Xcode reports that your team can’t provision a capability, use the simulator or a team that supports the listed capabilities.

## Pair and install

1. Connect the Mac and Apple TV to the same network. Leave **Settings → Remotes and Devices → Remote App and Devices** open on the TV.
2. In Xcode, open [Device Hub](https://developer.apple.com/documentation/xcode/managing-your-simulated-and-physical-devices-in-device-hub), select your Apple TV, choose **Pair** and enter the code on the TV. If prompted to enable Developer Mode on the TV, follow the instructions there.
3. Choose the **Foyer** scheme and your physical TV as the destination. Click **Run**. The first build also downloads the pinned Swift packages.
4. In Foyer enter the address you use for Jellyfin, including any path prefix. For instance, if you open `https://media.example.org/jellyfin/web/index.html`, enter `https://media.example.org/jellyfin`.
5. Choose **Quick Connect** and use your existing Jellyfin session to [approve the code](https://jellyfin.org/docs/general/server/quick-connect/). You can also choose **Username and password**. Sign-in belongs in the app. Keep passwords and Quick Connect codes out of Terminal and chat.

When the library appears, press Down to highlight a movie. Press Play/Pause to watch. To switch accounts, select the name at the top right. Back from the profile chooser keeps the current account.

For updates, repeat the Run step with the original team and identifiers. Development installs need to be signed again when their profiles expire.

## Use the iPhone remote

1. Connect your iPhone to Xcode, choose the **FoyerRemote** target, select the same signing team and run the **FoyerRemote** scheme on the phone.
2. Sign into Jellyfin. To sign in a new TV, use the QR code on its Quick Connect screen and review the request on the phone.
3. Open Foyer on Apple TV and choose the TV on the phone. If it’s missing, check the server address, active profile and that the TV app is still open. Jellyfin controls which sessions that profile may operate.

## Request a movie or season

If your household uses Seerr, you can request a title that’s missing from Jellyfin.

1. In Foyer, open **Settings → Services & Safety → Connect Seerr**. Enter the HTTPS address and the email and password for a local Seerr account.
2. In **Find**, select **Request via Seerr** to browse, or search for a title first. For a series, choose a season. Foyer shows which ones you have and which are already requested.
3. Review the title and season before you confirm. If you lose the connection while sending a request, check its status before trying again.

## If you get stuck

| What you see | First thing to check |
| --- | --- |
| Only simulators appear | Keep the pairing page open on the TV and check that Device Hub shows the physical device as paired. |
| Xcode can’t register the identifier | Check that you set a unique name in a fresh copy. Both TV targets need the same team and App Group. |
| The server address fails | Test the same HTTPS address on the same network. Check the certificate and any path prefix. |
| No Quick Connect option in Jellyfin | Use the username and password option or ask the server owner to enable Quick Connect. |
| No Downloads tab | A standard Jellyfin installation doesn’t supply the FileList and storage service. There’s nothing to enable in the TV app alone. |
