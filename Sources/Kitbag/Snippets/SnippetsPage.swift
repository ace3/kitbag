import Snippets
import SwiftUI

/// Commands and code in a folder of Markdown files, with the open one beside the list.
struct SnippetsPage: View {
    let model: AppModel
    let snippets: SnippetsModel
    @AppStorage(SettingKey.snippetListWidth) private var listWidth = 260.0
    private static let listWidths = 200.0...420.0

    var body: some View {
        Group {
            switch snippets.phase {
            case .noFolder:
                ContentUnavailableView {
                    Label("Your Commands and Code", systemImage: SidebarPage.snippets.symbol)
                } description: {
                    Text("Snippets are Markdown files in a folder you choose, so they also work in other editors and in git. They aren’t encrypted: passwords belong on the Secrets page.")
                } actions: {
                    Button("Choose Folder…") { snippets.chooseFolder() }.glassButton(prominent: true)
                }
            case .loading: ProgressView()
            case .failed(let problem):
                ContentUnavailableView {
                    Label("Can’t Read the Snippets", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("\(((snippets.path ?? "") as NSString).abbreviatingWithTildeInPath)\n\(problem)")
                } actions: {
                    Button("Try Again") { Task { await snippets.reload() } }.glassButton()
                    Button("Choose Another Folder…") { snippets.chooseFolder() }.glassButton()
                }
            case .ready:
                HStack(spacing: 0) {
                    SnippetList(model: model, snippets: snippets)
                        .frame(width: listWidth.clamped(to: Self.listWidths))
                        .overlay(alignment: .trailing) { ResizeHandle(width: $listWidth, widths: Self.listWidths).offset(x: ResizeHandle.hitWidth / 2).zIndex(1) }
                    Divider()
                    if let draft = snippets.open {
                        SnippetDetail(model: model, snippets: snippets, draft: draft).id(ObjectIdentifier(draft))
                    } else {
                        ContentUnavailableView(snippets.snippets.isEmpty ? "No Snippets Yet" : "No Snippet Open", systemImage: SidebarPage.snippets.symbol, description: Text(snippets.snippets.isEmpty ? "Make one with the plus above, or import those of SnippetsLab from the menu next to it." : "Choose one from the list."))
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { snippets.loadIfNeeded() }
        .onDisappear { snippets.flush() }
    }
}

/// Filters, adds and imports, in the page's top bar.
struct SnippetButtons: View {
    @Bindable var model: AppModel

    var body: some View {
        let snippets = model.snippets
        if snippets.phase == .ready {
            if snippets.isImporting { ProgressView().controlSize(.small) }
            FilterField(text: $model.filter)
            Button("New Snippet", systemImage: "plus") {
                let folder = snippets.open?.snippet.folder ?? ""
                model.prompt = NamePrompt(title: "New Snippet", action: "Make Snippet", example: "Restart nginx") { title in
                    var new = Snippet(title: title, parts: [.init(language: "bash")])
                    new.created = Date()
                    snippets.add(new, in: folder)
                }
            }
            .labelStyle(.iconOnly)
            .glassButton(circle: true)
            .help("New snippet")
            Menu {
                Button("Import From SnippetsLab…") { snippets.chooseImport() }.disabled(snippets.isImporting)
                Divider()
                Button("Show Folder in Finder") { snippets.reveal(nil) }
                Button("Choose Another Folder…") { snippets.chooseFolder() }
                Divider()
                SettingsLink { Text("Snippet Settings…") }
            } label: { Label("Snippets", systemImage: "ellipsis").labelStyle(.iconOnly) }
                .glassMenu(circle: true)
                .help("Import, or change the folder")
        }
    }
}

// MARK: List

private struct SnippetList: View {
    let model: AppModel
    let snippets: SnippetsModel

    private var sections: [(id: String, title: String, snippets: [Snippet])] {
        let found = snippets.snippets.filter { $0.matches(model.filter) }.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        let pinned = found.filter(\.isPinned)
        return (pinned.isEmpty ? [] : [(id: "/pinned", title: "Pinned", snippets: pinned)])
            + Dictionary(grouping: found.filter { !$0.isPinned }, by: \.folder).sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { (id: $0.key, title: $0.key.isEmpty ? "Top level" : $0.key.replacing("/", with: " › "), snippets: $0.value) }
    }

    var body: some View {
        let sections = sections
        VStack(spacing: 0) {
            if sections.isEmpty, !model.filter.isEmpty {
                ContentUnavailableView.search(text: model.filter)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(sections, id: \.id) { section in
                            HStack(spacing: 6) {
                                Text(section.title).font(.callout.weight(.semibold)).truncationMode(.head).accessibilityAddTraits(.isHeader)
                                Text("\(section.snippets.count)").font(.callout).foregroundStyle(.secondary)
                            }
                            .lineLimit(1)
                            .padding(.horizontal, 10)
                            .padding(.top, 14)
                            .padding(.bottom, 4)
                            ForEach(section.snippets) { SnippetRow(model: model, snippets: snippets, snippet: $0) }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.bottom, 16)
                }
            }
            if !snippets.unreadable.isEmpty {
                Divider()
                Label(snippets.unreadable.count == 1 ? "1 file can’t be read" : "\(snippets.unreadable.count) files can’t be read", systemImage: "exclamationmark.triangle")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .help(snippets.unreadable.joined(separator: "\n"))
            }
        }
        .frame(maxHeight: .infinity)
    }
}

private struct SnippetRow: View {
    let model: AppModel
    let snippets: SnippetsModel
    let snippet: Snippet

    var body: some View {
        let isSelected = snippets.open?.snippet.path == snippet.path
        let detail = snippet.tags.isEmpty ? snippet.parts.lazy.map(\.language).first { !$0.isEmpty }.map { Language.named($0)?.name ?? $0 } ?? "" : snippet.tags.map { "#\($0)" }.joined(separator: " ")
        Button { snippets.select(snippet) } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(snippet.title)
                    Spacer(minLength: 0)
                    if !snippet.typedName.isEmpty, snippet.typedName != snippet.title { Text(snippet.typedName).font(.caption.monospaced()).foregroundStyle(.secondary).layoutPriority(1).accessibilityLabel("Abbreviation \(snippet.abbreviation)") }
                }
                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary) }
            }
            .lineLimit(1)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isSelected ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.clear)))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(snippet.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .contextMenu { SnippetActions(model: model, snippets: snippets, snippet: snippet) }
    }
}

private struct SnippetActions: View {
    let model: AppModel
    let snippets: SnippetsModel
    let snippet: Snippet

    var body: some View {
        if snippet.parts.count == 1, let part = snippet.parts.first, !part.code.isEmpty {
            Button("Copy Code") { snippets.copy(part.code, part.language, title: snippet.title) }
            Button("Send to Terminal…") { snippets.flush(); snippets.sending = .init(title: snippet.title, code: part.code, language: part.language) }
            Divider()
        }
        Button(snippet.isPinned ? "Unpin" : "Pin to Top") { snippets.setPinned(snippet, !snippet.isPinned) }
        Menu("Move to Folder") {
            if !snippet.folder.isEmpty { Button("Top Level") { snippets.move(snippet, folder: "") } }
            ForEach(snippets.folders.filter { $0 != snippet.folder }, id: \.self) { folder in Button(folder) { snippets.move(snippet, folder: folder) } }
            Divider()
            Button("New Folder…") {
                model.prompt = NamePrompt(title: "Move “\(snippet.title)” to a New Folder", action: "Move", example: "Servers/Web") { snippets.move(snippet, folder: $0) }
            }
        }
        Button("Duplicate") { snippets.duplicate(snippet) }
        Button("Show in Finder") { snippets.reveal(snippet) }
        Divider()
        Button("Move to Trash", role: .destructive) { snippets.trash(snippet) }
    }
}

// MARK: Detail

private struct SnippetDetail: View {
    let model: AppModel
    let snippets: SnippetsModel
    @Bindable var draft: SnippetDraft

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            EditableTitle(title: draft.snippet.title) { snippets.move(draft.snippet, title: $0) }
                            if draft.snippet.isPinned { Image(systemName: "pin.fill").foregroundStyle(.secondary).accessibilityLabel("Pinned") }
                            Menu {
                                Button("Add Part") { draft.snippet.parts.append(.init(language: draft.snippet.parts.last?.language ?? "")) }
                                Divider()
                                SnippetActions(model: model, snippets: snippets, snippet: draft.snippet)
                            } label: { Label("More", systemImage: "ellipsis").labelStyle(.iconOnly) }
                                .glassMenu(circle: true)
                                .help("More actions")
                        }
                        HStack(spacing: 6) {
                            Image(systemName: "tag").foregroundStyle(.secondary).accessibilityHidden(true)
                            EditField(value: draft.snippet.tags.joined(separator: ", "), placeholder: "Tags, with commas between them", label: "Tags", alignment: .left) {
                                draft.snippet.tags = Snippet.tags($0.split(separator: ",").map(String.init))
                                return true
                            }
                        }
                        .font(.callout)
                        HStack(spacing: 6) {
                            Image(systemName: "character.cursor.ibeam").foregroundStyle(.secondary).accessibilityHidden(true)
                            EditField(value: draft.snippet.abbreviation, placeholder: draft.snippet.typedName.isEmpty ? "Abbreviation that types it, such as gssh;" : "\(draft.snippet.typedName) from the title", label: "Abbreviation", alignment: .left) {
                                guard let new = Abbreviations.cleaned($0) else {
                                    model.notice = Notice(title: "This Can’t Be an Abbreviation", message: "Use \(Abbreviations.lengths.lowerBound) to \(Abbreviations.lengths.upperBound) characters, without spaces.")
                                    return false
                                }
                                draft.snippet.abbreviation = new
                                return true
                            }
                        }
                        .font(.callout)
                        .help("Type this in a terminal to get the code. For other apps, turn it on in Settings.")
                        if let other = Abbreviations.conflict(of: draft.snippet, among: snippets.snippets) {
                            Label("Typing this brings up “\(other.title)”, which has the abbreviation \(other.typedName).", systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange)
                        }
                    }
                    ForEach($draft.snippet.parts) { $part in
                        PartView(snippets: snippets, part: $part, title: draft.snippet.title, isOnly: draft.snippet.parts.count == 1) { draft.snippet.parts.removeAll { $0.id == part.id } }
                    }
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let problem = draft.problem {
                Divider()
                HStack(spacing: 10) {
                    Label("Not saved. \(problem)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Try Again") { snippets.flush() }.glassButton()
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Renames the file once the typing ends.
struct EditableTitle: View {
    let title: String
    let rename: (String) -> Bool
    @ViewState private var text = ""
    @ViewState private var handled = ""

    var body: some View {
        PlainTextField(placeholder: "Title", text: $text, font: .systemFont(ofSize: 20, weight: .semibold), onSubmit: { NSApp.keyWindow?.makeFirstResponder(nil) }, onCancel: { text = title; NSApp.keyWindow?.makeFirstResponder(nil) }, onEndEditing: commit)
            .onChange(of: title, initial: true) { text = title; handled = title }
            .onDisappear(perform: commit)
            .accessibilityLabel("Title")
    }

    private func commit() {
        guard text != handled else { return }
        handled = text
        if !rename(text) { text = title; handled = title }
    }
}

private struct PartView: View {
    let snippets: SnippetsModel
    @Binding var part: Snippet.Part
    let title: String
    let isOnly: Bool
    let remove: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !isOnly || !part.title.isEmpty {
                HStack {
                    TextField("Part title", text: $part.title, prompt: Text("Part title")).textFieldStyle(.plain).font(.headline)
                    if !isOnly {
                        Button("Remove part", systemImage: "minus.circle", action: remove).labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary).help("Remove this part")
                    }
                }
            }
            TextField("Note", text: $part.note, prompt: Text("Note"), axis: .vertical).textFieldStyle(.plain).lineLimit(1...30).foregroundStyle(.secondary)
            GlassGroup {
                VStack(spacing: 0) {
                    HStack(spacing: 12) {
                        LanguageMenu(language: $part.language)
                        Spacer()
                        Button("Copy", systemImage: "doc.on.doc") { snippets.copy(part.code, part.language, title: name) }.help("Copy the code")
                        Button("Send to Terminal…", systemImage: "apple.terminal") { snippets.flush(); snippets.sending = .init(title: name, code: part.code, language: part.language) }
                            .help("Paste it into a connection")
                    }
                    .buttonStyle(.borderless)
                    .disabled(part.code.isEmpty)
                    .font(.callout)
                    .padding(.horizontal, 12)
                    .frame(height: 34)
                    Divider()
                    CodeEditor(text: $part.code, label: "Code", language: part.language)
                        .frame(height: min(max(CGFloat(part.code.utf8.count { $0 == 0x0A } + 1) * 15 + 36, 96), 520))
                }
            }
        }
    }

    private var name: String { part.title.isEmpty ? title : "\(title): \(part.title)" }
}

private struct LanguageMenu: View {
    @Binding var language: String

    var body: some View {
        let known = Language.named(language)
        Menu(known?.name ?? (language.isEmpty ? "Plain Text" : language)) {
            Button("Plain Text") { language = "" }
            Divider()
            ForEach(Language.all) { choice in Button(choice.name) { language = choice.id } }
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        // Also for an empty snippet.
        .environment(\.isEnabled, true)
        .accessibilityLabel("Language")
    }
}
