import XCTest
import LoomKit
import LoomShell

/// The Agent feed's four commands, and the switch that makes a session produce insights, against a
/// real loomd that the harness starts with its own state directory and port.
///
/// Like `ContractTests` it runs only when `LOOMD_BIN` names a daemon binary, never uses port 7440
/// or `~/.loom`, calls no model (the configured one is never reached), and stops only the process
/// it started. The daemon is started with `[insights] development = "on"` for the first test, and
/// with the default for the second, which is what a daemon without the flag answers.
final class InsightsContractTests: XCTestCase {
    private struct Running {
        let daemon: Process
        let root: URL
        let state: URL
        let workspace: URL
        let config: URL
    }

    private func launch(port: Int, insights: Bool) async throws -> Running {
        guard let binary = ProcessInfo.processInfo.environment["LOOMD_BIN"] else { throw XCTSkip("set LOOMD_BIN=<loomd>") }
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("loom-contract-\(UUID().uuidString)")
        let state = root.appendingPathComponent("state")
        let home = root.appendingPathComponent("home")
        let workspace = root.appendingPathComponent("ws")
        for directory in [state, home, workspace] { try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true) }
        let config = root.appendingPathComponent("loom.toml")
        try """
        [models.fake]
        dialect = "openai"
        base_url = "http://127.0.0.1:1/v1"
        api_key_env = "FAKE_KEY"
        model_id = "fake"
        thinking = "unsupported"
        context_window = 200000
        max_output_tokens = 4096

        [roles]
        main = ["fake"]
        summarize = ["fake"]

        \(insights ? "[insights]\ndevelopment = \"on\"" : "")
        """.write(to: config, atomically: true, encoding: .utf8)

        let daemon = Process()
        daemon.executableURL = URL(fileURLWithPath: binary)
        daemon.arguments = ["--config", config.path, "--state-dir", state.path, "--bind", "127.0.0.1:\(port)"]

        // A checkout's daemon looks for its sandbox helper in the working directory, so it is named beside the binary.
        let helper = URL(fileURLWithPath: binary).deletingLastPathComponent().appendingPathComponent("loom-exec")
        if FileManager.default.isExecutableFile(atPath: helper.path) { daemon.arguments? += ["--helper", helper.path] }
        var environment = ProcessInfo.processInfo.environment.filter { !$0.key.hasPrefix("LOOM_") }
        environment["HOME"] = home.path
        environment["FAKE_KEY"] = "placeholder"
        daemon.environment = environment
        let log = root.appendingPathComponent("loomd.log")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        let handle = try FileHandle(forWritingTo: log)
        daemon.standardOutput = handle
        daemon.standardError = handle
        try daemon.run()
        return Running(daemon: daemon, root: root, state: state, workspace: workspace, config: config)
    }

    private func stop(_ running: Running) {
        // The harness's own daemon wrote this log, and a failed run is read from its last lines.
        if !running.daemon.isRunning || ProcessInfo.processInfo.environment["INSIGHTS_CONTRACT_LOG"] != nil {
            let log = running.root.appendingPathComponent("loomd.log")
            if let text = try? String(contentsOf: log, encoding: .utf8) {
                print("loomd exited=\(!running.daemon.isRunning) log tail:\n" + text.split(separator: "\n").suffix(12).joined(separator: "\n"))
            }
        }
        if running.daemon.isRunning { running.daemon.terminate() }
        try? FileManager.default.removeItem(at: running.root)
    }

    private func connect(_ running: Running) async throws -> (DaemonHost, ControlClient) {
        var found: DaemonEndpoint?
        for _ in 0..<100 {
            found = try? DaemonDiscovery.discover(root: running.state)
            if found != nil { break }
            try await Task.sleep(for: .milliseconds(300))
        }
        _ = try XCTUnwrap(found, "loomd published no endpoint record")
        let state = running.state
        let host = DaemonHost(open: {
            let endpoint = try DaemonDiscovery.discover(root: state)
            return (endpoint, WebSocket(url: try endpoint.url(path: "/v2/control"), bearer: endpoint.token))
        })
        await host.start()
        var connected = false
        for await output in host.outputs {
            if case .state(.connected) = output { connected = true; break }
        }
        XCTAssertTrue(connected, "the host never reached the connected state")
        let control = ControlClient(exchange: host)
        var status: DaemonStatus?
        for _ in 0..<40 where status == nil {
            status = try? await control.status()
            if status == nil { try await Task.sleep(for: .milliseconds(500)) }
        }
        XCTAssertNotNil(status, "the daemon never answered status")
        return (host, control)
    }

    /// With the flag on, a session the credential does not hold has no head, a mark on it is a typed
    /// refusal and not a failure or "off", and the switch is served and refuses it by name.
    func testTheReadsAndAMarkAgainstARealDaemonWithTheFlagOn() async throws {
        let running = try await launch(port: 17744, insights: true)
        defer { stop(running) }
        let (host, control) = try await connect(running)
        defer { Task { await host.stop() } }
        let stranger = "0198c0de-0000-7000-8000-000000000001"

        let heads = try await control.insightHeads(sessions: [stranger])
        XCTAssertTrue(heads.heads.isEmpty, "a session the credential does not hold has no head")
        let cards = try await control.insightCards(sessions: [stranger])
        XCTAssertTrue(cards.rows.isEmpty)

        do {
            try await control.markInsightCard(session: InsightSessionID(stranger), card: "nope", kind: .useful, view: "0.0.1.0123456789abcdef0123456789abcdef")
            XCTFail("a mark on a session nobody holds was stored")
        } catch let error as InsightsError {
            guard case .refused(let refusal) = error else { return XCTFail("a refusal was expected, got \(error)") }
            XCTAssertNotEqual(refusal, .off, "the flag is on")
            XCTAssertTrue([InsightsRefusal.notFound, .staleView, .forbidden].contains(refusal), "unexpected refusal \(refusal)")
        }

        let current = await host.epoch()
        let epoch = try XCTUnwrap(current)
        do {
            _ = try await host.request("insights.switch", body: ["session": .string(stranger), "switch": "off", "epoch": .string(epoch)], priority: .owner)
            XCTFail("a switch on a session nobody holds was served")
        } catch LoomError.server(let code, _, _) {
            XCTAssertEqual(code, "not_found")
        }
        await control.close()
    }

    /// The session panel's menu: turning a session off by the typed client is served and refuses a
    /// session nobody holds with `not_found`, and deleting is answered as the refusal that today means
    /// an unknown command (`insights.delete` is defined by 135 and not served yet), never as a crash.
    func testTheMenusSwitchOffAndDeleteAreTypedAgainstARealDaemon() async throws {
        let running = try await launch(port: 17748, insights: true)
        defer { stop(running) }
        let (host, control) = try await connect(running)
        defer { Task { await host.stop() } }
        let stranger = InsightSessionID("0198c0de-0000-7000-8000-000000000001")

        do {
            try await control.switchInsightsOff(session: stranger)
            XCTFail("a switch on a session nobody holds was served")
        } catch let error as InsightsError {
            // A daemon built before the Insights door answers an unknown command, which reads as off.
            if error.refusal == .off { throw XCTSkip("this loomd does not serve insights.switch") }
            XCTAssertEqual(error.refusal, .notFound)
        }
        do {
            try await control.deleteInsights(session: stranger)
            XCTFail("a delete on a session nobody holds was served")
        } catch let error as InsightsError {
            XCTAssertNotNil(error.refusal, "the refusal is typed: \(error)")
        }
        await control.close()
    }

    /// Which of the commands the session tab would like are served. With the flag on, `sessions.insights`
    /// (the model and the two facts folds), `insights.source` (a card's records) and `insights.delete` are
    /// answered as an unknown command by the daemon this suite is pointed at, which the client types as off.
    /// The case states that, so the day a daemon serves one the case fails and says so.
    func testTheCommandsTheTabCannotUseYetAreUnknownToTheDaemon() async throws {
        let running = try await launch(port: 17749, insights: true)
        defer { stop(running) }
        let (host, control) = try await connect(running)
        defer { Task { await host.stop() } }
        let current = await host.epoch()
        let epoch = try XCTUnwrap(current)
        let session = "0198c0de-0000-7000-8000-000000000001"
        let bodies: [(String, JSONValue)] = [
            ("sessions.insights", ["session": .string(session), "epoch": .string(epoch)]),
            ("insights.source", ["session": .string(session), "id": "f1", "epoch": .string(epoch)]),
            ("insights.delete", ["session": .string(session), "confirm": "delete_insights", "epoch": .string(epoch)]),
        ]
        for (command, body) in bodies {
            do {
                _ = try await host.request(command, body: body, priority: .owner)
                XCTFail("\(command) was served, so the tab can use it now")
            } catch LoomError.server(let code, let message, _) {
                XCTAssertEqual(message, "unsupported control command", "\(command) (\(code))")
            }
        }
        await control.close()
    }

    /// A running session: a recipient that is not the route's is refused with a conflict, and turning
    /// the session on with the route's own is served. It needs a daemon that can start a session, so
    /// it is skipped where the daemon says it has no sandbox helper.
    func testTheSwitchRefusesAWrongRecipientAndTurnsOnWithTheRoutes() async throws {
        let running = try await launch(port: 17746, insights: true)
        defer { stop(running) }
        let (host, control) = try await connect(running)
        defer { Task { await host.stop() } }

        let record = try await control.createSession(requestKey: UUID().uuidString, workspace: running.workspace.path, name: "insights", configuration: running.config.path)
        do {
            _ = try await control.openUntilResident(sessionID: record.id)
        } catch {
            throw XCTSkip("this daemon cannot start a session here: \(error)")
        }
        let current = await host.epoch()
        let epoch = try XCTUnwrap(current)
        func switchOn(_ recipient: JSONValue) async throws -> JSONValue {
            try await host.request("insights.switch", body: [
                "session": .string(record.id), "switch": "on", "recipient": recipient, "epoch": .string(epoch),
            ], priority: .owner)
        }
        let wrong: JSONValue = ["dialect": "openai", "scheme": "https", "host": "inference.example.invalid", "port": 443, "path": "/v1", "key_name": "EXAMPLE_API_KEY", "profile": .null]
        var returned: JSONValue?
        do {
            _ = try await switchOn(wrong)
            XCTFail("a recipient that is not the route's was accepted")
        } catch LoomError.server(let code, _, let details) {
            XCTAssertEqual(code, "conflict")

            // The refusal names the current recipient in its own members (`recipient` and `words`), which the
            // control lane does not carry (it keeps only `details`), so this reads nil against loomd today and the
            // route's recipient is taken from the configuration instead.
            returned = details?["recipient"]
        }
        let route: JSONValue = returned ?? ["dialect": "openai", "scheme": "http", "host": "127.0.0.1", "port": 1, "path": "/v1", "key_name": "FAKE_KEY", "profile": .null]
        let reply = try await switchOn(route)
        XCTAssertEqual(reply["insights_switch"]?["switch"]?.string, "on")
        XCTAssertEqual(reply["insights_switch"]?["session"]?.string, record.id)
        await control.close()
    }

    /// The consent flow against a real daemon: the probe names the route's recipient and turns nothing
    /// on, approving with exactly that recipient turns Insights on, and off and on again works. The
    /// summarize route points at a port nothing listens on, so no model is ever reached.
    func testTheProbeNeverTurnsOnAndApprovingTurnsOnAndOffAndOnAgainWorks() async throws {
        let running = try await launch(port: 17750, insights: true)
        defer { stop(running) }
        let (host, control) = try await connect(running)
        defer { Task { await host.stop() } }

        let record = try await control.createSession(requestKey: UUID().uuidString, workspace: running.workspace.path, name: "turn-on", configuration: running.config.path)
        do {
            _ = try await control.openUntilResident(sessionID: record.id)
        } catch {
            throw XCTSkip("this daemon cannot start a session here: \(error)")
        }
        let id = InsightSessionID(record.id)

        // The probe is a conflict that names the route's recipient, and nothing is stored by it.
        let probe = try await control.switchInsightsOn(session: id, recipient: InsightsWire.probeRecipient)
        guard case .needsApproval(let recipient) = probe else { return XCTFail("the probe answered \(probe)") }
        XCTAssertFalse(recipient.words.isEmpty)
        XCTAssertNotEqual(recipient.json["host"]?.string, "recipient-probe.invalid")
        let afterProbe = try await control.insightHeads(sessions: [record.id])
        XCTAssertFalse(afterProbe.heads.contains { $0.status == .working || $0.status == .current }, "the probe turned Insights on")

        // Approving sends back exactly that recipient.
        let approved = try await control.switchInsightsOn(session: id, recipient: recipient.json)
        XCTAssertEqual(approved, .turnedOn)

        // Off, and on again with the same two presses.
        try await control.switchInsightsOff(session: id)
        let again = try await control.switchInsightsOn(session: id, recipient: InsightsWire.probeRecipient)
        XCTAssertEqual(again, probe, "the route is the same, so the daemon names the same recipient")
        let back = try await control.switchInsightsOn(session: id, recipient: recipient.json)
        XCTAssertEqual(back, .turnedOn)
        await control.close()
    }

    /// A daemon without the flag answers the reads `unavailable`, which the client types as off.
    func testAFlagThatIsOffIsTypedAsOff() async throws {
        let running = try await launch(port: 17745, insights: false)
        defer { stop(running) }
        let (host, control) = try await connect(running)
        defer { Task { await host.stop() } }
        do {
            _ = try await control.insightHeads(sessions: ["0198c0de-0000-7000-8000-000000000001"])
            XCTFail("a daemon with the flag off answered a read")
        } catch let error as InsightsError {
            XCTAssertEqual(error.refusal, .off)
        }
        await control.close()
    }
}
