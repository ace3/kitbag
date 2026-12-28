import SSHRuntime
import SwiftUI

/// Picks a machine from gcloud's list and adds it as a host.
struct GoogleCloudSheet: View {
    let model: AppModel
    @ViewState private var cloud: GoogleCloud?
    @ViewState private var project = ""
    /// Whose machines are shown.
    @ViewState private var listed = ""
    @ViewState private var machines: [GoogleCloud.Machine]?
    @ViewState private var chosen: String?
    @ViewState private var name = ""
    @ViewState private var group: String?
    @ViewState private var setsUp = true
    @ViewState private var status = ""
    @ViewState private var problem: String?
    @ViewState private var work: Task<Void, Never>?

    private var machine: GoogleCloud.Machine? { machines?.first { $0.id == chosen } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Add a Google Cloud Machine").font(.title3.weight(.semibold))
            if cloud == nil, work == nil {
                Text("Kitbag uses Google’s own gcloud program, which isn’t installed. Install it, sign in with “gcloud auth login”, then open this again.")
                Link("Install gcloud", destination: URL(string: "https://cloud.google.com/sdk/docs/install")!)
            } else {
                HStack {
                    TextField("Project", text: $project, prompt: Text("Project ID")).onSubmit(list)
                    Button("List Machines", action: list).disabled(project.isEmpty || work != nil)
                }
                List(machines ?? [], selection: $chosen) { machine in
                    HStack {
                        Text(machine.name)
                        Spacer()
                        Text(machine.isRunning ? machine.address == nil ? "Through Google’s tunnel" : "Public address" : "Stopped").foregroundStyle(.secondary)
                        Text(machine.zone).foregroundStyle(.secondary)
                    }
                    .font(.callout)
                    .selectionDisabled(!machine.isRunning)
                    .opacity(machine.isRunning ? 1 : 0.5)
                }
                .frame(height: 180)
                .overlay { if machines?.isEmpty == true { Text("No machines in this project").foregroundStyle(.secondary) } }
                Form {
                    TextField("Name", text: $name, prompt: Text("web-1"))
                    Picker("Group", selection: $group) {
                        Text("Ungrouped").tag(String?.none)
                        ForEach(model.groupChoices, id: \.id) { Text($0.title).tag(String?.some($0.id)) }
                    }
                }
                .disabled(machine == nil)
                VStack(alignment: .leading, spacing: 4) {
                    Toggle("Sign in once with gcloud now", isOn: $setsUp)
                    Text("Needed the first time. gcloud makes a key if you have none, puts its public part on Google Cloud, and remembers the machine’s own key.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    if setsUp, let machine {
                        Text("gcloud " + GoogleCloud.setUpArguments(machine, project: listed).joined(separator: " ")).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .disabled(machine == nil)
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle").font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if work != nil {
                    ProgressView().controlSize(.small)
                    Text(status).font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Cancel") { work?.cancel(); model.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Add", action: add).keyboardShortcut(.defaultAction).disabled(machine == nil || work != nil || name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 520)
        .onAppear {
            group = model.currentSpace?.groupID
            cloud = GoogleCloud.find(home: model.home)
            guard let cloud else { return }
            start("Asking gcloud for your project") {
                project = await cloud.currentProject() ?? ""
                if !project.isEmpty { try await load(cloud) }
            }
        }
        .onChange(of: chosen) { name = machine?.name ?? "" }
    }

    private func start(_ text: String, _ body: @escaping () async throws -> Void) {
        (status, problem) = (text, nil)
        work = Task {
            do { try await body() } catch { if !Task.isCancelled { problem = (error as? GoogleCloud.Failure)?.message ?? model.explain(error) } }
            work = nil
        }
    }

    private func load(_ cloud: GoogleCloud) async throws {
        status = "Listing the machines"
        let project = project.trimmingCharacters(in: .whitespaces)
        machines = try await cloud.machines(in: project)
        (listed, chosen) = (project, nil)
    }

    private func list() {
        guard let cloud, work == nil else { return }
        start("Listing the machines") { try await load(cloud) }
    }

    private func add() {
        guard let cloud, let machine else { return }
        let project = listed, name = name.trimmingCharacters(in: .whitespaces)
        start(setsUp ? "Signing in with gcloud. The first time can take a minute." : "Asking gcloud how to connect") {
            if setsUp { try await cloud.setUp(machine, project: project) }
            let options = try await cloud.options(for: machine, project: project)
            guard !Task.isCancelled else { return }
            if model.addHost(name, options: options, group: group) { model.sheet = nil }
        }
    }
}
