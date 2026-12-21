import Foundation

struct AmbienceWallItem: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let artID: String
    let isPoster: Bool
}

struct AmbienceWallTile: Identifiable, Equatable, Sendable {
    let slotIndex: Int
    var front: AmbienceWallItem
    var back: AmbienceWallItem
    var showingFront: Bool
    var flipCount: Int

    var id: Int { slotIndex }
    var activeItem: AmbienceWallItem { showingFront ? front : back }
}

/// Deterministic, non-repeating cover-wall scheduler and OLED pixel-orbit calculator.
struct AmbienceWallEngine: Sendable {
    static let columns = 5
    static let rows = 3
    static let slotCount = columns * rows

    private(set) var catalog: [AmbienceWallItem] = []
    private(set) var tiles: [AmbienceWallTile] = []
    private(set) var galleryIndex: Int = 0
    private(set) var lastFlippedSlot: Int? = nil
    private(set) var spotlightSlot: Int = 0
    private(set) var tickCount: Int = 0

    private var slotBag: [Int] = []
    private var rngState: UInt64

    init(seed: UInt64 = 0x46_4F_59_45_52_57_41_4C) {
        self.rngState = seed == 0 ? 0x9E3779B97F4A7C15 : seed
    }

    var currentGalleryItem: AmbienceWallItem? {
        let ordered = galleryCatalog
        guard !ordered.isEmpty else { return nil }
        return ordered[galleryIndex % ordered.count]
    }

    var spotlightItem: AmbienceWallItem? {
        guard tiles.indices.contains(spotlightSlot) else { return tiles.first?.activeItem }
        return tiles[spotlightSlot].activeItem
    }

    /// Prioritizes landscape backdrops for full-bleed Cinema Gallery mode, falling back to posters.
    var galleryCatalog: [AmbienceWallItem] {
        let backdrops = catalog.filter { !$0.isPoster }
        return backdrops.isEmpty ? catalog : backdrops
    }

    mutating func updateCatalog(_ items: [AmbienceWallItem]) {
        var seen = Set<String>()
        let unique = items.filter { !$0.artID.isEmpty && seen.insert($0.id).inserted }
        catalog = unique

        guard !unique.isEmpty else {
            tiles = []
            slotBag = []
            lastFlippedSlot = nil
            spotlightSlot = 0
            galleryIndex = 0
            return
        }

        // Preserve live tiles if already populated and every tile's art is still valid.
        if tiles.count == Self.slotCount,
           tiles.allSatisfy({ seen.contains($0.activeItem.id) })
        {
            return
        }

        var initialOrder = unique
        shuffle(&initialOrder)

        var built: [AmbienceWallTile] = []
        built.reserveCapacity(Self.slotCount)
        for slot in 0 ..< Self.slotCount {
            let item = initialOrder[slot % initialOrder.count]
            built.append(
                AmbienceWallTile(
                    slotIndex: slot,
                    front: item,
                    back: item,
                    showingFront: true,
                    flipCount: 0
                )
            )
        }
        tiles = built
        slotBag = []
        lastFlippedSlot = nil
        spotlightSlot = 0
        galleryIndex = galleryIndex % max(1, galleryCatalog.count)
    }

    /// Selects the next slot from a shuffled non-repeating bag and flips it to a title
    /// not currently visible anywhere else on the wall (whenever the catalog has > 15 items).
    @discardableResult
    mutating func advanceMosaicFlip() -> Int? {
        guard !tiles.isEmpty, !catalog.isEmpty else { return nil }
        guard catalog.count > 1 else {
            spotlightSlot = (spotlightSlot + 1) % tiles.count
            tickCount += 1
            return nil
        }

        if slotBag.isEmpty {
            var freshBag = Array(0 ..< tiles.count)
            shuffle(&freshBag)
            if tiles.count > 1, freshBag.last == lastFlippedSlot {
                freshBag.swapAt(0, freshBag.count - 1)
            }
            slotBag = freshBag
        }
        let slot = slotBag.removeLast()
        let currentVisibleIDs = Set(tiles.map(\.activeItem.id))
        let currentSlotID = tiles[slot].activeItem.id

        let offscreen = catalog.filter { !currentVisibleIDs.contains($0.id) }
        let candidates = offscreen.isEmpty ? catalog.filter { $0.id != currentSlotID } : offscreen
        guard !candidates.isEmpty else { return nil }

        let pick = candidates[nextRandomInt(upperBound: candidates.count)]
        var tile = tiles[slot]
        if tile.showingFront {
            tile.back = pick
        } else {
            tile.front = pick
        }
        tile.showingFront.toggle()
        tile.flipCount += 1
        tiles[slot] = tile

        lastFlippedSlot = slot
        spotlightSlot = slot
        tickCount += 1
        return slot
    }

    @discardableResult
    mutating func advanceGallery() -> AmbienceWallItem? {
        let ordered = galleryCatalog
        guard !ordered.isEmpty else { return nil }
        galleryIndex = (galleryIndex + 1) % ordered.count
        tickCount += 1
        return ordered[galleryIndex]
    }

    /// Smooth Lissajous OLED pixel-orbit drift strictly bounded within `[-maxAmplitude, +maxAmplitude]`.
    static func burnInOrbitOffset(elapsedSeconds: Double, maxAmplitude: Double = 18.0) -> (dx: Double, dy: Double) {
        let amp = max(0, maxAmplitude)
        let dx = amp * sin(elapsedSeconds * (2.0 * .pi / 240.0))
        let dy = (amp * 0.72) * sin(elapsedSeconds * (2.0 * .pi / 388.0) + 0.9)
        return (dx, dy)
    }

    private mutating func nextRandomUInt64() -> UInt64 {
        rngState &+= 0x9E3779B97F4A7C15
        var z = rngState
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    private mutating func nextRandomInt(upperBound: Int) -> Int {
        precondition(upperBound > 0)
        return Int(nextRandomUInt64() % UInt64(upperBound))
    }

    private mutating func shuffle<T>(_ array: inout [T]) {
        guard array.count > 1 else { return }
        for i in stride(from: array.count - 1, through: 1, by: -1) {
            let j = nextRandomInt(upperBound: i + 1)
            if i != j { array.swapAt(i, j) }
        }
    }
}

enum AmbienceIdleState: Equatable, Sendable {
    case active
    case wallPresented(startedAt: Date, preview: Bool)
    case handedOffToSystemSleep
}

enum AmbienceIdleTransition: Equatable, Sendable {
    case noChange
    case presentWall
    case dismissWall
    case handOffToSystemSleep
}

/// Pure clock-injected idle tracker enforcing idle timeout, suppression during playback/background,
/// explicit settings preview, and a 60-minute OLED sleep handoff cap.
struct AmbienceIdleTracker: Sendable {
    var maxWallDurationSeconds: TimeInterval = 3600

    private(set) var lastActivity: Date
    private(set) var state: AmbienceIdleState = .active

    init(now: Date = Date(), maxWallDurationSeconds: TimeInterval = 3600) {
        self.lastActivity = now
        self.maxWallDurationSeconds = maxWallDurationSeconds
    }

    var isWallPresented: Bool {
        if case .wallPresented = state { return true }
        return false
    }

    mutating func noteActivity(at now: Date) -> AmbienceIdleTransition {
        lastActivity = now
        let wasPresented = isWallPresented
        state = .active
        return wasPresented ? .dismissWall : .noChange
    }

    mutating func presentPreview(at now: Date, restricted: Bool) -> Bool {
        guard !restricted else { return false }
        lastActivity = now
        state = .wallPresented(startedAt: now, preview: true)
        return true
    }

    mutating func dismiss(at now: Date) {
        lastActivity = now
        state = .active
    }

    mutating func evaluate(
        at now: Date,
        preferences: AmbiencePreferences,
        isSuppressed: Bool
    ) -> AmbienceIdleTransition {
        if isSuppressed {
            let wasPresented = isWallPresented
            lastActivity = now
            state = .active
            return wasPresented ? .dismissWall : .noChange
        }

        switch state {
        case .wallPresented(let startedAt, let preview):
            if !preview && !preferences.coverWallEnabled {
                lastActivity = now
                state = .active
                return .dismissWall
            }
            if now.timeIntervalSince(startedAt) >= maxWallDurationSeconds {
                state = .handedOffToSystemSleep
                return .handOffToSystemSleep
            }
            return .noChange

        case .handedOffToSystemSleep:
            // Stay dismissed until fresh user activity resets the tracker.
            return .noChange

        case .active:
            guard preferences.coverWallEnabled else { return .noChange }
            let threshold = TimeInterval(max(1, preferences.coverWallIdleMinutes) * 60)
            if now.timeIntervalSince(lastActivity) >= threshold {
                state = .wallPresented(startedAt: now, preview: false)
                return .presentWall
            }
            return .noChange
        }
    }
}
