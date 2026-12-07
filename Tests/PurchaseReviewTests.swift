import XCTest
@testable import SamFinance

private func purchaseCategory(_ name: String, _ type: TransactionType = .expense) throws -> AppCategory {
    try XCTUnwrap(AppCategory.defaultCategories.first { $0.name == name && $0.type == type })
}

private func purchase(
    _ title: String,
    _ amount: Double,
    category: String = "Прочее",
    type: TransactionType = .expense,
    date: Date = Date(),
    debtId: UUID? = nil,
    kind: PurchaseKind? = nil
) throws -> Transaction {
    Transaction(
        title: title,
        amount: amount,
        type: type,
        category: try purchaseCategory(category, type),
        date: date,
        debtId: debtId,
        purchaseKind: kind
    )
}

/// Чистая логика разбора покупок: модель, решение по жесту, колода, статистика и переводы
final class PurchaseLogicTests: XCTestCase {

    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar
    }

    private func date(_ year: Int, _ month: Int, _ day: Int) throws -> Date {
        try XCTUnwrap(calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12)))
    }

    // MARK: - Модель и старые файлы

    func testOldFileWithoutMarkIsStillRead() throws {
        let json = """
        [{"id":"11111111-2222-3333-4444-555555555555","title":"Old","amount":100,"type":"expense",
          "category":{"id":"5A3F1C00-0000-4000-8000-000000000004","name":"Продукты","icon":"cart.fill","colorHex":"#FF9500","type":"expense"},
          "date":"2026-11-01T10:00:00Z"}]
        """
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let items = try decoder.decode([Transaction].self, from: Data(json.utf8))
        XCTAssertEqual(items.count, 1)
        XCTAssertNil(items.first?.purchaseKind)
    }

    func testMissingMarkIsNotWrittenAndMarkSurvivesEncoding() throws {
        let plain = try purchase("Кофе", 900)
        let plainText = try XCTUnwrap(String(data: try JSONEncoder().encode(plain), encoding: .utf8))
        XCTAssertFalse(plainText.contains("purchaseKind"), plainText)

        for kind in PurchaseKind.allCases {
            let marked = try purchase("Кофе", 900, kind: kind)
            let data = try JSONEncoder().encode(marked)
            XCTAssertEqual(try JSONDecoder().decode(Transaction.self, from: data).purchaseKind, kind)
        }
    }

    func testOnlyRealPurchasesAreRateable() throws {
        XCTAssertTrue(try purchase("Кофе", 900, category: "Рестораны").isRateablePurchase)
        XCTAssertFalse(try purchase("Зарплата", 900, category: "Зарплата", type: .income).isRateablePurchase)
        XCTAssertFalse(try purchase("Перевод", 900, category: "Переводы").isRateablePurchase)
        XCTAssertFalse(try purchase("Кредит", 900, category: "Долги").isRateablePurchase)
        XCTAssertFalse(try purchase("Интернет", 900, category: "Жилье", debtId: UUID()).isRateablePurchase)
    }

    // MARK: - Жест

    private func decision(_ x: CGFloat, _ y: CGFloat, predicted: CGFloat, width: CGFloat = 342) -> PurchaseKind? {
        PurchaseSwipe.decision(
            translation: CGSize(width: x, height: y),
            predictedEnd: CGSize(width: predicted, height: y),
            cardWidth: width
        )
    }

    func testRightIsPlannedAndLeftIsImpulsive() {
        XCTAssertEqual(decision(120, 10, predicted: 130), .planned)
        XCTAssertEqual(decision(-120, 10, predicted: -130), .impulsive)
    }

    func testShortDragReturnsTheCard() {
        XCTAssertNil(decision(80, 0, predicted: 100))
        XCTAssertNil(decision(-80, 0, predicted: -100))
        XCTAssertNil(decision(0, 0, predicted: 0))
    }

    func testFlickCountsButATinyOneDoesNot() {
        XCTAssertEqual(decision(50, 0, predicted: 260), .planned)
        XCTAssertEqual(decision(-50, 0, predicted: -260), .impulsive)
        XCTAssertNil(decision(20, 0, predicted: 400))
    }

    func testVerticalMovementAndThrowingBackDoNotDecide() {
        XCTAssertNil(decision(120, 200, predicted: 200))
        XCTAssertNil(decision(120, 0, predicted: -150))
    }

    func testThresholdStaysWithinBounds() {
        XCTAssertEqual(PurchaseSwipe.threshold(cardWidth: 100), 90, accuracy: 0.001)
        XCTAssertEqual(PurchaseSwipe.threshold(cardWidth: 1_000), 140, accuracy: 0.001)
        XCTAssertEqual(PurchaseSwipe.threshold(cardWidth: 342), 102.6, accuracy: 0.001)
    }

    // MARK: - Колода

    func testDeckCountsDecisionsAndUndoesThemInOrder() {
        let ids = [UUID(), UUID(), UUID()]
        var deck = PurchaseDeck(queue: ids)
        XCTAssertEqual(deck.remaining, 3)
        XCTAssertEqual(deck.current, ids[0])
        XCTAssertEqual(deck.next, ids[1])
        XCTAssertFalse(deck.canUndo)

        deck.decide(.impulsive, amount: 500)
        deck.skip()
        deck.decide(.planned, amount: 300)
        XCTAssertNil(deck.current)
        XCTAssertEqual(deck.remaining, 0)
        XCTAssertEqual(deck.total(of: .impulsive), 500, accuracy: 0.001)
        XCTAssertEqual(deck.total(of: .planned), 300, accuracy: 0.001)
        XCTAssertEqual(deck.count(of: .planned), 1)
        XCTAssertEqual(deck.skippedCount, 1)

        let last = deck.undo()
        XCTAssertEqual(last?.kind, .planned)
        XCTAssertEqual(deck.current, ids[2])
        XCTAssertEqual(deck.total(of: .planned), 0, accuracy: 0.001)

        let skipped = deck.undo()
        XCTAssertNil(skipped?.kind)
        XCTAssertEqual(deck.current, ids[1])
        XCTAssertEqual(deck.skippedCount, 0)

        deck.undo()
        XCTAssertEqual(deck.queue, ids)
        let nothing = deck.undo()
        XCTAssertNil(nothing)
    }

    func testEmptyDeckIgnoresActions() {
        var deck = PurchaseDeck(queue: [])
        deck.decide(.planned, amount: 100)
        deck.skip()
        XCTAssertFalse(deck.canUndo)
        XCTAssertEqual(deck.remaining, 0)
    }

    func testPendingTakesUnratedPurchasesOfThePeriodNewestFirst() throws {
        let now = try date(2026, 12, 7)
        let transactions = [
            try purchase("older", 100, category: "Продукты", date: try date(2026, 11, 27)),
            try purchase("new", 100, category: "Рестораны", date: try date(2026, 12, 6)),
            try purchase("old", 100, date: try date(2026, 10, 1)),
            try purchase("salary", 100, category: "Зарплата", type: .income, date: now),
            try purchase("transfer", 100, category: "Переводы", date: now),
            try purchase("loan", 100, category: "Долги", date: now),
            try purchase("bill", 100, category: "Жилье", date: now, debtId: UUID()),
            try purchase("rated", 100, date: now, kind: .planned)
        ]
        let month = PurchaseDeck.pending(in: transactions, period: .month, now: now, calendar: calendar)
        XCTAssertEqual(month.map(\.title), ["new", "older"])
        let all = PurchaseDeck.pending(in: transactions, period: .allTime, now: now, calendar: calendar)
        XCTAssertEqual(all.map(\.title), ["new", "older", "old"])
    }

    // MARK: - Статистика

    func testStatsSplitMoneyByMarkAndRankImpulsiveCategories() throws {
        let stats = PurchaseStats(transactions: [
            try purchase("a", 6_000, category: "Развлечения", kind: .impulsive),
            try purchase("b", 2_000, category: "Рестораны", kind: .impulsive),
            try purchase("c", 1_000, category: "Развлечения", kind: .impulsive),
            try purchase("d", 3_000, category: "Продукты", kind: .planned),
            try purchase("e", 8_000),
            try purchase("transfer", 100_000, category: "Переводы"),
            try purchase("salary", 400_000, category: "Зарплата", type: .income)
        ])
        XCTAssertEqual(stats.impulsiveTotal, 9_000, accuracy: 0.001)
        XCTAssertEqual(stats.plannedTotal, 3_000, accuracy: 0.001)
        XCTAssertEqual(stats.unratedTotal, 8_000, accuracy: 0.001)
        XCTAssertEqual(stats.total, 20_000, accuracy: 0.001)
        XCTAssertEqual(stats.count, 5)
        XCTAssertEqual(stats.ratedCount, 4)
        XCTAssertEqual(stats.share(of: stats.impulsiveTotal), 0.45, accuracy: 0.001)
        XCTAssertEqual(stats.impulsiveCategories.map(\.name), ["Развлечения", "Рестораны"])
        XCTAssertEqual(stats.impulsiveCategories.map(\.total), [7_000, 2_000])
    }

    func testStatsCountAMarkedTransferAndSurviveNoData() throws {
        let marked = PurchaseStats(transactions: [try purchase("transfer", 500, category: "Переводы", kind: .impulsive)])
        XCTAssertEqual(marked.impulsiveTotal, 500, accuracy: 0.001)

        let empty = PurchaseStats(transactions: [])
        XCTAssertEqual(empty.count, 0)
        XCTAssertEqual(empty.share(of: empty.impulsiveTotal), 0, accuracy: 0.001)
        XCTAssertTrue(empty.impulsiveCategories.isEmpty)
    }

    // MARK: - Запросы ИИ

    func testQueryFiltersByMarkAndTellsTheModel() throws {
        let transactions = [
            try purchase("Кроссовки", 30_000, kind: .impulsive),
            try purchase("Продукты", 5_000, category: "Продукты", kind: .planned),
            try purchase("Такси", 2_000, category: "Транспорт"),
            try purchase("Перевод", 9_000, category: "Переводы")
        ]
        func total(_ filter: DataQuery.Purchase) -> Double {
            DataQueryEngine.run(DataQuery(kind: .sum, purchase: filter), transactions: transactions, cards: []).total
        }
        XCTAssertEqual(total(.impulsive), 30_000, accuracy: 0.001)
        XCTAssertEqual(total(.planned), 5_000, accuracy: 0.001)
        XCTAssertEqual(total(.unrated), 2_000, accuracy: 0.001, "перевод не покупка")

        let result = DataQueryEngine.run(DataQuery(kind: .list, purchase: .impulsive), transactions: transactions, cards: [])
        let text = DataQueryEngine.render(result, number: 1, money: { "\(Int($0))" }, date: { _ in "день" })
        XCTAssertTrue(text.contains("только импульсивные покупки"), text)
        XCTAssertTrue(text.contains("покупка импульсивная"), text)
    }

    // MARK: - Переводы

    func testPurchaseStringsAreTranslated() throws {
        let bundle = Bundle(for: FinanceService.self)
        let keys = [
            "Продуманная", "Импульсивная", "Разбор покупок", "Осталось %lld", "Вправо — продуманная, влево — импульсивная",
            "Пропустить", "Вернуть", "Здесь пока нечего оценивать", "Всё разобрано", "Пропущено: %lld", "Покупок: %lld",
            "Не оценена", "Разобрать покупки", "Ждут оценки: %lld", "Обдуманность покупок", "Без отметки",
            "Разобрать покупки: %lld", "Переводы и долги здесь не считаются.", "Снять отметку", "Отметить покупку",
            "Продуманная покупка: «%@» на %@", "Импульсивная покупка: «%@» на %@", "Продуманные: %@. Без отметки: %@."
        ]
        for language in ["en", "hy"] {
            let path = try XCTUnwrap(bundle.path(forResource: "Localizable", ofType: "strings", inDirectory: nil, forLocalization: language))
            let table = try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: String])
            for key in keys {
                XCTAssertNotNil(table[key], "[\(language)] \(key)")
            }
        }
        XCTAssertEqual(AppLanguage.english.string("Продуманная"), "Planned")
        XCTAssertEqual(AppLanguage.english.string("Импульсивная"), "Impulse")
        XCTAssertEqual(AppLanguage.armenian.string("Импульсивная"), "Իմպուլսիվ")
    }
}

/// Отметка в сервисе, у ИИ-помощников и в данных для облачной модели
@MainActor
final class PurchaseServiceTests: XCTestCase {
    private var service: FinanceService { FinanceService.shared }

    // Вызов super.setUp() здесь не нужен (он пустой) и не компилируется в Swift 6 для MainActor-классов
    override func setUp() async throws {
        service.resetAllData()
    }

    override func tearDown() async throws {
        service.resetAllData()
    }

    private func mark(of id: UUID, in source: FinanceService) -> PurchaseKind? {
        source.transactions.first { $0.id == id }?.purchaseKind
    }

    func testMarkIsSavedChangedAndRemoved() throws {
        let shoes = try purchase("Кроссовки", 30_000)
        XCTAssertTrue(service.addTransaction(shoes))

        XCTAssertTrue(service.setPurchaseKind(.impulsive, transactionID: shoes.id))
        XCTAssertEqual(mark(of: shoes.id, in: service), .impulsive)
        XCTAssertEqual(mark(of: shoes.id, in: FinanceService()), .impulsive, "отметка записана в файл")

        XCTAssertTrue(service.setPurchaseKind(.planned, transactionID: shoes.id))
        XCTAssertEqual(mark(of: shoes.id, in: FinanceService()), .planned)

        XCTAssertTrue(service.setPurchaseKind(nil, transactionID: shoes.id))
        XCTAssertNil(mark(of: shoes.id, in: FinanceService()))
    }

    func testIncomeAndUnknownOperationsCannotBeMarked() throws {
        let salary = try purchase("Зарплата", 400_000, category: "Зарплата", type: .income)
        XCTAssertTrue(service.addTransaction(salary))
        XCTAssertFalse(service.setPurchaseKind(.planned, transactionID: salary.id))
        XCTAssertNil(mark(of: salary.id, in: service))
        XCTAssertFalse(service.setPurchaseKind(.planned, transactionID: UUID()))
    }

    func testMarkSurvivesCategoryChange() throws {
        let item = try purchase("Наушники", 20_000, kind: .impulsive)
        XCTAssertTrue(service.addTransaction(item))
        service.updateCategory(transactionID: item.id, category: try purchaseCategory("Развлечения"))
        XCTAssertEqual(mark(of: item.id, in: service), .impulsive)
    }

    func testAssistantActionMarksAPurchaseAfterConfirmation() throws {
        let shoes = try purchase("Кроссовки", 30_000)
        XCTAssertTrue(service.addTransaction(shoes))
        let target = AIActionExecutor.shortID(shoes.id)

        let planned = AIActionExecutor.plan(AIAction(kind: .setPurchaseKind, target: target, value: "impulsive"), service: service)
        XCTAssertTrue(planned.canApply, planned.problem ?? "")
        XCTAssertNil(mark(of: shoes.id, in: service), "до подтверждения ничего не меняется")
        XCTAssertEqual(AIActionExecutor.apply(planned, service: service), .done)
        XCTAssertEqual(mark(of: shoes.id, in: service), .impulsive)

        let removal = AIActionExecutor.plan(AIAction(kind: .setPurchaseKind, target: target, value: "none"), service: service)
        XCTAssertEqual(AIActionExecutor.apply(removal, service: service), .done)
        XCTAssertNil(mark(of: shoes.id, in: service))

        XCTAssertFalse(AIActionExecutor.plan(AIAction(kind: .setPurchaseKind, target: target), service: service).canApply, "нет отметки")
        XCTAssertFalse(AIActionExecutor.plan(AIAction(kind: .setPurchaseKind, target: target, value: "maybe"), service: service).canApply)
    }

    func testAssistantActionRefusesIncome() throws {
        let salary = try purchase("Зарплата", 400_000, category: "Зарплата", type: .income)
        XCTAssertTrue(service.addTransaction(salary))
        let action = AIAction(kind: .setPurchaseKind, target: AIActionExecutor.shortID(salary.id), value: "planned")
        XCTAssertFalse(AIActionExecutor.plan(action, service: service).canApply)
    }

    func testCloudContextCarriesTheMarks() throws {
        XCTAssertTrue(service.addTransaction(try purchase("Кроссовки", 30_000, kind: .impulsive)))
        let context = CloudFinanceAssistant.financeContext()
        XCTAssertTrue(context.contains("покупка импульсивная"), context)
        XCTAssertTrue(context.contains("Отметки покупок за 30 дней"), context)
    }

    func testCloudQuerySchemaAndParsingKnowTheMark() throws {
        let schema = CloudFinanceAssistant.responseSchema()
        let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        let queries = try XCTUnwrap(properties["queries"] as? [String: Any])
        let item = try XCTUnwrap(queries["items"] as? [String: Any])
        let itemProperties = try XCTUnwrap(item["properties"] as? [String: Any])
        let field = try XCTUnwrap(itemProperties["purchase"] as? [String: Any])
        XCTAssertEqual(field["enum"] as? [String], ["any", "planned", "impulsive", "unrated"])
        XCTAssertTrue((item["required"] as? [String] ?? []).contains("purchase"))

        let json = """
        {"reply":"Считаю…","operations":[],"actions":[],"queries":[
          {"kind":"sum","type":"expense","date_from":"","date_to":"","category":"","merchant":"","card_last4":"","group_by":"none","sort":"newest","limit":0,"purchase":"impulsive"},
          {"kind":"sum","type":"expense","date_from":"","date_to":"","category":"","merchant":"","card_last4":"","group_by":"none","sort":"newest","limit":0,"purchase":"any"}
        ]}
        """
        let reply = try CloudFinanceAssistant.parse(json, provider: .gemini)
        XCTAssertEqual(reply.queries.map(\.purchase), [DataQuery.Purchase.impulsive, nil])
    }

    func testLocalAssistantAnswersAboutImpulsiveSpendingInThreeLanguages() throws {
        XCTAssertTrue(service.addTransaction(try purchase("Кроссовки", 30_000, kind: .impulsive)))
        XCTAssertTrue(service.addTransaction(try purchase("Продукты", 5_000, category: "Продукты", kind: .planned)))
        let expected = CurrencyManager.shared.format(30_000)

        for question in ["сколько я потратил импульсивно?", "how much did I spend on impulse buys?", "որքա՞ն եմ ծախսել իմպուլսիվ գնումների վրա"] {
            let reply = LocalFinanceAssistant.answer(question, financeService: service)
            XCTAssertNotEqual(reply, LocalFinanceAssistant.helpText, question)
            XCTAssertTrue(reply.contains(expected), "\(question) → \(reply)")
        }
    }

    func testLocalAssistantWithoutMarksStillAnswers() {
        let reply = LocalFinanceAssistant.answer("сколько я потратил импульсивно?", financeService: service)
        XCTAssertNotEqual(reply, LocalFinanceAssistant.helpText)
        XCTAssertFalse(reply.isEmpty)
    }
}
