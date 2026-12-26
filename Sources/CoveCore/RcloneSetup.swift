import Foundation

/// Sets up cloud drives in rclone's own settings.
///
/// Passwords are never passed on a command line, where other programs could read them. They go to a private rclone
/// that listens on this Mac only, asks for a one-time password itself, and is stopped as soon as the setup is done.
public actor RcloneSetup {
    private let process: Process
    private let address: URL
    private let login: String
    private let messages: Pipe

    public init(_ rclone: Rclone) async throws {
        let password = (0..<4).map { _ in String(UInt64.random(in: .min ... .max), radix: 36) }.joined()
        login = "Basic " + Data("cove:\(password)".utf8).base64EncodedString()
        messages = Pipe()
        process = try FileOperations.rclone(
            rclone.tool, ["rcd", "--rc-addr", "127.0.0.1:0", "--ask-password=false"] + (rclone.config.map { ["--config", $0.path] } ?? []),
            environment: ["RCLONE_RC_USER": "cove", "RCLONE_RC_PASS": password], messages: messages
        )
        let (lines, more) = AsyncStream.makeStream(of: String.self)
        messages.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; more.finish() } else { more.yield(String(decoding: data, as: UTF8.self)) }
        }
        let started = process
        let limit = Task { try await Task.sleep(for: .seconds(15)); more.finish() }
        defer { limit.cancel() }
        var text = "", found: URL?
        for await part in lines {
            text += part
            if let match = text.firstMatch(of: /http:\/\/127\.0\.0\.1:\d+\//) { found = URL(string: String(match.output)); break }
        }
        guard let found else {
            started.terminate()
            throw Rclone.Problem(Rclone.reason(in: text) ?? "rclone did not start.")
        }
        address = found
    }

    deinit { if process.isRunning { process.terminate() } }

    /// Also ends a sign-in that is still waiting for the browser.
    public nonisolated func stop() { if process.isRunning { process.terminate() } }

    private func call(_ command: String, _ values: [String: Any]) async throws -> [String: Any] {
        var request = URLRequest(url: address.appending(path: command), timeoutInterval: 900)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(login, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: values)
        let (data, response) = try await URLSession.shared.data(for: request)
        let answer = try JSONSerialization.jsonObject(with: data) as? [String: Any] ?? [:]
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Rclone.Problem(answer["error"] as? String ?? "rclone reported an unknown problem.")
        }
        return answer
    }

    public func names() async throws -> [String] { try await call("config/listremotes", [:])["remotes"] as? [String] ?? [] }

    /// Services with a sign-in page open it in the browser. This returns when the user is done there.
    public func add(_ name: String, type: String, _ values: [String: String]) async throws {
        // rclone would overwrite an existing one without asking.
        guard try await !names().contains(name) else { throw Rclone.Problem("“\(name)” already exists.") }
        do {
            _ = try await call("config/create", ["name": name, "type": type, "parameters": values, "opt": ["obscure": true, "noOutput": true]])
        } catch {
            _ = try? await call("config/delete", ["name": name])
            throw error
        }
    }

    /// Forgets a drive that was set up a moment ago but doesn't work. Files in the cloud stay.
    public func forget(_ name: String) async { _ = try? await call("config/delete", ["name": name]) }

    /// How many entries the top folder has. Throws if the drive doesn't work.
    public func count(_ location: String) async throws -> Int {
        (try await call("operations/list", ["fs": location, "remote": "", "opt": ["noModTime": true, "noMimeType": true]])["list"] as? [Any])?.count ?? 0
    }

    public enum EncryptionProblem: Error { case wrongPassword }

    /// Adds an encrypted drive that keeps its files in a folder of another one.
    /// If that folder is already in use, the password has to fit the files in it.
    public func addEncrypted(_ name: String, in remote: String, folder: String, password: String, salt: String) async throws {
        let place = remote + ":" + folder
        _ = try await call("operations/mkdir", ["fs": remote + ":", "remote": folder])
        let present = try await count(place)
        try await add(name, type: "crypt", [
            "remote": place, "password": password, "filename_encryption": "standard", "directory_name_encryption": "true",
        ].merging(salt.isEmpty ? [:] : ["password2": salt]) { $1 })
        do {
            // Names that can't be decrypted are left out, so an empty list means the password is wrong.
            if try await count(name + ":") == 0, present > 0 { throw EncryptionProblem.wrongPassword }
        } catch {
            await forget(name)
            throw error
        }
    }
}
