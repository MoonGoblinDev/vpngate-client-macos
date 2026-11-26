import Foundation

/// Runs a shell command as root through the standard macOS administrator prompt.
enum Privileged {
    enum Failure: LocalizedError {
        case cancelled
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .cancelled: "Administrator authorization was cancelled."
            case .failed(let message): message
            }
        }
    }

    static func run(_ command: String, prompt: String) async throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        // The command and prompt are passed as argv, so nothing is spliced into AppleScript source.
        process.arguments = [
            "-e", "on run argv",
            "-e", "do shell script (item 1 of argv) with prompt (item 2 of argv) with administrator privileges",
            "-e", "end run",
            command, prompt,
        ]
        let stderr = Pipe()
        process.standardError = stderr
        process.standardOutput = Pipe()

        let status: Int32 = try await withCheckedThrowingContinuation { continuation in
            process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { continuation.resume(throwing: error) }
        }
        guard status != 0 else { return }
        let raw = String(decoding: stderr.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        if raw.contains("(-128)") { throw Failure.cancelled }
        throw Failure.failed(summarize(raw) ?? "Privileged command failed (\(status)).")
    }

    /// osascript reports "N:M: execution error: <command output> (<code>)". Pick the line that
    /// actually explains the failure instead of the first line of output (often a warning).
    static func summarize(_ raw: String) -> String? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let range = text.range(of: #"^\d+:\d+: execution error: "#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        if let range = text.range(of: #" \(-?\d+\)$"#, options: .regularExpression) {
            text.removeSubrange(range)
        }
        let lines = text.split(whereSeparator: \.isNewline)
            .map { $0.replacingOccurrences(of: #"^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d "#, with: "", options: .regularExpression) }
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        let explanatory = lines.first { line in
            !line.hasPrefix("DEPRECATED") && !line.hasPrefix("WARNING")
                && (line.localizedCaseInsensitiveContains("error") || line.localizedCaseInsensitiveContains("fatal"))
        }
        return explanatory ?? lines.last
    }

    /// Quotes a string for /bin/sh.
    static func quote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
