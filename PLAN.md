# Foyer development plan

The first job is to make it safe to pick up a film on a different screen. A release must have a complete way in, a way back and a clear outcome when the network fails.

| Milestone | What a viewer should be able to do | Evidence required |
| --- | --- | --- |
| TV source preview | Sign in, choose a film or episode, seek, resume after relaunch and return to the same poster | Clean checkout, remote journeys, two full rows after paging, real Jellyfin position and a silent failure case |
| TV continuity | Shuffle a show or season, change tracks and receive commands intended for this TV | Queue order, no unintended retargeting, interrupted playback and conflicting positions |
| iPhone | Play on the phone or choose a TV to control in the same app | Touch and rotation, lock and return, constrained connection, loss of a chosen TV, resume on another device |
| Mac | Browse and watch in a native window using keyboard, trackpad and menus | Resize, full screen, sleep and wake, actual CPU, memory and video measurements on Apple silicon |
| Personal server tools | Check availability, transfers and storage on an authorized installation | Isolated target, server permissions, cancel, retry and exact affected items before changing anything |
| Distribution | Install without a development setup and understand the product’s limits | Device playback, accessibility, reviewer access, dependency rights, privacy and support review |

Only the TV source preview is included in this revision. The remaining rows are planned work. The previous release is preserved in Git history.

For each milestone, map the viewer’s actions and the ways they can fail. Compare existing products and implementations. Review independent designs before selecting one. Verify the integrated result on the exact revision and record unresolved limits. Keep the public branch runnable as each complete journey lands.
