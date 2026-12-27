# Downloads on a home server

The standard build uses Jellyfin alone. The extra Downloads screen needs a separate service at `/filelist/api/` on the same HTTPS host as Jellyfin. Most servers don’t have this service. If yours doesn’t, leave the defaults alone.

## Using it

On Apple TV, open **Downloads**. On iPhone, use the down arrow at the top of **Watch**. On Mac, use the down arrow beside Settings.

### Find a film or show

Choose **FileList** in Search. It keeps the words you typed. Foyer sends those words to the service only when you use FileList. Move through the results on Apple TV, use ↑ and ↓ on Mac or tap a title on iPhone to preview it. You’ll see artwork, a synopsis and a rating when available. Choose **View versions** on iPhone, press Return on Mac or select the title on Apple TV. If it’s already in your library, you can open it there.

If a search expires while you browse, choose **Refresh results** to start again with the same search.

For a show with several seasons, choose a season first. Compare the picture quality, size, source count and space left. In FileList, **Download** starts a request for the server. Foyer won’t move or remove other titles to make room. You can close the app while the server works. Reopen Downloads to check progress or review a cancellation. A linked file needs to finish downloading before you can play it.

To take a finished title with you, open the film or episode in your library and [download a device copy](Setup.md#watch-offline). The down arrow opens local copies on iPhone and Mac. The drive icon opens server downloads. Removing a local copy leaves the server file alone.

### Make room

Open **Downloads** and choose **On server** to see transfers and stored titles. Use the amount available for downloads when choosing a version. The server keeps some of its free space in reserve. Select a series to see its seasons. The size of the series already includes them. Check which season or series you’ve chosen before you confirm.

The server checks the exact file size when you request a download. If it needs more space than the estimate and you can manage files, choose **Make space**. Review a title before deciding whether to remove it. Foyer checks the available space again when you return to your original version. You decide when to start the download.

For a film or show in your library, choose **Options** on Apple TV or **Manage on server** on iPhone or Mac. In **Downloads** on iPhone, tap a finished title to open its library page or tap **…** beside it to manage the files.

- **Pin on server** keeps a title out of automatic archiving. Unpin it before moving or removing it.
- **Archive** moves a copy to a configured destination. After verification, the server can free the space. Open **Archive** in Downloads and choose a title to restore it. A backup can exist while the title is still on the server.
- **Remove from server** deletes the selected files for everyone. Check the title, year, scope and backup information before you confirm. **Keep** or Back leaves the files alone.

If the connection drops during confirmation, check Downloads before trying again. The server may have received the request. Some controls depend on the viewer’s permissions and the archive providers on the server.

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

When you browse FileList or open details, Foyer can load a poster from `image.tmdb.org` or `m.media-amazon.com`. This contacts the image host directly. It gets an image request without your Jellyfin credential. No other website is needed to open a library title.

For HTTP library sources, `tv/source` must distinguish an unmanaged link from a transfer that hasn’t finished. The app asks for status alone. If the check fails, wait for the service or try another version. An incomplete file can start playing and still freeze when you jump ahead.

The service can link a finished download to an entry in `storage?view=tv` by returning an exact `available.storage_id` for that viewer. Management uses the library item’s storage identity at `archive/context`. A title or a filename alone cannot identify the files to remove. The [archive actions](../Core/Archive.swift) also need the service’s provider and restore information.
