import Testing
@testable import SSHRuntime

@Suite struct GoogleCloudTests {
    private let machine = GoogleCloud.Machine(id: "123456", name: "web", zone: "europe-west1-b", isRunning: true, address: nil)

    @Test func theList() throws {
        let json = """
        [{"id":"2","name":"web","networkInterfaces":[{"accessConfigs":[{"natIP":"203.0.113.7"}]}],"status":"RUNNING","zone":"europe-west1-b"},
         {"id":"1","name":"db","networkInterfaces":[{}],"status":"TERMINATED","zone":"europe-west1-b"},
         {"id":"3","name":"x; rm -rf ~","status":"RUNNING","zone":"europe-west1-b"},{"id":"3 4","name":"y","status":"RUNNING","zone":"a"},{"id":"4","name":"--flag","status":"RUNNING","zone":"a"}]
        """
        let machines = try GoogleCloud.machines(json)
        #expect(machines.map(\.name) == ["db", "web"])
        #expect(!machines[0].isRunning && machines[0].address == nil && machines[1].address == "203.0.113.7")
        #expect(throws: GoogleCloud.Failure.self) { try GoogleCloud.machines("Listed 0 items.") }
    }

    @Test func throughTheTunnel() throws {
        let line = #"/usr/bin/ssh -t -i /Users/me/.ssh/google_compute_engine -o CheckHostIP=no -o HostKeyAlias=compute.123456 -o "ProxyCommand /usr/bin/python3 -S /x/gcloud.py compute start-iap-tunnel web %p --listen-on-stdin --project=shop --zone=europe-west1-b" me_example_com@compute.123456"# + "\n"
        let options = Dictionary(uniqueKeysWithValues: try GoogleCloud.options(fromDryRun: line, machine, project: "shop", program: "/opt/homebrew/bin/gcloud"))
        #expect(options["HostName"] == "compute.123456" && options["User"] == "me_example_com" && options["HostKeyAlias"] == "compute.123456")
        #expect(options["ProxyCommand"] == "/opt/homebrew/bin/gcloud compute start-iap-tunnel web %p --listen-on-stdin --project=shop --zone=europe-west1-b --verbosity=warning")
    }

    @Test func overAPublicAddress() throws {
        let options = Dictionary(uniqueKeysWithValues: try GoogleCloud.options(fromDryRun: "/usr/bin/ssh -t -i /k -o HostKeyAlias=compute.123456 me@203.0.113.7", machine, project: "shop", program: "gcloud"))
        #expect(options["HostName"] == "203.0.113.7" && options["ProxyCommand"] == nil)
    }

    @Test func whatItRefuses() {
        for text in ["", "ssh", "ssh me@$(id)", "ssh -o CertificateFile=/k-cert.pub me@203.0.113.7"] {
            #expect(throws: GoogleCloud.Failure.self) { try GoogleCloud.options(fromDryRun: text, machine, project: "shop", program: "gcloud") }
        }
        #expect(throws: GoogleCloud.Failure.self) { try GoogleCloud.options(fromDryRun: "ssh me@203.0.113.7", machine, project: "shop; id", program: "gcloud") }
        #expect(GoogleCloud.isProject("example.com:web-1") && !GoogleCloud.isProject("--project") && !GoogleCloud.isProject("a b"))
    }

    @Test func reasons() {
        #expect(GoogleCloud.reason("WARNING: old\nERROR: (gcloud.compute) You are not signed in.\n\nRun:\n  gcloud auth login\n") == "ERROR: (gcloud.compute) You are not signed in.\nRun:\ngcloud auth login")
        #expect(GoogleCloud.reason("") == "gcloud failed without saying why.")
    }
}
