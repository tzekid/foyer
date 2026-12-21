import JellyfinAPI
import SwiftUI

@main
struct RemoteApp: App {
    @State private var model = RemoteModel()

    var body: some Scene {
        WindowGroup {
            RemoteRootView(model: model)
                .preferredColorScheme(.dark)
                .tint(Color.foyerAmber)
        }
    }
}

private enum RemoteTab: Hashable {
    case remote
    case browse
    case account
}

struct RemoteRootView: View {
    @Bindable var model: RemoteModel
    @Environment(\.scenePhase) private var scenePhase

    @State private var selectedTab: RemoteTab = .remote
    @State private var handoffItem: BaseItemDto?
    @State private var signInSheetServer: String?
    @State private var deferredConsent: RemoteConsentRequest?
    @State private var showingAddAccount = false

    var body: some View {
        ZStack(alignment: .top) {
            Group {
                if model.active != nil {
                    TabView(selection: $selectedTab) {
                        NavigationStack {
                            RemoteNowPlayingTab(
                                model: model,
                                onOpenQuickConnect: { selectedTab = .account },
                                onBrowse: { selectedTab = .browse },
                                onPickHandoffItem: { handoffItem = $0 }
                            )
                        }
                        .tabItem { Label("Remote", systemImage: "appletvremote.gen4.fill") }
                        .tag(RemoteTab.remote)

                        NavigationStack {
                            RemoteBrowseTab(
                                model: model,
                                onPickPlayable: { handoffItem = $0 }
                            )
                        }
                        .id(model.active?.id)
                        .tabItem { Label("Library", systemImage: "play.tv") }
                        .tag(RemoteTab.browse)

                        NavigationStack {
                            RemoteAccountTab(
                                model: model,
                                onOpenSignIn: { prefill in
                                    signInSheetServer = prefill
                                    showingAddAccount = true
                                }
                            )
                        }
                        .tabItem { Label("TV & Account", systemImage: "person.crop.circle") }
                        .tag(RemoteTab.account)
                    }
                } else {
                    RemoteSignInView(
                        model: model,
                        initialServer: signInSheetServer,
                        dismissable: false
                    )
                    .id(signInSheetServer)
                }
            }

            if let toast = model.statusToast {
                Text(toast)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color.foyerTheatre)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.foyerLinen, in: Capsule())
                    .shadow(color: .black.opacity(0.45), radius: 12, y: 4)
                    .padding(.top, model.active != nil ? 59 : 24)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: model.statusToast)
        .onOpenURL { url in
            model.handleIncomingURL(url)
        }
        .onChange(of: scenePhase, initial: true) { _, phase in
            model.setSceneActive(phase == .active)
        }
        .onChange(of: model.active?.id) {
            handoffItem = nil
        }
        .task(id: model.active?.id) {
            guard let active = model.active else { return }
            if let deferred = deferredConsent, deferred.origin == active.server {
                deferredConsent = nil
                model.pendingConsent = deferred
            }
            await model.refreshSessions(silent: false)
            await model.refreshHomeShelves()
            await model.runLivePollingLoop()
        }
        .sheet(item: $handoffItem) { item in
            RemoteHandoffSheet(item: item, model: model) {
                selectedTab = .remote
            }
            .presentationDragIndicator(.visible)
        }
        .sheet(item: $model.pendingConsent) { consent in
            RemoteConsentSheet(consent: consent, model: model) { origin in
                signInSheetServer = origin.absoluteString
                deferredConsent = consent
                model.declinePendingConsent()
                if model.active != nil {
                    showingAddAccount = true
                }
            }
            .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showingAddAccount, onDismiss: {
            if let deferred = deferredConsent, deferred.origin != model.active?.server {
                deferredConsent = nil
            }
        }) {
            RemoteSignInView(
                model: model,
                initialServer: signInSheetServer,
                dismissable: true
            )
        }
    }
}
