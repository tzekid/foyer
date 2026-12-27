# How Foyer keeps your place

Suppose you’re watching at 32 minutes, drag to 51 minutes, then press Back. A preview at 51 minutes can appear before the player decodes a single frame there. Sending the preview time to Jellyfin would make the next device open 19 minutes too far into the film.

Foyer keeps the preview, the player clock, the last confirmed picture and the server’s saved position separate. The TV can draw a filmstrip and the phone can show a single time under your finger. Both must wait for a seek to land before reporting a new place.

## From selection to playback

| Decision | Where to look | Why |
| --- | --- | --- |
| Move the remote, touch or keyboard focus | [TV](../TV/Sections.swift), [poster grid](../TV/Wall.swift), [Mac and iPhone](../Screens/LibraryWindow.swift) | UIKit gives the Siri Remote a real focus target. SwiftUI uses navigation stacks on iPhone and a persistent selection and detail pane on Mac. |
| Find the item to open | [Watch](../Core/Watch.swift), [episode guide](../Core/EpisodeGuide.swift) | Merge resume, next-up and local viewing evidence. Distinguish the next regular episode from a shuffle choice. |
| Open an edition | [ViewingPlan and Viewing](../Core/Playback.swift), [tracks](../Core/Tracks.swift) | Ask Jellyfin for a playable source and current viewer data. Map the server’s stream numbers to the decoder’s track numbers, including external subtitles. |
| Draw a frame | [Projection](../Playback/Projection.swift) | AetherEngine and FFmpeg handle media. The view and the system remote use the same commands. |
| Return to the right place | [LocalPlace](../Core/Places.swift), [TV player](../TV/Player.swift), [Mac and phone player](../Screens/Screening.swift) | Keep a recovery note through a failed stop, sleep or an interrupted connection. Check the viewer and edition before offering a resume point. |

The app targets use Swift 6 with complete concurrency checking. The two UI layers own platform behavior, including the TV focus engine and AppKit termination. Playback preparation, presentation, command types, track selection, progress reconciliation and the episode order live below them. The player adapters still own different presentation state machines.

### When two versions share a poster

Jellyfin can put the last version watched first in a playback response. The first entry may be the wrong cut. [ViewingPlan](../Core/Playback.swift) asks for the source that matches the selected item ID and checks it again before opening the stream. Switching versions reloads the detail, progress and chapters for that item. Timing from one release cannot identify a scene in another.

[PlaybackGuide](../Core/PlaybackGuide.swift) reads the [server’s media segments](https://jellyfin.org/docs/general/server/metadata/media-segments/) while the film starts. Recognized intros, recaps and previews take precedence over overlapping chapter labels. A skip needs a known end inside the file. The same [checked decision](../Proof/Decisions.lean) removes the action once the viewer reaches the end of the range.

### What gets written, and when

1. **Open.** Resolve the media source from the server. Refuse an unknown duration. On the test server an unknown length could turn the first report into a completed viewing.
2. **Preview.** Pause the main picture. The filmstrip can fetch keyframes while the last stable position stays available. Cancelling leaves that position alone.
3. **Commit.** Tell the engine to seek. Wait for a displayed picture before allowing a progress write. Rapid seeks supersede older work.
4. **Report.** Serialize writes for the active viewer. Check progress on the server before sending a report and read it back after. The extra requests help detect viewing on another device and Jellyfin’s treatment of the beginning and end of a film. A second client could write between the checks.
5. **Leave.** Save a local recovery point before waiting for a stop. A completed stop can clear its own receipt. A failure leaves a choice if the server and local copy later disagree.

A `.strm` entry can point to an HTTP file. Jellyfin calls the source remote because it lives elsewhere. If Jellyfin offers direct play, Foyer asks the signed-in server for the selected edition’s bytes. It never opens the path from the library record. The [route rule](../Proof/Decisions.lean) rejects live sources and those that need a separate opening step. Requiring a known running time prevents a first progress report from marking an unscanned file as watched.

The application builds authenticated media requests from the server you chose. [Transport](../Core/Transport.swift) rejects redirects and uses an ephemeral session. [Tools/prepare](../Tools/prepare) checks a pinned engine source, applies a loopback-only listener change and checks the result. The local relay should stay on the playing device. AirPlay and playback through external receivers have not been qualified.

### When you take a title offline

[DeviceTransfer](../Screens/DeviceCopy.swift) asks Jellyfin for the selected item. An ordinary file can resume at a completed byte range when the edition, length and HTTP validator still match. A managed stream can have a tiny pointer file, so Foyer checks completion and takes the length from the authenticated static media response. A partial response with the wrong range never gets appended. Foyer checks the resulting size and probes the video with the playback engine before a rename makes it visible as ready.

[DeviceShelf](../Screens/DeviceShelf.swift) separates files by server, viewer and sign-in. A disconnected launch with saved credentials can open only that shelf. The [permission check](../Proof/Decisions.lean) needs an enabled account with playback, downloads and unrestricted hours. The manifest contains the title and track metadata. It has no authorization header, access token or remote source URL.

[Screening](../Screens/Screening.swift) opens local video and subtitles without a playback session. The device saves the playhead beside the file and keeps a separate [resume note](../Core/Places.swift) for that edition. Returning to the library uses the normal position check. Playing a local copy to the end does not silently mark the title watched on Jellyfin.

### Browsing while the server is busy

[Watch](../TV/Home.swift) draws the first usable row while recommendations load. If the viewer has moved down, later results can add rows below, without inserting a card in front of the remote. [Gallery](../Playback/Gallery.swift) combines simultaneous image requests and decodes at the requested size away from the screen update. The Mac and phone [catalog](../Screens/Shelves.swift) indexes entries for local filtering. A changed favorite or played item invalidates its entry instead of making both catalogs download every page again.

[Search](../TV/Find.swift) keeps the field, list and preview in place. Titles and people use separate, paged Jellyfin requests. Changing the query cancels the previous search. A failed next page leaves earlier results available. The [TV list](../TV/SearchList.swift) reuses cells as the remote moves through the results.

When Jellyfin has [trickplay images](../Core/PreviewIndex.swift), the [preview reader](../Playback/VideoStills.swift) fetches a sheet for the current video and crops the frame at the chosen time. If there is no usable sheet, the player can still extract frames from the video. A preview never changes the saved position.

### Remote playback

The [TV listener](../TV/RemoteListener.swift) uses Jellyfin’s existing session connection. **Playback only** permits pause, seek, resume and stop after the TV reports a video. **Start and control** also advertises video playback while Watch is in the foreground. The TV refuses a request if the viewer, selected cut or current screen fails the [start check](../Proof/Decisions.lean). It checks again after resolving the item. Jellyfin can append later episodes to a single request. Foyer uses just the first ID and leaves the next choice to the TV.

[Session discovery](../Screens/TVSession.swift) checks the selected device and viewer before sending a command. An HTTP acknowledgement alone doesn’t confirm playback. The requesting device waits for the TV to report the selected title and source. No automatic retry sends a second play command.

One connection serves the foreground viewer. Watch accepts a start request. After the first progress report the player accepts playback controls. Between them there’s no active handler. Separate sockets can compete because Jellyfin picks the most recently active socket for a command. A change of title between the final check and delivery can still race a command addressed to a session.

### People and scenes

A title’s cast comes from Jellyfin. [SceneCredits](../Core/SceneCredits.swift) looks for a [timing sheet](SceneCredits.md) embedded in the current MKV. Playback starts independently. Each source registers its own item ID, source ID, file tag, size and duration. The reader matches the runtime and joins exact roles to Jellyfin person IDs using the viewer’s accessible provider metadata. It never follows a URL from a file. The start of an interval counts and the end does not. A gap, changed source, malformed file or missing identity leaves ordinary credits available.

The iPhone remote reads the source ID and position in the active session. It displays the last reported timestamp, which can trail playback. Opening a profile freezes that position on the phone. The TV can keep playing.

## Reproduce the checks

Open the [setup guide](Setup.md) for a normal build. The generated Xcode project is checked in. If you edit [project.yml](../project.yml), run [XcodeGen](https://github.com/yonaskolb/XcodeGen) after preparing the local dependency and inspect the project changes.

With Lean 4.37.1 on your path, run `bash Proof/check` from the repository root. [Decisions.lean](../Proof/Decisions.lean) contains the proofs and emits [Decisions.swift](../Core/Decisions.swift). The check audits declarations, compares the emitted Swift against the checked-in file and runs Swift against Lean’s outputs. Use `bash Proof/check --write` only when intentionally regenerating the file.

The proof covers decision rules for reporting, session transitions, shuffle, resume, scene membership and starting a title from another device. It cannot certify a video decoder, a server response or a remote control. These are the most useful manual checks after changing that boundary.

- Select a poster far down a library. Open it, return, switch sections and come back. Check the poster, its neighbors and the selection ring.
- Pause, look ahead, cancel and confirm the original picture. Repeat, commit and leave playback. Reopen on another device with the same viewer.
- Shuffle an episode while halfway through the series. Leave and check that the usual episode is still offered.
- Disconnect during a stop. Restore the connection, advance from a second device and verify that the choice of times is understandable.
- Try a film without a backdrop and a show with a single playable episode. Look for an unreadable title or a shuffle button with nowhere to go.

The public preview is for direct play. The silent simulator journeys give evidence about navigation, timing and server state. Physical remote feel, sound, HDR, energy use and performance on a large home server need separate device checks.
