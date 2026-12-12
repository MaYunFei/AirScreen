import Foundation
let language = CommandLine.arguments.count > 2 && !CommandLine.arguments[2].hasPrefix("-") ? CommandLine.arguments[2] : "ja"
let global = UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String]
switch CommandLine.arguments[1] {
case "set":
    precondition(AppLanguage.selection == "system")
    AppLanguage.select(language)
    precondition(AppLanguage.selection == language)
    AppLanguage.select("invalid")
    precondition(AppLanguage.selection == language)
case "verify":
    precondition(AppLanguage.selection == language)
    precondition(Bundle.main.preferredLocalizations.first == language)
    precondition(!L("语言").isEmpty)
    AppLanguage.select("system")
case "reset":
    precondition(AppLanguage.selection == "system")
    precondition(Bundle.main.preferredLocalizations.first == "en")
    precondition(L("语言") == "Language")
    UserDefaults.standard.removePersistentDomain(forName: Bundle.main.bundleIdentifier!)
default: fatalError("Invalid test mode")
}
precondition(global == UserDefaults.standard.persistentDomain(forName: UserDefaults.globalDomain)?["AppleLanguages"] as? [String])
UserDefaults.standard.synchronize()
print("PASS language preference \(CommandLine.arguments[1])")
