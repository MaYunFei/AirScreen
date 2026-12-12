import Foundation
let expected = CommandLine.arguments[1]
let labels = ["en": "Settings…", "zh-Hans": "设置…", "zh-Hant": "設定…", "ja": "設定…", "de": "Einstellungen…", "ko": "설정…", "fr": "Réglages…", "es": "Ajustes…", "it": "Impostazioni…", "pt": "Definições…", "ru": "Настройки…", "tr": "Ayarlar…", "pl": "Ustawienia…"]
precondition(Bundle.main.preferredLocalizations.first == expected, "wrong preferred localization: \(Bundle.main.preferredLocalizations)")
precondition(L("设置…") == labels[expected], "wrong localized label")
precondition(SettingsError.invalidPIN.localizedDescription == L("连接码需要四位数字。"))
precondition(SettingsError.invalidName.localizedDescription == L("请输入 1 到 50 个 UTF-8 字节的名称，去掉控制字符和开头的减号。"))
let version = L("AirScreen 版本 %@", "0.3.5")
precondition(version.contains("0.3.5") && !version.contains("%@"))
let progress = L("正在下载分片 %@/%@…", "3", "12")
precondition(progress.contains("3/12") && !progress.contains("%@"))
let descriptions = ["en": "AirScreen uses your local network", "zh-Hans": "AirScreen 使用局域网", "zh-Hant": "AirScreen 使用區域網路", "ja": "AirScreen は AirPlay"]
let description = Bundle.main.localizedInfoDictionary?["NSLocalNetworkUsageDescription"] as? String
precondition(description?.hasPrefix((descriptions[expected] ?? "AirScreen")) == true, "network permission text is not localized")
print("PASS \(expected): \(L("设置…")), \(version), \(progress)")
