import Foundation

struct GitError: LocalizedError, Sendable {
    let command: String
    let status: Int32
    let stderr: String

    /// Credentials embedded in URLs are removed here, so no later display, log or copy can leak them.
    init(command: String, status: Int32, stderr: String) {
        self.command = RemoteURL.redactingCredentials(in: command)
        self.status = status
        self.stderr = RemoteURL.redactingCredentials(in: stderr)
    }

    /// Raw git output (trimmed), never rewritten.
    var rawMessage: String {
        let msg = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return msg.isEmpty ? "git \(command) failed (\(status))" : msg
    }

    enum Failure: Equatable, Sendable {
        case signInRequired, authentication, accessDenied, sshKeyRejected, repositoryNotFound, hostKeyUnknown, hostKeyChanged
        case nonFastForward, staleLease, noUpstream, noRemote, network, localChangesOverwritten, branchInWorktree, other

        /// Failures of reaching or being let into a remote: the UI offers a way to fix these.
        var isAccess: Bool {
            switch self {
            case .signInRequired, .authentication, .accessDenied, .sshKeyRejected, .repositoryNotFound, .hostKeyUnknown, .hostKeyChanged: true
            default: false
            }
        }
    }

    /// Classifies well-known failures so the UI can explain them and suggest a next step.
    var failure: Failure {
        let s = stderr.lowercased()
        func has(_ needles: String...) -> Bool { needles.contains { s.contains($0) } }
        // A changed key also ends in "Host key verification failed", so it is matched first.
        if has("remote host identification has changed") { return .hostKeyChanged }
        if has("host key verification failed") { return .hostKeyUnknown }
        if has("permission denied (publickey") { return .sshKeyRejected }
        // GitHub and GitLab answer this for private repositories the account in use cannot see.
        if has("repository not found", "project you were looking for could not be found")
            || (has("fatal: repository '") && has("' not found")) { return .repositoryNotFound }
        // Signed in, but as someone without permission.
        if has("returned error: 403", "permission to ") { return .accessDenied }
        // Credentials were sent and refused. git then erases them from the helper, so asking again works.
        if has("authentication failed", "invalid username or password",
               "support for password authentication was removed", "returned error: 401") { return .authentication }
        // Nothing to send.
        if has("could not read username", "could not read password", "terminal prompts disabled") { return .signInRequired }
        if has("stale info") { return .staleLease }
        if has("non-fast-forward", "fetch first", "updates were rejected", "[rejected]", "failed to push some refs")
            && !has("pre-receive hook declined", "protected branch") { return .nonFastForward }
        if has("no tracking information", "has no upstream branch", "no upstream configured") { return .noUpstream }
        if has("does not appear to be a git repository", "no such remote", "no configured push destination", "no remote is configured") { return .noRemote }
        if has("could not resolve host", "failed to connect", "connection timed out", "network is unreachable",
               "unable to access", "operation timed out", "connection refused") { return .network }
        if has("would be overwritten by checkout", "would be overwritten by merge") { return .localChangesOverwritten }
        if has("is already used by worktree at", "is already checked out at", "used by worktree at", "checked out at '") { return .branchInWorktree }
        return .other
    }

    var errorDescription: String? {
        switch failure {
        case .signInRequired:
            return "This remote needs you to sign in."
        case .authentication:
            return "Sign-in was rejected. Check the user name and password or token, then sign in again."
        case .accessDenied:
            return "Access denied. The account in use doesn't have permission for this repository."
        case .sshKeyRejected:
            return "SSH key rejected. Choose a key that has access to this repository. If your key has a passphrase, retry to enter it."
        case .repositoryNotFound:
            return "Repository not found. Check the URL, and that the account or SSH key in use has access to it."
        case .hostKeyUnknown:
            return "This server's SSH host key isn't trusted yet. Check its fingerprint before trusting it."
        case .hostKeyChanged:
            return "Blocked: the server's SSH host key has changed. Confirm the new key with the server's owner before editing ~/.ssh/known_hosts."
        case .nonFastForward:
            return "Push rejected: the remote has commits you don't have yet. Pull first (⇧⌘L), then push again."
        case .staleLease:
            return "Force push rejected: the remote branch changed since your last fetch. Fetch and review the new commits first."
        case .noUpstream:
            return "This branch has no upstream. Push it once (⇧⌘P) to publish it and set tracking."
        case .noRemote:
            return "No usable remote is configured for this repository."
        case .network:
            return "Couldn't reach the remote. Check your network connection and the remote URL."
        case .branchInWorktree:
            return "That branch is checked out in another worktree. \(rawMessage)"
        case .localChangesOverwritten, .other:
            return rawMessage
        }
    }
}

/// Runs the system `git` binary. All calls are async and run off the main actor.
struct GitRunner: Sendable {
    let workingDirectory: URL
    let executable: String

    init(workingDirectory: URL, executable: String = GitRunner.gitPath) {
        self.workingDirectory = workingDirectory
        self.executable = executable
    }

    static let gitPath: String = {
        for path in ["/usr/bin/git", "/opt/homebrew/bin/git", "/usr/local/bin/git"]
        where FileManager.default.isExecutableFile(atPath: path) { return path }
        return "/usr/bin/git"
    }()

    private static let baseArguments = ["-c", "core.quotepath=off", "-c", "color.ui=false"]

    private static func environment(adding extra: [String: String]) -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["GIT_TERMINAL_PROMPT"] = "0"
        env["GIT_OPTIONAL_LOCKS"] = "0"
        env["LANG"] = "en_US.UTF-8"
        // Never let git block on an editor: there is no terminal to type into.
        env["GIT_EDITOR"] = "true"
        env["GIT_SEQUENCE_EDITOR"] = "true"
        env["PATH"] = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:" + (env["PATH"] ?? "")
        // An inherited askpass (Graph launched from an editor's terminal) could prompt during a background call.
        for key in ["GIT_ASKPASS", "SSH_ASKPASS", "SSH_ASKPASS_REQUIRE"] { env[key] = nil }
        // Only operations the user started carry a session, and only they may ask questions.
        if let session = AskpassSession.current, let bridge = AskpassServer.shared.environment(for: session) {
            env.merge(bridge) { $1 }
        }
        for (k, v) in extra { env[k] = v }
        return env
    }

    /// For commands that talk to a remote and may hang: cancelling the calling task stops git and its ssh or
    /// transport children (`CancellationError`), and `timeout` does the same (`ProcessRunError.timedOut`).
    @discardableResult
    func runCancellable(_ args: [String], stdin: String? = nil, environment: [String: String] = [:],
                        timeout: TimeInterval? = nil,
                        onErrorOutput: (@Sendable (String) -> Void)? = nil,
                        onOutput: (@Sendable (String) -> Void)? = nil) async throws -> String {
        let session = AskpassSession.current
        let result = try await ProcessRunner.run(executable: executable,
                                                 arguments: GitRunner.baseArguments + args,
                                                 environment: GitRunner.environment(adding: environment),
                                                 directory: workingDirectory, stdin: stdin,
                                                 timeout: timeout,
                                                 // Time spent waiting for the user's answer doesn't count.
                                                 isTimeoutPaused: { session?.isPrompting ?? false },
                                                 onErrorOutput: onErrorOutput,
                                                 onOutput: onOutput)
        guard result.status == 0 else {
            // Progress lines share stderr with the failure: keep only the failure, so it is classified and shown
            // as without `--progress`. Some failures (merge conflicts) are reported on stdout only.
            let stderr = TransferProgress.removing(from: result.stderr)
            let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? result.stdout : stderr
            throw GitError(command: args.joined(separator: " "), status: result.status, stderr: detail)
        }
        return result.stdout
    }

    @discardableResult
    func run(_ args: [String], stdin: String? = nil, environment: [String: String] = [:],
             allowedExitCodes: Set<Int32> = [0]) async throws -> String {
        let data = try await runData(args, stdin: stdin.map { Data($0.utf8) }, environment: environment, allowedExitCodes: allowedExitCodes)
        return String(decoding: data, as: UTF8.self)
    }

    /// `stdin` is raw bytes so patches containing non-UTF-8 content can be piped through unchanged.
    @discardableResult
    func runData(_ args: [String], stdin: Data? = nil, environment: [String: String] = [:],
                 allowedExitCodes: Set<Int32> = [0]) async throws -> Data {
        let result = try await runResult(args, stdin: stdin, environment: environment, maxOutputBytes: nil)
        try result.requireSuccess(command: args, allowed: allowedExitCodes)
        return result.stdout
    }

    /// Exit codes are data; only launch, cancellation, timeout and output-limit failures throw here.
    func runResult(_ args: [String], stdin: Data? = nil, environment: [String: String] = [:],
                   timeout: TimeInterval? = nil, maxOutputBytes: Int? = 32 * 1_048_576) async throws -> GitCommandResult {
        ProcessRunner.ensureSIGPIPEIgnored()
        try Task.checkCancellation()
        let cwd = workingDirectory
        // Built here: the task's session isn't visible on the dispatch queue.
        let childEnvironment = GitRunner.environment(adding: environment)
        let control = ProcessControl()
        let executable = executable
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                DispatchQueue.global(qos: .userInitiated).async {
                    // The pipes are autoreleased, and a busy pool thread may not drain its own pool for a long time:
                    // without this every finished run keeps its descriptors open, until the app has none left.
                    autoreleasepool {
                        if control.isCancelled {
                            cont.resume(throwing: CancellationError())
                            return
                        }
                        let process = Process()
                        process.executableURL = URL(fileURLWithPath: executable)
                        process.arguments = GitRunner.baseArguments + args
                        process.currentDirectoryURL = cwd
                        process.environment = childEnvironment

                        let out = Pipe(), err = Pipe()
                        process.standardOutput = out
                        process.standardError = err
                        let inPipe: Pipe? = stdin != nil ? Pipe() : nil
                        if let inPipe { process.standardInput = inPipe } else { process.standardInput = FileHandle.nullDevice }
                        control.attach(process)

                        // Launch before starting the readers: after a failed launch (a missing working directory, such as a
                        // removed worktree) nothing closes the pipes, and two blocked readers would leak per attempt until
                        // the dispatch pool ran out and every git call hung.
                        do {
                            try process.run()
                            #if GRAPH_PERF
                            if args == ["status", "--porcelain", "--untracked-files=normal"] {
                                print("PROCESS worktreeStatus")
                            }
                            #endif
                        } catch {
                            control.detach()
                            ProcessPipe.close(out)
                            ProcessPipe.close(err)
                            ProcessPipe.close(inPipe)
                            cont.resume(throwing: GitError(command: args.joined(separator: " "), status: -1, stderr: error.localizedDescription))
                            return
                        }
                        control.didLaunch()

                        let timer = DispatchSource.makeTimerSource(queue: .global())
                        if let timeout {
                            timer.schedule(deadline: .now() + max(0, timeout))
                            timer.setEventHandler { control.timeout() }
                        }
                        timer.activate()
                        defer { timer.cancel() }

                        // Drain both pipes (and feed stdin) concurrently to avoid deadlocks on large input or output.
                        // This block holds a pool thread until they finish, so the helpers must not need one from the
                        // same pool: with enough concurrent runs every thread would wait for work that can never start.
                        let errBox = GitOutputBuffer(limit: maxOutputBytes)
                        let outBox = GitOutputBuffer(limit: maxOutputBytes)
                        let group = DispatchGroup()
                        group.spawnThread {
                            ProcessPipe.read(err.fileHandleForReading, control: control) {
                                if !errBox.append($0) { control.cancel() }
                            }
                        }
                        if let inPipe, let stdin {
                            group.spawnThread {
                                ProcessPipe.write(stdin, to: inPipe.fileHandleForWriting, control: control)
                            }
                        }
                        ProcessPipe.read(out.fileHandleForReading, control: control) {
                            if !outBox.append($0) { control.cancel() }
                        }
                        process.waitUntilExit()
                        group.wait()
                        let termStatus = process.terminationStatus
                        control.detach()

                        if outBox.exceededLimit || errBox.exceededLimit {
                            cont.resume(throwing: GitInspectionError.outputTooLarge(maxOutputBytes ?? 0))
                            return
                        }
                        switch control.outcome {
                        case .cancelled: cont.resume(throwing: CancellationError())
                        case .timedOut: cont.resume(throwing: ProcessRunError.timedOut(timeout ?? 0))
                        case .normal:
                            cont.resume(returning: GitCommandResult(status: termStatus,
                                                                   stdout: outBox.data, stderr: errBox.data))
                        }
                    }
                }
            }
        } onCancel: {
            control.cancel()
        }
    }
}
