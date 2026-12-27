import SwiftUI

/// The few things a host needs. Everything else is set in its panel afterwards.
struct NewHostSheet: View {
    let model: AppModel
    @ViewState private var name = ""
    @ViewState private var address = ""
    @ViewState private var user = ""
    @ViewState private var port = ""
    @ViewState private var group: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("New Host").font(.title3.weight(.semibold))
            Form {
                TextField("Name", text: $name, prompt: Text("web-1"))
                TextField("Address", text: $address, prompt: Text("web-1.example.com"))
                TextField("User", text: $user, prompt: Text(NSUserName()))
                TextField("Port", text: $port, prompt: Text("22"))
                Picker("Group", selection: $group) {
                    Text("Ungrouped").tag(String?.none)
                    ForEach(model.groupChoices, id: \.id) { Text($0.title).tag(String?.some($0.id)) }
                }
            }
            HStack {
                Spacer()
                Button("Cancel") { model.sheet = nil }.keyboardShortcut(.cancelAction)
                Button("Add") {
                    if model.addHost(name.trimmingCharacters(in: .whitespaces), options: [("HostName", address), ("User", user), ("Port", port)], group: group) { model.sheet = nil }
                }
                .keyboardShortcut(.defaultAction)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear { group = model.currentSpace?.groupID }
    }
}
