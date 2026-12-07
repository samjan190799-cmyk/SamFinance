import Foundation

/// Проверяет предложения ИИ и вносит их в приложение. Сначала `plan`: находит долг, копилку, карту или напоминание
/// по номеру или названию, проверяет суммы и даты и описывает результат одной строкой. Потом `apply` вызывает те же методы,
/// что и обычные экраны. ИИ ничего не меняет сам: применяются только предложения, подтверждённые в чате.
@MainActor
enum AIActionExecutor {

    // MARK: - Короткие номера

    /// Номер, под которым долг, копилка, карта, напоминание или операция показаны ИИ в подсказке: первые 8 знаков идентификатора
    static func shortID(_ id: UUID) -> String {
        String(id.uuidString.prefix(8))
    }

    private enum Match<T> {
        case found(T)
        case notFound
        case ambiguous
    }

    private static func normalized(_ text: String) -> String {
        text.lowercased().filter { $0.isLetter || $0.isNumber }
    }

    /// Ищет объект по короткому номеру, затем по точному названию, затем по частичному совпадению (если оно одно)
    private static func match<T>(_ target: String?, in items: [T], id: (T) -> UUID, names: (T) -> [String]) -> Match<T> {
        guard let raw = target?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else { return .notFound }

        if let range = raw.range(of: "[0-9A-Fa-f]{8}", options: .regularExpression) {
            let short = raw[range].uppercased()
            let byID = items.filter { shortID(id($0)) == short }
            if byID.count == 1 { return .found(byID[0]) }
        }

        let needle = normalized(raw)
        guard !needle.isEmpty else { return .notFound }

        let exact = items.filter { item in names(item).contains { normalized($0) == needle } }
        if exact.count == 1 { return .found(exact[0]) }
        if exact.count > 1 { return .ambiguous }

        let partial = items.filter { item in
            names(item).contains { name in
                let candidate = normalized(name)
                return !candidate.isEmpty && (candidate.contains(needle) || needle.contains(candidate))
            }
        }
        if partial.count == 1 { return .found(partial[0]) }
        return partial.isEmpty ? .notFound : .ambiguous
    }

    // MARK: - Разбор значений

    private static func money(_ amountInBase: Double) -> String {
        CurrencyManager.shared.format(amountInBase)
    }

    private static func shortDate(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year())
    }

    private static func shortDateTime(_ date: Date) -> String {
        date.formatted(.dateTime.day().month(.abbreviated).year().hour().minute())
    }

    private static func cleanName(_ text: String?) -> String? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        return trimmed
    }

    /// Сумма в базовой валюте приложения. Если валюта не названа, это валюта, в которой пользователь видит суммы.
    private static func baseAmount(_ action: AIAction) -> Double? {
        baseValue(action.amount, action)
    }

    /// Любая сумма действия (платёж по кредиту, взнос) в базовой валюте: валюта у них общая с `amount`
    private static func baseValue(_ value: Double?, _ action: AIAction) -> Double? {
        guard let value, value.isFinite, value > 0, value < 1_000_000_000 else { return nil }
        let currency = action.currency ?? CurrencyManager.shared.currentCurrency
        return CurrencyService.shared.convert(amount: value, from: currency, to: CurrencyManager.shared.baseCurrency)
    }

    /// Карта, которая ещё есть в приложении
    private static func knownCardID(_ id: UUID?, service: FinanceService) -> UUID? {
        guard let id, service.cards.contains(where: { $0.id == id }) else { return nil }
        return id
    }

    /// Приписка к карточке оплаты: на какую карту запишется расход или доход, чтобы деньги не двигались незаметно
    private static func cardNote(for debt: Debt, service: FinanceService) -> String? {
        guard let id = debt.cardId, let card = service.cards.first(where: { $0.id == id }) else { return nil }
        return debt.paymentType == .income
            ? String(localized: "доход на карту •••• \(card.last4)")
            : String(localized: "расход с карты •••• \(card.last4)")
    }

    /// Ставка в процентах годовых: от 0 до 1000
    private static func validRate(_ rate: Double?) -> Double? {
        guard let rate, rate.isFinite, rate >= 0, rate <= 1_000 else { return nil }
        return rate
    }

    /// «14%» или «14.50%» для карточки
    private static func percentText(_ rate: Double) -> String {
        GoalQuickAmounts.plain(rate) + "%"
    }

    private static func parseMinutes(_ value: String?) -> Int? {
        guard let value else { return nil }
        let parts = value.trimmingCharacters(in: .whitespaces).split(separator: ":").map { Int($0) }
        guard parts.count == 2, let hour = parts[0], let minute = parts[1],
              (0..<24).contains(hour), (0..<60).contains(minute) else { return nil }
        return hour * 60 + minute
    }

    private static func parseSwitch(_ value: String?) -> Bool? {
        switch value?.trimmingCharacters(in: .whitespaces).lowercased() {
        case "on", "true", "yes", "1", "вкл", "да": return true
        case "off", "false", "no", "0", "выкл", "нет": return false
        default: return nil
        }
    }

    private static func clockText(_ minutes: Int) -> String {
        String(format: "%02d:%02d", minutes / 60, minutes % 60)
    }

    // MARK: - Подписки и балансы

    /// Сумма подписки в её валюте: подписка хранит сумму так, как её списывают, без пересчёта в базовую
    private static func subscriptionAmount(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value > 0, value < 1_000_000_000 else { return nil }
        return value
    }

    /// Период подписки из повтора: раз в неделю, месяц или год; nil, если повтор другой (каждый день, без повтора)
    private static func subscriptionPeriod(_ rule: ReminderRepeat?, default fallback: SubscriptionPeriod?) -> SubscriptionPeriod? {
        guard let rule else { return fallback }
        switch rule {
        case .weekly: return .weekly
        case .monthly: return .monthly
        case .yearly: return .yearly
        case .never, .daily: return nil
        }
    }

    /// Вид подписки по имени (video, music…) или по названию на языке приложения
    private static func subscriptionCategory(_ raw: String?) -> SubscriptionCategory? {
        guard let needle = cleanName(raw).map(normalized), !needle.isEmpty else { return nil }
        return SubscriptionCategory.allCases.first { normalized($0.rawValue) == needle || normalized($0.title) == needle }
    }

    /// Счёт для правки баланса: наличные («cash») или карта по последним четырём цифрам
    private static func balanceAccount(_ target: String?, service: FinanceService) -> Match<BalanceAccount> {
        let key = normalized(target ?? "")
        if key.hasPrefix("cash") || key.hasPrefix("налич") || key.hasPrefix("կանխիկ") {
            return .found(.cash)
        }
        switch match(target, in: service.cards, id: { $0.id }, names: { [$0.last4, $0.type] }) {
        case .found(let card): return .found(.card(card.id))
        case .notFound: return .notFound
        case .ambiguous: return .ambiguous
        }
    }

    private static func accountTitle(_ account: BalanceAccount, service: FinanceService) -> String {
        switch account {
        case .cash:
            return String(localized: "Наличные")
        case .card(let id):
            guard let card = service.cards.first(where: { $0.id == id }) else { return String(localized: "Карта") }
            return "•••• \(card.last4)"
        }
    }

    /// Новый баланс в базовой валюте: он может быть и нулём
    private static func baseBalance(_ value: Double?, _ action: AIAction) -> Double? {
        guard let value, value.isFinite, value >= 0, value < 1_000_000_000 else { return nil }
        let currency = action.currency ?? CurrencyManager.shared.currentCurrency
        return CurrencyService.shared.convert(amount: value, from: currency, to: CurrencyManager.shared.baseCurrency)
    }

    // MARK: - Проверка

    static func plan(_ action: AIAction, service: FinanceService = .shared, now: Date = Date(), calendar: Calendar = .current) -> PlannedAction {
        func result(_ operation: AIOperation, _ summary: String, _ icon: String) -> PlannedAction {
            PlannedAction(action: action, operation: operation, summary: summary, icon: icon, isDestructive: action.kind.isDestructive, problem: nil)
        }
        func failure(_ summary: String, _ problem: String, _ icon: String) -> PlannedAction {
            PlannedAction(action: action, operation: nil, summary: summary, icon: icon, isDestructive: action.kind.isDestructive, problem: problem)
        }

        switch action.kind {

        // MARK: Долги и платежи
        case .addDebt where action.debtType == .bill:
            // Регулярный платёж: коммуналка, интернет, подписка. Имя необязательно, без него берётся вид платежа.
            let kind = action.billKind ?? .other
            let icon = kind.icon
            let name = cleanName(action.name) ?? kind.title
            guard let amount = baseAmount(action) else {
                return failure(String(localized: "Добавить платёж: \(name)"), String(localized: "Не указана сумма"), icon)
            }
            guard let due = action.date else {
                return failure(String(localized: "Добавить платёж: \(name)"), String(localized: "Не указан срок: напишите, до какого числа"), icon)
            }
            // Всё, о чём пользователь не сказал, берётся из настроек этого вида платежей
            let typeSettings = DebtTypeSettings.load()
            let kindSetting = typeSettings[.bill(kind)]
            let repeatRule = action.repeatRule ?? kindSetting.repeatRule
            let isRecurring = repeatRule != .never
            let interval = isRecurring ? max(1, action.interval ?? (repeatRule == kindSetting.repeatRule ? kindSetting.repeatInterval : 1)) : 1
            let isVariable = isRecurring && (action.variableAmount ?? kindSetting.isVariableAmount)
            let reminderSetting = isRecurring ? kindSetting : typeSettings[.oneTimeBill]
            let day = calendar.startOfDay(for: due)
            let summary: String
            if repeatRule == .never {
                summary = String(localized: "Добавить платёж: \(name), \(money(amount)), срок \(shortDate(day))")
            } else {
                summary = String(localized: "Добавить платёж: \(name), \(money(amount)), срок \(shortDate(day)), \(repeatRule.title(every: interval).lowercased())")
            }
            let duplicate = service.debts.contains { debt in
                debt.type == .bill
                    && !debt.isPaid
                    && normalized(debt.name) == normalized(name)
                    && abs(debt.amount - amount) < 0.5
                    && calendar.isDate(debt.dueDate, inSameDayAs: day)
            }
            if duplicate {
                return failure(summary, String(localized: "Такой платёж уже есть"), icon)
            }
            let bill = Debt(
                name: name,
                amount: amount,
                dueDate: day,
                isLent: false,
                type: .bill,
                reminder: action.reminder ?? reminderSetting.defaultReminder,
                billKind: kind,
                repeatRule: repeatRule,
                firstDueDate: day,
                note: cleanName(action.note),
                repeatInterval: interval > 1 ? interval : nil,
                isVariableAmount: isVariable ? true : nil,
                cardId: knownCardID(reminderSetting.cardId, service: service)
            )
            return result(.addDebt(bill), summary, icon)

        case .addDebt:
            let icon = "person.badge.plus"
            guard let name = cleanName(action.name) else {
                return failure(String(localized: "Добавить долг"), String(localized: "Не указано, кому или от кого долг"), icon)
            }
            guard let amount = baseAmount(action) else {
                return failure(String(localized: "Добавить долг: \(name)"), String(localized: "Не указана сумма"), icon)
            }
            guard let due = action.date else {
                return failure(String(localized: "Добавить долг: \(name)"), String(localized: "Не указан срок: напишите, до какого числа"), icon)
            }
            let type = action.debtType ?? .person
            let isLent: Bool
            if type == .credit {
                isLent = false
            } else if let direction = action.direction {
                isLent = direction == .owedToMe
            } else {
                return failure(String(localized: "Добавить долг: \(name)"), String(localized: "Не ясно, кто кому должен"), icon)
            }
            let day = calendar.startOfDay(for: due)
            let duplicate = service.debts.contains { debt in
                !debt.isPaid
                    && normalized(debt.name) == normalized(name)
                    && abs(debt.amount - amount) < 0.5
                    && calendar.isDate(debt.dueDate, inSameDayAs: day)
            }
            // График кредита: платёж в месяц, ставка и сколько платежей осталось
            let monthlyPayment = type == .credit ? baseValue(action.monthlyPayment, action) : nil
            let interestRate = type == .credit ? validRate(action.interestRate).flatMap { $0 > 0 ? $0 : nil } : nil
            let paymentsLeft = monthlyPayment != nil ? action.paymentsLeft.flatMap { $0 >= 0 ? $0 : nil } : nil
            let profile: DebtProfile = type == .credit ? .credit : (isLent ? .owedToMe : .iOwe)

            let summary: String
            if type == .credit, let monthlyPayment {
                summary = String(localized: "Добавить кредит: \(name), остаток \(money(amount)), платёж \(money(monthlyPayment)) в месяц, ближайший \(shortDate(day))")
            } else if type == .credit {
                summary = String(localized: "Добавить кредит: \(name), \(money(amount)), срок \(shortDate(day))")
            } else if isLent {
                summary = String(localized: "Добавить долг: \(name) должен вам \(money(amount)), срок \(shortDate(day))")
            } else {
                summary = String(localized: "Добавить долг: вы должны \(name) \(money(amount)), срок \(shortDate(day))")
            }
            if duplicate {
                return failure(summary, String(localized: "Такой долг уже есть"), icon)
            }
            let debt = Debt(
                name: name,
                amount: amount,
                dueDate: day,
                isLent: isLent,
                type: type,
                reminder: action.reminder ?? DebtTypeSettings.load()[profile].defaultReminder,
                firstDueDate: monthlyPayment != nil ? day : nil,
                note: cleanName(action.note),
                monthlyPayment: monthlyPayment,
                interestRate: interestRate,
                paymentsLeft: paymentsLeft,
                cardId: knownCardID(DebtTypeSettings.load()[profile].cardId, service: service)
            )
            return result(.addDebt(debt), summary, icon)

        case .changeDebt:
            let icon = "pencil"
            switch match(action.target, in: service.debts, id: { $0.id }, names: { [$0.name] }) {
            case .notFound:
                return failure(String(localized: "Изменить долг"), String(localized: "Не нашёл долг «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Изменить долг"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let debt):
                var updated = debt
                var changes: [String] = []
                if let name = cleanName(action.name), name != debt.name {
                    updated.name = name
                    changes.append(String(localized: "название «\(name)»"))
                }
                if action.amount != nil {
                    guard let amount = baseAmount(action) else {
                        return failure(String(localized: "Изменить долг «\(debt.name)»"), String(localized: "Неверная сумма"), icon)
                    }
                    updated.amount = amount
                    changes.append(String(localized: "сумма \(money(amount))"))
                }
                if let due = action.date {
                    updated.dueDate = calendar.startOfDay(for: due)
                    changes.append(String(localized: "срок \(shortDate(updated.dueDate))"))
                }
                if updated.type == .bill {
                    if let kind = action.billKind, kind != debt.billKind {
                        updated.billKind = kind
                        changes.append(String(localized: "вид: \(kind.title)"))
                    }
                    var repeatChanged = false
                    if let rule = action.repeatRule, rule != (debt.repeatRule ?? .never) {
                        updated.repeatRule = rule
                        repeatChanged = true
                    }
                    if let interval = action.interval, max(1, interval) != debt.effectiveInterval {
                        updated.repeatInterval = interval > 1 ? interval : nil
                        repeatChanged = true
                    }
                    if repeatChanged {
                        if updated.repeatRule == .never {
                            updated.repeatInterval = nil
                            updated.isVariableAmount = nil
                        }
                        changes.append(updated.effectiveRepeat.title(every: updated.effectiveInterval).lowercased())
                    }
                    if let variable = action.variableAmount, variable != (debt.isVariableAmount ?? false), updated.isRecurringBill {
                        updated.isVariableAmount = variable ? true : nil
                        changes.append(variable ? String(localized: "сумма меняется") : String(localized: "сумма постоянная"))
                    }
                }
                if updated.type == .credit {
                    if action.monthlyPayment != nil {
                        guard let payment = baseValue(action.monthlyPayment, action) else {
                            return failure(String(localized: "Изменить долг «\(debt.name)»"), String(localized: "Неверная сумма"), icon)
                        }
                        updated.monthlyPayment = payment
                        changes.append(String(localized: "платёж \(money(payment))"))
                    }
                    if let rate = validRate(action.interestRate) {
                        updated.interestRate = rate > 0 ? rate : nil
                        let percent = percentText(rate)
                        changes.append(String(localized: "ставка \(percent)"))
                    }
                    if let left = action.paymentsLeft, left >= 0 {
                        updated.paymentsLeft = left
                        changes.append(String(localized: "осталось платежей: \(left)"))
                    }
                }
                if let note = action.note {
                    updated.note = cleanName(note)
                    changes.append(String(localized: "заметка"))
                }
                // Новый срок платежа или кредита с графиком становится точкой отсчёта для следующих
                if updated.type == .bill || updated.hasPaymentPlan {
                    if action.date != nil || updated.firstDueDate == nil {
                        updated.firstDueDate = updated.dueDate
                    }
                }
                if let reminder = action.reminder {
                    updated.reminder = reminder
                    changes.append(String(localized: "напоминание: \(reminder.title)"))
                }
                let changeTitle = debt.type == .bill ? String(localized: "Изменить платёж «\(debt.name)»") : String(localized: "Изменить долг «\(debt.name)»")
                guard !changes.isEmpty else {
                    return failure(changeTitle, String(localized: "Нечего менять"), icon)
                }
                return result(.updateDebt(updated), changeTitle + ": " + changes.joined(separator: ", "), icon)
            }

        case .markDebtPaid, .markDebtUnpaid:
            let paid = action.kind == .markDebtPaid
            let icon = paid ? "checkmark.circle" : "arrow.uturn.backward.circle"
            switch match(action.target, in: service.debts, id: { $0.id }, names: { [$0.name] }) {
            case .notFound:
                return failure(String(localized: "Отметить долг"), String(localized: "Не нашёл долг «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Отметить долг"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let debt):
                // Сумма оплаты: сколько вышло по платежу, платёж по кредиту или часть долга
                var payment: Double? = nil
                if paid && action.amount != nil {
                    guard let value = baseAmount(action) else {
                        return failure(String(localized: "Отметить долг «\(debt.name)»"), String(localized: "Неверная сумма"), icon)
                    }
                    payment = value
                }

                // Если у записи есть карта, в карточке видно, на какую карту запишется расход
                func withCard(_ summary: String) -> String {
                    guard paid, !debt.isPaid, let note = cardNote(for: debt, service: service) else { return summary }
                    return summary + " (" + note + ")"
                }

                if paid && !debt.isPaid && (payment != nil || debt.hasPaymentPlan) {
                    if debt.isRecurring {
                        // Срок переходит на следующий период, а у кредита уменьшается остаток
                        let value = payment ?? debt.monthlyPayment ?? debt.amount
                        let next = debt.nextDueDate(now: now, calendar: calendar)
                        let summary = next.map { String(localized: "Оплатить «\(debt.name)»: \(money(value)), следующий срок: \(shortDate($0))") }
                            ?? String(localized: "Оплатить «\(debt.name)»: \(money(value))")
                        return result(.payDebt(debt.id, payment), withCard(summary), icon)
                    }
                    if let value = payment, value < debt.amount - Debt.cent {
                        let rest = debt.amount - value
                        return result(.payDebt(debt.id, value), withCard(String(localized: "Внести \(money(value)) в счёт «\(debt.name)», останется \(money(rest))")), icon)
                    }
                }

                if debt.type == .bill {
                    // Повторяющийся платёж при оплате не закрывается, а переносит срок на следующий период
                    let next = paid ? debt.nextDueDate(now: now, calendar: calendar) : nil
                    let summary: String
                    if let next {
                        summary = String(localized: "Отметить платёж «\(debt.name)» оплаченным, следующий срок: \(shortDate(next))")
                    } else if paid {
                        summary = String(localized: "Отметить платёж «\(debt.name)» оплаченным")
                    } else {
                        summary = String(localized: "Вернуть платёж «\(debt.name)» в активные")
                    }
                    if debt.isPaid == paid {
                        return failure(summary, paid ? String(localized: "Платёж уже оплачен") : String(localized: "Платёж и так не оплачен"), icon)
                    }
                    return result(.setDebtPaid(debt.id, paid), withCard(summary), icon)
                }
                let summary = paid
                    ? String(localized: "Отметить долг «\(debt.name)» погашенным")
                    : String(localized: "Вернуть долг «\(debt.name)» в активные")
                if debt.isPaid == paid {
                    return failure(summary, paid ? String(localized: "Долг уже погашен") : String(localized: "Долг и так не погашен"), icon)
                }
                return result(.setDebtPaid(debt.id, paid), withCard(summary), icon)
            }

        case .deleteDebt:
            let icon = "trash"
            switch match(action.target, in: service.debts, id: { $0.id }, names: { [$0.name] }) {
            case .notFound:
                return failure(String(localized: "Удалить долг"), String(localized: "Не нашёл долг «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Удалить долг"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let debt):
                return result(.deleteDebt(debt.id), String(localized: "Удалить долг «\(debt.name)»"), icon)
            }

        // MARK: Копилки
        case .addGoal:
            let icon = "flag.fill"
            guard let name = cleanName(action.name) else {
                return failure(String(localized: "Создать копилку"), String(localized: "Не указано название"), icon)
            }
            guard let target = baseAmount(action) else {
                return failure(String(localized: "Создать копилку «\(name)»"), String(localized: "Не указана цель по сумме"), icon)
            }
            let deadline = action.date.map { calendar.startOfDay(for: $0) }
            let summary = deadline.map { String(localized: "Создать копилку «\(name)» на \(money(target)), срок \(shortDate($0))") }
                ?? String(localized: "Создать копилку «\(name)» на \(money(target))")
            let goal = Goal(
                title: name,
                targetAmount: target,
                colorHex: "#C6F432",
                gradientColors: ["#C6F432", "#B2E01E"],
                deadline: deadline,
                symbol: GoalSymbol.fallback
            )
            return result(.addGoal(goal), summary, icon)

        case .changeGoal:
            let icon = "pencil"
            switch match(action.target, in: service.goals, id: { $0.id }, names: { [$0.title] }) {
            case .notFound:
                return failure(String(localized: "Изменить копилку"), String(localized: "Не нашёл копилку «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Изменить копилку"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let goal):
                var updated = goal
                var changes: [String] = []
                if let name = cleanName(action.name), name != goal.title {
                    updated.title = name
                    changes.append(String(localized: "название «\(name)»"))
                }
                if action.amount != nil {
                    guard let target = baseAmount(action) else {
                        return failure(String(localized: "Изменить копилку «\(goal.title)»"), String(localized: "Неверная сумма"), icon)
                    }
                    updated.targetAmount = target
                    changes.append(String(localized: "цель \(money(target))"))
                }
                if let date = action.date {
                    updated.deadline = calendar.startOfDay(for: date)
                    changes.append(String(localized: "срок \(shortDate(calendar.startOfDay(for: date)))"))
                }
                guard !changes.isEmpty else {
                    return failure(String(localized: "Изменить копилку «\(goal.title)»"), String(localized: "Нечего менять"), icon)
                }
                return result(.updateGoal(updated), String(localized: "Изменить копилку «\(goal.title)»: \(changes.joined(separator: ", "))"), icon)
            }

        case .depositGoal, .withdrawGoal:
            let deposit = action.kind == .depositGoal
            let icon = deposit ? "arrow.down.circle" : "arrow.up.circle"
            switch match(action.target, in: service.goals, id: { $0.id }, names: { [$0.title] }) {
            case .notFound:
                return failure(String(localized: "Копилка"), String(localized: "Не нашёл копилку «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Копилка"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let goal):
                guard let amount = baseAmount(action) else {
                    let title = deposit ? String(localized: "Пополнить копилку «\(goal.title)»") : String(localized: "Снять из копилки «\(goal.title)»")
                    return failure(title, String(localized: "Не указана сумма"), icon)
                }
                if deposit {
                    return result(.moveGoal(goal.id, amount), String(localized: "Пополнить копилку «\(goal.title)» на \(money(amount))"), icon)
                }
                let summary = String(localized: "Снять из копилки «\(goal.title)» \(money(amount))")
                if amount > goal.currentAmount + 0.0001 {
                    return failure(summary, String(localized: "В копилке только \(money(goal.currentAmount))"), icon)
                }
                return result(.moveGoal(goal.id, -amount), summary, icon)
            }

        case .deleteGoal:
            let icon = "trash"
            switch match(action.target, in: service.goals, id: { $0.id }, names: { [$0.title] }) {
            case .notFound:
                return failure(String(localized: "Удалить копилку"), String(localized: "Не нашёл копилку «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Удалить копилку"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let goal):
                return result(.deleteGoal(goal.id), String(localized: "Удалить копилку «\(goal.title)»"), icon)
            }

        // MARK: Свои напоминания
        case .addReminder:
            let icon = "bell.badge"
            guard let title = cleanName(action.name) else {
                return failure(String(localized: "Поставить напоминание"), String(localized: "Не указано, что напомнить"), icon)
            }
            guard let date = action.date else {
                return failure(String(localized: "Поставить напоминание «\(title)»"), String(localized: "Не указана дата и время"), icon)
            }
            let repeatRule = action.repeatRule ?? .never
            let summary: String
            if repeatRule == .never {
                summary = String(localized: "Поставить напоминание «\(title)»: \(shortDateTime(date))")
            } else {
                summary = String(localized: "Поставить напоминание «\(title)»: \(shortDateTime(date)), \(repeatRule.title.lowercased())")
            }
            if repeatRule == .never && date <= now {
                return failure(summary, String(localized: "Это время уже прошло"), icon)
            }
            let reminder = CustomReminder(title: title, date: date, repeatRule: repeatRule, note: cleanName(action.note))
            return result(.addReminder(reminder), summary, icon)

        case .changeReminder:
            let icon = "bell"
            switch match(action.target, in: service.customReminders, id: { $0.id }, names: { [$0.title] }) {
            case .notFound:
                return failure(String(localized: "Изменить напоминание"), String(localized: "Не нашёл напоминание «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Изменить напоминание"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let reminder):
                var updated = reminder
                var changes: [String] = []
                if let name = cleanName(action.name), name != reminder.title {
                    updated.title = name
                    changes.append(String(localized: "текст «\(name)»"))
                }
                if let date = action.date {
                    updated.date = date
                    changes.append(shortDateTime(date))
                }
                if let repeatRule = action.repeatRule {
                    updated.repeatRule = repeatRule
                    changes.append(repeatRule.title.lowercased())
                }
                if let note = cleanName(action.note) {
                    updated.note = note
                    changes.append(String(localized: "заметка «\(note)»"))
                }
                guard !changes.isEmpty else {
                    return failure(String(localized: "Изменить напоминание «\(reminder.title)»"), String(localized: "Нечего менять"), icon)
                }
                return result(.updateReminder(updated), String(localized: "Изменить напоминание «\(reminder.title)»: \(changes.joined(separator: ", "))"), icon)
            }

        case .deleteReminder:
            let icon = "bell.slash"
            switch match(action.target, in: service.customReminders, id: { $0.id }, names: { [$0.title] }) {
            case .notFound:
                return failure(String(localized: "Удалить напоминание"), String(localized: "Не нашёл напоминание «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Удалить напоминание"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let reminder):
                return result(.deleteReminder(reminder.id), String(localized: "Удалить напоминание «\(reminder.title)»"), icon)
            }

        // MARK: Карты
        case .freezeCard, .unfreezeCard:
            let freeze = action.kind == .freezeCard
            let icon = freeze ? "snowflake" : "sun.max"
            switch match(action.target, in: service.cards, id: { $0.id }, names: { [$0.last4, $0.type] }) {
            case .notFound:
                return failure(String(localized: "Карта"), String(localized: "Не нашёл карту «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Карта"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let card):
                let summary = freeze
                    ? String(localized: "Заморозить карту •••• \(card.last4)")
                    : String(localized: "Разморозить карту •••• \(card.last4)")
                if card.isFrozen == freeze {
                    return failure(summary, freeze ? String(localized: "Карта уже заморожена") : String(localized: "Карта не заморожена"), icon)
                }
                return result(.setCardFrozen(card.id, freeze), summary, icon)
            }

        // MARK: Операции
        case .deleteTransaction:
            let icon = "trash"
            switch match(action.target, in: service.transactions, id: { $0.id }, names: { [$0.title] }) {
            case .notFound:
                return failure(String(localized: "Удалить операцию"), String(localized: "Не нашёл операцию «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Удалить операцию"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let transaction):
                return result(
                    .deleteTransaction(transaction.id),
                    String(localized: "Удалить операцию «\(transaction.title)» на \(money(transaction.amount)) от \(shortDate(transaction.date))"),
                    icon
                )
            }

        case .setTransactionCategory:
            let icon = "tag"
            switch match(action.target, in: service.transactions, id: { $0.id }, names: { [$0.title] }) {
            case .notFound:
                return failure(String(localized: "Сменить категорию"), String(localized: "Не нашёл операцию «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Сменить категорию"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let transaction):
                guard let name = cleanName(action.category) else {
                    return failure(String(localized: "Сменить категорию операции «\(transaction.title)»"), String(localized: "Не указана категория"), icon)
                }
                let category = service.categories.first { $0.type == transaction.type && normalized($0.name) == normalized(name) }
                guard let category else {
                    return failure(String(localized: "Сменить категорию операции «\(transaction.title)»"), String(localized: "Нет категории «\(name)» для этой операции"), icon)
                }
                return result(
                    .setTransactionCategory(transaction.id, category),
                    String(localized: "Категория операции «\(transaction.title)»: \(category.displayName)"),
                    icon
                )
            }

        case .setPurchaseKind:
            let icon = "hand.draw"
            switch match(action.target, in: service.transactions, id: { $0.id }, names: { [$0.title] }) {
            case .notFound:
                return failure(String(localized: "Отметить покупку"), String(localized: "Не нашёл операцию «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Отметить покупку"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let transaction):
                let value = action.value?.lowercased() ?? ""
                let kind = PurchaseKind(rawValue: value)
                guard kind != nil || value == "none" else {
                    return failure(String(localized: "Отметить покупку"), String(localized: "Не указана отметка"), icon)
                }
                guard transaction.type == .expense else {
                    return failure(String(localized: "Отметить покупку"), String(localized: "Отметка ставится только расходам"), icon)
                }
                let summary: String
                switch kind {
                case .planned?:
                    summary = String(localized: "Продуманная покупка: «\(transaction.title)» на \(money(transaction.amount))")
                case .impulsive?:
                    summary = String(localized: "Импульсивная покупка: «\(transaction.title)» на \(money(transaction.amount))")
                case nil:
                    summary = String(localized: "Снять отметку с покупки «\(transaction.title)»")
                }
                return result(.setPurchaseKind(transaction.id, kind), summary, icon)
            }

        // MARK: Подписки
        case .addSubscription:
            let icon = "repeat.circle"
            guard let name = cleanName(action.name) else {
                return failure(String(localized: "Добавить подписку"), String(localized: "Не указано название"), icon)
            }
            guard let amount = subscriptionAmount(action.amount) else {
                return failure(String(localized: "Добавить подписку «\(name)»"), String(localized: "Не указана сумма"), icon)
            }
            guard let period = subscriptionPeriod(action.repeatRule, default: .monthly) else {
                return failure(String(localized: "Добавить подписку «\(name)»"), String(localized: "Подписка может повторяться раз в неделю, месяц или год"), icon)
            }
            let currency = action.currency ?? CurrencyManager.shared.currentCurrency
            let firstCharge = calendar.startOfDay(for: action.date ?? now)
            let interval: Int? = (action.interval ?? 1) > 1 ? min(action.interval ?? 1, 36) : nil
            let subscription = AppSubscription(
                name: name,
                amount: amount,
                currency: currency,
                period: period,
                interval: interval,
                firstChargeDate: firstCharge,
                category: subscriptionCategory(action.category) ?? .other,
                reminder: action.reminder,
                note: cleanName(action.note)
            )
            let schedule = period.repeatRule.title(every: interval ?? 1).lowercased()
            let summary = String(localized: "Добавить подписку «\(name)»: \(currency.formatAmount(amount)), \(schedule), ближайшее списание \(shortDate(firstCharge))")
            return result(.addSubscription(subscription), summary, icon)

        case .changeSubscription:
            let icon = "pencil"
            switch match(action.target, in: service.subscriptions, id: { $0.id }, names: { [$0.name] }) {
            case .notFound:
                return failure(String(localized: "Изменить подписку"), String(localized: "Не нашёл подписку «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Изменить подписку"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let subscription):
                var updated = subscription
                var changes: [String] = []
                if let name = cleanName(action.name), name != subscription.name {
                    updated.name = name
                    changes.append(String(localized: "название «\(name)»"))
                }
                if let currency = action.currency, currency != updated.currency {
                    updated.currency = currency
                    changes.append(String(localized: "валюта \(currency.rawValue)"))
                }
                if action.amount != nil {
                    guard let amount = subscriptionAmount(action.amount) else {
                        return failure(String(localized: "Изменить подписку «\(subscription.name)»"), String(localized: "Неверная сумма"), icon)
                    }
                    updated.amount = amount
                    changes.append(String(localized: "сумма \(updated.currency.formatAmount(amount))"))
                }
                if let date = action.date {
                    let day = calendar.startOfDay(for: date)
                    updated.firstChargeDate = day
                    changes.append(String(localized: "списание \(shortDate(day))"))
                }
                if action.repeatRule != nil || action.interval != nil {
                    guard let period = subscriptionPeriod(action.repeatRule, default: updated.period) else {
                        return failure(String(localized: "Изменить подписку «\(subscription.name)»"), String(localized: "Подписка может повторяться раз в неделю, месяц или год"), icon)
                    }
                    updated.period = period
                    if let interval = action.interval {
                        updated.interval = interval > 1 ? min(interval, 36) : nil
                    }
                    changes.append(period.repeatRule.title(every: updated.effectiveInterval).lowercased())
                }
                if let category = subscriptionCategory(action.category), category != updated.category {
                    updated.category = category
                    changes.append(category.title)
                }
                if let reminder = action.reminder {
                    updated.reminder = reminder
                    changes.append(String(localized: "напоминание: \(reminder.title)"))
                }
                if let note = cleanName(action.note) {
                    updated.note = note
                    changes.append(String(localized: "заметка «\(note)»"))
                }
                guard !changes.isEmpty else {
                    return failure(String(localized: "Изменить подписку «\(subscription.name)»"), String(localized: "Нечего менять"), icon)
                }
                return result(.updateSubscription(updated), String(localized: "Изменить подписку «\(subscription.name)»: \(changes.joined(separator: ", "))"), icon)
            }

        case .pauseSubscription, .resumeSubscription, .archiveSubscription, .deleteSubscription:
            let icon: String
            switch action.kind {
            case .pauseSubscription: icon = "pause.circle"
            case .resumeSubscription: icon = "play.circle"
            case .archiveSubscription: icon = "archivebox"
            default: icon = "trash"
            }
            switch match(action.target, in: service.subscriptions, id: { $0.id }, names: { [$0.name] }) {
            case .notFound:
                return failure(String(localized: "Подписка"), String(localized: "Не нашёл подписку «\(action.target ?? "")»"), icon)
            case .ambiguous:
                return failure(String(localized: "Подписка"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let subscription):
                let status: SubscriptionStatus
                let summary: String
                switch action.kind {
                case .pauseSubscription:
                    status = .paused
                    summary = String(localized: "Поставить подписку «\(subscription.name)» на паузу")
                case .resumeSubscription:
                    status = .active
                    summary = String(localized: "Возобновить подписку «\(subscription.name)»")
                case .archiveSubscription:
                    status = .archived
                    summary = String(localized: "Отправить подписку «\(subscription.name)» в архив")
                default:
                    return result(.deleteSubscription(subscription.id), String(localized: "Удалить подписку «\(subscription.name)»"), icon)
                }
                if subscription.status == status {
                    return failure(summary, String(localized: "Подписка уже в этом состоянии"), icon)
                }
                return result(.setSubscriptionStatus(subscription.id, status), summary, icon)
            }

        // MARK: Балансы наличных и карт
        case .topUpBalance, .reduceBalance, .setBalance:
            let icon: String
            switch action.kind {
            case .topUpBalance: icon = "plus.circle"
            case .reduceBalance: icon = "minus.circle"
            default: icon = "equal.circle"
            }
            switch balanceAccount(action.target, service: service) {
            case .notFound:
                return failure(String(localized: "Баланс"), String(localized: "Не нашёл счёт «\(action.target ?? "")»: нужны наличные или карта"), icon)
            case .ambiguous:
                return failure(String(localized: "Баланс"), String(localized: "Подходит несколько вариантов: «\(action.target ?? "")». Уточните"), icon)
            case .found(let account):
                let title = accountTitle(account, service: service)
                switch action.kind {
                case .setBalance:
                    guard let value = baseBalance(action.amount, action) else {
                        return failure(String(localized: "Поставить баланс (\(title))"), String(localized: "Не указана сумма"), icon)
                    }
                    return result(.setBalance(account, value), String(localized: "Поставить баланс (\(title)): \(money(value))"), icon)
                case .topUpBalance:
                    guard let amount = baseAmount(action) else {
                        return failure(String(localized: "Пополнить баланс (\(title))"), String(localized: "Не указана сумма"), icon)
                    }
                    return result(.adjustBalance(account, amount), String(localized: "Пополнить баланс (\(title)) на \(money(amount))"), icon)
                default:
                    guard let amount = baseAmount(action) else {
                        return failure(String(localized: "Убавить баланс (\(title))"), String(localized: "Не указана сумма"), icon)
                    }
                    return result(.adjustBalance(account, -amount), String(localized: "Убавить баланс (\(title)) на \(money(amount))"), icon)
                }
            }

        // MARK: Настройки
        case .setCurrency:
            let icon = "dollarsign.circle"
            let code = action.value?.trimmingCharacters(in: .whitespaces).uppercased() ?? action.currency?.rawValue ?? ""
            guard let currency = AppCurrency(rawValue: code) else {
                return failure(String(localized: "Сменить валюту"), String(localized: "Неизвестная валюта"), icon)
            }
            return result(.setCurrency(currency), String(localized: "Показывать суммы в валюте: \(currency.rawValue)"), icon)

        case .setReminderSetting:
            let icon = "gearshape"
            guard let setting = action.setting else {
                return failure(String(localized: "Настройка напоминаний"), String(localized: "Неизвестная настройка"), icon)
            }
            return planReminderSetting(setting, value: action.value, action: action, icon: icon)
        }
    }

    private static func planReminderSetting(_ setting: AIAction.ReminderSetting, value: String?, action: AIAction, icon: String) -> PlannedAction {
        func result(_ change: ReminderSettingChange, _ summary: String) -> PlannedAction {
            PlannedAction(action: action, operation: .setReminderSetting(change), summary: summary, icon: icon, isDestructive: false, problem: nil)
        }
        func failure(_ summary: String) -> PlannedAction {
            PlannedAction(action: action, operation: nil, summary: summary, icon: icon, isDestructive: false, problem: String(localized: "Неверное значение настройки"))
        }
        func onOff(_ on: Bool, _ enabled: String, _ disabled: String, _ make: (Bool) -> ReminderSettingChange) -> PlannedAction {
            result(make(on), on ? enabled : disabled)
        }

        switch setting {
        case .debts:
            guard let on = parseSwitch(value) else { return failure(String(localized: "Напоминания о долгах")) }
            return onOff(on, String(localized: "Напоминания о долгах: включить"), String(localized: "Напоминания о долгах: выключить")) { .debts($0) }
        case .goalDeadlines:
            guard let on = parseSwitch(value) else { return failure(String(localized: "Напоминания о сроках копилок")) }
            return onOff(on, String(localized: "Напоминания о сроках копилок: включить"), String(localized: "Напоминания о сроках копилок: выключить")) { .goalDeadlines($0) }
        case .cardExpiry:
            guard let on = parseSwitch(value) else { return failure(String(localized: "Напоминания о сроке карт")) }
            return onOff(on, String(localized: "Напоминания о сроке карт: включить"), String(localized: "Напоминания о сроке карт: выключить")) { .cardExpiry($0) }
        case .dailyLog:
            guard let on = parseSwitch(value) else { return failure(String(localized: "Вечернее напоминание записать траты")) }
            return onOff(on, String(localized: "Вечернее напоминание «запишите траты»: включить"), String(localized: "Вечернее напоминание «запишите траты»: выключить")) { .dailyLog($0) }
        case .goalSaving:
            let option = GoalSavingReminder(rawValue: value?.trimmingCharacters(in: .whitespaces).lowercased() ?? "")
                ?? (parseSwitch(value) == false ? GoalSavingReminder.off : nil)
            guard let option else { return failure(String(localized: "Напоминание «отложить в копилки»")) }
            return result(.goalSaving(option), String(localized: "Напоминание «отложить в копилки»: \(option.title)"))
        case .reminderTime:
            guard let minutes = parseMinutes(value) else { return failure(String(localized: "Время напоминаний")) }
            return result(.time(minutes), String(localized: "Время напоминаний: \(clockText(minutes))"))
        case .dailyLogTime:
            guard let minutes = parseMinutes(value) else { return failure(String(localized: "Время вечернего напоминания")) }
            return result(.dailyLogTime(minutes), String(localized: "Время вечернего напоминания: \(clockText(minutes))"))
        }
    }

    // MARK: - Применение

    @discardableResult
    static func apply(_ plan: PlannedAction, service: FinanceService = .shared) -> AIApplyOutcome {
        guard plan.problem == nil, let operation = plan.operation else {
            return .failed(plan.problem ?? String(localized: "Нечего применять"))
        }

        switch operation {
        case .addDebt(let debt):
            service.addDebt(debt)
        case .updateDebt(let debt):
            service.updateDebt(debt)
        case .setDebtPaid(let id, let paid):
            service.setDebtPaid(id: id, isPaid: paid)
        case .payDebt(let id, let amount):
            guard service.debts.contains(where: { $0.id == id && !$0.isPaid }) else {
                return .failed(String(localized: "Долг уже погашен"))
            }
            service.payDebt(id: id, amount: amount)
        case .deleteDebt(let id):
            service.deleteDebt(id: id)

        case .addGoal(let goal):
            service.addGoal(goal)
        case .updateGoal(let goal):
            service.updateGoal(goal)
        case .moveGoal(let id, let amount):
            let outcome = amount > 0
                ? service.deposit(goalID: id, amount: amount)
                : service.withdraw(goalID: id, amount: -amount)
            if outcome == .rejected {
                return .failed(String(localized: "Копилка не приняла сумму"))
            }
        case .deleteGoal(let id):
            service.deleteGoal(id: id)

        case .addReminder(let reminder):
            service.addCustomReminder(reminder)
        case .updateReminder(let reminder):
            service.updateCustomReminder(reminder)
        case .deleteReminder(let id):
            service.deleteCustomReminder(id: id)

        case .setCardFrozen(let id, let frozen):
            guard let card = service.cards.first(where: { $0.id == id }) else {
                return .failed(String(localized: "Карта уже удалена"))
            }
            if card.isFrozen != frozen {
                service.toggleFreezeCard(id: id)
            }

        case .deleteTransaction(let id):
            guard let transaction = service.transactions.first(where: { $0.id == id }) else {
                return .failed(String(localized: "Операция уже удалена"))
            }
            service.deleteTransaction(transaction)
        case .setTransactionCategory(let id, let category):
            guard let transaction = service.transactions.first(where: { $0.id == id }) else {
                return .failed(String(localized: "Операция уже удалена"))
            }
            service.updateCategory(transactionID: id, category: category)
            // Выбор запоминается: следующая такая операция получит эту категорию сама
            AutomationService.shared.learnCategory(merchant: transaction.brandName ?? transaction.title, category: category)
        case .setPurchaseKind(let id, let kind):
            guard service.setPurchaseKind(kind, transactionID: id) else {
                return .failed(String(localized: "Операция уже удалена"))
            }

        case .addSubscription(let subscription):
            service.addSubscription(subscription)
        case .updateSubscription(let subscription):
            service.updateSubscription(subscription)
        case .setSubscriptionStatus(let id, let status):
            guard service.subscriptions.contains(where: { $0.id == id }) else {
                return .failed(String(localized: "Подписка уже удалена"))
            }
            service.setSubscriptionStatus(id: id, status: status)
        case .deleteSubscription(let id):
            service.deleteSubscription(id: id)

        case .adjustBalance(let account, let delta):
            let isDone: Bool
            switch account {
            case .cash: isDone = service.adjustCashBalance(by: delta)
            case .card(let id): isDone = service.adjustCardBalance(id: id, by: delta)
            }
            if !isDone {
                return .failed(String(localized: "Не удалось изменить баланс"))
            }
        case .setBalance(let account, let value):
            let isDone: Bool
            switch account {
            case .cash: isDone = service.setCashBalance(to: value)
            case .card(let id): isDone = service.setCardBalance(id: id, to: value)
            }
            if !isDone {
                return .failed(String(localized: "Не удалось изменить баланс"))
            }

        case .setCurrency(let currency):
            CurrencyManager.shared.currentCurrency = currency
        case .setReminderSetting(let change):
            let defaults = UserDefaults.standard
            switch change {
            case .debts(let on): defaults.set(on, forKey: ReminderKeys.debts)
            case .goalDeadlines(let on): defaults.set(on, forKey: ReminderKeys.goalDeadlines)
            case .goalSaving(let option): defaults.set(option.rawValue, forKey: ReminderKeys.goalSaving)
            case .cardExpiry(let on): defaults.set(on, forKey: ReminderKeys.cardExpiry)
            case .dailyLog(let on): defaults.set(on, forKey: ReminderKeys.dailyLog)
            case .time(let minutes): defaults.set(minutes, forKey: ReminderKeys.time)
            case .dailyLogTime(let minutes): defaults.set(minutes, forKey: ReminderKeys.dailyLogTime)
            }
            ReminderService.shared.update(from: service)
        }
        return .done
    }

    /// После этого изменения могут прийти уведомления: приложению нужно разрешение
    static func needsNotifications(_ plan: PlannedAction) -> Bool {
        switch plan.operation {
        case .addDebt(let debt)?: return debt.effectiveReminder != .off
        case .updateDebt(let debt)?: return debt.effectiveReminder != .off
        case .addGoal(let goal)?, .updateGoal(let goal)?: return goal.deadline != nil
        case .addReminder?, .updateReminder?: return true
        case .addSubscription(let subscription)?, .updateSubscription(let subscription)?: return subscription.effectiveReminder != .off
        case .setReminderSetting?: return true
        default: return false
        }
    }
}
