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

    /// A control connection. With no `bearer` it is the owner's, from the endpoint record. With one it is
    /// a member's, which the owner enrolled by digest.
    private func connect(_ running: Running, bearer: String? = nil) async throws -> (DaemonHost, ControlClient) {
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
            return (endpoint, WebSocket(url: try endpoint.url(path: "/v2/control"), bearer: bearer ?? endpoint.token))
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
    /// session nobody holds with `not_found`, and so is deleting, which the daemon serves with the flag on.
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
            if error.refusal == .off { throw XCTSkip("this loomd does not serve insights.delete") }
            XCTAssertEqual(error.refusal, .notFound, "a session nobody holds is not found: \(error)")
        }
        await control.close()
    }

    /// `sessions.insights` (a model's folds, which the tab does not read) is the one command the tab's design
    /// names that the daemon still answers as an unknown one. The case states that, so the day a daemon
    /// serves it the case fails and says so. `insights.source` and `insights.delete` are served now, and
    /// the cases below hold them.
    func testTheOneCommandTheTabDoesNotReadIsStillUnknownToTheDaemon() async throws {
        let running = try await launch(port: 17749, insights: true)
        defer { stop(running) }
        let (host, control) = try await connect(running)
        defer { Task { await host.stop() } }
        let current = await host.epoch()
        let epoch = try XCTUnwrap(current)
        do {
            _ = try await host.request("sessions.insights", body: ["session": "0198c0de-0000-7000-8000-000000000001", "epoch": .string(epoch)], priority: .owner)
            XCTFail("sessions.insights was served")
        } catch LoomError.server(_, let message, _) {
            XCTAssertEqual(message, "unsupported control command")
        }
        await control.close()
    }

    // MARK: Sources and delete

    /// What a session with an owner and one observer needs: a daemon with the flag on, a running session,
    /// and the observer's own control connection, enrolled by the owner under a credential it drew.
    private struct Observed: @unchecked Sendable {
        let running: Running
        let owner: ControlClient
        let ownerHost: DaemonHost
        let observer: ControlClient
        let observerHost: DaemonHost
        let session: InsightSessionID
    }

    private func observed(port: Int) async throws -> Observed {
        let running = try await launch(port: port, insights: true)
        let (ownerHost, owner) = try await connect(running)

        // A session in the owner's own workspace cannot be shared, so it is created with a domain of its own.
        let record = try await owner.createSession(
            requestKey: UUID().uuidString, workspace: running.workspace.path, name: "sources", configuration: running.config.path,
            options: CreationOptions(isShareable: true)
        )
        do {
            _ = try await owner.openUntilResident(sessionID: record.id)
        } catch {
            await owner.close()
            await ownerHost.stop()
            stop(running)
            throw XCTSkip("this daemon cannot start a session here: \(error)")
        }

        let bearer = Claim.newCredential()
        let current = await ownerHost.epoch()
        let epoch = try XCTUnwrap(current)
        _ = try await ownerHost.request("sessions.invite", body: [
            "session_id": .string(record.id), "principal_id": "watcher-1", "name": "Watcher", "role": "observer",
            "credential_digest": .string(Claim.digest(of: bearer)), "epoch": .string(epoch),
        ], priority: .owner)
        let (observerHost, observer) = try await connect(running, bearer: bearer)
        return Observed(running: running, owner: owner, ownerHost: ownerHost, observer: observer, observerHost: observerHost, session: InsightSessionID(record.id))
    }

    private static func close(_ world: Observed) async {
        await world.observer.close()
        await world.owner.close()
        await world.observerHost.stop()
        await world.ownerHost.stop()
    }

    /// An observer may read a card's records. A model is never reached, so the session holds no card and no
    /// record to return, and the case proves the authority and the typed refusals instead: an observer of a
    /// running session is told the source is not there ("no such source"), where a session it does not hold
    /// is told there is no such session. Neither is `forbidden` and neither is `off`.
    func testAnObserversSourceReadPassesTheAuthorityAndRefusesAnUnknownCardByName() async throws {
        let world = try await observed(port: 17751)
        defer {
            stop(world.running)
            Task { await Self.close(world) }
        }

        do {
            _ = try await world.observer.insightSource(session: world.session, card: "f1")
            XCTFail("a card the session does not hold was answered")
        } catch let error as InsightsError {
            if error.refusal == .off { throw XCTSkip("this loomd does not serve insights.source") }
            XCTAssertEqual(error.refusal, .notFound)
        }

        // The refusal's own words say which of the two it is, which the typed client does not carry.
        let current = await world.observerHost.epoch()
        let epoch = try XCTUnwrap(current)
        func message(_ session: String) async throws -> String {
            do {
                _ = try await world.observerHost.request("insights.source", body: ["session": .string(session), "id": "f1", "epoch": .string(epoch)], priority: .background)
                XCTFail("the read was answered")
                return ""
            } catch LoomError.server(let code, let message, _) {
                XCTAssertEqual(code, "not_found")
                return message
            }
        }
        let held = try await message(world.session.rawValue)
        let stranger = try await message("0198c0de-0000-7000-8000-000000000001")
        XCTAssertEqual(held, "no such source")
        XCTAssertEqual(stranger, "no such session")
    }

    /// The owner turns Insights on and then deletes. The daemon answers with the new generation, and the
    /// next read of the heads says the session is off. A second
    /// delete converges, because the control cell is already off.
    func testTheOwnersDeleteLeavesTheSessionReadingOffAndConvergesWhenRepeated() async throws {
        let world = try await observed(port: 17752)
        defer {
            stop(world.running)
            Task { await Self.close(world) }
        }

        let probe = try await world.owner.switchInsightsOn(session: world.session, recipient: InsightsWire.probeRecipient)
        guard case .needsApproval(let recipient) = probe else { return XCTFail("the probe answered \(probe)") }
        let approved = try await world.owner.switchInsightsOn(session: world.session, recipient: recipient.json)
        XCTAssertEqual(approved, .turnedOn)

        // No model is reachable, so no copy has been built yet, and the delete still turns the session off.
        try await world.owner.deleteInsights(session: world.session)
        let after = try await world.owner.insightHeads(sessions: [world.session.rawValue])
        XCTAssertEqual(try XCTUnwrap(after.heads.first).status, .off, "the saved copy is the off stub")
        let rows = try await world.owner.insightCards(sessions: [world.session.rawValue])
        // No model ran, so there was never a card to delete: this shows the read still answers after a delete, not that a delete removed cards.
        XCTAssertEqual(rows.rows.first?.cards.count ?? 0, 0, "the read after a delete holds no card")

        try await world.owner.deleteInsights(session: world.session)
        let again = try await world.owner.insightHeads(sessions: [world.session.rawValue])
        XCTAssertEqual(again.heads.first?.status, .off)
    }

    /// An observer holds the session and is still not its owner, so its delete is `forbidden`, and a delete of
    /// a session it does not hold is `not_found`. Neither one changes the owner's Insights.
    func testANonOwnersDeleteIsRefusedAndChangesNothing() async throws {
        let world = try await observed(port: 17753)
        defer {
            stop(world.running)
            Task { await Self.close(world) }
        }

        let probe = try await world.owner.switchInsightsOn(session: world.session, recipient: InsightsWire.probeRecipient)
        guard case .needsApproval(let recipient) = probe else { return XCTFail("the probe answered \(probe)") }
        _ = try await world.owner.switchInsightsOn(session: world.session, recipient: recipient.json)

        do {
            try await world.observer.deleteInsights(session: world.session)
            XCTFail("an observer's delete was served")
        } catch let error as InsightsError {
            if error.refusal == .off { throw XCTSkip("this loomd does not serve insights.delete") }
            XCTAssertEqual(error.refusal, .forbidden)
        }
        do {
            try await world.observer.deleteInsights(session: InsightSessionID("0198c0de-0000-7000-8000-000000000001"))
            XCTFail("a delete of a session nobody holds was served")
        } catch let error as InsightsError {
            XCTAssertEqual(error.refusal, .notFound)
        }
        let heads = try await world.owner.insightHeads(sessions: [world.session.rawValue])

        // No model is reachable, so there is no copy to read back. What this shows is that a refused delete wrote no off stub for the owner.
        XCTAssertNotEqual(heads.heads.first?.status, .off, "the refused delete wrote an off stub")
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
