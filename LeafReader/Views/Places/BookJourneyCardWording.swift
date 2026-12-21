import Foundation

struct BookJourneyCardWording {
    var language: OfflineMapLanguage = .preferred

    private var isChinese: Bool { language.locale.language.languageCode?.identifier == "zh" }
    private static let english = Bundle.main.url(forResource: "en", withExtension: "lproj").flatMap(Bundle.init)
    private static let simplified = Bundle.main.url(forResource: "zh-Hans", withExtension: "lproj").flatMap(Bundle.init)
    private static let traditionalScript = StringTransform("Simplified-Traditional")

    func text(_ key: String, _ arguments: CVarArg...) -> String {
        let key = "journey.card." + key
        let bundle = isChinese ? Self.simplified : Self.english
        var format = bundle?.localizedString(forKey: key, value: nil, table: nil) ?? key
        // The shared resources have two tables. Match the map's Traditional script without
        // transforming any title, author or city name supplied as an argument.
        if isChinese, language.locale.language.script?.identifier == "Hant" {
            format = format.applyingTransform(Self.traditionalScript, reverse: false) ?? format
        }
        return String(format: format, locale: language.locale, arguments: arguments)
    }

    func days(_ count: Int) -> String { text(count == 1 ? "oneDay" : "days", count) }

    func endpoints(_ ends: BookJourney.CardSummary.Ends) -> (first: String, last: String) {
        switch ends {
        case let .chapters(first, last): (text("chapter", first), text("chapter", last))
        case let .pages(first, last): (text("page", first), text("page", last))
        case .startEnd: (text("start"), text("end"))
        }
    }

    func mark(_ mark: BookJourney.CardSummary.Mark) -> String {
        switch mark {
        case .read: text("read")
        case .listened: text("listened")
        case .both: text("both")
        case .noRecord: text("noRecord")
        }
    }

    func accessibilityLabel(_ card: BookJourney.CardSummary, cities: [String]?) -> String {
        let ends = endpoints(card.ends)
        let marks = card.cells.map { mark($0.mark) }.joined(separator: isChinese ? "，" : ", ")
        return ([card.title, card.author, days(card.days), card.isBySection ? text("bySection") : nil,
                 ends.first, marks, ends.last] + (cities ?? []).map(Optional.some))
            .compactMap { $0 }.joined(separator: isChinese ? "。" : ". ")
    }
}
