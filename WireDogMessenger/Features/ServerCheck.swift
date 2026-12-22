#if DEMO_DATA
import SwiftUI

/// Test builds only: can the app reach the server, and the server its database?
struct ServerCheckScreen: View {
    private struct Outcome: Identifiable {
        let id: String
        let ok: Bool
        let text: String
    }

    @Environment(\.dismiss) private var dismiss
    @State private var address = AppConfig.apiBaseURL?.absoluteString ?? ""
    @State private var outcomes: [Outcome] = []
    @State private var running = false

    var body: some View {
        VStack(spacing: 0) {
            NavBar(title: "Server check", backTitle: "Back", onBack: { dismiss() })
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Server address").wdFont(14).foregroundStyle(WD.text2)
                    TextField("https://", text: $address)
                        .wdMono(15)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .wdField()
                    Button(running ? "Checking..." : "Check") {
                        Task { await check() }
                    }
                    .buttonStyle(.wdPrimary)
                    .disabled(running)
                    ForEach(outcomes) { outcome in
                        Banner(kind: outcome.ok ? .success : .error, text: outcome.text, margin: 0)
                    }
                }
                .padding(20)
            }
        }
        .wdScreen()
    }

    private func check() async {
        running = true
        defer { running = false }
        outcomes = []

        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let base = URL(string: trimmed), base.scheme != nil, base.host != nil else {
            outcomes = [Outcome(id: "address", ok: false, text: "That isn't a web address.")]
            return
        }
        outcomes.append(await request(base.appending(path: "health"), label: "Server"))
        outcomes.append(await request(base.appending(path: "health/ready"), label: "Database"))
    }

    private func request(_ url: URL, label: String) async -> Outcome {
        // Nothing cached and no cookies. A sleeping server can take a while to answer.
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        let started = Date()
        do {
            let (_, response) = try await session.data(from: url)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            let milliseconds = Int(Date().timeIntervalSince(started) * 1000)
            let line = "\(url.host() ?? "?")\(url.path()) HTTP \(status) in \(milliseconds) ms"
            if status == 200 { AppLog.info("server", line) } else { AppLog.error("server", line) }
            return Outcome(id: label, ok: status == 200,
                           text: "\(label): HTTP \(status) in \(milliseconds) ms")
        } catch {
            let code = (error as NSError).code
            AppLog.error("server", "\(url.host() ?? "?")\(url.path()) failed, code \(code): \(error.localizedDescription)")
            return Outcome(id: label, ok: false, text: "\(label): \(error.localizedDescription)")
        }
    }
}
#endif
