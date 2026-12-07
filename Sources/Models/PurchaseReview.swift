import Foundation
import CoreGraphics

/// Отметка покупки: продуманная или импульсивная. Ставится только расходам; без отметки операция считается неоценённой.
public enum PurchaseKind: String, Codable, Sendable, CaseIterable {
    case planned
    case impulsive

    /// Название отметки на языке приложения
    var title: String {
        switch self {
        case .planned: return String(localized: "Продуманная")
        case .impulsive: return String(localized: "Импульсивная")
        }
    }

    /// Значок SF Symbols
    var icon: String {
        switch self {
        case .planned: return "checkmark.seal.fill"
        case .impulsive: return "bolt.fill"
        }
    }

    /// Как отметка называется в данных для облачной модели: подсказка модели на русском
    var promptName: String {
        switch self {
        case .planned: return "продуманная"
        case .impulsive: return "импульсивная"
        }
    }
}

extension Category {
    /// Переводы и долги — не покупки: спрашивать, обдуманными ли они были, не о чем
    var allowsPurchaseMark: Bool {
        name != "Переводы" && name != "Долги"
    }
}

extension Transaction {
    /// Можно ли спросить «это было обдуманно?»: расход, но не перевод, не долг и не оплата из раздела «Долги»
    var isRateablePurchase: Bool {
        type == .expense && debtId == nil && category.allowsPurchaseMark
    }

    /// Участвует в статистике покупок: расход, который можно оценить или который уже оценён
    var countsAsPurchase: Bool {
        type == .expense && (purchaseKind != nil || isRateablePurchase)
    }
}

/// Решение по жесту на карточке: вправо — продуманная, влево — импульсивная
enum PurchaseSwipe {
    /// На сколько нужно увести карточку, чтобы решение засчиталось: около трети ширины, но в разумных пределах
    static func threshold(cardWidth: CGFloat) -> CGFloat {
        min(max(cardWidth * 0.3, 90), 140)
    }

    /// nil — карточка возвращается на место. Засчитывается увод за порог или быстрый бросок в ту же сторону.
    /// Движение, где по вертикали пройдено больше, чем по горизонтали, решением не считается.
    static func decision(translation: CGSize, predictedEnd: CGSize, cardWidth: CGFloat) -> PurchaseKind? {
        let horizontal = translation.width
        guard abs(horizontal) > abs(translation.height) else { return nil }

        let limit = threshold(cardWidth: cardWidth)
        let passed = abs(horizontal) >= limit
        let flicked = abs(horizontal) >= limit * 0.35
            && abs(predictedEnd.width) >= limit * 2
            && (predictedEnd.width > 0) == (horizontal > 0)
        // Увели за порог, но резко бросили обратно: передумали
        let thrownBack = (predictedEnd.width > 0) != (horizontal > 0) && abs(predictedEnd.width) >= limit
        guard (passed && !thrownBack) || flicked else { return nil }
        return horizontal > 0 ? .planned : .impulsive
    }
}

/// Колода «Разбор покупок»: очередь операций, пропуски, отмена последнего шага и итог за сеанс.
/// Сама ничего не сохраняет: отметку в файл записывает `FinanceService`.
struct PurchaseDeck: Equatable, Sendable {
    struct Step: Equatable, Sendable {
        let id: UUID
        let amount: Double
        /// nil — карточку пропустили
        let kind: PurchaseKind?
    }

    private(set) var queue: [UUID]
    private(set) var history: [Step] = []

    init(queue: [UUID]) {
        self.queue = queue
    }

    var current: UUID? { queue.first }
    var next: UUID? { queue.count > 1 ? queue[1] : nil }
    var remaining: Int { queue.count }
    var canUndo: Bool { !history.isEmpty }
    var skippedCount: Int { history.filter { $0.kind == nil }.count }

    /// Сколько операций отмечено этой отметкой за сеанс
    func count(of kind: PurchaseKind) -> Int {
        history.filter { $0.kind == kind }.count
    }

    /// На какую сумму отмечено этой отметкой за сеанс
    func total(of kind: PurchaseKind) -> Double {
        history.filter { $0.kind == kind }.reduce(0.0) { $0 + $1.amount }
    }

    /// Верхняя карточка оценена и уходит из очереди
    mutating func decide(_ kind: PurchaseKind, amount: Double) {
        guard let id = queue.first else { return }
        queue.removeFirst()
        history.append(Step(id: id, amount: amount, kind: kind))
    }

    /// Верхняя карточка отложена: в этом сеансе она больше не покажется, а отметки так и не получит
    mutating func skip() {
        guard let id = queue.first else { return }
        queue.removeFirst()
        history.append(Step(id: id, amount: 0, kind: nil))
    }

    /// Возвращает последнюю карточку наверх и сообщает, что это был за шаг
    @discardableResult
    mutating func undo() -> Step? {
        guard let step = history.popLast() else { return nil }
        queue.insert(step.id, at: 0)
        return step
    }

    /// Убирает из очереди операцию, которой больше нет
    mutating func drop(_ id: UUID) {
        queue.removeAll { $0 == id }
    }

    /// Что ждёт оценки за период: покупки без отметки, новые сверху (их ещё помнят)
    static func pending(in transactions: [Transaction], period: TimePeriodFilter, now: Date = Date(), calendar: Calendar = .current) -> [Transaction] {
        transactions
            .filter { $0.isRateablePurchase && $0.purchaseKind == nil && period.contains($0.date, now: now, calendar: calendar) }
            .sorted { $0.date > $1.date }
    }
}

/// Сколько денег ушло на продуманные, импульсивные и неоценённые покупки
struct PurchaseStats: Equatable, Sendable {
    struct CategoryShare: Equatable, Sendable, Identifiable {
        /// Название категории в данных (у встроенных — по-русски)
        let name: String
        let total: Double
        var id: String { name }
    }

    private(set) var plannedTotal = 0.0
    private(set) var impulsiveTotal = 0.0
    private(set) var unratedTotal = 0.0
    private(set) var plannedCount = 0
    private(set) var impulsiveCount = 0
    private(set) var unratedCount = 0
    /// Категории импульсивных покупок: самые дорогие сверху
    private(set) var impulsiveCategories: [CategoryShare] = []

    /// Операции за нужный период; доходы, переводы и долги отбрасываются здесь
    init(transactions: [Transaction]) {
        var byCategory: [String: Double] = [:]
        for transaction in transactions where transaction.countsAsPurchase {
            switch transaction.purchaseKind {
            case .planned?:
                plannedTotal += transaction.amount
                plannedCount += 1
            case .impulsive?:
                impulsiveTotal += transaction.amount
                impulsiveCount += 1
                byCategory[transaction.category.name, default: 0.0] += transaction.amount
            case nil:
                unratedTotal += transaction.amount
                unratedCount += 1
            }
        }
        impulsiveCategories = byCategory
            .map { CategoryShare(name: $0.key, total: $0.value) }
            .sorted { $0.total != $1.total ? $0.total > $1.total : $0.name < $1.name }
    }

    var total: Double { plannedTotal + impulsiveTotal + unratedTotal }
    var count: Int { plannedCount + impulsiveCount + unratedCount }
    var ratedCount: Int { plannedCount + impulsiveCount }

    /// Доля суммы в общих покупках, от 0 до 1
    func share(of amount: Double) -> Double {
        total > 0 ? amount / total : 0
    }
}
