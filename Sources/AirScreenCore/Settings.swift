import Foundation

public enum SettingsError: Error, LocalizedError {
    case invalidName, invalidPIN
    public var errorDescription: String? {
        switch self {
        case .invalidName: return NSLocalizedString("请输入 1 到 50 个 UTF-8 字节的名称，去掉控制字符和开头的减号。", comment: "")
        case .invalidPIN: return NSLocalizedString("连接码需要四位数字。", comment: "")
        }
    }
}

public enum PlayerEngine: String, Equatable {
    case vlc
    case avFoundation
    public static func resolve(from defaults: UserDefaults = .standard) -> PlayerEngine {
        if let env = ProcessInfo.processInfo.environment["AIRSCREEN_PLAYER_ENGINE"] {
            return env == "avfoundation" ? .avFoundation : .vlc
        }
        return defaults.string(forKey: "playerEngine") == PlayerEngine.avFoundation.rawValue ? .avFoundation : .vlc
    }
}

public struct ReceiverSettings: Equatable {
    public var name: String
    public var identifier: String
    public var pin: String
    public var playerEngine: PlayerEngine = .vlc

    public static func validName(_ input: String) throws -> String {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines).precomposedStringWithCanonicalMapping
        guard !value.isEmpty, value.utf8.count <= 50, value.first != "-",
              value.rangeOfCharacter(from: .controlCharacters) == nil else { throw SettingsError.invalidName }
        return value
    }

    public static func validPIN(_ input: String) throws -> String {
        guard input.isEmpty || (input.utf8.count == 4 && input.utf8.allSatisfy { (48...57).contains($0) })
        else { throw SettingsError.invalidPIN }
        return input
    }

    public static func load(from defaults: UserDefaults = .standard, host: String) -> Self {
        var initial = "AirSreen · " + host
        while initial.utf8.count > 50 { initial.removeLast() }
        let name = (try? validName(defaults.string(forKey: "name") ?? initial)) ?? "AirSreen"
        let id: String
        if let saved = defaults.string(forKey: "deviceID"), UUID(uuidString: saved) != nil {
            id = saved
        } else {
            id = UUID().uuidString
            defaults.set(id, forKey: "deviceID")
        }
        return Self(name: name, identifier: id, pin: (try? validPIN(defaults.string(forKey: "pin") ?? "")) ?? "", playerEngine: PlayerEngine.resolve(from: defaults))
    }

    public func save(to defaults: UserDefaults = .standard) {
        defaults.set(name, forKey: "name")
        defaults.set(pin, forKey: "pin")
        defaults.set(playerEngine.rawValue, forKey: "playerEngine")
    }

    public var airPlayID: String {
        let hex = Array(identifier.replacingOccurrences(of: "-", with: "").lowercased().prefix(12))
        var pairs = stride(from: 0, to: 12, by: 2).map { String(hex[$0...($0 + 1)]) }
        let byte = (UInt8(pairs[0], radix: 16)! & 0xfc) | 0x02
        pairs[0] = String(format: "%02x", byte)
        return pairs.joined(separator: ":")
    }
}
