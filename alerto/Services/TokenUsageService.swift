import Foundation

nonisolated struct TokenUsageReport: Sendable {
    let days: [TokenUsageDay]
    let tokens: TokenUsageBreakdown
    let totalTokens: Int64
    let models: [TokenUsageModel]
}

nonisolated struct TokenUsageDay: Identifiable, Sendable {
    var id: Date { date }
    let date: Date
    let tokens: TokenUsageBreakdown
    let totalTokens: Int64
}

nonisolated struct TokenUsageModel: Identifiable, Sendable {
    var id: String { name }
    let name: String
    let totalTokens: Int64
}

// Tokscale splits cache reads out of input and reasoning out of output.
nonisolated struct TokenUsageBreakdown: Decodable, Sendable {
    let input: Int64
    let output: Int64
    let cacheRead: Int64
    let cacheWrite: Int64
    let reasoning: Int64

    static let zero = Self(input: 0, output: 0, cacheRead: 0, cacheWrite: 0, reasoning: 0)

    var total: Int64 { input + output + cacheRead + cacheWrite + reasoning }

    static func + (left: Self, right: Self) -> Self {
        Self(
            input: left.input + right.input,
            output: left.output + right.output,
            cacheRead: left.cacheRead + right.cacheRead,
            cacheWrite: left.cacheWrite + right.cacheWrite,
            reasoning: left.reasoning + right.reasoning
        )
    }
}

nonisolated enum TokenUsageService {
    static func load(provider: UsageProvider, days: Int) async throws -> TokenUsageReport {
        let scan = Task.detached(priority: .utility) {
            try Task.checkCancellation()
            return try readReport(client: provider.rawValue, days: days)
        }
        return try await withTaskCancellationHandler {
            try await scan.value
        } onCancel: {
            scan.cancel()
        }
    }

    private static func readReport(client: String, days: Int) throws -> TokenUsageReport {
        let calendar = Calendar.autoupdatingCurrent
        let today = calendar.startOfDay(for: Date())
        let dates = (0..<max(1, days)).reversed().compactMap { offset in
            calendar.date(byAdding: .day, value: -offset, to: today)
        }
        let format = DateFormatter()
        format.locale = Locale(identifier: "en_US_POSIX")
        format.calendar = Calendar(identifier: .gregorian)
        format.timeZone = calendar.timeZone
        format.dateFormat = "yyyy-MM-dd"

        let directories = toolDirectories()
        let process = Process()
        process.executableURL = try executable(in: directories)
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = directories.map(\.path).joined(separator: ":")
        process.environment = environment
        process.arguments = [
            "graph", "--offline", "--no-spinner", "--client", client,
            "--since", format.string(from: dates[0]), "--until", format.string(from: today)
        ]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        process.standardInput = FileHandle.nullDevice
        try process.run()
        let timeout = DispatchWorkItem {
            if process.isRunning {
                process.terminate()
            }
        }
        DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 45, execute: timeout)
        defer { timeout.cancel() }
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        process.waitUntilExit()
        try Task.checkCancellation()
        guard process.terminationStatus == 0 else { throw ReportError.scanFailed }
        let graph = try JSONDecoder().decode(TokscaleGraph.self, from: data)
        return graph.report(dates: dates, format: format, client: client)
    }

    private static func toolDirectories() -> [URL] {
        let fileManager = FileManager.default
        let home = fileManager.homeDirectoryForCurrentUser
        let applicationSupport = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)
        let pathDirectories = ProcessInfo.processInfo.environment["PATH"]?
            .split(separator: ":").filter { $0.hasPrefix("/") }.map(String.init) ?? []
        return applicationSupport.map { $0.appendingPathComponent("Alerto/Tools") }
            + [home.appendingPathComponent(".local/bin"), home.appendingPathComponent(".cargo/bin")]
            + (["/opt/homebrew/bin", "/usr/local/bin"] + pathDirectories + ["/usr/bin", "/bin"])
            .map { URL(fileURLWithPath: $0) }
    }

    private static func executable(in directories: [URL]) throws -> URL {
        for directory in directories {
            let executable = directory.appendingPathComponent("tokscale")
            if FileManager.default.isExecutableFile(atPath: executable.path) {
                return executable
            }
        }
        throw ReportError.tokscaleMissing
    }

    private enum ReportError: LocalizedError {
        case tokscaleMissing
        case scanFailed

        var errorDescription: String? {
            switch self {
            case .tokscaleMissing:
                return "Install the Tokscale CLI to read local token usage."
            case .scanFailed:
                return "Tokscale couldn’t read token usage. Check that Tokscale is up to date and try again."
            }
        }
    }
}

nonisolated struct TokscaleGraph: Decodable, Sendable {
    struct Contribution: Decodable, Sendable {
        struct Model: Decodable, Sendable {
            let client: String
            let modelId: String
            let tokens: TokenUsageBreakdown
        }

        struct Totals: Decodable, Sendable {
            let tokens: Int64
        }

        let date: String
        let totals: Totals
        let tokenBreakdown: TokenUsageBreakdown
        let clients: [Model]
    }

    let contributions: [Contribution]

    func report(dates: [Date], format: DateFormatter, client: String) -> TokenUsageReport {
        let byDate = Dictionary(grouping: contributions, by: \.date)
        var modelTotals: [String: Int64] = [:]
        let daily = dates.map { date in
            let contributions = byDate[format.string(from: date), default: []]
            for contribution in contributions {
                for model in contribution.clients where model.client == client {
                    modelTotals[model.modelId, default: 0] += model.tokens.total
                }
            }
            return TokenUsageDay(
                date: date,
                tokens: contributions.map(\.tokenBreakdown).reduce(.zero, +),
                totalTokens: contributions.reduce(0) { $0 + $1.totals.tokens }
            )
        }
        return TokenUsageReport(
            days: daily,
            tokens: daily.map(\.tokens).reduce(.zero, +),
            totalTokens: daily.reduce(0) { $0 + $1.totalTokens },
            models: modelTotals.map { TokenUsageModel(name: $0.key, totalTokens: $0.value) }
                .sorted { $0.totalTokens == $1.totalTokens ? $0.name < $1.name : $0.totalTokens > $1.totalTokens }
        )
    }
}
