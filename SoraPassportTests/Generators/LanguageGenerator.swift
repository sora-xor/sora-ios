import Foundation
@testable import SoraPassport

func createRandomLanguageList() -> [Language] {
    Locale.LanguageCode.isoLanguageCodes.map { Language(code: $0.identifier) }
}
