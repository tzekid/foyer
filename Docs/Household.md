# Downloads on a home server

The standard build uses Jellyfin alone. The extra Downloads screen needs a separate service at `/filelist/api/` on the same HTTPS host as Jellyfin. Most servers don’t have this service. If yours doesn’t, leave the defaults alone.

## Using it

On Apple TV, open **Downloads**. On iPhone, use the down arrow at the top of **Watch**. On Mac, use the down arrow beside Settings.

- **Find a title.** Open **Search FileList** to browse recent titles or look up a film, show or IMDb ID. You can also start in the regular Search screen and choose **Search FileList** to reuse the words you typed. Searching your own library doesn’t send that search to FileList.
- **Check the version.** If the server has a matching library copy, try **Open in library** first. For shows with several seasons, choose the season. Check the version, size, source count and space left. The final **Download** action adds it to the server for everyone. Foyer won’t automatically move or remove other titles to make room.
- **Come back to it.** Reopen Downloads to see progress. Once Jellyfin has imported the title, open it in the library. You can leave the screen or close the app while the server works. This doesn’t save a copy on your phone.
- **Cancel or remove.** If your account allows it, select an unfinished download to review cancellation, or open **Storage** and select a removable title. Read which files will be affected. Choosing **Keep** or going back leaves them alone. A deletion can affect everyone on the server. A changed or expired preview requires a fresh review.

If the connection drops during the last step, check Downloads or Storage before trying again. The server may have received the request. A missing Storage control can mean the viewer doesn’t have permission.

## Building the optional client

For people who already run the compatible service. Use it only with a server and proxy you control and titles you have permission to download. The service receives this viewer’s Jellyfin session credential. It must authenticate the viewer and enforce access on each operation.

1. Follow [Setup](Setup.md) through preparing the player. Keep your local configuration outside the checkout.
2. In your private build configuration, set these two user-defined settings for the app target. Replace the example hostname. Omit the scheme, path, port and trailing slash.

   ```xcconfig
   FOYER_FEATURES = FOYER_HOUSEHOLD
   FOYER_HOME_HOST = media.example.org
   ```

3. Use your usual signing settings. For a command-line Mac build with the settings saved in a file, run this from the checkout.

   ```sh
   xcodebuild -project Foyer.xcodeproj -scheme 'Foyer Mac' \
     -destination 'platform=macOS,arch=arm64' \
     -xcconfig "$HOME/Foyer.local.xcconfig" build
   ```

4. Connect to the exact HTTPS root you configured, for example `https://media.example.org`. Other server addresses keep the regular library screens. The configured hostname is readable in this build’s Info.plist. Keep the build private.

## What the service must provide

The service is separate from this project. The client uses the [requests and confirmation rules](../Core/HouseService.swift) and [response formats](../Core/Household.swift). The TV, iPhone and Mac use the same contract. The service handles source accounts and storage. No FileList credentials belong in the app.

On title focus on TV or when you open details on Mac and iPhone, Foyer can load a poster from `image.tmdb.org` or `m.media-amazon.com`. This contacts the image host directly. It gets an image request without your Jellyfin credential. No other website is needed to open a library title.

These controls cover completed imports, server requests, cancellation and removal. Playback during an unfinished download, cloud moves and archiving still require other tools.
