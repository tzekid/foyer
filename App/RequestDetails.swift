import SwiftUI

struct RequestDetails: View {
    @Environment(Room.self) var room
    @Environment(\.dismiss) private var dismiss
    let item: RequestTitle
    let desk: RequestDesk

    @State var detail: RequestTitle?
    @State var season: Int?
    @State var confirm = false
    @State var message: String?
    @State private var pendingSeason: Int?
    @State private var messageTone: MessageTone = .neutral
    @State private var selectionNote: String?
    @FocusState private var focusedSeason: Int?
    @State private var related: [RequestTitle] = []
    @State private var relatedChoice: RequestTitle?
    @State private var sending = false
    @State private var submitted: Set<Int> = []
    @State private var uncertain: Set<Int> = []
    @State private var refresh = 0
    @State private var loadError: String?

    private enum MessageTone {
        case positive, warning, neutral
    }

    private var current: RequestTitle { detail ?? item }
    private var requestKey: Int { season ?? -1 }

    private var seasons: [RequestTitle.Season] {
        detail?.sortedSeasons ?? []
    }

    private var requestableSeasons: [RequestTitle.Season] {
        seasons.filter { detail?.mediaInfo?.canRequest("tv", season: $0.seasonNumber) != false }
    }

    private func seasonTitle(for number: Int) -> String {
        if let obj = seasons.first(where: { $0.seasonNumber == number }) { return obj.displayName }
        return number == 0 ? "Specials" : "Season \(number)"
    }

    private var selectedSeasonTitle: String {
        guard let season else { return "Season" }
        return seasonTitle(for: season)
    }

    private var confirmationTitle: String {
        if current.isSeries {
            let target = pendingSeason.map(seasonTitle(for:)) ?? selectedSeasonTitle
            return "Request \(current.label) · \(target) on Seerr?"
        }
        let yearSuffix = current.year.isEmpty ? "" : " (\(current.year))"
        return "Request \(current.label)\(yearSuffix) on Seerr?"
    }

    private var canSubmitSelected: Bool {
        guard let detail else { return false }
        if current.isSeries {
            guard let season else { return false }
            return !submitted.contains(requestKey)
                && !uncertain.contains(requestKey)
                && detail.mediaInfo?.canRequest("tv", season: season) != false
        }
        return !submitted.contains(requestKey)
            && !uncertain.contains(requestKey)
            && detail.mediaInfo?.canRequest("movie", season: nil) != false
    }

    var body: some View {
        HStack(alignment: .center, spacing: 68) {
            leftSummaryColumn
                .frame(maxWidth: 774, alignment: .leading)

            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    Text("SEERR")
                        .font(.system(size: 19, weight: .bold))
                        .tracking(1.2)
                        .foregroundStyle(Color.amber)

                    TheatreSectionHeader(
                        title: current.isSeries ? "Seasons" : "Request",
                        detail: detail?.mediaInfo?.state
                    )

                    if let detail {
                        actionPanel(for: detail)
                    } else if let loadError {
                        VStack(alignment: .leading, spacing: 18) {
                            Text(loadError)
                                .font(.system(size: 25, weight: .medium))
                                .foregroundStyle(Color.amber)
                            HStack(spacing: 18) {
                                Button("Try again") { refresh += 1 }
                                    .buttonStyle(TheatrePrimaryButtonStyle())
                                    .accessibilityIdentifier("seerr.detail.retry")
                                Button("Back") { dismiss() }
                                    .buttonStyle(TheatreGlassButtonStyle())
                            }
                        }
                    } else {
                        HStack(spacing: 16) {
                            ProgressView().tint(Color.linen)
                            Text("Checking availability on Seerr…")
                                .font(.system(size: 25))
                                .foregroundStyle(TheatreTheme.secondaryText)
                        }
                        .padding(.vertical, 20)
                    }

                    if !related.isEmpty {
                        relatedSection
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .scrollIndicators(.hidden)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .focusSection()
        }
        .padding(.horizontal, 44)
        .padding(.vertical, 36)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(EmptyStage())
        .navigationDestination(item: $relatedChoice) { title in
            RequestDetails(item: title, desk: desk)
        }
        .task(id: item.key) {
            related = (try? await desk.recommendations(item)) ?? []
        }
        .task(id: refresh) {
            await pollAvailability()
        }
        .confirmationDialog(
            confirmationTitle,
            isPresented: $confirm,
            titleVisibility: .visible
        ) {
            Button("Confirm request") { submitSelected() }
            Button("Cancel", role: .cancel) { pendingSeason = nil }
        }
    }

    // MARK: - Left Cinema Summary Column

    private var leftSummaryColumn: some View {
        VStack(alignment: .leading, spacing: 26) {
            HStack(alignment: .top, spacing: 28) {
                PublicPoster(
                    path: current.posterURL,
                    title: current.label,
                    symbol: current.isSeries ? "tv" : "film",
                    width: 225
                )

                VStack(alignment: .leading, spacing: 14) {
                    Text(current.label)
                        .font(.system(size: 56, weight: .semibold, design: .serif))
                        .foregroundStyle(Color.linen)
                        .lineLimit(3)
                        .minimumScaleFactor(0.7)

                    if !current.factsLine.isEmpty {
                        Text(current.factsLine)
                            .font(.system(size: 24, weight: .medium))
                            .foregroundStyle(TheatreTheme.secondaryText)
                            .lineLimit(2)
                    }

                    if let genres = current.genreSummary {
                        Text(genres)
                            .font(.system(size: 23))
                            .foregroundStyle(Color.linen.opacity(0.88))
                            .lineLimit(2)
                    }

                    HStack(spacing: 14) {
                        if let rating = current.ratingLabel {
                            Text(rating)
                                .font(.system(size: 24, weight: .semibold))
                                .foregroundStyle(Color.amber)
                        }
                        if let status = current.mediaInfo?.status {
                            SeerrStatusBadge(status: status)
                        }
                    }
                }
            }

            if let progress = current.mediaInfo?.progress {
                VStack(alignment: .leading, spacing: 10) {
                    ProgressView(value: min(1, max(0, progress)))
                        .tint(Color.amber)
                    Text("Downloading · \(progress.formatted(.percent.precision(.fractionLength(0))))")
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(Color.amber)
                        .monospacedDigit()
                }
            }

            if let synopsis = current.cleanOverview {
                Text(synopsis)
                    .font(.system(size: 28))
                    .lineSpacing(5)
                    .lineLimit(6)
                    .foregroundStyle(Color.linen.opacity(0.92))
            }
        }
    }

    // MARK: - Right Action & Season Selection Panel

    @ViewBuilder
    private func actionPanel(for detail: RequestTitle) -> some View {
        if let jellyfinID = detail.mediaInfo?.jellyfinID {
            Button("Open in Jellyfin library") {
                Task { await room.byID(jellyfinID) }
            }
            .buttonStyle(TheatrePrimaryButtonStyle())
            .accessibilityIdentifier("seerr.openLibrary")
        }

        if current.isSeries {
            if seasons.isEmpty {
                statusBanner(
                    "Seerr didn’t list any seasons to request for this series.",
                    tone: .neutral
                )
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    ForEach(seasons, id: \.seasonNumber) { entry in
                        seasonRow(entry, detail: detail)
                    }
                }
            }

            if !seasons.isEmpty && requestableSeasons.isEmpty {
                statusBanner(
                    "No seasons are open for requests.",
                    tone: .neutral
                )
            } else if !requestableSeasons.isEmpty && season == nil && selectionNote == nil && uncertain.isEmpty {
                statusBanner(
                    "Choose a season above to request it on Seerr.",
                    tone: .neutral
                )
            }
        } else if let reason = detail.mediaInfo?.unavailableReason(for: "movie", season: nil) {
            statusBanner(reason, tone: detail.mediaInfo?.status == 5 ? .positive : .neutral)
        }

        if let selectionNote {
            statusBanner(selectionNote, tone: .neutral)
        }

        if let message {
            statusBanner(message, tone: messageTone)
        }

        if let loadError {
            VStack(alignment: .leading, spacing: 12) {
                Text(loadError)
                    .font(.system(size: 23, weight: .medium))
                    .foregroundStyle(Color.amber)
                Button(uncertain.contains(requestKey) ? "Check request status" : "Refresh status") { refresh += 1 }
                    .buttonStyle(TheatreGlassButtonStyle(compact: true))
                    .accessibilityIdentifier("seerr.detail.retry")
            }
        } else {
            requestControls(for: detail)
        }
    }

    private func seasonRow(_ entry: RequestTitle.Season, detail: RequestTitle) -> some View {
        let num = entry.seasonNumber
        let isRequestable = detail.mediaInfo?.canRequest("tv", season: num) != false
        let isChosen = isRequestable && season == num
        let isSubmittedHere = submitted.contains(num)
        let isUncertainHere = uncertain.contains(num)
        let statusCode = detail.mediaInfo?.seasonStatus(num)

        let subtitle = [
            entry.episodeCount.flatMap { $0 > 0 ? ($0 == 1 ? "1 episode" : "\($0) episodes") : nil },
            entry.airYear
        ].compactMap { $0 }.joined(separator: " · ")

        let badgeLabel: String
        let badgeSymbol: String
        let badgeColor: Color
        if isUncertainHere {
            badgeLabel = "Check status"
            badgeSymbol = "exclamationmark.triangle"
            badgeColor = Color.amber
        } else if !isRequestable {
            switch statusCode {
            case .failed:
                badgeLabel = "Request failed"
                badgeSymbol = "exclamationmark.triangle"
                badgeColor = Color.amber
            case .available:
                badgeLabel = "In library"
                badgeSymbol = "checkmark.circle.fill"
                badgeColor = Color.sea
            case .processing:
                badgeLabel = "Processing"
                badgeSymbol = "arrow.down.circle"
                badgeColor = Color.amber
            case .pending:
                badgeLabel = "Pending"
                badgeSymbol = "clock"
                badgeColor = Color.amber
            case .blocked:
                badgeLabel = "Blocked"
                badgeSymbol = "nosign"
                badgeColor = TheatreTheme.mutedText
            default:
                badgeLabel = detail.mediaInfo?.seasonState(num) ?? "Unavailable"
                badgeSymbol = "info.circle"
                badgeColor = TheatreTheme.secondaryText
            }
        } else if isSubmittedHere {
            badgeLabel = "Requested"
            badgeSymbol = "checkmark.circle.fill"
            badgeColor = Color.sea
        } else if isChosen {
            badgeLabel = "Selected"
            badgeSymbol = "checkmark.circle.fill"
            badgeColor = Color.amber
        } else {
            badgeLabel = "Available to request"
            badgeSymbol = "plus.circle"
            badgeColor = Color.linen.opacity(0.82)
        }

        return Button {
            message = nil
            if isRequestable || isUncertainHere {
                season = num
                selectionNote = nil
            } else {
                season = nil
                selectionNote = detail.mediaInfo?.unavailableReason(for: "tv", season: num)
                    ?? "\(entry.displayName) is already handled on Seerr."
            }
        } label: {
            SeerrSeasonRowFace(
                title: entry.displayName,
                subtitle: subtitle,
                badgeLabel: badgeLabel,
                badgeSymbol: badgeSymbol,
                badgeColor: badgeColor
            )
        }
        .buttonStyle(TheatreRowButtonStyle(selected: isChosen))
        .accessibilityAddTraits(isChosen ? .isSelected : [])
        .focused($focusedSeason, equals: num)
        .accessibilityIdentifier("seerr.season.\(num)")
    }

    @ViewBuilder
    private func requestControls(for detail: RequestTitle) -> some View {
        HStack(spacing: 18) {
            if uncertain.contains(requestKey) {
                Button("Check request status") { refresh += 1 }
                    .buttonStyle(TheatrePrimaryButtonStyle())
                    .accessibilityIdentifier("seerr.checkStatus")
            } else if sending {
                HStack(spacing: 14) {
                    ProgressView().tint(Color.linen)
                    Text("Sending request…")
                        .font(.system(size: 26, weight: .medium))
                        .foregroundStyle(Color.linen)
                }
                .padding(.vertical, 12)
            } else if canSubmitSelected {
                Button(current.isSeries ? "Request \(selectedSeasonTitle) on Seerr" : "Request on Seerr") {
                    pendingSeason = current.isSeries ? season : nil
                    confirm = true
                }
                .buttonStyle(TheatrePrimaryButtonStyle())
                .accessibilityIdentifier("seerr.request")
            }

            if detail.mediaInfo?.jellyfinID == nil && !canSubmitSelected && !uncertain.contains(requestKey) {
                Button("Refresh status") { refresh += 1 }
                    .buttonStyle(TheatreGlassButtonStyle())
                    .accessibilityIdentifier("seerr.detail.refresh")
                Button { dismiss() } label: {
                    Label("Back", systemImage: "chevron.left")
                }
                .buttonStyle(TheatreGlassButtonStyle())
            }
        }
        .padding(.top, 6)
    }

    private var relatedSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("RECOMMENDED ON SEERR")
                .font(.system(size: 18, weight: .bold))
                .tracking(1.1)
                .foregroundStyle(TheatreTheme.mutedText)
                .padding(.top, 12)

            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 20) {
                    ForEach(related.prefix(8), id: \.key) { suggestion in
                        VStack(alignment: .leading, spacing: 8) {
                            Button {
                                relatedChoice = suggestion
                            } label: {
                                PublicPoster(
                                    path: suggestion.posterURL,
                                    title: suggestion.label,
                                    symbol: suggestion.isSeries ? "tv" : "film",
                                    width: 146,
                                    radius: 12
                                )
                            }
                            .buttonStyle(ArtFocus(radius: 12))
                            .accessibilityLabel([suggestion.label, suggestion.year.isEmpty ? nil : suggestion.year].compactMap { $0 }.joined(separator: ", "))
                            .accessibilityIdentifier("seerr.related." + suggestion.key)

                            Text(suggestion.label)
                                .font(.system(size: 21, weight: .semibold))
                                .foregroundStyle(Color.linen)
                                .lineLimit(1)
                                .frame(width: 146, alignment: .leading)
                            if !suggestion.year.isEmpty {
                                Text(suggestion.year)
                                    .font(.system(size: 18))
                                    .foregroundStyle(TheatreTheme.mutedText)
                            }
                        }
                    }
                }
                .padding(.vertical, 12)
                .padding(.horizontal, 4)
            }
            .scrollClipDisabled()
            .scrollIndicators(.hidden)
            .focusSection()
        }
    }

    private func statusBanner(_ text: String, tone: MessageTone) -> some View {
        let accent: Color = switch tone {
        case .positive: Color.sea
        case .warning: Color.amber
        case .neutral: TheatreTheme.secondaryText
        }
        return Text(text)
            .font(.system(size: 23, weight: .medium))
            .foregroundStyle(accent)
            .padding(.horizontal, 22)
            .padding(.vertical, 16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(TheatreTheme.surface.opacity(0.72), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .strokeBorder(accent.opacity(tone == .neutral ? 0.2 : 0.45), lineWidth: 1)
            )
    }

    // MARK: - Availability Polling & Safe Submission

    private func pollAvailability() async {
        loadError = nil
        while !Task.isCancelled {
            do {
                // Only settle uncertain states using a response that started after the failure.
                let checking = uncertain
                let initialLoad = (detail == nil)
                let currentDetail = try await desk.detail(item)
                try Task.checkCancellation()
                detail = currentDetail
                loadError = nil

                if !checking.isEmpty {
                    let activeKey = requestKey
                    for key in checking {
                        uncertain.remove(key)
                    }
                    if checking.contains(activeKey) {
                        let seasonArg = currentDetail.isSeries ? season : nil
                        if currentDetail.mediaInfo?.canRequest(currentDetail.mediaType, season: seasonArg) == false {
                            let label = currentDetail.isSeries
                                ? (season.map { currentDetail.mediaInfo?.seasonState($0) } ?? currentDetail.mediaInfo?.state)
                                : currentDetail.mediaInfo?.state
                            message = label.map { "Seerr status: \($0)." } ?? "Request is recorded on Seerr."
                            messageTone = season.flatMap { currentDetail.mediaInfo?.seasonStatus($0) } == .failed ? .warning : .positive
                        } else {
                            message = "Seerr shows no active request for this selection. You can try again."
                            messageTone = .warning
                        }
                    }
                }

                reconcileSeasonSelection(with: currentDetail, initialLoad: initialLoad)
            } catch {
                if !Task.isCancelled { loadError = explain(error) }
                return
            }
            try? await Task.sleep(for: .seconds(detail?.mediaInfo?.progress != nil ? 6 : 30))
        }
    }

    private func reconcileSeasonSelection(with fresh: RequestTitle, initialLoad: Bool) {
        guard fresh.isSeries else { return }
        let options = fresh.sortedSeasons
        let availableToRequest = options.filter {
            fresh.mediaInfo?.canRequest("tv", season: $0.seasonNumber) != false
        }
        if let chosen = season {
            let stillListed = options.contains { $0.seasonNumber == chosen }
            let stillOpen = availableToRequest.contains { $0.seasonNumber == chosen }
            if !stillListed || (!stillOpen && !uncertain.contains(chosen)) {
                season = nil
            }
        } else if initialLoad && availableToRequest.count == 1 {
            season = availableToRequest.first?.seasonNumber
            if fresh.mediaInfo?.jellyfinID == nil { focusedSeason = season }
        }
    }

    private func submitSelected() {
        let chosenSeason = current.isSeries ? (pendingSeason ?? season) : nil
        pendingSeason = nil
        let key = chosenSeason ?? -1
        let targetSeasonTitle = chosenSeason.map(seasonTitle(for:)) ?? selectedSeasonTitle
        guard !sending, !submitted.contains(key), !uncertain.contains(key) else { return }
        sending = true
        selectionNote = nil
        message = nil
        Task {
            defer { sending = false }
            let outcome = await desk.submit(item, season: chosenSeason)
            guard !Task.isCancelled else { return }
            switch outcome {
            case .sent:
                submitted.insert(key)
                if requestKey == key {
                    message = current.isSeries
                        ? "Requested \(targetSeasonTitle) on Seerr."
                        : "Request sent to Seerr."
                    messageTone = .positive
                }
                refresh += 1
            case .rejected(let reason, let shouldRefresh):
                if requestKey == key {
                    message = reason
                    messageTone = .warning
                }
                if shouldRefresh { refresh += 1 }
            case .uncertain(let reason):
                uncertain.insert(key)
                if requestKey == key {
                    message = reason
                    messageTone = .warning
                }
            }
        }
    }
}

private struct SeerrSeasonRowFace: View {
    @Environment(\.isFocused) private var focused
    let title: String
    let subtitle: String
    let badgeLabel: String
    let badgeSymbol: String
    let badgeColor: Color

    var body: some View {
        HStack(spacing: 18) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.system(size: 27, weight: .semibold))
                    .lineLimit(1)
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 21))
                        .opacity(0.75)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 12)
            Label(badgeLabel, systemImage: badgeSymbol)
                .font(.system(size: 22, weight: .medium))
                .foregroundStyle(focused ? Color.theatre : badgeColor)
                .fixedSize()
        }
    }
}
