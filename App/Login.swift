import SwiftUI
import CoreImage.CIFilterBuiltins
import JellyfinAPI

/// Jellyfin 12 can report a passwordless profile with automatic login disabled.
/// Only an explicit selection of this named public account sends a sign-in.
private struct PublicViewer: Decodable {
    let name: String?
    let password: Bool?
    enum CodingKeys: String, CodingKey { case name = "Name", password = "HasPassword" }
}

struct Login: View {
    @Environment(House.self) var house
    @State private var discovered: [JellyfinClient.PublicServer] = []
    @State private var discoveryTask: Task<Void, Never>?
    private var finding: Bool { discoveryTask != nil }
    @State private var publicAccounts: [PublicViewer] = []
    @State private var address = Account.home?.absoluteString ?? ""
    @State private var username = ""
    @State private var password = ""
    @State private var manual = false
    @State private var code: String?
    @State private var busy = false
    @State private var loginTask: Task<Void, Never>?
    @State private var errorText: String?
    @State private var device = UUID().uuidString
    private enum Field { case server, quick, manual, username, password }
    @FocusState private var focus: Field?
    @State private var destination: Field?

    private var heading: String {
        if code != nil { return "Enter this code in Jellyfin" }
        if manual { return "Sign in to Jellyfin" }
        return house.profiles.isEmpty ? "Connect to Jellyfin" : "Who’s watching?"
    }

    private var instructions: String {
        if code != nil { return "On your phone or computer, open Jellyfin and choose Quick Connect from your profile." }
        if manual { return "Use the username and password for this Jellyfin server." }
        return house.profiles.isEmpty ? "Use the same server address you use on your phone or computer."
            : "Choose a profile or sign in to another server."
    }

    var body: some View {
        ZStack {
            EmptyStage()
            HStack(spacing: 92) {
                VStack(alignment: .leading, spacing: 30) {
                    Marque()
                    Text(heading)
                        .font(.system(size: 87, weight: .medium, design: .serif))
                        .lineLimit(3).minimumScaleFactor(0.8)
                    Text(instructions)
                        .font(.system(size: 31)).foregroundStyle(.white.opacity(0.82))
                        .lineSpacing(5)
                    if code != nil, let server = try? Account.parse(address) {
                        Text(server.host ?? server.absoluteString).font(.headline).foregroundStyle(Color.amber)
                    }
                    if let s = errorText { Text(s).foregroundStyle(Color.amber).font(.body) }
                }.frame(width: 740, alignment: .leading)
                VStack(alignment: .leading, spacing: 22) {
                    if let code {
                        if let qr = qr(code) {
                            Image(uiImage: qr).interpolation(.none).resizable().frame(width: 315, height: 315).padding(25)
                                .background(
                                    .white,
                                    in: RoundedRectangle(cornerRadius: 20)
                                )
                            Text("Scan with Foyer Remote on iPhone").font(.caption)
                        }
                        Text(code).font(.system(size: 108, weight: .semibold, design: .monospaced)).tracking(8)
                            .foregroundStyle(Color.amber)
                        Button("Cancel", action: cancel)
                    } else if busy {
                        ProgressView("Connecting…")
                        Button("Cancel", action: cancel)
                    } else {
                        if !manual && !house.profiles.isEmpty {
                            ScrollView {
                                VStack(spacing: 15) {
                                    ForEach(house.profiles) { p in
                                        Button { house.current = p } label: { Label(
                                            p.name + " · " + (p.server.host ?? ""),
                                            systemImage: "person.circle"
                                        ).frame(maxWidth: .infinity, alignment: .leading) }
                                    }
                                }.padding(15)
                            }.frame(height: min(255, CGFloat(house.profiles.count) * 92 + 28))
                        }
                        Text("Jellyfin server").font(.headline)
                        TheatreField(title: "https://", text: $address).keyboardType(.URL).textInputAutocapitalization(.never)
                            .autocorrectionDisabled().accessibilityIdentifier("server").focused($focus, equals: .server)
                        if manual {
                            TheatreField(title: "Username", text: $username).textContentType(.username).textInputAutocapitalization(.never)
                                .autocorrectionDisabled().accessibilityIdentifier("username").focused($focus, equals: .username)
                            TheatreField(title: "Password", text: $password, secure: true).textContentType(.password)
                                .accessibilityIdentifier("password").focused($focus, equals: .password)
                            Button("Sign in") { begin(true) }.accessibilityIdentifier("signIn")
                            Button("Other sign-in options", action: showOptions)
                        } else {
                            Button { begin(false) } label: { Label("Quick Connect", systemImage: "iphone").frame(
                                maxWidth: .infinity,
                                alignment: .leading
                            ) }.accessibilityIdentifier("quickConnect").focused($focus, equals: .quick)
                            if !publicAccounts.isEmpty {
                                Menu("Choose a Jellyfin user") {
                                    ForEach(publicAccounts.indices, id: \.self) { i in
                                        let entry = publicAccounts[i]
                                        if let name = entry.name {
                                            Button(name) { username = name
                                                password = ""
                                                manual = true
                                                if entry.password == false { begin(true) }
                                                else { destination = .password }}
                                        }
                                    }
                                }
                            }
                            Button {
                                errorText = nil
                                manual = true
                                destination = .username
                            } label: {
                                Label("Username and password", systemImage: "person.crop.circle")
                            }.accessibilityIdentifier("credentials").focused($focus, equals: .manual)
                            if discovered.isEmpty {
                                Button(finding ? "Looking nearby…" : "Find nearby servers") { discover() }
                            } else {
                                Menu("Nearby servers") { ForEach(discovered) { s in
                                    Button(s.name) { address = s.url.absoluteString }}}
                            }
                        }
                    }
                }.frame(width: 690).buttonStyle(TheatreRowButtonStyle())
            }
        }.onDisappear { cancel() }
            .onExitCommand(perform: backAction)
            .task(id: destination) {
                guard let destination else { return }
                // Restore focus once the old code or form has left the hierarchy.
                await Task.yield()
                guard !Task.isCancelled else { return }
                focus = destination
                self.destination = nil
            }
            .onChange(of: manual) { _, _ in stopDiscovery() }
            .onChange(of: address) { old, new in
                guard !busy, old != new else { return }
                stopDiscovery()
                username = ""
                password = ""
                errorText = nil
            }
            .task(id: address) {
                publicAccounts = []
                #if DEBUG && targetEnvironment(simulator)
                    if
                        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil || ProcessInfo.processInfo
                            .environment["FOYER_LOCAL"] != nil { return }
                #endif
                guard
                    !busy,!manual, let origin = try? Account.parse(address),
                    origin == Account.home || house.profiles.contains(where: { $0.server == origin }) else { return }
                try? await Task.sleep(for: .milliseconds(500))
                guard !Task.isCancelled else { return }
                let client = Account.connect(origin, device: device)
                guard let response = try? await client.data(for: Paths.getPublicUsers) else { return }
                let entries = (try? JSONDecoder().decode([PublicViewer].self, from: response.value)) ?? []
                if !Task.isCancelled { publicAccounts = entries.filter { $0.name != nil }}
            }
            .onAppear {
                #if DEBUG && targetEnvironment(simulator)
                    let env = ProcessInfo.processInfo.environment
                    if let url = env["FOYER_LOCAL"], let u = URL(string: url), u.host == "127.0.0.1" {
                        address = url
                        if let test = env["FOYER_TEST_USER"], let pw = env["FOYER_TEST_PASSWORD"] { username = test
                            password = pw
                            begin(true) }
                    }
                #endif
            }
    }

    func qr(_ code: String) -> UIImage? {
        guard let origin = try? Account.parse(address) else { return nil }
        var link = URLComponents()
        link.scheme = "foyer-remote"
        link.host = "sign-in"
        link.queryItems = [URLQueryItem(name: "origin", value: origin.absoluteString), URLQueryItem(name: "code", value: code)]
        let qr = CIFilter.qrCodeGenerator()
        qr.message = Data((link.string ?? "").utf8)
        qr.correctionLevel = "Q"
        guard let image = qr.outputImage, let out = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: out)
    }

    private func stopDiscovery() {
        discoveryTask?.cancel()
        discoveryTask = nil
    }

    private func discover() {
        guard !finding, !manual, !busy else { return }
        errorText = nil
        discoveryTask = Task {
            defer { if !Task.isCancelled { discoveryTask = nil } }
            do {
                var insecure = false
                for try await s in JellyfinClient.discover() {
                    try Task.checkCancellation()
                    guard (try? Account.parse(s.url.absoluteString)) != nil else {
                        insecure = true
                        continue
                    }
                    if !discovered.contains(where: { $0.id == s.id }) { discovered.append(s) }
                }
                try Task.checkCancellation()
                if discovered.isEmpty {
                    errorText = insecure ? "A nearby server didn’t advertise an HTTPS address. Enter it above."
                        : "No local servers found. Enter the HTTPS address above."
                    focus = .server
                }
            } catch {
                guard !Task.isCancelled else { return }
                errorText = "Couldn’t discover nearby servers. Enter the HTTPS address."
                focus = .server
            }
        }
    }

    private var backAction: (() -> Void)? {
        if busy { return cancel }
        if manual { return showOptions }
        if house.canReturnToProfile { return house.returnToProfile }
        return nil
    }

    private func showOptions() {
        password = ""
        manual = false
        errorText = nil
        destination = .manual
    }

    private func cancel() {
        stopDiscovery()
        loginTask?.cancel()
        loginTask = nil
        busy = false
        code = nil
        password = ""
        destination = manual ? .password : .quick
    }

    func begin(_ credentials: Bool) {
        guard !busy else { return }
        stopDiscovery()
        guard !address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            errorText = "Enter your Jellyfin server address first."
            focus = .server
            return
        }
        busy = true
        errorText = nil
        loginTask = Task {
            var retryField = Field.server
            do {
                let url = try Account.parse(address)
                retryField = credentials ? (username.isEmpty ? .username : .password) : .quick
                let c = Account.connect(url, device: device)
                let result: AuthenticationResult
                if credentials {
                    guard !username.isEmpty else { throw Failure("Enter your username.") }
                    result = try await c.signIn(username: username, password: password)
                } else {
                    var approved: String?
                    for try await e in c.quickConnect.connect(poll: 3, max: 90) {
                        try Task.checkCancellation()
                        switch e {
                        case let .polling(value): code = value
                        case let .authenticated(secret): approved = secret
                        }
                    }
                    guard let approved else { throw Failure("This code expired. Request a new one.") }
                    result = try await c.signIn(quickConnectSecret: approved)
                }
                try Task.checkCancellation()
                let p = try Account.decode(result, server: url, device: device)
                house.open(p)
            } catch {
                guard !Task.isCancelled else { return }
                code = nil
                destination = retryField
                errorText = explain(error)
            }
            busy = false
            password = ""
        }
    }
}
