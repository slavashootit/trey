// Ukrainian when it is the Mac's first language, English otherwise. `--lang uk|en` for screenshots.
import Foundation

enum Language {
    static let isUkrainian: Bool = {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--lang"), i + 1 < args.count { return args[i + 1] == "uk" }
        return Locale.preferredLanguages.first?.hasPrefix("uk") == true
    }()
}

func L(_ uk: String, _ en: String) -> String { Language.isUkrainian ? uk : en }
