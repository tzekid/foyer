# Engineering notes

## Why the remote drives the design

On a TV, a control can be on screen and still be unreachable. An early Downloads screen put a single Play button at the far right of a completed download. The Storage and Refresh buttons above it occupied a narrower strip. Pressing Up could leave the viewer stranded.

The row now acts as one wide target. The toolbar spans the screen. Back goes to the active tab and returns from Storage to its own button. [The remote tests](../UITests/DownloadsJourney.swift) press the buttons and check which element has focus at each step. A test of the download API alone missed this failure.

Two more failures were visible only after scrolling. A permanent information bar took space from the second row of movies. Moving the details into the header made room for the posters, but the grid could still stop halfway through both rows. [The grid](../App/PosterGrid.swift) adjusts the destination of the native scroll animation. The test moves down through 180 titles, checks the bounds of both rows after loading the next page, opens Movie 86 and returns to it.

Search exposed a different problem. A result can arrive before its poster and synopsis. Comparing only the title ID prevented the preview from updating. [Find](../App/Discovery.swift) keeps the ID for navigation and compares the content for display. The test enters a query on the TV keyboard and checks that late details appear without moving focus.

The server can return so many matching episodes that the first page contains no movies. Foyer searches [titles and episodes separately](../Core/Service.swift). Jellyfin’s [search provider request](https://github.com/jellyfin/jellyfin/blob/248e0dbfa8125a092f998a0a8abcf3837a030e9e/Jellyfin.Api/Controllers/ItemsController.cs#L353-L394) limits the candidate set before ranking it. If that limit is reached, Foyer marks the count with a plus sign. As the viewer asks for more results, it widens the search and merges unseen IDs without moving the earlier rows.

## Where the code runs

| Component | Choice | What it owns |
| --- | --- | --- |
| [Apple TV](../App/Library.swift) | Swift 6, SwiftUI, Observation | Active profile, top-level sections, navigation and playback presentation |
| [Movies and shows](../App/PosterGrid.swift) | UIKit, diffable data source | Reuse cells, keep two poster rows visible and preserve the selected title as another page arrives |
| [Long seasons](../App/Episodes.swift) | UIKit, diffable data source | Incremental episode updates and focus restoration by episode ID |
| [Playback](../Core/Session.swift) | MPVUI, libmpv, Jellyfin Swift SDK | Source selection, seeking, track changes, quality and progress reports |
| [iPhone](../Companion/RemoteModel.swift) | SwiftUI, Swift concurrency | Browse and control a selected Jellyfin session, then reconcile its reported state |
| [Intro detection](../Markers) | Swift and C23 | Compare audio fingerprints for recurring segments |
| [Experimental player](../Pilot) | C23, Clang bounds safety, FFmpeg and Apple sample buffers | Test byte-range access, decoder cancellation and timestamp behaviour separately from the shipping player |

SwiftUI handles most layout and focus. The poster grid and episode list use UIKit to keep stable item identities as data arrives. The player also uses UIKit so one responder owns the remote while control panels appear and disappear. A [pure state transition](../App/TheatrePlayerState.swift) decides what a remote event means, and the [responder](../App/Remote.swift) applies the resulting action.

## Following a seek

1. The [timeline](../App/Timeline.swift) draws the proposed time above the destination on the track. When Jellyfin provides trickplay tiles, the preview and timestamp travel together. The original playback position stays visible.
2. [ScreenModel](../Core/Session.swift) keeps the proposed time separate from the position the player has confirmed. Cancelling a preview leaves playback where it was.
3. For an in-progress file from the optional download service, the client can check availability at the destination before it attempts the jump. It can’t infer that a timestamp is readable from the percentage downloaded.
4. [Playback reporting](../Core/Service.swift) serialises updates for a session, so an older progress report can’t overtake a stop.

The production player uses an existing decoder stack to cover heterogeneous libraries. The [C23 pilot](../Pilot/RESULTS.md) investigates a narrower question. Can a decoder seek across partial data and resume both video and audio in sync? A regression delivered a picture after a backward seek while dropping audio. The repaired test checks timestamps and continued delivery on both tracks. Its timings describe the simulator fixture. HDMI output and performance on a real TV require separate measurements.

## When the stream fails

A saved position can point partway into a film even when the first frame never appears. [The player](../Core/Session.swift) keeps that position separate from whether it has displayed a frame. Retry asks Jellyfin for a fresh session with the same file, audio selection and quality limit. It can start while the old session reports its failure.

[The remote test](../UITests/Journey.swift) points the first play attempt at a missing file. It selects Retry, seeks, changes the sleep timer and returns to the original film. This checks who receives the next remote press after each screen disappears.

## Episode order

[WatchQueue](../Core/WatchQueue.swift) keeps the play order on the TV. Jellyfin owns the playback session. Shuffle draws from watched and unwatched episodes, placing unfinished episodes and the last 20 titles played by this profile later in the queue. An episode starts at the beginning. Switching shuffle during playback keeps the current episode and its position.

**Shuffle episodes** covers the whole show. When there are regular episodes, it leaves out Season 0 extras. Select **Shuffle season** on the specials season to play those separately. A tag such as `Era · Early years` enables era browsing on a fully tagged show. **Shuffle era** stays within that selection. Switching shuffle off and on during the same episode preserves the chosen season or era.

A tag such as `Alternate of S01E04` lets Foyer keep one cut in the queue. It prefers the original when available. All versions remain visible for manual playback. Group viewing uses the shared session’s order.

[Remote tests](../UITests/Journey.swift) start playback from a show, a season and an individual episode. A two-season library with two and three episodes makes it possible to check the scope after advancing to the next item.

## Measuring scrolling

A display callback can arrive on time while focus lands on the wrong item. To check both, record the requested and selected item IDs in order, the time of each focus change and the intervals between display callbacks. Run the same route forward and back several times, then leave the section and return. A stable average can hide a pause on the first press.

The [remote tests](../UITests/DownloadsJourney.swift) also exercise a failed page load, a large mixed search and a return from Settings or Storage. They run in a simulator. A repeatable focus sequence on the Apple TV can check layout and timing, but only a real remote can establish how a swipe or a sustained press feels.

## Run the workflows

Start with [the setup guide](Install.md). The Xcode project and Swift package lock are committed. After changing targets or source membership, regenerate with `xcodegen generate`.

The test lab needs Xcode, the tvOS 26.4 simulator runtime, Python 3, FFmpeg and a running Podman machine. Set `PODMAN_CONNECTION` if you use a different connection. `TVOS_RUNTIME` and `IOS_RUNTIME` override the simulator runtime identifiers.

```sh
./Tools/test-local.sh
./Tools/test-local.sh --remote
./Tools/test-local.sh --handoff
(cd Markers && swift test)
```

The lab starts an isolated Jellyfin server, a media origin, a local download fixture and a disposable TV simulator. It uses loopback ports 18886 and 18887. The video samples have silent audio streams. The player routes simulator playback to a null output.

* The default run covers server sessions, restricted accounts, codec changes, long seasons, playback recovery and storage.
* `--remote` presses the remote buttons in a fresh tvOS simulator. It verifies both the guest volume and the guest’s interface sound service before sending any button events. It stops if it can’t verify silence.
* `--handoff` also needs the iOS 26.4 runtime. It exercises Quick Connect approval, playback, pause, seek and stop across two simulator processes.

The [lab setup](../Tools/test-local.sh) pins container images, checks fixture availability and cleans up its own containers and devices. The [installer](../Tools/install-tv.sh) selects a paired physical TV, checks the signature and confirms the installed bundle. Signing certificates and provisioning profiles stay on the Mac.

## Service boundary

Foyer uses Jellyfin’s user permissions. The phone never needs an administrator API key to control the TV. The standard client supports HTTPS Jellyfin servers. The optional [FileList contract](../Core/FileList.swift) expects a separately managed service under the same origin. A regular Jellyfin server doesn’t implement those routes. The [fixture](../Tools/fixture.py) shows the request and response shapes for development.

On a compatible server, administrators can open **Library → Archived** to see what needs restoring. A cloud-only episode stays in its season with a restore action. **Backups** lists copies of videos that are still playable. [The archive model](../Core/Archive.swift) keeps background uploads from triggering library reloads.

If a download or restore needs more space, **Make room** shows which watched titles the server proposes to move. The client [checks the plan again](../Core/SpaceRequest.swift) before sending the request. The server rechecks pins and viewing activity as it works, so the final list may change. These controls appear only on servers that support them.

The public checkout runs against standard Jellyfin by default. It includes a [disposable archive service](../Tools/fixture.py) for testing the TV flows. It has no production storage bridge or cloud credentials.

Use the simulator to check control flow, focus, recovery and stream selection. Check HDR, receiver output, real Siri Remote swipes and Wi-Fi behaviour on physical equipment.
