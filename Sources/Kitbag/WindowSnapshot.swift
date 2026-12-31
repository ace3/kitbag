#if DEBUG
import AppKit
import SSHRuntime

/// Debug builds only: `KITBAG_SNAPSHOT=/path/to.png` writes the window to an image and quits.
/// `KITBAG_SHOW` sets it up first, such as `host=web1,tab=file`, `group=work`, `page=doctor` or
/// `search=web`. `go=right:/tmp` opens a folder on the Files page, `pick=left:a+b` selects files there and `permit=left:a` shows the permissions of one, `open=left:a` and `trash=left:a` open and delete it. `snippets=/folder` uses a folder of snippets, `snippet=a.md` opens one, `code=text` changes its code, `elsewhere=text` types in another app (and prints the keys that would be sent) and `bring=/file.json` imports. `tunnel=web1:local:8080 localhost:80` opens a tunnel, `tunnel=web1:8080` turns it on or off, `tunnels=ports` shows a tab of that page and `ports=web1` the ports of a host. `overview=web1` looks at a server, `servers=run` shows the other tab, `chosen=a+b` picks hosts there and `run=uptime` types a command. `notice=click` acts like a click on a terminal's notification. `sheets=/folder` uses a folder of sheets, `sheet=a.txt` opens one, `type=text` sets what the calculator says (`|` is a new line) `termkey=` does that for the terminal window, and `hotkey=8:1572864:C` or `hotkey=press` sets or presses the shortcut. `scan=/folder` looks at what fills a folder or a disk, and `into=name` opens a folder of it (`..` goes up), `bin=name` asks to delete one. `connect=web1` opens a terminal, `connect=quick:web1` one in the terminal window and `connect=mac` one on this Mac. `click=400:114`, `double=400:114`, `drag=400:114:500:114` and `key=down` (or `return`, `escape`, `cmd-k`, or text to type) then act
/// like the mouse and keyboard, `press=Name` and `field=Name` use the control VoiceOver calls that, `menu=Edit>Redo` picks a menu item, `choose=Off` one of a menu opened by `press`, `wait=1` waits, and the state after each is printed. Add `-appearance light` or `-appearance dark` to choose the look.
enum WindowSnapshot {
    static func runIfAsked(_ model: AppModel) {
        let environment = ProcessInfo.processInfo.environment
        guard let path = environment["KITBAG_SNAPSHOT"] else { return }
        SheetTextView.pasteboard = NSPasteboard(name: .init("KitbagTest"))
        Reminders.record = { print("  \($0)"); fflush(stdout) }
        Task {
            while model.inventory == nil, model.loadError == nil { try? await Task.sleep(for: .milliseconds(20)) }
            for part in (environment["KITBAG_SHOW"] ?? "").split(separator: ",") {
                let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                switch pair[0] {
                case "host": model.host(named: pair[1]).map(model.show)
                case "group": model.spaceID = model.spaces.first { $0.name == pair[1] }?.id
                case "tab": model.panelTab = PanelTab(rawValue: pair[1]) ?? .settings
                case "page": model.page = SidebarPage(rawValue: pair[1]) ?? .hosts
                case "filter": model.filter = pair[1]
                case "browse": model.browseFiles(pair[1])
                case "search":
                    model.searchQuery = pair[1]
                    model.isSearching = true
                default: break
                }
            }
            NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
                nonisolated(unsafe) let menu = note.object as? NSMenu
                MainActor.assumeIsolated { openMenu = menu }
            }
            // Clicks only reach the front app.
            if environment["KITBAG_SHOW"]?.contains("click=") == true || environment["KITBAG_SHOW"]?.contains("double=") == true { NSApp.activate(ignoringOtherApps: true) }
            for part in (environment["KITBAG_SHOW"] ?? "").split(separator: ",") where ["click=", "key=", "press=", "field=", "wait=", "undo=", "select=", "soulver=", "clip=", "names=", "screen=", "import=", "menu=", "choose=", "go=", "pick=", "permit=", "open=", "trash=", "double=", "snippets=", "snippet=", "sheets=", "sheet=", "type=", "hotkey=", "scan=", "into=", "bin=", "termkey=", "drag=", "bring=", "code=", "connect=", "elsewhere=", "notice=", "tunnel=", "ports=", "overview=", "servers=", "run=", "chosen=", "tunnels="].contains(where: part.hasPrefix) {
                try? await Task.sleep(for: .milliseconds(220))
                // A comma in a name is written as a semicolon.
                await act(String(part).replacing(";", with: ","))
                try? await Task.sleep(for: .milliseconds(220))
                print("\(part): active=\(NSApp.isActive) key=\(NSApp.keyWindow != nil) page=\(model.page) group=\(model.currentSpace?.name ?? "-") host=\(model.selectedHost?.alias ?? "-") searching=\(model.isSearching) tab=\(model.panelTab) filter=\(model.filter) sheet=\(model.sheet?.rawValue ?? "-") notice=\(model.notice.map { "\($0.title): \($0.message)" } ?? "-") vault=\(model.vault.phase)/\(model.vault.items.map(\.name))/secrets:\(model.vault.secrets.map(\.path))/logins:\(model.vault.logins.map(\.content.title))/chrome:\(model.browser.isOn)\(model.browser.problem ?? "")/ssh:\(model.vault.available.count)/\(model.vault.syncState)/\(model.vault.notice.map { "\($0.title): \($0.message)" } ?? "-") agents=\(model.agents.isOn)/\(model.vault.sharedFolders)/asking:\(model.agents.current != nil)+\(model.agents.waitingCount)/log:\(model.agents.entries.map(\.outcome.rawValue))/\(model.agents.problem ?? "-")/files:\(model.files.summary)/snippets:\(model.snippets.phase) \(model.snippets.snippets.map(\.path)) open:\(model.snippets.open?.snippet.path ?? "-")/sheets:\(model.calculator.phase) \(model.calculator.texts.keys.sorted()) open:\(model.calculator.open.title) quick:\(model.calculator.quick.text.debugDescription) copied:\(SheetTextView.pasteboard.string(forType: .string) ?? "-") key:\(model.quickCalculator.shortcut.hotKey?.text ?? "-") \(model.quickCalculator.shortcut.problem ?? "")/disk:\(model.disk.summary)/tunnels:\(model.tunnels.summary)/servers:\(model.servers.summary)/runs:\(model.runs.summary)/term:\(terminals(model)) conflicts=\(model.conflicts.count) changes=\(changes(model))"); fflush(stdout)
            }
            try? await Task.sleep(for: .seconds(1.2))
            while model.isCheckingCloudflare { try? await Task.sleep(for: .milliseconds(50)) }
            try? await Task.sleep(for: .seconds(0.3))
            guard let view = front?.contentView?.superview,
                  let image = view.bitmapImageRepForCachingDisplay(in: view.bounds)
            else { exit(1) }
            view.cacheDisplay(in: view.bounds, to: image)
            do { try image.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path)) } catch { exit(1) }
            exit(0)
        }
    }

    private static var openMenu: NSMenu?

    /// The window, or the sheet, alert or popover over it.
    private static var front: NSWindow? {
        // A question from an agent floats over everything.
        if let question = NSApp.windows.first(where: { $0.isVisible && $0 is ApprovalPanel }) { return question }
        if let terminal = KitbagApp.model.quickTerminal.window { return terminal.attachedSheet ?? terminal.childWindows?.last { $0.isVisible && $0.canBecomeKey } ?? terminal }
        if let question = NSApp.windows.first(where: { $0.isVisible && $0 is FillInPanel }) { return question }
        if let calculator = NSApp.windows.first(where: { $0.isVisible && $0 is CalculatorPanel }) { return calculator }
        let main = NSApp.windows.first { $0.isVisible && $0.canBecomeMain && $0.sheetParent == nil }
        // The Settings window isn't the main scene's.
        if let settings = NSApp.windows.first(where: { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true }) { return settings }
        var sheet = main?.attachedSheet
        while let next = sheet?.attachedSheet { sheet = next }
        return NSApp.modalWindow ?? sheet ?? main?.childWindows?.last { $0.isVisible && $0.canBecomeKey } ?? main
    }

    /// The tabs of both windows with their panes. `>` is the one that has the keys, `*` the open tab.
    private static func terminals(_ model: AppModel) -> String {
        [model.terminals.main, model.terminals.quick].map { group in
            group.tabs.map { tab in
                (tab.id == group.selectedTabID ? "*" : "") + "[" + group.sessions(in: tab).map { session in
                    let hasKeys = (session.screen.view.window?.firstResponder as? NSView)?.isDescendant(of: session.screen.view) == true
                    return "\(session.id == tab.focusedID ? ">" : "")\(session.alias) \(session.phase) \(session.title)\(session.place) \(Int(session.screen.view.frame.width))x\(Int(session.screen.view.frame.height))\(hasKeys ? " keys" : "")\(session.hasNotice ? " notice" : "")"
                }.joined(separator: " | ") + "]"
            }.joined(separator: " ")
        }.joined(separator: " quick:") + (model.quickTerminal.isVisible ? "(shown)" : "(hidden)")
    }

    /// The edited lines, so a test can see exactly what a click did.
    private static func changes(_ model: AppModel) -> String {
        guard let draft = model.draft, model.hasChanges else { return "none" }
        return draft.documents.flatMap { path, document in
            document.lines.difference(from: draft.base.document(at: path)?.lines ?? []).map { change in
                switch change {
                case .insert(_, let line, _): "+" + line.text.trimmingCharacters(in: .whitespaces)
                case .remove(_, let line, _): "-" + line.text.trimmingCharacters(in: .whitespaces)
                }
            }
        }.joined(separator: " | ")
    }

    private struct Element {
        let names: [String], role: String, isEnabled: Bool, frame: CGRect, reference: AXUIElement
        func press() { AXUIElementPerformAction(reference, kAXPressAction as CFString) }
    }

    /// Everything VoiceOver can reach, asked the way VoiceOver asks.
    private static func elements() -> [Element] {
        func read(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
            var value: CFTypeRef?
            return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
        }
        var found: [Element] = []
        func walk(_ element: AXUIElement, _ depth: Int) {
            guard depth < 60 else { return }
            let names = [kAXDescriptionAttribute, kAXTitleAttribute, kAXValueAttribute, kAXPlaceholderValueAttribute].compactMap { read(element, $0) as? String }.filter { !$0.isEmpty }
            var point = CGPoint.zero, size = CGSize.zero
            if let value = read(element, kAXPositionAttribute) { AXValueGetValue(value as! AXValue, .cgPoint, &point) }
            if let value = read(element, kAXSizeAttribute) { AXValueGetValue(value as! AXValue, .cgSize, &size) }
            found.append(Element(names: names, role: read(element, kAXRoleAttribute) as? String ?? "", isEnabled: read(element, kAXEnabledAttribute) as? Bool ?? true,
                                 frame: CGRect(origin: point, size: size), reference: element))
            for child in read(element, kAXChildrenAttribute) as? [AXUIElement] ?? [] { walk(child, depth + 1) }
        }
        let app = AXUIElementCreateApplication(getpid())
        AXUIElementSetAttributeValue(app, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        for window in read(app, kAXWindowsAttribute) as? [AXUIElement] ?? [] { walk(window, 0) }
        return found
    }

    private static func act(_ step: String) async {
        // Also with every window closed.
        if step.hasPrefix("hotkey=") { if step == "hotkey=press" { HotKeyCenter.simulate(1) } else { KitbagApp.model.quickCalculator.shortcut.hotKey = HotKey(saved: String(step.dropFirst(7))) }; return }
        if step.hasPrefix("termkey=") { if step == "termkey=press" { HotKeyCenter.simulate(2) } else { KitbagApp.model.quickTerminal.shortcut.hotKey = HotKey(saved: String(step.dropFirst(8))) }; return }
        guard let window = front else { return }
        window.makeKeyAndOrderFront(nil)
        var step = step
        var value = step.split(separator: "=", maxSplits: 1)[1]
        if step.hasPrefix("wait=") { return }
        // The Edit menu is off while the app isn't in front.
        if step.hasPrefix("select=") { return (window.firstResponder as? NSText)?.selectAll(nil) ?? () }
        if step.hasPrefix("undo=") { return value == "redo" ? window.firstResponder?.undoManager?.redo() ?? () : window.firstResponder?.undoManager?.undo() ?? () }
        if step.hasPrefix("menu=") {
            let path = value.split(separator: ">").map(String.init)
            guard let menu = NSApp.mainMenu?.item(withTitle: path[0])?.submenu else { return print("  not found: \(value)") }
            menu.delegate?.menuNeedsUpdate?(menu)
            menu.update()
            guard let index = menu.items.firstIndex(where: { $0.title.hasPrefix(path[1]) && $0.isEnabled }) else { return print("  not available: \(value)") }
            menu.performActionForItem(at: index)
            return
        }
        if step.hasPrefix("go=") || step.hasPrefix("pick=") || step.hasPrefix("permit=") || step.hasPrefix("open=") || step.hasPrefix("trash=") {
            let files = KitbagApp.model.files, parts = value.split(separator: ":", maxSplits: 1).map(String.init), pane = parts[0] == "left" ? files.left : files.right
            if step.hasPrefix("permit="), let spot = pane.spot, let entry = pane.shown.first(where: { $0.name == parts[1] }) {
                files.permissions = .init(pane: pane, spot: spot, path: "\(pane.path)/\(entry.name)", entry: entry)
                return
            }
            if step.hasPrefix("open=") {
                guard let entry = pane.shown.first(where: { $0.name == parts[1] }) else { return print("  not found: \(value)") }
                return files.openEntry(entry, in: pane)
            }
            if step.hasPrefix("trash=") { return files.delete(pane.shown.filter { parts[1].split(separator: "+").map(String.init).contains($0.name) }, in: pane) }
            if step.hasPrefix("go=") { files.go(to: parts[1], in: pane) } else { pane.selection = Set(parts[1].split(separator: "+").map(String.init)) }
            return
        }
        let snippets = KitbagApp.model.snippets
        if step.hasPrefix("elsewhere=") {
            Expander.record = { print("  \($0.replacing("\n", with: " ⏎ "))"); fflush(stdout) }
            for character in value { KitbagApp.model.expander.typeElsewhere(String(character)) }
            return
        }
        if step.hasPrefix("notice=") { return KitbagApp.model.terminals.sessions.first(where: \.hasNotice).map { KitbagApp.model.showTerminal($0.id) } ?? print("  no notice") }
        if step.hasPrefix("tunnel=") {
            // `tunnel=web1:local:8080 localhost:80` makes one, `tunnel=web1:8080` turns the one on that port on or off.
            let tunnels = KitbagApp.model.tunnels, parts = value.split(separator: ":", maxSplits: 2).map(String.init)
            if parts.count == 3, let kind = PortForward.Kind(rawValue: parts[1]) { return PortForward(kind, words: parts[2].split(separator: " ").map(String.init)).map { tunnels.add(HostForward(alias: parts[0], forward: $0)) } ?? print("  not a tunnel") }
            guard let item = tunnels.hosts.first(where: { $0.alias == parts[0] })?.forwards.first(where: { $0.forward.port == Int(parts[1]) }) else { return print("  not found: \(value)") }
            return tunnels.setOn(!tunnels.wanted.contains(item), item)
        }
        if step.hasPrefix("tunnels=") { KitbagApp.model.tunnels.tab = value == "ports" ? .ports : value == "cloudflare" ? .cloudflare : .forwards; return }
        if step.hasPrefix("overview=") { return KitbagApp.model.showOverview(of: String(value)) }
        if step.hasPrefix("servers=") {
            // `servers=run` shows the other tab, `servers=containers` and `servers=state` a part of the open server, `servers=all` leaves it.
            let servers = KitbagApp.model.servers
            switch value { case "run": servers.tab = .run; case "containers": servers.part = .containers; case "state": servers.part = .state; default: (servers.tab, servers.selected) = (.servers, nil) }
            return
        }
        if step.hasPrefix("chosen=") { KitbagApp.model.runs.chosen = Set(value.split(separator: "+").map(String.init)); return }
        if step.hasPrefix("run=") { KitbagApp.model.runs.command = String(value); return }
        if step.hasPrefix("ports=") { return KitbagApp.model.showPorts(of: value == "mac" ? nil : String(value)) }
        if step.hasPrefix("connect=") { return value == "mac" ? KitbagApp.model.openLocalTerminal() : value.hasPrefix("quick:") ? KitbagApp.model.openTerminal(String(value.dropFirst(6)), at: .newTab(isQuick: true)) : KitbagApp.model.openTerminal(String(value)) }
        if step.hasPrefix("snippets=") { return snippets.use(String(value)) }
        if step.hasPrefix("snippet=") { return snippets.select(snippets.snippets.first { $0.path == value }) }
        if step.hasPrefix("bring=") { return await snippets.importSnippets(URL(fileURLWithPath: String(value))) }
        if step.hasPrefix("code=") { snippets.open?.snippet.parts[0].code = String(value); return }
        let calculator = KitbagApp.model.calculator
        if step.hasPrefix("sheets=") { return calculator.use(String(value)) }
        if step.hasPrefix("soulver=") { return await calculator.importSoulver(URL(fileURLWithPath: String(value))) }
        if step.hasPrefix("clip=") { return print("  clip: \((SheetTextView.pasteboard.string(forType: .string) ?? "-").replacing("\n", with: " ⏎ "))") }
        if step.hasPrefix("sheet=") { return calculator.select(value == "quick" ? nil : String(value)) }
        if step.hasPrefix("type=") { calculator.open.text = String(value).replacing("|", with: "\n"); return }
        let disk = KitbagApp.model.disk
        if step.hasPrefix("scan=") { return disk.start(folder: String(value)) }
        if step.hasPrefix("bin=") {
            guard let item = disk.items.first(where: { $0.name == value }) else { return print("  not found: \(value)") }
            return disk.askToTrash(item)
        }
        if step.hasPrefix("into=") {
            if value == ".." { return disk.goUp() }
            guard let folder = disk.items.first(where: { $0.name == value })?.folder else { return print("  not found: \(value)") }
            return disk.enter(folder)
        }
        if step.hasPrefix("import=") { return await KitbagApp.model.vault.importLogins(URL(fileURLWithPath: String(step.dropFirst(7)))) }
        if step.hasPrefix("screen=") {
            let text = (window is QuickTerminalPanel ? KitbagApp.model.terminals.quick : KitbagApp.model.terminals.main).selected?.screen.text ?? "none"
            print("  window: \(window.windowNumber)")
            fflush(stdout)
            print("  screen: " + text.split(separator: "\n").map { $0.replacingOccurrences(of: "\0", with: " ").trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: " ⏎ "))
            return
        }
        if step.hasPrefix("names=") {
            print("  names: " + elements().filter { !$0.names.isEmpty }.map { "\($0.role.dropFirst(2)):\($0.names.joined(separator: "/"))\($0.isEnabled ? "" : " (off)")" }.joined(separator: " | ").replacing("\n", with: " ⏎ "))
            return
        }
        if step.hasPrefix("choose=") {
            guard let menu = openMenu else { return print("  no menu is open") }
            func find(_ path: ArraySlice<String>, in menu: NSMenu) -> (NSMenu, Int)? {
                menu.delegate?.menuNeedsUpdate?(menu)
                menu.update()
                guard let index = menu.items.firstIndex(where: { $0.title == path.first }) else { return nil }
                return path.count == 1 ? (menu, index) : menu.items[index].submenu.flatMap { find(path.dropFirst(), in: $0) }
            }
            let found = find(value.split(separator: ">").map(String.init)[...], in: menu)
            menu.cancelTrackingWithoutAnimation()
            guard let found, found.0.items[found.1].isEnabled else { return print("  not available: \(value) in \(menu.items.map(\.title))") }
            found.0.performActionForItem(at: found.1)
            return
        }
        if step.hasPrefix("press=") || step.hasPrefix("field=") {
            let isField = step.hasPrefix("field="), name = String(value)
            guard let element = elements().last(where: { $0.names.contains(name) && $0.isEnabled && (isField ? $0.role == kAXTextFieldRole || $0.role == kAXTextAreaRole : $0.role != kAXStaticTextRole) }) else {
                print("  not found: \(value)")
                return
            }
            if !isField, element.role != kAXPopUpButtonRole {
                // A press that opens a menu doesn't return until the menu closes.
                DispatchQueue.main.async { element.press() }
                return
            }
            // A click only puts the cursor in a text view when the app is in front.
            if element.role == kAXTextAreaRole {
                AXUIElementSetAttributeValue(element.reference, kAXFocusedAttribute as CFString, kCFBooleanTrue)
                return
            }
            // Screen points are counted from the top left of the first screen.
            let frame = element.frame, top = (NSScreen.screens.first?.frame.maxY ?? 0) - window.frame.maxY
            step = "click="
            value = "\(frame.midX - window.frame.minX):\(frame.midY - top)"
        }
        if step.hasPrefix("click=") || step.hasPrefix("double=") || step.hasPrefix("drag=") {
            let isDouble = step.hasPrefix("double=")
            let window = front ?? window
            let point = value.split(separator: ":").compactMap { Double($0) }
            let location = NSPoint(x: point[0], y: window.frame.height - point[1])
            func post(_ type: NSEvent.EventType, _ delay: Double, _ count: Int = 1, at place: NSPoint? = nil) {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                    NSEvent.mouseEvent(with: type, location: place ?? location, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                       context: nil, eventNumber: 1, clickCount: count, pressure: type == .leftMouseDown ? 1 : 0).map { NSApp.postEvent($0, atStart: false) }
                }
            }
            if step.hasPrefix("drag=") {
                let end = NSPoint(x: point[2], y: window.frame.height - point[3])
                post(.leftMouseDown, 0)
                for part in 1...8 { post(.leftMouseDragged, 0.02 * Double(part), at: NSPoint(x: location.x + (end.x - location.x) * Double(part) / 8, y: location.y + (end.y - location.y) * Double(part) / 8)) }
                return post(.leftMouseUp, 0.18, at: end)
            }
            post(.leftMouseDown, 0)
            post(.leftMouseUp, 0.05)
            if isDouble {
                post(.leftMouseDown, 0.1, 2)
                post(.leftMouseUp, 0.15, 2)
            }
            return
        }
        let named: [String: (String, UInt16, NSEvent.ModifierFlags)] = [
            "down": ("\u{F701}", 125, [.function, .numericPad]), "up": ("\u{F700}", 126, [.function, .numericPad]),
            "return": ("\r", 36, []), "cmd-return": ("\r", 36, .command), "escape": ("\u{1B}", 53, []), "cmd-k": ("k", 40, .command), "cmd-2": ("2", 19, .command), "group-1": ("1", 18, [.command, .option]), "sidebar": ("s", 1, [.command, .control]),
            "cmd-s": ("s", 1, .command), "cmd-n": ("n", 45, .command), "cmd-z": ("z", 6, .command), "cmd-shift-z": ("Z", 6, [.command, .shift]), "cmd-a": ("a", 0, .command),
            "cmd-shift-d": ("D", 2, [.command, .shift]), "cmd-]": ("]", 30, .command), "cmd-[": ("[", 33, .command), "cmd-t": ("t", 17, .command), "cmd-up": ("\u{F700}", 126, [.command, .function, .numericPad]),
            "pane-left": ("\u{F702}", 123, [.command, .control, .function, .numericPad]), "pane-up": ("\u{F700}", 126, [.command, .control, .function, .numericPad]),
            "cmd-shift-c": ("C", 8, [.command, .shift]), "cmd-d": ("d", 2, .command), "cmd-w": ("w", 13, .command), "tab": ("\t", 48, []), "delete": ("\u{7F}", 51, []), "space": (" ", 49, []),
            "left": ("\u{F702}", 123, [.function, .numericPad]), "right": ("\u{F703}", 124, [.function, .numericPad]), "cmd-backslash": ("\\", 42, .command), "cmd-slash": ("/", 44, .command), "line-up": ("\u{F700}", 126, [.command, .control, .function, .numericPad]), "line-down": ("\u{F701}", 125, [.command, .control, .function, .numericPad]), "copy-answers": ("C", 8, [.command, .option, .shift]), "forward-delete": ("\u{F728}", 117, .function),
        ]
        for (characters, code, flags) in named[String(value)].map({ [$0] }) ?? value.map({ (String($0), 0, []) }) {
            if flags.contains(.command) {
                // Only macOS fills in the letters the way that menus look for them.
                let event = CGEvent(keyboardEventSource: nil, virtualKey: code, keyDown: true)
                event?.flags = CGEventFlags(rawValue: UInt64(flags.rawValue))
                // An app that isn't in front doesn't ask its views about shortcuts.
                if !NSApp.isActive, let keys = event.flatMap(NSEvent.init(cgEvent:)), (window.firstResponder as? NSView)?.performKeyEquivalent(with: keys) == true { continue }
                event.flatMap(NSEvent.init(cgEvent:)).map { NSApp.postEvent($0, atStart: false) }
                continue
            }
            for type in [NSEvent.EventType.keyDown, .keyUp] {
                NSEvent.keyEvent(with: type, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                 context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code).map { NSApp.postEvent($0, atStart: false) }
            }
        }
    }
}
#endif
