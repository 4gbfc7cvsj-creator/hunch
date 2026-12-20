import Foundation

/// The languages every spell check asks about (autocorrect's finder, the Strong reread, screen
/// words, learning's typo checks): one list, so the paths agree. Today the writer's preferred
/// languages. Readable from any thread.
enum SpellLanguages {
    static var current: [String] { Locale.preferredLanguages }
}
