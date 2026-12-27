# Who’s in this scene?

On Apple TV, pause a film or episode and press **Up**. Choose a person to see their role, photo and biography. **Back** returns to the same picture. On Mac or iPhone, open **Cast** in the player.

You can also leave the TV playing. Open [TV Remote](Setup.md#use-your-iphone-as-a-remote) on iPhone and choose **Cast**. The time above the names is the last position Jellyfin reported. Opening a profile holds that time on the phone. **Follow TV** catches up without seeking or pausing the TV.

Jellyfin supplies the people, photos and roles. **In this scene** needs an extra list of appearances, prepared for the cut you’re watching. Without it, you still have the ordinary cast list. An IMDb link opens in the browser only when you choose it.

## Add timings to an MKV

This is optional. It’s useful if you already have reviewed timings for a film or episode. The helper packages them. It can’t infer who appears from a cast list.

1. In Jellyfin, check the exact role spelling and the IMDb person ID for each performer. A person ID starts with `nm`.
2. Save your list as a UTF-8 CSV with the header below. Times can use `mm:ss` or `hh:mm:ss.mmm`. The start counts. The end is the first moment the credit disappears. Concurrent appearances use separate rows.

   ```csv
   start,end,imdb,role
   00:25.000,00:40.000,nm4495815,Thom
   00:25.000,00:40.000,nm3912956,Celia
   ```

   These two rows illustrate one hand-timed passage of [*Tears of Steel*](Credits.md). Your copy may start at a different time.

3. Use a Mac with Python 3, FFmpeg and ffprobe. Allow enough space for another copy of the film. From the project folder run this command with your own paths.

   ```sh
   python3 Tools/add-scene-credits "film.mkv" appearances.csv "film with credits.mkv"
   ```

4. Add the new copy to Jellyfin and scan the library. Keep the original until you’ve checked the new file. If you have [multiple versions](https://jellyfin.org/docs/general/server/media/movies/#multiple-versions), select the prepared version in Foyer. Pause at a time covered by the sheet.

The helper copies streams without re-encoding, includes the original chapters and attachments, and writes to a new file. It refuses to overwrite an existing file. If you re-edit the film, prepare timings again.

## If you see the full cast

Check the version first. The server must list `foyer-scenes.json` as an `application/json` attachment for that source. The runtime, roles and linked performer IDs must match. A missing or ambiguous identity invalidates the sheet. Ordinary credits remain available during a lookup or when it fails.

The helper accepts up to 30,000 appearances in 4 MiB. The [reader](../Core/SceneCredits.swift) fetches the attachment and person IDs from your authenticated Jellyfin server. It keeps timings in memory during playback. The embedded list is readable by anyone who has the file. It contains person IDs, roles and times, with no server address, account or viewing history.
