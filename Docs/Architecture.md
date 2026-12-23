# A playback session in Foyer

Follow a film from its poster to its saved position.

1. [Home](../TV/App/Home.swift) gives Watch, Films, Shows and Search their own content. [Wall](../TV/Views/Wall.swift) appends pages to a UIKit collection view. It remembers a title’s ID and its row. The scroll delegate keeps a pair of rows in view on the return trip. Restoring focus alone left an entire row split between the top and bottom.
2. [Library](../Media/Jellyfin.swift) requests the selected account’s metadata. [Playback](../Media/Playback.swift) asks Jellyfin for an eligible direct-play source. API calls use an ephemeral URL session with redirects disabled. The stream URL carries item, device and session IDs. The access token goes in an HTTP header. Treat URLs as sensitive too.
3. [Decoder](../TV/Player/Decoder.swift) owns the AetherEngine adapter. A profile reuses a single renderer. A separate extractor obtains stills without moving the playback clock. Playback uses the engine’s networking, which can follow redirects. The preview has been exercised against plain Jellyfin. Use caution behind proxies that set session cookies.
4. [Player](../TV/Player/Player.swift) distinguishes preview, requested seek and confirmed position. A reported seek target alone can be optimistic. The adapter listens for the engine’s landing event. Back cancels a preview. An early ending offers recovery instead of marking the title complete.
5. The profile’s local journal serializes reports. On reconnect, a difference between the last local and remote positions is a choice for the viewer. Comparing device clocks can lose a newer session. Jellyfin 12.3 can mark a file with unknown runtime watched on its first position update. For those files the client omits the position from automatic reports, closes tracking with the failure flag to suppress automatic completion, and writes the actual checkpoint through the user data API.

## What Lean verifies

[Playback.lean](../Proof/Playback.lean) defines the transitions and generates the [C23 table](../Policy/Cells.inc) and [Swift domains](../Policy/Domains.swift). The app calls the same table. Building the app uses the checked-in output, so Xcode needs no Lean installation.

The proof covers which events must emit start, progress and stop, a closed session staying closed over arbitrary later inputs, the limit of one logical stop per reducer instance, stale event rejection, and the destinations of modeled Back transitions. A decoder error, misclassified event, lost network request or actual focus trap lies outside those theorems.

To reproduce the checks, install the pinned [Lean toolchain](../lean-toolchain), a C23 compiler and Swift 6. From the repository root run

```sh
Proof/check
```

This checks theorem dependencies, regenerates and compares both files, passes every cell through the compiled C and Swift consumers, and tries intentionally broken rules. After a deliberate rule change, run `Proof/check --write` and review the generated changes.

## What still needs to run

The [simulator journey](../Journeys/Viewing.swift) exercises login, playback, preview cancellation, a committed seek, Back, process restart, resume and a trip through the Apple TV Home Screen. It expects a fresh, silenced 1080p tvOS 26.4 simulator with English controls and a disposable Jellyfin at `http://127.0.0.1:18886`. Enable Quick Connect and create a local test user called `Movie Night` with an empty password, no admin permissions, and a visible film library. Bind the server to loopback only. Its first alphabetical film must be an unplayed, directly playable video about ten minutes long with a known duration. The development run used a silent copy of *Big Buck Bunny*. This test changes that user’s watch history. Never use a personal profile.

Open the Foyer scheme and run the journey in Xcode’s Test navigator. Inspect the screenshots. Returning from Home should show a paused frame. After Play and one more skip, verify the server’s resume time a little past one minute. The TV simulator mutes video in Foyer. Simulator system sounds are independent.

The checked-in Xcode project is generated from [project.yml](../project.yml) with [XcodeGen](https://github.com/yonaskolb/XcodeGen). Only regenerate it when the source layout or settings change.

## Limits

Direct play, simulated remote navigation and short playback runs do not establish device performance, HDR output, audio fidelity or accessibility. Client support also depends on the server’s libraries and permissions. Review [dependency notices](../Licenses/Readme.txt) and distribution obligations separately before distributing any binary.
