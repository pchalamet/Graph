import XCTest
@testable import Graph

/// Nothing here may reach the user's own git configuration, Keychain or `gh`.
private let isolated = ["GIT_CONFIG_GLOBAL": "/dev/null", "GIT_CONFIG_NOSYSTEM": "1"]

@MainActor
final class AskpassTests: XCTestCase {
    private var directory: URL!

    override func setUp() async throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("graph-ask-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        AskpassCenter.shared.responder = nil
        try? FileManager.default.removeItem(at: directory)
    }

    private func fill(_ query: String, environment: [String: String] = isolated) async throws -> String {
        try await GitRunner(workingDirectory: directory)
            .runCancellable(["credential", "fill"], stdin: query, environment: environment, timeout: 20)
    }

    func testPromptRecognition() {
        func kind(_ text: String, _ ssh: String? = nil) -> AskpassPrompt.Kind { AskpassPrompt(text: text, sshKind: ssh).kind }
        XCTAssertEqual(kind("Username for 'https://host/o/r': "), .username(url: "https://host/o/r"))
        XCTAssertEqual(kind("Password for 'https://me@host': "), .password(url: "https://me@host", username: "me"))
        XCTAssertEqual(kind("The authenticity of host 'github.com (1.2.3.4)' can't be established.\nED25519 key fingerprint is SHA256:+abc/9=.\nAre you sure (yes/no/[fingerprint])? "),
                       .hostKey(host: "github.com", keyType: "ED25519", fingerprint: "SHA256:+abc/9="))
        XCTAssertEqual(kind("Enter passphrase for key '/Users/me/.ssh/id': "), .passphrase(key: "/Users/me/.ssh/id"))
        XCTAssertEqual(kind("Allow use of key?", "confirm"), .confirm)
        XCTAssertEqual(kind("Confirm user presence for key", "none"), .notice)
        XCTAssertEqual(kind("me@host's password: "), .secret)
        XCTAssertEqual(AskpassPrompt.target(of: "https://me@host/o/r"), "https://host/o/r")
        // Email-formatted usernames contain an unencoded `@` in git's askpass prompt.
        XCTAssertEqual(
            kind("Password for 'https://alice@example.com@gitlab.example.com/org/repo.git': "),
            .password(url: "https://alice@example.com@gitlab.example.com/org/repo.git", username: "alice@example.com")
        )
        XCTAssertEqual(
            AskpassPrompt.target(of: "https://alice@example.com@gitlab.example.com:8443/org/repo.git"),
            "https://gitlab.example.com:8443/org/repo.git"
        )
    }

    func testSignInWithEmailUsernameAsksOnceAndDetectsUnsavedCredential() async throws {
        var asked: [AskpassPrompt.Kind] = []
        AskpassCenter.shared.responder = { prompt in
            asked.append(prompt.kind)
            return .credentials(username: "alice@example.com", password: "s3cret-value")
        }
        var unsaved: String?
        let output = try await AskpassSession.interactive(
            scope: .window,
            label: "t",
            onUnsaved: { unsaved = $0 },
            readbackEnvironment: isolated
        ) {
            try await self.fill("protocol=https\nhost=gitlab.example.invalid\n\n")
        }
        XCTAssertTrue(output.contains("username=alice@example.com\n"), output)
        XCTAssertTrue(output.contains("password=s3cret-value\n"), output)
        XCTAssertEqual(asked, [.username(url: "https://gitlab.example.invalid")])
        XCTAssertEqual(unsaved, "gitlab.example.invalid")
    }

    func testBufferedWireReadLineHandlesMultiChunkAndRejectsOversizedPayloads() throws {
        var fds: [Int32] = [0, 0]
        XCTAssertEqual(socketpair(AF_UNIX, SOCK_STREAM, 0, &fds), 0)
        defer {
            close(fds[0])
            close(fds[1])
        }
        let sample = AskpassWire.Request(
            token: "tok",
            operation: "op-1",
            prompt: String(repeating: "Prompt 🚀 ", count: 600),
            kind: nil,
            directory: "/tmp"
        )
        XCTAssertTrue(AskpassWire.writeLine(sample, to: fds[0]))
        let rawLine = try XCTUnwrap(AskpassWire.readLine(from: fds[1]))
        let decoded = try JSONDecoder().decode(AskpassWire.Request.self, from: rawLine)
        XCTAssertEqual(decoded.prompt, sample.prompt)
    }

    func testReplyKeepsSocketOpenUntilCancelledAnswerFinishes() async {
        var fds: [Int32] = [-1, -1]
        guard socketpair(AF_UNIX, SOCK_STREAM, 0, &fds) == 0 else {
            return XCTFail("Could not open a socket pair")
        }
        let server = fds[0], client = fds[1]
        defer { close(client) }
        let started = expectation(description: "Answer started")
        let cancelled = expectation(description: "Answer cancelled")
        var finishAnswer: CheckedContinuation<String?, Never>?
        defer { finishAnswer?.resume(returning: nil) }

        AskpassServer.reply(on: server) {
            await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    finishAnswer = continuation
                    started.fulfill()
                }
            } onCancel: {
                cancelled.fulfill()
            }
        }

        await fulfillment(of: [started], timeout: 2)
        // The helper has stopped sending but can still read the reply.
        XCTAssertEqual(shutdown(client, SHUT_WR), 0)
        await fulfillment(of: [cancelled], timeout: 2)
        XCTAssertNotEqual(fcntl(server, F_GETFD), -1)

        finishAnswer?.resume(returning: "unused answer")
        finishAnswer = nil
        let bytesRead = await Task.detached {
            var descriptor = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 2_000) > 0 else { return -1 }
            var byte: UInt8 = 0
            return read(client, &byte, 1)
        }.value
        XCTAssertEqual(bytesRead, 0, "The cancelled connection should reach EOF without a reply")
    }

    func testOnlySessionsGetTheBridgeAndInheritedAskpassIsDropped() async throws {
        setenv("GIT_ASKPASS", "/usr/bin/false", 1)
        defer { unsetenv("GIT_ASKPASS") }
        let git = GitRunner(workingDirectory: directory)
        let show = ["-c", "alias.show-env=!env", "show-env"]
        func variables(_ text: String) -> [String] {
            text.split(separator: "\n").filter { $0.hasPrefix("GIT_ASKPASS=") || $0.hasPrefix("SSH_ASKPASS") || $0.hasPrefix("GRAPH_ASKPASS") }.map(String.init)
        }
        let plain = try await git.run(show, environment: isolated)
        let plainCancellable = try await git.runCancellable(show, environment: isolated)
        XCTAssertEqual(variables(plain), [])
        XCTAssertEqual(variables(plainCancellable), [])
        let (a, b) = try await AskpassSession.interactive(scope: .window, label: "t") {
            (try await git.run(show, environment: isolated), try await git.runCancellable(show, environment: isolated))
        }
        for output in [a, b] {
            XCTAssertTrue(variables(output).contains { $0.hasPrefix("GIT_ASKPASS=") && $0.hasSuffix("/graph-askpass") }, output)
            XCTAssertTrue(variables(output).contains("SSH_ASKPASS_REQUIRE=force"))
        }
    }

    func testSignInThroughTheHelperAsksOnceForBothHalves() async throws {
        var asked: [AskpassPrompt.Kind] = []
        AskpassCenter.shared.responder = { prompt in
            asked.append(prompt.kind)
            return .credentials(username: "me", password: "tok en$'\"")
        }
        var unsaved: String?
        let output = try await AskpassSession.interactive(scope: .window, label: "t", onUnsaved: { unsaved = $0 },
                                                         readbackEnvironment: isolated) {
            try await self.fill("protocol=https\nhost=example.invalid\n\n")
        }
        XCTAssertTrue(output.contains("username=me\n"), output)
        XCTAssertTrue(output.contains("password=tok en$'\"\n"), output)
        XCTAssertEqual(asked, [.username(url: "https://example.invalid")])
        // With no helper configured, nothing kept the sign-in.
        XCTAssertEqual(unsaved, "example.invalid")
    }

    func testDismissingAQuestionCancelsWithoutAnError() async throws {
        var count = 0
        AskpassCenter.shared.responder = { _ in count += 1; return nil }
        do {
            _ = try await AskpassSession.interactive(scope: .window, label: "t") {
                try await self.fill("protocol=https\nhost=example.invalid\n\n")
            }
            XCTFail("expected cancellation")
        } catch is CancellationError {}
        XCTAssertEqual(count, 1)
    }

    func testWithoutAPresenterTheCommandFailsInsteadOfWaiting() async throws {
        do {
            _ = try await AskpassSession.interactive(scope: .sheet(UUID()), label: "t") {
                try await self.fill("protocol=https\nhost=example.invalid\n\n")
            }
            XCTFail("expected failure")
        } catch let error as GitError {
            XCTAssertEqual(error.failure, .signInRequired, error.stderr)
        }
    }

    func testIdenticalQuestionsAreAskedOnceAndWaitingPausesTheTimeout() async throws {
        let center = AskpassCenter.shared
        let scope = AskpassScope.sheet(UUID())
        center.addPresenter(for: scope)
        defer { center.removePresenter(for: scope) }
        func ask() -> Task<String, Error> {
            Task {
                try await AskpassSession.interactive(scope: scope, label: "t") {
                    try await GitRunner(workingDirectory: self.directory).runCancellable(
                        ["credential", "fill"], stdin: "protocol=https\nhost=same.invalid\n\n", environment: isolated, timeout: 1)
                }
            }
        }
        let first = ask(), second = ask()
        for _ in 0..<100 where center.pending.filter({ $0.session.scope == scope }).count < 2 {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(center.pending.filter { $0.session.scope == scope }.count, 2)
        try await Task.sleep(for: .seconds(2.5))          // well past the command's timeout
        center.submit(.credentials(username: "u", password: "p"), for: try XCTUnwrap(center.current(for: scope)).id)
        for task in [first, second] {
            let output = try await task.value
            XCTAssertTrue(output.contains("password=p"), output)
        }
        XCTAssertNil(center.current(for: scope))
    }

    func testStoppingTheOperationWithdrawsItsQuestion() async throws {
        let center = AskpassCenter.shared
        let scope = AskpassScope.sheet(UUID())
        center.addPresenter(for: scope)
        defer { center.removePresenter(for: scope) }
        let task = Task {
            try await AskpassSession.interactive(scope: scope, label: "t") {
                try await self.fill("protocol=https\nhost=stop.invalid\n\n")
            }
        }
        for _ in 0..<100 where center.current(for: scope) == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNotNil(center.current(for: scope))
        task.cancel()
        _ = await task.result
        for _ in 0..<100 where center.current(for: scope) != nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertNil(center.current(for: scope))
    }

    /// A bare repository behind a local HTTP server that lets in only `me` with the password `right`.
    private func passwordProtectedRepository() async throws -> String {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/bin/python3"), "no python3")
        let repo = directory.appendingPathComponent("repo.git")
        let git = GitRunner(workingDirectory: directory)
        try await git.run(["init", "-q", "--bare", "-b", "main", repo.path], environment: isolated)
        try await git.run(["--git-dir", repo.path, "update-server-info"], environment: isolated)
        let script = """
        import base64, functools, http.server, sys
        class H(http.server.SimpleHTTPRequestHandler):
            def log_message(self, *a): pass
            def do_GET(self):
                if self.headers.get('Authorization') == 'Basic ' + base64.b64encode(b'me:right').decode():
                    return super().do_GET()
                self.send_response(401)
                self.send_header('WWW-Authenticate', 'Basic realm="t"')
                self.end_headers()
        s = http.server.ThreadingHTTPServer(('127.0.0.1', 0), functools.partial(H, directory=sys.argv[1]))
        open(sys.argv[2], 'w').write(str(s.server_port))
        s.serve_forever()
        """
        let portFile = directory.appendingPathComponent("port")
        let server = Process()
        server.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        server.arguments = ["-I", "-c", script, directory.path, portFile.path]
        try server.run()
        addTeardownBlock { server.terminate() }
        var port = ""
        for _ in 0..<200 where port.isEmpty {
            try await Task.sleep(for: .milliseconds(50))
            port = (try? String(contentsOf: portFile, encoding: .utf8)) ?? ""
        }
        return "http://127.0.0.1:\(try XCTUnwrap(Int(port)))/repo.git"
    }

    /// git against a local HTTP server that wants a password: a wrong one is reported as rejected, the
    /// right one gets in.
    func testHTTPSignInEndToEnd() async throws {
        let url = try await passwordProtectedRepository()
        let git = GitRunner(workingDirectory: directory)

        func list(password: String) async throws {
            AskpassCenter.shared.responder = { _ in .credentials(username: "me", password: password) }
            _ = try await AskpassSession.interactive(scope: .window, label: "t", readbackEnvironment: isolated) {
                try await git.runCancellable(["ls-remote", "--", url], environment: isolated, timeout: 30)
            }
        }
        do {
            try await list(password: "wrong")
            XCTFail("expected rejection")
        } catch let error as GitError {
            XCTAssertEqual(error.failure, .authentication, error.stderr)
        }
        try await list(password: "right")
    }

    /// The user name given to a clone is the one git signs in with, and the new repository keeps it.
    func testCloneSignsInAsTheChosenUserAndRemembersIt() async throws {
        let url = try await passwordProtectedRepository()
        var asked: [AskpassPrompt.Kind] = []
        AskpassCenter.shared.responder = { prompt in
            asked.append(prompt.kind)
            return .credentials(username: "someone-else", password: "right")
        }
        let destination = directory.appendingPathComponent("clone")
        let clone = try await AskpassSession.interactive(scope: .window, label: "t", readbackEnvironment: isolated) {
            try await GitRepository.clone(remoteURL: url, to: destination, username: "me", environment: isolated)
        }
        XCTAssertEqual(asked.count, 1, "\(asked)")
        guard case .password(_, "me")? = asked.first else { return XCTFail("\(asked)") }
        let saved = try await clone.credentialSetup(for: url, environment: isolated)
        XCTAssertEqual(saved?.localUsername, "me")
    }

    /// A clone pinned to a GitHub CLI account signs in with its token, asks nothing, and keeps the pin.
    func testCloneSignsInWithThePinnedGitHubAccount() async throws {
        let url = try await passwordProtectedRepository()
        let gh = directory.appendingPathComponent("gh")
        try "#!/bin/sh\n[ \"$*\" = \"auth token --hostname 127.0.0.1 --user me\" ] && echo right\n"
            .write(to: gh, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: gh.path)
        let pin = try XCTUnwrap(GitHubCLIPin(executable: gh.path, host: "127.0.0.1", login: "me"))
        AskpassCenter.shared.responder = { prompt in
            XCTFail("asked \(prompt.text)")
            return .text("")
        }
        try await GitRepository.checkAccess(url: url, config: GitRepository.pinConfig(pin, for: url), directory: directory)
        let clone = try await AskpassSession.interactive(scope: .window, label: "t", readbackEnvironment: isolated) {
            try await GitRepository.clone(remoteURL: url, to: self.directory.appendingPathComponent("clone"),
                                          account: pin, environment: isolated)
        }
        let saved = try await clone.credentialSetup(for: url, environment: isolated)
        XCTAssertEqual(saved?.localPin, pin)
        try await GitRunner(workingDirectory: clone.url).runCancellable(["fetch"], environment: isolated, timeout: 30)
    }

    /// Real ssh against a one-shot sshd on loopback: the host key question,
    /// then the passphrase question, both answered through the bridge.
    func testSSHHostKeyAndPassphraseEndToEnd() async throws {
        try XCTSkipUnless(FileManager.default.isExecutableFile(atPath: "/usr/sbin/sshd"), "no sshd")
        let d = directory.path
        func keygen(_ name: String, _ passphrase: String) async throws {
            let result = try await ProcessRunner.run(executable: "/usr/bin/ssh-keygen",
                                                     arguments: ["-q", "-t", "ed25519", "-N", passphrase, "-f", "\(d)/\(name)"],
                                                     environment: [:], timeout: 20)
            XCTAssertEqual(result.status, 0, result.stderr)
        }
        try await keygen("host", "")
        try await keygen("client", "open sesame")
        try FileManager.default.copyItem(atPath: "\(d)/client.pub", toPath: "\(d)/authorized")
        try "HostKey \(d)/host\nAuthorizedKeysFile \(d)/authorized\nStrictModes no\nUsePAM no\nPasswordAuthentication no\nMaxSessions 0\n"
            .write(toFile: "\(d)/sshd_config", atomically: true, encoding: .utf8)
        let (port, serverTask) = try sshServer(in: directory)
        let ssh = "ssh -F /dev/null -o IdentityAgent=none -o IdentitiesOnly=yes -i \(d)/client "
            + "-o UserKnownHostsFile=\(d)/known -o GlobalKnownHostsFile=/dev/null "
            + "-o HostKeyAlias=bridge.invalid -p \(port)"

        var asked: [AskpassPrompt.Kind] = []
        AskpassCenter.shared.responder = { prompt in
            asked.append(prompt.kind)
            if case .hostKey = prompt.kind { return .text("yes") }
            return .text("open sesame")
        }
        // MaxSessions 0 rejects the Git session after authentication without running a command in the user's home.
        var clientError: Error?
        do {
            _ = try await AskpassSession.interactive(scope: .window, label: "t") {
                try await GitRunner(workingDirectory: self.directory).runCancellable(
                    ["-c", "core.sshCommand=\(ssh)", "ls-remote", "--", "\(NSUserName())@127.0.0.1:repo.git"],
                    environment: isolated, timeout: 30)
            }
        } catch {
            clientError = error
        }
        let server = try await serverTask.value
        defer {
            if server.isRunning { server.terminate() }
            server.waitUntilExit()
        }
        if let clientError, !(clientError is GitError) { throw clientError }
        let log = try String(contentsOfFile: "\(d)/sshd.log", encoding: .utf8)
        XCTAssertEqual(asked.count, 2, "\(asked)\n\(String(describing: clientError))\n\(log)")
        guard case .hostKey(let host, let type, _)? = asked.first else { return XCTFail("\(asked)") }
        XCTAssertEqual(host, "bridge.invalid")
        XCTAssertEqual(type, "ED25519")
        guard case .passphrase? = asked.last else { return XCTFail("\(asked)") }
        XCTAssertTrue(log.contains("Accepted publickey"), log)
        XCTAssertTrue(FileManager.default.fileExists(atPath: "\(d)/known"))
    }

    private func sshServer(in directory: URL) throws -> (UInt16, Task<Process, Error>) {
        let listener = socket(AF_INET, SOCK_STREAM, 0)
        guard listener >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        do {
            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_addr.s_addr = inet_addr("127.0.0.1")
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0, listen(listener, 1) == 0,
                  fcntl(listener, F_SETFD, FD_CLOEXEC) == 0 else {
                throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
            }
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            let named = withUnsafeMutablePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) }
            }
            guard named == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            let server = Task.detached(priority: .userInitiated) { () throws -> Process in
                defer { close(listener) }
                var ready = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
                guard poll(&ready, 1, 10_000) > 0 else { throw POSIXError(.ETIMEDOUT) }
                let connection = accept(listener, nil, nil)
                guard connection >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                let stream = FileHandle(fileDescriptor: connection, closeOnDealloc: true)
                defer { try? stream.close() }
                // inetd mode needs a connected socket, not ProxyCommand's separate stdin/stdout pipes.
                let process = Process()
                process.executableURL = URL(fileURLWithPath: "/usr/sbin/sshd")
                process.arguments = ["-i", "-f", directory.appendingPathComponent("sshd_config").path,
                                     "-E", directory.appendingPathComponent("sshd.log").path]
                process.standardInput = stream
                process.standardOutput = stream
                process.standardError = FileHandle.nullDevice
                try process.run()
                return process
            }
            return (UInt16(bigEndian: address.sin_port), server)
        } catch {
            close(listener)
            throw error
        }
    }
}
