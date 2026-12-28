import Foundation

public struct YeelightConfig: Codable, Sendable, Equatable {
    public var defaultDevice: YeelightDevice?
    public var lastDiscoveredAt: Date?

    public init(defaultDevice: YeelightDevice? = nil, lastDiscoveredAt: Date? = nil) {
        self.defaultDevice = defaultDevice
        self.lastDiscoveredAt = lastDiscoveredAt
    }
}

public struct ConfigStore: Sendable {
    public let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL
        } else {
            let base: URL
            if let xdg = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"], !xdg.isEmpty {
                base = URL(fileURLWithPath: xdg, isDirectory: true)
            } else {
                base = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config", isDirectory: true)
            }
            self.fileURL = base
                .appendingPathComponent("yeelight-native", isDirectory: true)
                .appendingPathComponent("config.json")
        }
    }

    public func load() -> YeelightConfig {
        guard let data = try? Data(contentsOf: fileURL) else {
            return YeelightConfig()
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode(YeelightConfig.self, from: data)) ?? YeelightConfig()
    }

    public func save(_ config: YeelightConfig) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(config)
        try data.write(to: fileURL, options: .atomic)
    }

    public func saveDefaultDevice(_ device: YeelightDevice) {
        var config = load()
        config.defaultDevice = device
        config.lastDiscoveredAt = Date()
        try? save(config)
    }
}
