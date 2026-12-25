import Foundation

enum AppLocalization {
    static func text(_ resource: LocalizedStringResource) -> String { String(localized: resource) }
}
