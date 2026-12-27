import SwiftUI

struct SettingsPanel: View {
    @Bindable var room: ScreeningRoom
    @Environment(ViewerLink.self) private var viewer
    @Environment(\.dismiss) private var dismiss
    @State private var test:String?
    @State private var checking = false
    @State private var signout = false
    @State private var switching = false
    @State private var sample:Title?
    @State private var hidden = 0

    var body: some View {
        VStack(spacing:4) {
            HStack {
                Text("Settings").font(.marquee(31)).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("Done") { dismiss() }
                    .buttonStyle(CinemaButton(primary:true,compact:true))
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal,20).padding(.top,18)
            Form {
                Section("Subtitles") {
                    sampleCaption
                    Picker("Language",selection:$room.preferences.captions) {
                        Text("Use Jellyfin").tag("server")
                        Text("Off").tag("")
                        languages
                    }
                    Picker("Text size",selection:$room.preferences.size) {
                        ForEach(Preferences.CaptionSize.allCases,id:\.self) { value in Text(value.rawValue).tag(value) }
                    }
                    .pickerStyle(.segmented)
                    Toggle("Dark background behind text",isOn:$room.preferences.shade)
                }
                Section("Playback") {
                    Picker("Sound",selection:$room.preferences.audio) {
                        Text("Use Jellyfin").tag("")
                        languages
                    }
                    Toggle("Play the next episode after 10 seconds",isOn:$room.preferences.continueSeries)
                    Toggle("Reduce motion",isOn:$room.preferences.reducedMotion)
                }
                if hidden > 0 {
                    Section("Watch") {
                        Button("Show hidden titles again (\(hidden))") {
                            HiddenFromWatch.restore(room.library.account)
                            room.refresh += 1
                            hidden = 0
                        }
                    }
                }
                Section("Who’s watching") {
                    LabeledContent("Viewer",value:room.library.account.viewer.Name)
                    if !room.copies.entries.isEmpty {
                        Text("Changing viewers or signing out removes downloads from this device.").foregroundStyle(Light.quieter)
                    }
                    Button("Change viewer or server") { switching = true }
                    Button("Sign out",role:.destructive) { signout = true }
                }
                Section("Server") {
                    LabeledContent("Name",value:room.library.account.name)
                    Text(room.library.account.server.display).foregroundStyle(Light.quieter).textSelection(.enabled)
                    HStack {
                        Button("Check connection") { check() }.disabled(checking)
                        Spacer()
                        if checking { ProgressView().controlSize(.small) }
                    }
                    if let test { Text(test).foregroundStyle(Light.quieter) }
                }
                Section("About") {
                    Text("Foyer for Jellyfin").font(.body.weight(.medium))
                    if let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String {
                        Text("Build " + build).font(.footnote).foregroundStyle(Light.quieter)
                    }
                    Button("Third-party licenses") { showLicenses = true }
                }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
        }
        .background(Light.backdrop(cool:true))
        .task {
            hidden = HiddenFromWatch.list(room.library.account).count
            let sample = try? await room.library.home()
            if !Task.isCancelled { self.sample = sample?.picks.first { $0.landscape != nil } }
        }
        .sheet(isPresented:$switching) {
            SignInPanel(changing:true)
                #if os(macOS)
                .frame(width:510,height:590)
                #endif
                .preferredColorScheme(.dark)
        }
        .sheet(isPresented:$showLicenses) { LicensesPanel() }
        .confirmationDialog("Sign out of \(room.library.account.name)?",isPresented:$signout,titleVisibility:.visible) {
            Button("Sign out",role:.destructive) { viewer.signOut() }
            Button("Cancel",role:.cancel) {}
        } message: {
            if !room.copies.entries.isEmpty { Text("Signing out removes offline videos from this device. Your server library stays intact.") }
        }
    }

    @State private var showLicenses = false

    private var languages: some View {
        ForEach(Preferences.languages,id:\.self) { code in
            Text(Preferences.name(code,default:code)).tag(code)
        }
    }

    private var sampleCaption: some View {
        let options = room.preferences
        return Light.cold.aspectRatio(16/8,contentMode:.fit)
            .overlay { ArtworkView(sample?.landscape,in:room.gallery,width:750) }
            .overlay(alignment:.bottom) {
                Text("This is how subtitles will look.")
                    .multilineTextAlignment(.center)
                    .font(.system(size:options.size.points*0.36,weight:.semibold))
                    .foregroundStyle(.white)
                    .shadow(color:.black,radius:2,y:1)
                    .padding(.vertical,3).padding(.horizontal,6)
                    .background(options.shade ? .black.opacity(0.73) : .clear,in:.rect(cornerRadius:5))
                    .padding(13)
            }.clipShape(.rect(cornerRadius:11))
    }

    private func check() {
        checking = true
        test = nil
        Task {
            defer { checking = false }
            do {
                try await room.library.verify()
                test = "Connected"
            } catch {
                if error as? Failure == .expired { room.report(error) }
                else { test = Failure.accessError(error) }
            }
        }
    }
}

private struct LicensesPanel: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selected = "Readme"
    private let files = (Bundle.main.urls(forResourcesWithExtension:"txt",subdirectory:"Licenses") ?? [])
        .sorted { $0.lastPathComponent < $1.lastPathComponent }

    var body: some View {
        VStack {
            HStack {
                Picker("License",selection:$selected) {
                    ForEach(files,id:\.self) { path in
                        let name = path.deletingPathExtension().lastPathComponent
                        Text(name).tag(name)
                    }
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(CinemaButton(primary:true,compact:true))
            }
            ScrollView {
                if let path = files.first(where:{ $0.deletingPathExtension().lastPathComponent == selected }),
                   let text = try? String(contentsOf:path,encoding:.utf8) {
                    Text(text).font(.system(.caption,design:.monospaced)).textSelection(.enabled)
                        .frame(maxWidth:.infinity,alignment:.leading)
                }
            }.id(selected)
        }.padding(16)
            #if os(macOS)
            .frame(width:610,height:548)
            #endif
    }
}
