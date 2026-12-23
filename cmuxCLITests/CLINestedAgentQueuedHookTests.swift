import Darwin
import Foundation
import Testing

/// (cm-132) A queued hook from an agent that runs inside another agent must not take over the outer
/// agent's tab or clear its notifications.
///
/// Each case runs the bundled CLI twice, as the app does: a stand-in agent tree queues the hook against
/// a fake socket, then the hook is replayed from outside that tree with the environment the socket got.
@Suite(.serialized)
struct CLINestedAgentQueuedHookTests {
    @Test func agyInsidePi() throws {
        let stage = try Stage()
        let calls = try stage.queueAndReplay(["pi", "agy"], agent: "antigravity", subcommand: "session-start")

        #expect(calls.names.contains("set_agent_pid"), "the hook was not replayed: \(calls.names)")
        #expect(!calls.names.contains("surface.resume.set"), "\(calls.names)")
    }

    @Test func agyInsideClaude() throws {
        let stage = try Stage()
        let calls = try stage.queueAndReplay(["claude", "agy"], agent: "antigravity", subcommand: "session-start")

        #expect(calls.names.contains("set_agent_pid"), "the hook was not replayed: \(calls.names)")
        #expect(!calls.names.contains("surface.resume.set"), "\(calls.names)")
    }

    @Test func claudeInsidePiStartHook() throws {
        let stage = try Stage()
        let calls = try stage.queueAndReplay(["pi", "claude"], agent: "claude", subcommand: "session-start")

        #expect(calls.names.contains("agent_journal_append"), "the hook was not replayed: \(calls.names)")
        #expect(!calls.names.contains("surface.resume.set"), "\(calls.names)")
    }

    @Test func claudeInsidePiExitedBeforeLastHook() throws {
        let stage = try Stage()
        let forwarder = try stage.startForwarder(under: ["pi"])

        // The forwarder is held until Claude is gone, so it reads the record after the exit.
        try #require(kill(forwarder.forwarderPID, SIGSTOP) == 0)
        try stage.publishRecord("stop", claudePID: forwarder.claudePID)
        stage.closeTreeInput()
        try stage.waitForExit(of: forwarder.claudePID)
        try #require(kill(forwarder.forwarderPID, SIGCONT) == 0)

        let calls = try stage.replay(stage.queuedEvent())

        #expect(calls.names.contains("agent_journal_append"), "the hook was not replayed: \(calls.names)")
        #expect(!calls.names.contains("surface.resume.set"), "\(calls.names)")
    }

    @Test func innerAgentExitedBeforeReplay() throws {
        let stage = try Stage()
        try stage.queue(["pi", "agy"], agent: "antigravity", subcommands: ["session-start"])
        try stage.stopTree()

        let calls = try stage.replay(stage.queuedEvent())

        #expect(calls.names.contains("set_agent_pid"), "the hook was not replayed: \(calls.names)")
        #expect(!calls.names.contains("surface.resume.set"), "\(calls.names)")
    }

    /// cmux's wrapper starts the forwarder first and only then turns into Claude.
    @Test func forwarderStartsBeforeClaude() throws {
        let stage = try Stage()
        let forwarder = try stage.startForwarderFromScript(under: ["pi"])
        try stage.publishRecord("stop", claudePID: forwarder.claudePID)

        let calls = try stage.replay(stage.queuedEvent())

        #expect(calls.names.contains("agent_journal_append"), "the hook was not replayed: \(calls.names)")
        #expect(!calls.names.contains("surface.resume.set"), "\(calls.names)")
    }

    @Test func nestedHookNeverClearsTheOwner() throws {
        // Without Pi's record to read back, a capture-less `omp` hook has nothing to clear.
        let stage = try Stage(resumeBinding: Stage.piBinding)
        try stage.queue(["pi", "omp"], agent: "omp", subcommands: ["session-start"])
        // With `omp` still running, the replay would read a launch record from its process and publish instead.
        try stage.stopTree()
        let calls = try stage.replay(stage.queuedEvent())

        #expect(calls.names.contains("set_agent_pid"), "the hook was not replayed: \(calls.names)")
        #expect(!calls.names.contains("surface.resume.clear"), "\(calls.names)")
        #expect(!calls.names.contains("surface.resume.set"), "\(calls.names)")
    }

    @Test func innerClaudeLeavesNotificationsAlone() throws {
        let stage = try Stage()
        try stage.queue(["pi", "claude"], agent: "claude", subcommands: ["session-start", "session-end"])

        for subcommand in ["session-start", "session-end"] {
            let calls = try stage.replay(stage.queuedEvent(subcommand))

            #expect(calls.names.contains("agent_journal_append"), "\(subcommand) was not replayed: \(calls.names)")
            #expect(!calls.names.contains("clear_notifications"), "\(subcommand): \(calls.names)")
        }
    }

    @Test func settingOffStillKeepsTheTab() throws {
        let stage = try Stage()
        let calls = try stage.queueAndReplay(
            ["pi", "agy"], agent: "antigravity", subcommand: "session-start",
            hookEnvironment: ["CMUX_SUPPRESS_SUBAGENT_NOTIFICATIONS": "0"]
        )

        #expect(calls.names.contains("set_agent_pid"), "the hook was not replayed: \(calls.names)")
        #expect(!calls.names.contains("surface.resume.set"), "\(calls.names)")
    }

    @Test func innerAgentStateStillShows() throws {
        let stage = try Stage()
        let calls = try stage.queueAndReplay(["pi", "agy"], agent: "antigravity", subcommand: "session-start")

        #expect(calls.names.contains("set_agent_pid"), "\(calls.names)")
        #expect(calls.names.contains("agent_journal_append"), "\(calls.names)")
        #expect(calls.names.contains("feed.push"), "\(calls.names)")
    }

    /// The tab still carries the record of a Pi that was closed here.
    @Test func agyAlone() throws {
        let stage = try Stage(resumeBinding: Stage.piBinding)
        let calls = try stage.queueAndReplay(["agy"], agent: "antigravity", subcommand: "session-start")

        #expect(calls.publishedKinds == ["antigravity"], "\(calls.names)")
    }

    @Test func claudeAlone() throws {
        let queued = try Stage()
        let hookCalls = try queued.queueAndReplay(["claude"], agent: "claude", subcommand: "session-start")

        #expect(hookCalls.publishedKinds == ["claude"], "\(hookCalls.names)")

        // Claude's own hooks go through the forwarder, which must not count Claude itself as an outer agent.
        let spooled = try Stage()
        let forwarder = try spooled.startForwarder(under: [])
        try spooled.publishRecord("stop", claudePID: forwarder.claudePID)
        let spoolCalls = try spooled.replay(spooled.queuedEvent())

        #expect(spoolCalls.publishedKinds == ["claude"], "\(spoolCalls.names)")
    }

    @Test func piPromptClaimsTheTab() throws {
        let stage = try Stage(resumeBinding: [
            "kind": "antigravity", "checkpoint_id": "agy-session-0", "source": "agent-hook", "command": "agy",
        ])
        let calls = try stage.queueAndReplay(["pi"], agent: "pi", subcommand: "prompt-submit")

        #expect(calls.publishedKinds == ["pi"], "\(calls.names)")
    }

    @Test func agentGoneWhenQueued() throws {
        let stage = try Stage()
        // Above the largest pid macOS hands out, so nothing can be read about it.
        try stage.queue(
            ["pi", "agy"], agent: "antigravity", subcommands: ["session-start"],
            agentPID: String(Stage.unreadablePID)
        )
        let event = try stage.queuedEvent()

        #expect(event.environment["CMUX_AGENT_HOOK_NESTED"] == nil)
        let calls = try stage.replay(event)
        #expect(calls.publishedKinds == ["antigravity"], "\(calls.names)")
    }

    /// The pid was handed out by another machine, so whatever holds it here says nothing about the agent.
    @Test func remoteHookIsNeverMatchedAgainstThisMac() throws {
        let stage = try Stage()
        try stage.queue(
            ["pi", "agy"], agent: "antigravity", subcommands: ["session-start"],
            hookEnvironment: ["CMUX_AGENT_HOOK_RELAY_ORIGIN": "1"]
        )

        #expect(try stage.queuedEvent().environment["CMUX_AGENT_HOOK_NESTED"] == nil)
    }

    @Test func pidTooLargeForThisMac() throws {
        let stage = try Stage()
        try stage.queue(
            ["pi", "agy"], agent: "antigravity", subcommands: ["session-start"], agentPID: "99999999999"
        )

        #expect(try stage.queuedEvent().environment["CMUX_AGENT_HOOK_NESTED"] == nil)
    }
}

// MARK: - Stage

extension CLINestedAgentQueuedHookTests {
    fileprivate struct QueuedEvent {
        let agent: String
        let subcommand: String
        let payload: String
        let environment: [String: String]
    }

    fileprivate struct Calls {
        let lines: [String]

        /// The v2 method, or the first word of a v1 command.
        var names: [String] {
            lines.map { line in
                Stage.object(line)?["method"] as? String ?? String(line.prefix { $0 != " " })
            }
        }

        var publishedKinds: [String] {
            lines.compactMap { line in
                guard let request = Stage.object(line),
                      request["method"] as? String == "surface.resume.set",
                      let params = request["params"] as? [String: Any] else { return nil }
                return params["kind"] as? String
            }
        }
    }

    /// One tab: a temporary HOME, a fake cmux socket and the stand-in processes running in it.
    fileprivate final class Stage {
        static let workspaceID = "11111111-1111-1111-1111-111111111111"
        static let surfaceID = "22222222-2222-2222-2222-222222222222"
        static let unreadablePID = 99_999
        static let piBinding: [String: String] = [
            "kind": "pi", "checkpoint_id": "pi-session-1", "source": "agent-hook",
            "command": "pi --session pi-session-1",
        ]

        private let root: URL
        private let cli: String
        private let standIns: URL
        private let server: FakeSocket
        private var tree: Process?
        private var treeInput: Pipe?
        private var treeOutput: Pipe?
        private var processGroup: pid_t = 0
        private var outputBuffer = Data()

        init(resumeBinding: [String: String]? = nil) throws {
            cli = try BundledCLITestSupport.bundledCLIPath()
            standIns = try StandIns.directory.get()
            // Short, because a Unix socket path has about 100 bytes.
            root = URL(fileURLWithPath: "/tmp/cm132-\(UUID().uuidString.prefix(8))", isDirectory: true)
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            server = try FakeSocket(path: root.appendingPathComponent("s").path, resumeBinding: resumeBinding)
        }

        deinit {
            closeTreeInput()
            if processGroup > 1 { kill(-processGroup, SIGKILL) }
            server.stop()
            try? FileManager.default.removeItem(at: root)
        }

        private var socketPath: String { root.appendingPathComponent("s").path }
        private var spool: URL { root.appendingPathComponent("spool", isDirectory: true) }

        /// The environment both runs share. Nothing comes from the test host.
        private var baseEnvironment: [String: String] {
            [
                "HOME": root.path,
                "CFFIXED_USER_HOME": root.path,
                "XDG_CONFIG_HOME": root.appendingPathComponent(".config").path,
                "PATH": "/usr/bin:/bin:/usr/sbin:/sbin",
                "CMUX_CLI_SENTRY_DISABLED": "1",
            ]
        }

        private var tabEnvironment: [String: String] {
            baseEnvironment.merging([
                "PWD": root.path,
                "CMUX_SOCKET_PATH": socketPath,
                "CMUX_WORKSPACE_ID": Self.workspaceID,
                "CMUX_SURFACE_ID": Self.surfaceID,
                "CMUX_AGENT_HOOK_STATE_DIR": root.path,
                "CMUX_BUNDLED_CLI_PATH": cli,
                "CMUXTERM_CLI_RESPONSE_TIMEOUT_SEC": "5",
            ]) { _, new in new }
        }

        // MARK: Trees

        /// Starts `chain`, outermost first, as an orphan so its parents end at launchd as in a real tab.
        private func startTree(_ chain: [String], then command: [String], environment: [String: String]) throws {
            let process = Process()
            let input = Pipe()
            let output = Pipe()
            process.executableURL = standIns.appendingPathComponent("detach")
            process.arguments = chain.map { standIns.appendingPathComponent($0).path } + command
            process.environment = environment
            process.currentDirectoryURL = root
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            tree = process
            treeInput = input
            treeOutput = output
            let group = try readOutputLine()
            processGroup = try #require(pid_t(group), "no process group from detach: \(group)")
        }

        func closeTreeInput() {
            try? treeInput?.fileHandleForWriting.close()
            treeInput = nil
        }

        /// Ends every process in the tree, as when the agents have quit.
        func stopTree() throws {
            closeTreeInput()
            try #require(processGroup > 1)
            try waitUntil("the tree to exit") { kill(-processGroup, 0) != 0 && errno == ESRCH }
            processGroup = 0
        }

        func waitForExit(of pid: pid_t) throws {
            try waitUntil("process \(pid) to exit") { kill(pid, 0) != 0 && errno == ESRCH }
        }

        // MARK: Queued hooks

        /// Runs `cmux hooks enqueue` once per subcommand as the innermost agent's hook.
        func queue(
            _ chain: [String],
            agent: String,
            subcommands: [String],
            agentPID: String = "$PPID",
            hookEnvironment: [String: String] = [:]
        ) throws {
            // $PPID is the agent, as in the installed hook command.
            var script = "export CMUX_\(agent.uppercased())_PID=\(agentPID)\n"
            for subcommand in subcommands {
                script += "printf %s '\(try payload(subcommand))' | '\(cli)' --socket '\(socketPath)' "
                    + "hooks enqueue \(agent) \(subcommand) >>'\(root.path)/out' 2>>'\(root.path)/err'\n"
            }
            script += "echo done >'\(root.path)/done'\n"
            let hook = root.appendingPathComponent("hook.sh")
            try script.write(to: hook, atomically: true, encoding: .utf8)
            try startTree(
                chain,
                then: ["/bin/sh", hook.path],
                environment: tabEnvironment.merging(hookEnvironment) { _, new in new }
            )
            let done = root.appendingPathComponent("done").path
            try waitUntil("the hooks to be queued") { FileManager.default.fileExists(atPath: done) }
        }

        /// Queues one hook and replays it while the agents are still running.
        func queueAndReplay(
            _ chain: [String],
            agent: String,
            subcommand: String,
            hookEnvironment: [String: String] = [:]
        ) throws -> Calls {
            try queue(chain, agent: agent, subcommands: [subcommand], hookEnvironment: hookEnvironment)
            return try replay(queuedEvent())
        }

        // MARK: Spooled hooks

        /// A Claude that starts the forwarder as its child.
        func startForwarder(under chain: [String]) throws -> (claudePID: pid_t, forwarderPID: pid_t) {
            try createSpool()
            try startTree(
                chain + ["forwarder/claude"],
                then: [cli, "--socket", socketPath, "hooks", "claude", "spool-forwarder"],
                environment: spoolEnvironment
            )
            return try forwarderPIDs()
        }

        /// The wrapper's order: start the forwarder, and turn into Claude only once it has published its keys,
        /// which it does after asking what it runs inside.
        func startForwarderFromScript(under chain: [String]) throws -> (claudePID: pid_t, forwarderPID: pid_t) {
            try createSpool()
            let claude = standIns.appendingPathComponent("claude").path
            let script = """
            export CMUX_CLAUDE_PID=$$
            '\(cli)' --socket '\(socketPath)' hooks claude spool-forwarder &
            echo "$$ $!"
            until [ -e '\(spool.path)/keys' ]; do sleep 0.02; done
            exec '\(claude)'
            """
            let wrapper = root.appendingPathComponent("wrapper.sh")
            try script.write(to: wrapper, atomically: true, encoding: .utf8)
            try startTree(chain, then: ["/bin/sh", wrapper.path], environment: spoolEnvironment)
            return try forwarderPIDs()
        }

        private var spoolEnvironment: [String: String] {
            tabEnvironment.merging(["CMUX_CLAUDE_HOOK_SPOOL_DIR": spool.path]) { _, new in new }
        }

        private func createSpool() throws {
            try FileManager.default.createDirectory(
                at: spool, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
            )
        }

        private func forwarderPIDs() throws -> (claudePID: pid_t, forwarderPID: pid_t) {
            let line = try readOutputLine()
            let pids = line.split(separator: " ").compactMap { pid_t($0) }
            try #require(pids.count == 2, "no forwarder pids: \(line)")
            // The key list is what tells a producer the forwarder is ready.
            let keys = spool.appendingPathComponent("keys").path
            try waitUntil("the forwarder to be ready") { FileManager.default.fileExists(atPath: keys) }
            return (pids[0], pids[1])
        }

        /// Writes one spool record the way the hook's shell producer does.
        func publishRecord(_ subcommand: String, claudePID: pid_t) throws {
            let environment = [
                "CMUX_WORKSPACE_ID": Self.workspaceID,
                "CMUX_SURFACE_ID": Self.surfaceID,
                "CMUX_CLAUDE_PID": String(claudePID),
                "CMUX_AGENT_HOOK_INVOKER_PID": String(claudePID),
                "CMUX_AGENT_HOOK_STATE_DIR": root.path,
                "PWD": root.path,
            ]
            var record = "cmux-agent-hook-v1\nclaude\n\(subcommand)\n"
            for (key, value) in environment { record += "\(key)=\(value)\0" }
            record += "\0"
            record += try payload(subcommand)
            let name = "\(Int(Date().timeIntervalSince1970)).000000001-\(getpid())"
            let pending = spool.appendingPathComponent("\(name).tmp")
            try Data(record.utf8).write(to: pending)
            try FileManager.default.moveItem(at: pending, to: spool.appendingPathComponent("\(name).rec"))
        }

        // MARK: Replay

        /// The hook the fake socket was asked to queue.
        func queuedEvent(_ subcommand: String? = nil) throws -> QueuedEvent {
            var event: QueuedEvent?
            try waitUntil("an agent.hook.enqueue call") {
                event = server.lines().lazy.compactMap { line -> QueuedEvent? in
                    guard let request = Self.object(line),
                          request["method"] as? String == "agent.hook.enqueue",
                          let params = request["params"] as? [String: Any],
                          let agent = params["agent"] as? String,
                          let queued = params["subcommand"] as? String,
                          let payload = params["payload"] as? String,
                          let environment = params["environment"] as? [String: String],
                          subcommand == nil || subcommand == queued else { return nil }
                    return QueuedEvent(agent: agent, subcommand: queued, payload: payload, environment: environment)
                }.first
                return event != nil
            }
            return try #require(event)
        }

        /// Delivers a queued hook as the app does, and returns the calls that delivery made.
        func replay(_ event: QueuedEvent) throws -> Calls {
            let before = server.lines().count
            var environment = baseEnvironment.merging(event.environment) { _, new in new }
            environment["CMUX_SOCKET_PATH"] = socketPath
            environment["CMUX_BUNDLED_CLI_PATH"] = cli
            environment["CMUX_AGENT_HOOK_DELIVERY_PROCESS_GROUP"] = "1"
            environment["CMUXTERM_CLI_RESPONSE_TIMEOUT_SEC"] = "12"
            let result = CLIHookProcessRunner.run(
                executablePath: cli,
                arguments: ["--socket", socketPath, "hooks", event.agent, event.subcommand],
                environment: environment,
                standardInput: event.payload,
                timeout: 30
            )
            try #require(!result.timedOut && result.status == 0, Comment(rawValue: result.stderr))
            return Calls(lines: Array(server.lines().dropFirst(before)))
        }

        // MARK: Helpers

        private func payload(_ subcommand: String) throws -> String {
            let events = [
                "session-start": "SessionStart", "prompt-submit": "UserPromptSubmit",
                "stop": "Stop", "session-end": "SessionEnd",
            ]
            let object: [String: String] = [
                "session_id": "inner-session-1", "conversationId": "inner-session-1", "cwd": root.path,
                "hook_event_name": try #require(events[subcommand]), "source": "startup", "prompt": "hi",
                "last_assistant_message": "done", "reason": "other",
            ]
            return String(decoding: try JSONSerialization.data(withJSONObject: object), as: UTF8.self)
        }

        private func waitUntil(_ what: String, timeout: TimeInterval = 30, _ condition: () -> Bool) throws {
            let deadline = Date().addingTimeInterval(timeout)
            while !condition() {
                try #require(Date() < deadline, "timed out waiting for \(what); calls: \(Calls(lines: server.lines()).names)")
                usleep(20_000)
            }
        }

        private func readOutputLine() throws -> String {
            let descriptor = try #require(treeOutput).fileHandleForReading.fileDescriptor
            let deadline = Date().addingTimeInterval(30)
            while true {
                if let newline = outputBuffer.firstIndex(of: 0x0A) {
                    let line = String(decoding: outputBuffer[outputBuffer.startIndex..<newline], as: UTF8.self)
                    outputBuffer = Data(outputBuffer[outputBuffer.index(after: newline)...])
                    return line
                }
                try #require(Date() < deadline, "timed out waiting for the tree's output")
                var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
                guard poll(&ready, 1, 100) > 0 else { continue }
                var bytes = [UInt8](repeating: 0, count: 256)
                let count = read(descriptor, &bytes, bytes.count)
                try #require(count > 0, "the tree closed its output early")
                outputBuffer.append(contentsOf: bytes[0..<count])
            }
        }

        static func object(_ line: String) -> [String: Any]? {
            guard line.hasPrefix("{") else { return nil }
            return (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any]
        }
    }
}

// MARK: - Stand-in programs

/// Compiled once for the suite. Each agent is named by its file, which is what the parent walk reads.
private enum StandIns {
    static let directory: Result<URL, Error> = Result { try build() }

    /// Runs its arguments as a child, then stays alive until stdin closes.
    private static let agent = """
    #include <spawn.h>
    #include <sys/wait.h>
    #include <unistd.h>
    extern char **environ;
    int main(int argc, char **argv) {
        pid_t child; int status; char buffer[64];
        alarm(120);
        if (argc > 1 && posix_spawn(&child, argv[1], 0, 0, argv + 1, environ) == 0) waitpid(child, &status, 0);
        while (read(0, buffer, sizeof buffer) > 0) {}
        return 0;
    }
    """

    /// A Claude that starts the hook forwarder as its child and exits when stdin closes, without
    /// waiting for it. It prints both pids.
    private static let forwardingClaude = """
    #include <spawn.h>
    #include <stdio.h>
    #include <stdlib.h>
    #include <unistd.h>
    extern char **environ;
    int main(int argc, char **argv) {
        pid_t child; char buffer[64]; char me[32];
        alarm(120);
        snprintf(me, sizeof me, "%d", getpid());
        setenv("CMUX_CLAUDE_PID", me, 1);
        if (argc > 1 && posix_spawn(&child, argv[1], 0, 0, argv + 1, environ) == 0) {
            printf("%d %d\\n", getpid(), child);
            fflush(stdout);
        }
        while (read(0, buffer, sizeof buffer) > 0) {}
        return 0;
    }
    """

    /// Prints the new process group, then runs its arguments as an orphan.
    private static let detach = """
    #include <stdio.h>
    #include <unistd.h>
    int main(int argc, char **argv) {
        if (argc < 2) return 2;
        pid_t child = fork();
        if (child < 0) return 3;
        if (child > 0) { printf("%d\\n", child); fflush(stdout); _exit(0); }
        setsid();
        while (getppid() != 1) usleep(1000);
        execv(argv[1], argv + 1);
        return 127;
    }
    """

    private static func build() throws -> URL {
        let files = FileManager.default
        let directory = files.temporaryDirectory
            .appendingPathComponent("cm132-stand-ins-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(
            at: directory.appendingPathComponent("forwarder", isDirectory: true),
            withIntermediateDirectories: true
        )
        try compile(agent, to: directory.appendingPathComponent("pi"))
        for name in ["agy", "claude", "omp"] {
            try files.copyItem(at: directory.appendingPathComponent("pi"), to: directory.appendingPathComponent(name))
        }
        try compile(forwardingClaude, to: directory.appendingPathComponent("forwarder/claude"))
        try compile(detach, to: directory.appendingPathComponent("detach"))
        return directory
    }

    private static func compile(_ source: String, to binary: URL) throws {
        let file = binary.appendingPathExtension("c")
        try source.write(to: file, atomically: true, encoding: .utf8)
        let build = CLIHookProcessRunner.run(
            executablePath: "/usr/bin/cc", arguments: [file.path, "-o", binary.path],
            environment: ["PATH": "/usr/bin:/bin"], standardInput: "", timeout: 60
        )
        try #require(build.status == 0, Comment(rawValue: build.stderr))
    }
}

// MARK: - Fake socket

/// Answers the calls a hook makes and records every line it was sent.
private final class FakeSocket: @unchecked Sendable {
    private let lock = NSLock()
    private let listener: Int32
    private let resumeBinding: [String: String]?
    private var received: [String] = []
    private var stopped = false

    init(path: String, resumeBinding: [String: String]?) throws {
        self.resumeBinding = resumeBinding
        listener = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(listener >= 0)
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        try #require(path.utf8.count < MemoryLayout.size(ofValue: address.sun_path))
        withUnsafeMutableBytes(of: &address.sun_path) { buffer in
            buffer.copyBytes(from: path.utf8)
        }
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        try #require(bound == 0 && listen(listener, 16) == 0, "cannot listen on \(path): \(errno)")
        Thread.detachNewThread { [self] in accepting() }
    }

    func lines() -> [String] {
        lock.withLock { received }
    }

    func stop() {
        lock.withLock { stopped = true }
    }

    private var isStopped: Bool {
        lock.withLock { stopped }
    }

    private func waitForInput(_ descriptor: Int32) -> Bool {
        var ready = pollfd(fd: descriptor, events: Int16(POLLIN), revents: 0)
        while !isStopped {
            if poll(&ready, 1, 50) > 0 { return true }
        }
        return false
    }

    private func accepting() {
        defer { close(listener) }
        while waitForInput(listener) {
            let client = accept(listener, nil, nil)
            guard client >= 0 else { continue }
            guard ignoreSIGPIPE(onAcceptedFixtureSocket: client) else {
                close(client)
                continue
            }
            Thread.detachNewThread { [self] in serve(client) }
        }
    }

    private func serve(_ client: Int32) {
        defer { close(client) }
        var pending = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while waitForInput(client) {
            let count = read(client, &buffer, buffer.count)
            guard count > 0 else { return }
            pending.append(contentsOf: buffer[0..<count])
            while let newline = pending.firstIndex(of: 0x0A) {
                let line = String(decoding: pending[pending.startIndex..<newline], as: UTF8.self)
                pending = Data(pending[pending.index(after: newline)...])
                let reply: String
                if line.hasPrefix("auth ") {
                    reply = "OK: Authenticated"
                } else {
                    lock.withLock { received.append(line) }
                    reply = response(to: line)
                }
                guard writeAllToFixtureSocket(reply + "\n", fd: client) else { return }
            }
        }
    }

    private func response(to line: String) -> String {
        typealias Stage = CLINestedAgentQueuedHookTests.Stage
        guard let request = Stage.object(line) else { return "OK" }
        let method = request["method"] as? String
        let params = request["params"] as? [String: Any] ?? [:]
        var result: [String: Any] = [:]
        var found = true
        switch method {
        case "agent.resolve_delivery_target":
            // The app has no terminal for a process that doesn't exist.
            found = (params["pid"] as? Int) != Stage.unreadablePID
            result = [
                "source": params["pid"] == nil ? "surface" : "pid",
                "workspace_id": Stage.workspaceID,
                "surface_id": Stage.surfaceID,
            ]
        case "surface.list":
            result = ["surfaces": [["id": Stage.surfaceID, "ref": "surface:1", "focused": true]]]
        case "surface.resume.get":
            if let resumeBinding { result = ["resume_binding": resumeBinding] }
        default:
            break
        }
        var response: [String: Any] = ["id": request["id"] ?? NSNull(), "ok": found]
        if found {
            response["result"] = result
        } else {
            response["error"] = ["code": "not_found", "message": "no such process"]
        }
        guard let data = try? JSONSerialization.data(withJSONObject: response) else { return "{}" }
        return String(decoding: data, as: UTF8.self)
    }
}
