import SwiftUI

struct SignInPanel: View {
    private enum Field { case server, user, password }
    let changing: Bool
    @Environment(ViewerLink.self) private var viewer
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var username = ""
    @State private var password = ""
    @State private var challenge: Server?
    @State private var endpoint: Entrance?
    @State private var code: Code?
    @State private var passwordMode = false
    @State private var remember = true
    @State private var working = false
    @State private var errorText: String?
    @State private var job: Task<Void,Never>?
    @State private var attempt = UUID()
    @FocusState private var field: Field?

    private var title: String {
        if challenge != nil { return "Unencrypted connection" }
        if let endpoint { return "Sign in to " + endpoint.name }
        return changing ? "Change server" : "Connect to Jellyfin"
    }

    var body: some View {
        ScrollView {
            VStack(alignment:.leading,spacing:17) {
                Text(endpoint?.connection.server.display ?? "Foyer")
                    .foregroundStyle(Light.quieter).font(.subheadline)
                Text(title).font(.marquee(37))
                    .fixedSize(horizontal:false,vertical:true)
                if let challenge {
                    Text("This connection to \(challenge.display) is unencrypted. People on the same network may be able to read your sign-in and activity. Use it only on a trusted network.")
                    primary("Connect anyway") { visit(challenge) }
                } else if let endpoint {
                    credentials(endpoint)
                } else {
                    if changing, viewer.room != nil {
                        Text("Your current library stays open until you sign in to another one.")
                    }
                    Text("Enter the address you use to watch Jellyfin in a browser.")
                        .foregroundStyle(Light.quieter)
                    TextField("Server address",text:$address,prompt:Text("https://movies.example.org"))
                        #if os(iOS)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        #endif
                        .focused($field,equals:.server)
                        .accessibilityIdentifier("Server address")
                        .onSubmit(connect)
                        .entry()
                    primary("Connect",disabled:address.isEmpty,action:connect)
                }
                if let message = errorText ?? (changing ? nil : viewer.message) {
                    Text(message).foregroundStyle(Color(red:1,green:0.79,blue:0.65))
                        .fixedSize(horizontal:false,vertical:true)
                }
                if challenge != nil || endpoint != nil || working {
                    Button(working ? "Cancel" : "Edit address",action:reset).buttonStyle(.plain)
                } else if changing {
                    Button("Cancel") { dismiss() }.buttonStyle(.plain)
                        .keyboardShortcut(.cancelAction)
                }
            }
            .font(.body)
            .foregroundStyle(Light.paper)
            .padding(24)
            .frame(maxWidth:430,alignment:.leading)
            .background(
                LinearGradient(colors:[Light.warm.opacity(0.94),Color(red:0.11,green:0.085,blue:0.073)],
                               startPoint:.topLeading,endPoint:.bottomTrailing),
                in:.rect(cornerRadius:20))
            .overlay(RoundedRectangle(cornerRadius:20).stroke(.white.opacity(0.09)))
            .shadow(color:.black.opacity(0.24),radius:20,y:12)
            .padding(.horizontal,16).padding(.vertical,24)
            .frame(maxWidth:.infinity)
        }
        .defaultScrollAnchor(.center,for:.alignment)
        .background(Light.dark.ignoresSafeArea())
        .onAppear {
            if changing { address = viewer.room?.library.account.server.display ?? viewer.saved?.server.display ?? "" }
            #if os(macOS)
            field = .server
            #endif
        }
        .onDisappear {
            job?.cancel()
            attempt = UUID()
            endpoint?.connection.close()
            password = ""
        }
    }

    private func primary(_ label: String, disabled:Bool = false, action:@escaping () -> Void) -> some View {
        Button(action:action) {
            HStack {
                if working { ProgressView().controlSize(.small).tint(.black) }
                Text(label)
            }.frame(maxWidth:.infinity)
        }
        .buttonStyle(CinemaButton(primary:true))
        .disabled(disabled || working)
    }

    @ViewBuilder private func credentials(_ endpoint: Entrance) -> some View {
        if viewer.canRemember {
            Toggle("Stay signed in",isOn:$remember)
        } else {
            Text("This build signs in for one session. Your password won’t be stored.").foregroundStyle(Light.quieter)
        }
        if let code {
            Text("On a signed-in device, open Jellyfin, choose your profile, then Quick Connect. Enter this code there.")
            Text(code.Code).font(.system(size:42,weight:.bold,design:.monospaced))
                .accessibilityIdentifier("Quick Connect code")
                .textSelection(.enabled)
            Button("Use a password") {
                cancel()
                self.code = nil
                passwordMode = true
                field = .user
            }.buttonStyle(CinemaButton())
        } else if passwordMode {
            TextField("Username",text:$username)
                .textContentType(.username)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                #endif
                .focused($field,equals:.user)
                .onSubmit { field = .password }
                .entry()
            SecureField("Password",text:$password)
                .textContentType(.password)
                .focused($field,equals:.password)
                .onSubmit { authenticate(endpoint) }
                .entry()
            primary("Sign in",disabled:username.isEmpty) { authenticate(endpoint) }
        } else {
            ProgressView("Checking sign-in options…")
        }
    }

    private func cancel() {
        attempt = UUID()
        working = false
        job?.cancel()
        job = nil
        errorText = nil
    }

    private func reset() {
        cancel()
        endpoint?.connection.close()
        challenge = nil
        endpoint = nil
        username = ""
        password = ""
        code = nil
        passwordMode = false
        field = .server
    }

    private func connect() {
        guard !working else { return }
        viewer.message = nil
        errorText = nil
        do {
            let server = try Server(address)
            if server.unencrypted { challenge = server; field = nil }
            else { visit(server) }
        } catch { errorText = Failure.message(error) }
    }

    private func visit(_ server: Server) {
        cancel()
        let current = attempt
        field = nil
        working = true
        job = Task {
            defer { if current == attempt { working = false } }
            do {
                let found = try await Entrance.visit(server)
                try Task.checkCancellation()
                guard attempt == current else { return }
                endpoint = found
                challenge = nil
                let pending = try await found.quickConnect()
                try Task.checkCancellation()
                guard attempt == current else { return }
                if let pending {
                    code = pending
                    working = false
                    let end = ContinuousClock.now.advanced(by:.seconds(270))
                    while .now < end {
                        try await Task.sleep(for:.seconds(2))
                        if let signed = try await found.check(pending) {
                            try await viewer.canEnter(signed,remember:remember)
                            return
                        }
                    }
                    errorText = "That code expired. Use a password or go back to request another."
                    code = nil
                }
                passwordMode = true
                field = .user
            } catch {
                guard !Task.isCancelled, current == attempt else { return }
                code = nil
                if endpoint != nil { passwordMode = true }
                errorText = Failure.message(error)
            }
        }
    }

    private func authenticate(_ endpoint: Entrance) {
        guard !working,!username.isEmpty else { return }
        cancel()
        let current = attempt
        working = true
        field = nil
        job = Task {
            defer { if current == attempt { password = ""; working = false } }
            do {
                let signed = try await endpoint.signIn(name:username,password:password)
                try await viewer.canEnter(signed,remember:remember)
            } catch {
                if !Task.isCancelled, current == attempt {
                    errorText = Failure.message(error)
                    field = .password
                }
            }
        }
    }
}

private extension View {
    func entry() -> some View {
        textFieldStyle(.plain)
            .padding(.horizontal,13)
            .frame(minHeight:46)
            .background(.white.opacity(0.085),in:.rect(cornerRadius:11))
    }
}
