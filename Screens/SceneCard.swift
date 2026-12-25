import SwiftUI

struct SceneCard: View {
    @Bindable var model: Screening
    @State private var complete = false

    private var known: Bool { !model.scene.isEmpty || !model.previously.isEmpty }

    var body: some View {
        if let person = model.person {
            ScrollView {
                VStack(alignment:.leading,spacing:16) {
                    PortraitStory(person:person,room:model.room)
                    if !model.previously.isEmpty {
                        Text("Earlier appearances").font(.headline)
                        ForEach(model.previously) { moment in
                            Button { model.visit(moment) } label:{
                                HStack {
                                    Label(FilmTime.stamp(moment.start),systemImage:"gobackward")
                                    Spacer()
                                    Image(systemName:"chevron.right").font(.caption)
                                }.padding(12)
                                    .background(.white.opacity(0.08),in:.rect(cornerRadius:10))
                                    .contentShape(.rect)
                            }.buttonStyle(.plain)
                                .accessibilityLabel("Go back to " + FilmTime.stamp(moment.start))
                        }
                    }
                }
            }.id(person.Id)
                .scrollBounceBehavior(.basedOnSize)
        } else {
            ScrollView {
                VStack(alignment:.leading,spacing:8) {
                    if !model.scene.isEmpty {
                        section("In this scene")
                        ForEach(model.scene,id:\.Id) { actor in row(actor) }
                    }
                    if !model.previously.isEmpty {
                        section("Earlier").padding(.top,9)
                        ForEach(model.previously) { moment in row(moment.credit,at:moment.start) }
                    }
                    if known {
                        DisclosureGroup(isExpanded:$complete) {
                            all
                        } label:{
                            Text("Full cast").font(.headline).frame(minHeight:42)
                        }.padding(.top,5)
                    } else {
                        section(model.item.episode ? "Episode cast" : "Cast")
                        all
                    }
                }.frame(maxWidth:.infinity,alignment:.leading)
            }
        }
    }

    private func section(_ title:String) -> some View {
        Text(title).font(.marquee(28)).accessibilityAddTraits(.isHeader)
    }

    private var all: some View {
        ForEach(Array(model.item.cast.enumerated()),id:\.offset) { _, actor in row(actor) }
    }

    private func row(_ actor:Credit,at time:Int64? = nil) -> some View {
        Button {
            model.person = actor
        } label:{
            CastLine(person:actor,gallery:model.room.gallery,time:time)
        }.buttonStyle(.plain)
            .accessibilityLabel([actor.Name,actor.Role,time.map(FilmTime.stamp)].compactMap{$0}.joined(separator:", "))
            .accessibilityIdentifier(actor.Name)
    }
}

struct CastLine: View {
    let person: Credit
    let gallery: Gallery
    var time:Int64?
    var body: some View {
        HStack(spacing:12) {
            Portrait(picture:person.portrait, name:person.Name,gallery:gallery)
                .frame(width:49,height:62)
                .clipShape(.rect(cornerRadius:8))
            VStack(alignment:.leading,spacing:4) {
                Text(person.Name).font(.headline).lineLimit(2)
                let detail = [person.Role,time.map(FilmTime.stamp)].compactMap { $0 }.joined(separator:"   ·   ")
                if !detail.isEmpty { Text(detail).font(.subheadline).foregroundStyle(Light.quieter).lineLimit(2) }
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength:0)
            Image(systemName:"chevron.right").font(.caption.weight(.bold)).foregroundStyle(Light.quieter)
        }.padding(.vertical,3).contentShape(.rect)
    }
}

struct Portrait: View {
    let picture: Artwork?
    let name: String
    let gallery: Gallery
    var fitting = false
    var body: some View {
        ZStack {
            Light.cold
            if !fitting {
                Text(name.split(separator:" ").prefix(2).compactMap(\.first).map(String.init).joined())
                    .font(.marquee(25))
                    .foregroundStyle(Light.quieter)
            }
            ArtworkView(picture,in:gallery,width:fitting ? 930 : 380,fit:fitting)
        }.accessibilityHidden(true)
    }
}

struct PortraitStory: View {
    let person: Credit
    let room: ScreeningRoom
    var expanded = false
    @State private var detail: Title?
    @State private var photo = 0
    @State private var problem: String?
    @State private var retry = 0

    private var shots: [Artwork] {
        let first = detail?.primary ?? person.portrait
        return [first].compactMap { $0 } + (detail?.BackdropImageTags ?? []).prefix(4).enumerated().compactMap {
            Artwork(person.Id,"Backdrop",$1,index:$0)
        }
    }

    var body: some View {
        let choices = shots
        let index = min(photo,max(0,choices.count-1))
        let picture = choices.isEmpty ? nil : choices[index]
        VStack(alignment:.leading,spacing:15) {
            HStack(alignment:.center,spacing:15) {
                let image = Portrait(picture:picture,name:person.Name,gallery:room.gallery,fitting:picture?.type == "Backdrop")
                    .frame(width:expanded ? 164 : 107,height:expanded ? 227 : 148)
                    .clipShape(.rect(cornerRadius:11))
                if choices.count > 1 {
                    Button { photo = (index+1) % choices.count } label:{
                        image.overlay(alignment:.bottomTrailing) {
                            Text("\(index+1) / \(choices.count)").font(.caption.weight(.semibold))
                                .padding(.horizontal,8).padding(.vertical,4)
                                .background(.black.opacity(0.74),in:.capsule)
                                .padding(6)
                        }
                    }.buttonStyle(.plain).accessibilityLabel("Next photo").accessibilityValue("Photo \(index+1) of \(choices.count)")
                } else { image }
                VStack(alignment:.leading,spacing:7) {
                    Text(person.Name).font(.marquee(expanded ? 40 : 30)).fixedSize(horizontal:false,vertical:true)
                    if let role = person.Role, !role.isEmpty { Text(role).foregroundStyle(Light.blue) }
                    if let url = detail?.imdb {
                        Link(destination:url) { Label("IMDb",systemImage:"arrow.up.right").font(.headline) }
                            .padding(.vertical,8).accessibilityLabel("Open on IMDb")
                    }
                }
                Spacer(minLength:0)
            }
            if let text = detail?.descriptionLine,!text.isEmpty {
                Text(text).font(.body).foregroundStyle(Light.quieter).lineSpacing(3)
                    .fixedSize(horizontal:false,vertical:true)
            }
            if let problem {
                Text(problem).foregroundStyle(Light.quieter)
                Button("Try again") { retry += 1 }.buttonStyle(CinemaButton(compact:true))
            }
        }
        .task(id:retry) {
            guard let id = person.Id,id.isServiceID else { return }
            problem = nil
            do {
                let value = try await room.library.title(id)
                guard value.Type == "Person" else { throw Failure.invalid }
                if !Task.isCancelled { detail = value }
            } catch {
                if error as? Failure == .expired { room.report(error) }
                else if !Task.isCancelled { problem = Failure.message(error) }
            }
        }
    }
}

extension Title {
    var imdb: URL? {
        let actor = Type == "Person"
        guard let id = ProviderIds?["Imdb"], id.hasPrefix(actor ? "nm" : "tt"),
              (7...12).contains(id.utf8.count), id.utf8.dropFirst(2).allSatisfy({ (48...57).contains($0) }) else { return nil }
        return URL(string:"https://www.imdb.com/" + (actor ? "name/" : "title/") + id + "/")
    }
}
