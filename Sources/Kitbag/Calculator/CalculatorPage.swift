import Calculator
import SwiftUI
import TextFolders

/// Sheets of calculations, with the open one beside the list.
struct CalculatorPage: View {
    let model: AppModel
    let calculator: CalculatorModel
    @AppStorage(SettingKey.sheetListWidth) private var listWidth = 220.0
    private static let listWidths = 180.0...420.0

    var body: some View {
        HStack(spacing: 0) {
            SheetList(model: model, calculator: calculator)
                .frame(width: listWidth.clamped(to: Self.listWidths))
                .overlay(alignment: .trailing) { ResizeHandle(width: $listWidth, widths: Self.listWidths).offset(x: ResizeHandle.hitWidth / 2).zIndex(1) }
            Divider()
            SheetDetail(model: model, calculator: calculator, draft: calculator.open).id(ObjectIdentifier(calculator.open))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear { calculator.loadIfNeeded() }
        .onDisappear { calculator.flush() }
    }
}

/// How the sheets of a folder follow each other in the list.
enum SheetOrder: String {
    case edited, name
}

/// Filters and adds, in the page's top bar.
struct CalculatorButtons: View {
    @Bindable var model: AppModel
    @Environment(\.openSettings) private var openSettings
    @AppStorage(SettingKey.calculatorOrder) private var order = SheetOrder.edited

    var body: some View {
        let calculator = model.calculator
        if calculator.phase == .ready {
            FilterField(text: $model.filter)
            Button("New Sheet", systemImage: "plus") {
                let folder = calculator.open.path.map(CalculatorModel.folder) ?? ""
                model.prompt = NamePrompt(title: "New Sheet", action: "Make Sheet", example: "Budget") { calculator.add($0, in: folder) }
            }
            .labelStyle(.iconOnly)
            .glassButton(circle: true)
            .help("New sheet")
        }
        Menu {
            if calculator.phase == .ready { Button("Show Folder in Finder") { calculator.reveal(nil) } }
            Button(calculator.path == nil ? "Choose Folder for Sheets…" : "Choose Another Folder…") { calculator.chooseFolder() }
            Button("Import From Soulver 3…") { calculator.importSoulver() }
            if calculator.phase == .ready {
                Divider()
                Picker("Sort Sheets", selection: $order) {
                    Text("By Last Change").tag(SheetOrder.edited)
                    Text("By Name").tag(SheetOrder.name)
                }
                .pickerStyle(.inline)
            }
            Divider()
            Button("Open Calculator Window") { model.quickCalculator.show() }
            Button("Shortcut…") { openSettings() }
        } label: { Label("Calculator", systemImage: "ellipsis").labelStyle(.iconOnly) }
            .glassMenu(circle: true)
            .help("Folder, import, order, window and shortcut")
    }
}

// MARK: List

private struct SheetList: View {
    let model: AppModel
    let calculator: CalculatorModel
    @AppStorage(SettingKey.calculatorOrder) private var order = SheetOrder.edited

    /// The pinned sheets first, then each folder.
    private var sections: [(id: String, title: String, paths: [String])] {
        let words = model.filter.split(separator: " ")
        let found = Set(calculator.texts.filter { path, text in words.allSatisfy { path.localizedCaseInsensitiveContains($0) || text.localizedCaseInsensitiveContains($0) } }.keys)
        let pinned = calculator.pinned.filter(found.contains), dates = calculator.dates
        func isBefore(_ a: String, _ b: String) -> Bool {
            if order == .edited, let first = dates[a], let second = dates[b], first != second { return first > second }
            return TextFolder.title(of: a).localizedStandardCompare(TextFolder.title(of: b)) == .orderedAscending
        }
        let folders = Dictionary(grouping: found.subtracting(pinned), by: CalculatorModel.folder)
            .sorted { $0.key.localizedStandardCompare($1.key) == .orderedAscending }
            .map { (id: "in:" + $0.key, title: $0.key.isEmpty ? "Sheets" : $0.key.replacing("/", with: " › "), paths: $0.value.sorted(by: isBefore)) }
        return (pinned.isEmpty ? [] : [(id: "pinned", title: "Pinned", paths: pinned)]) + folders
    }

    /// The first line that says more than the title does.
    private static func preview(_ text: String, title: String) -> String {
        var rest = text[...], tries = 0
        while !rest.isEmpty, tries < 8 {
            let end = rest.firstIndex(where: \.isNewline) ?? rest.endIndex
            let line = rest[..<end].prefix(120).trimmingCharacters(in: CharacterSet(charactersIn: "#/").union(.whitespaces))
            if !line.isEmpty, line.caseInsensitiveCompare(title) != .orderedSame { return line }
            rest = end < rest.endIndex ? rest[rest.index(after: end)...] : rest[end...]
            tries += 1
        }
        return ""
    }

    var body: some View {
        let sections = sections
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    row(calculator.quick.title, nil).padding(.top, 10)
                    ForEach(sections, id: \.id) { section in
                        HStack(spacing: 6) {
                            Text(section.title).font(.callout.weight(.semibold)).truncationMode(.head).accessibilityAddTraits(.isHeader)
                            Text("\(section.paths.count)").font(.callout).foregroundStyle(.secondary)
                        }
                        .lineLimit(1)
                        .padding(.horizontal, 10)
                        .padding(.top, 14)
                        .padding(.bottom, 4)
                        ForEach(section.paths, id: \.self) { path in
                            row(TextFolder.title(of: path), path).contextMenu { SheetActions(model: model, calculator: calculator, path: path) }
                        }
                    }
                }
                .padding(.horizontal, 10)
                .padding(.bottom, 16)
            }
            if sections.isEmpty, !model.filter.isEmpty, calculator.phase == .ready { note("No sheet matches “\(model.filter)”.") }
            switch calculator.phase {
            case .noFolder:
                VStack(alignment: .leading, spacing: 8) {
                    Text("To keep more than one, choose a folder. Each sheet is a text file in it.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Choose Folder…") { calculator.chooseFolder() }.glassButton()
                }
                .padding(12)
            case .loading: ProgressView().controlSize(.small).padding(12)
            case .failed(let problem):
                VStack(alignment: .leading, spacing: 8) {
                    Text("Can’t read \(((calculator.path ?? "") as NSString).abbreviatingWithTildeInPath). \(problem)").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    Button("Try Again") { Task { await calculator.reload() } }.glassButton()
                }
                .padding(12)
            case .ready:
                if !calculator.unreadable.isEmpty { note(calculator.unreadable.count == 1 ? "1 file can’t be read." : "\(calculator.unreadable.count) files can’t be read.").help(calculator.unreadable.joined(separator: "\n")) }
            }
        }
        .frame(maxHeight: .infinity)
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.caption).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading).padding(12)
    }

    private func row(_ title: String, _ path: String?) -> some View {
        let isSelected = calculator.open.path == path
        // What is being typed, for the open one.
        let preview = Self.preview(isSelected ? calculator.open.text : path.flatMap { calculator.texts[$0] } ?? calculator.quick.text, title: title)
        return Button { calculator.select(path) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                if !preview.isEmpty { Text(preview).font(.caption).foregroundStyle(.secondary) }
            }
                .lineLimit(1)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(isSelected ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.clear)))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .help(path.flatMap { calculator.dates[$0] }.map { "Changed \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "")
    }
}

private struct SheetActions: View {
    let model: AppModel
    let calculator: CalculatorModel
    let path: String

    var body: some View {
        let folder = CalculatorModel.folder(of: path), isPinned = calculator.pinned.contains(path)
        Button(isPinned ? "Unpin" : "Pin to Top") { calculator.setPinned(!isPinned, path) }
        Menu("Move to Folder") {
            if !folder.isEmpty { Button("Top Level") { calculator.move(path, folder: "") } }
            ForEach(calculator.folders.filter { $0 != folder }, id: \.self) { other in Button(other) { calculator.move(path, folder: other) } }
            Divider()
            Button("New Folder…") {
                model.prompt = NamePrompt(title: "Move “\(TextFolder.title(of: path))” to a New Folder", action: "Move", example: "Work/Budget") { calculator.move(path, folder: $0) }
            }
        }
        Button("Duplicate") { calculator.duplicate(path) }
        Button("Show in Finder") { calculator.reveal(path) }
        Divider()
        Button("Move to Trash", role: .destructive) { calculator.trash(path) }
    }
}

// MARK: Detail

private struct SheetDetail: View {
    let model: AppModel
    let calculator: CalculatorModel
    let draft: SheetDraft
    @ViewState private var problem: String?
    @ViewState private var chosen: Range<Int>?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                if let path = draft.path {
                    EditableTitle(title: draft.title) { calculator.move(path, title: $0) }
                    Menu { SheetActions(model: model, calculator: calculator, path: path) } label: { Label("More", systemImage: "ellipsis").labelStyle(.iconOnly) }
                        .glassMenu(circle: true)
                        .help("More actions")
                } else {
                    Text(draft.title).font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Spacer()
                    KeepButton(model: model, calculator: calculator)
                }
            }
            .padding(.leading, 18)
            .padding(.trailing, 14)
            .padding(.top, 16)
            .padding(.bottom, 4)
            SheetEditor(draft, problem: $problem, chosen: $chosen, focusesOnAppear: true)
                .overlay(alignment: .topLeading) { if draft.text.isEmpty { SheetExample().padding(.leading, 19).padding(.top, 14) } }
            SheetFooter(problem: problem, sheet: draft.sheet, chosen: chosen)
            if let problem = draft.problem {
                Divider()
                HStack(spacing: 10) {
                    Label("Not saved. \(problem)", systemImage: "exclamationmark.triangle").foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Button("Try Again") { calculator.flush() }.glassButton()
                }
                .font(.callout)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Turns the quick calculation into a file.
struct KeepButton: View {
    let model: AppModel
    let calculator: CalculatorModel

    var body: some View {
        Button("Save as Sheet…") { Self.ask(model, calculator) }
            .glassButton()
            .disabled(calculator.quick.text.allSatisfy(\.isWhitespace))
    }

    static func ask(_ model: AppModel, _ calculator: CalculatorModel) {
        guard !calculator.quick.text.allSatisfy(\.isWhitespace), calculator.path != nil || calculator.chooseFolder() else { return }
        model.prompt = NamePrompt(title: "Save as Sheet", action: "Save", example: "Budget") { calculator.keepQuick(as: $0) }
    }
}

/// Shown until something is typed.
struct SheetExample: View {
    @AppStorage(SettingKey.calculatorTextSize) private var size = 14.0

    var body: some View {
        Text("Rent: 1,200\nFood: 45 * 7\ntaxi about 25\ntax = 11%\nsum + tax")
            .font(.system(size: size, design: .monospaced))
            .foregroundStyle(.tertiary)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// Why the line with the cursor has no answer, and what the answers come to.
struct SheetFooter: View {
    let problem: String?
    let sheet: Calculation
    /// The lines of the selection, if it has more than one.
    let chosen: Range<Int>?

    var body: some View {
        HStack(spacing: 12) {
            Text(problem ?? " ")
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let summary = sheet.summary(of: chosen) { SheetSummary(summary: summary, isChosen: chosen != nil) }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 19)
        .padding(.vertical, 8)
    }
}

/// The total of the sheet or of the selected lines. A click chooses the average, median or count instead, or copies it.
struct SheetSummary: View {
    enum Kind: String, CaseIterable {
        case total, average, median, count

        var title: String { rawValue.capitalized }

        func value(of summary: Calculation.Summary) -> Value {
            switch self {
            case .total: Value(summary.sum)
            case .average: Value(summary.average)
            case .median: Value(summary.median)
            case .count: Value(Decimal(summary.count))
            }
        }
    }

    let summary: Calculation.Summary
    let isChosen: Bool
    @AppStorage(SettingKey.calculatorSummary) private var kind = Kind.total
    @AppStorage(SettingKey.calculatorPlaces) private var places = 6
    @AppStorage(SettingKey.calculatorGroups) private var groups = true
    @AppStorage(SettingKey.calculatorLarge) private var large = Format.Large.digits

    var body: some View {
        let format = Format(places: places, groups: groups, large: large), shown = kind.value(of: summary)
        Menu {
            Picker("Show", selection: $kind) {
                ForEach(Kind.allCases, id: \.self) { Text("\($0.title): \($0.value(of: summary).text(format))").tag($0) }
            }
            .pickerStyle(.inline)
            .labelsHidden()
            Divider()
            Button("Copy \(kind.title)") {
                SheetTextView.pasteboard.clearContents()
                SheetTextView.pasteboard.setString(shown.copyText(format), forType: .string)
            }
        } label: {
            Text("\(kind.title)\(isChosen ? " of \(summary.count) selected" : ""): ").foregroundStyle(.secondary) + Text(shown.text(format)).monospaced().fontWeight(.semibold).foregroundStyle(.primary)
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help(isChosen ? "Of the selected lines that have a number" : "Of the lines with a number. A name’s value, a rate, a total, and a line that another line uses are left out.")
        .accessibilityLabel("\(kind.title)\(isChosen ? " of the selected lines" : ""): \(shown.text(format))")
    }
}
