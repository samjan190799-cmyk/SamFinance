import Foundation

/// Что ИИ-помощник предлагает изменить в приложении: «добавь долг Арам 20 000 до 5 ноября», «поставь напоминание на пятницу».
/// Это только предложение. Изменения вносятся после того, как пользователь подтвердит их карточкой в чате.
struct AIAction: Sendable, Equatable {
    enum Kind: String, CaseIterable, Sendable {
        case addDebt = "add_debt"
        case changeDebt = "change_debt"
        case markDebtPaid = "mark_debt_paid"
        case markDebtUnpaid = "mark_debt_unpaid"
        case deleteDebt = "delete_debt"
        case addGoal = "add_goal"
        case changeGoal = "change_goal"
        case depositGoal = "deposit_goal"
        case withdrawGoal = "withdraw_goal"
        case deleteGoal = "delete_goal"
        case addReminder = "add_reminder"
        case changeReminder = "change_reminder"
        case deleteReminder = "delete_reminder"
        case freezeCard = "freeze_card"
        case unfreezeCard = "unfreeze_card"
        case deleteTransaction = "delete_transaction"
        case setTransactionCategory = "set_transaction_category"
        case setPurchaseKind = "set_purchase_kind"
        case setCurrency = "set_currency"
        case setReminderSetting = "set_reminder_setting"
        case addSubscription = "add_subscription"
        case changeSubscription = "change_subscription"
        case pauseSubscription = "pause_subscription"
        case resumeSubscription = "resume_subscription"
        case archiveSubscription = "archive_subscription"
        case deleteSubscription = "delete_subscription"
        case topUpBalance = "top_up_balance"
        case reduceBalance = "reduce_balance"
        case setBalance = "set_balance"

        /// Удаление нельзя отменить, поэтому такие предложения подсвечиваются красным
        var isDestructive: Bool {
            switch self {
            case .deleteDebt, .deleteGoal, .deleteReminder, .deleteTransaction, .deleteSubscription: return true
            default: return false
            }
        }
    }

    /// Настройки напоминаний, которые ИИ может переключить
    enum ReminderSetting: String, CaseIterable, Sendable {
        case debts
        case goalDeadlines = "goal_deadlines"
        case goalSaving = "goal_saving"
        case cardExpiry = "card_expiry"
        case dailyLog = "daily_log"
        case reminderTime = "reminder_time"
        case dailyLogTime = "daily_log_time"
    }

    var kind: Kind
    /// Что менять: короткий номер из списка в подсказке, последние 4 цифры карты или название
    var target: String?
    /// Название нового или переименованного: имя человека или банка, название копилки, текст напоминания
    var name: String?
    var amount: Double?
    var currency: AppCurrency?
    /// Срок долга, срок копилки или момент напоминания
    var date: Date?
    var direction: DebtSide?
    var debtType: DebtType?
    /// Вид платежа: коммуналка, интернет, подписка…; только для debtType == .bill
    var billKind: BillKind?
    var reminder: DebtReminder?
    var repeatRule: ReminderRepeat?
    var note: String?
    /// Название категории для операции
    var category: String?
    var setting: ReminderSetting?
    /// Значение настройки, валюта или отметка покупки: «on», «off», «weekly», «10:00», «USD», «impulsive»
    var value: String?
    /// «Каждые N периодов» у платежа: 3 при repeatRule == .monthly — раз в квартал
    var interval: Int?
    /// Сумма платежа каждый раз другая (коммуналка)
    var variableAmount: Bool?
    /// Ежемесячный платёж по кредиту; в валюте `currency`, как и `amount`
    var monthlyPayment: Double?
    /// Годовая ставка кредита в процентах
    var interestRate: Double?
    /// Сколько платежей по кредиту осталось
    var paymentsLeft: Int?

    init(
        kind: Kind,
        target: String? = nil,
        name: String? = nil,
        amount: Double? = nil,
        currency: AppCurrency? = nil,
        date: Date? = nil,
        direction: DebtSide? = nil,
        debtType: DebtType? = nil,
        billKind: BillKind? = nil,
        reminder: DebtReminder? = nil,
        repeatRule: ReminderRepeat? = nil,
        note: String? = nil,
        category: String? = nil,
        setting: ReminderSetting? = nil,
        value: String? = nil,
        interval: Int? = nil,
        variableAmount: Bool? = nil,
        monthlyPayment: Double? = nil,
        interestRate: Double? = nil,
        paymentsLeft: Int? = nil
    ) {
        self.interval = interval
        self.variableAmount = variableAmount
        self.monthlyPayment = monthlyPayment
        self.interestRate = interestRate
        self.paymentsLeft = paymentsLeft
        self.kind = kind
        self.target = target
        self.name = name
        self.amount = amount
        self.currency = currency
        self.date = date
        self.direction = direction
        self.debtType = debtType
        self.billKind = billKind
        self.reminder = reminder
        self.repeatRule = repeatRule
        self.note = note
        self.category = category
        self.setting = setting
        self.value = value
    }
}

/// Проверенное изменение: все названия найдены, суммы и даты в порядке, остаётся только применить
enum AIOperation: Equatable, Sendable {
    case addDebt(Debt)
    case updateDebt(Debt)
    case setDebtPaid(UUID, Bool)
    /// Оплата с суммой: сколько вышло по платежу, платёж по кредиту или часть долга
    case payDebt(UUID, Double?)
    case deleteDebt(UUID)
    case addGoal(Goal)
    case updateGoal(Goal)
    /// Больше нуля — пополнение, меньше нуля — снятие
    case moveGoal(UUID, Double)
    case deleteGoal(UUID)
    case addReminder(CustomReminder)
    case updateReminder(CustomReminder)
    case deleteReminder(UUID)
    case setCardFrozen(UUID, Bool)
    case deleteTransaction(UUID)
    case setTransactionCategory(UUID, Category)
    /// Отметка расхода; nil — снять
    case setPurchaseKind(UUID, PurchaseKind?)
    case setCurrency(AppCurrency)
    case setReminderSetting(ReminderSettingChange)
    case addSubscription(AppSubscription)
    case updateSubscription(AppSubscription)
    case setSubscriptionStatus(UUID, SubscriptionStatus)
    case deleteSubscription(UUID)
    /// Больше нуля — пополнить наличные или карту, меньше нуля — убавить; в базовой валюте
    case adjustBalance(BalanceAccount, Double)
    /// Новый баланс наличных или карты, в базовой валюте
    case setBalance(BalanceAccount, Double)
}

enum ReminderSettingChange: Equatable, Sendable {
    case debts(Bool)
    case goalDeadlines(Bool)
    case goalSaving(GoalSavingReminder)
    case cardExpiry(Bool)
    case dailyLog(Bool)
    /// Минуты от полуночи
    case time(Int)
    case dailyLogTime(Int)
}

/// Предложение ИИ после проверки: что получится, можно ли это применить и если нельзя, то почему
struct PlannedAction: Identifiable, Equatable, Sendable {
    let id = UUID()
    let action: AIAction
    let operation: AIOperation?
    /// Что произойдёт, одной строкой для карточки в чате
    let summary: String
    let icon: String
    let isDestructive: Bool
    let problem: String?

    var canApply: Bool {
        operation != nil && problem == nil
    }
}

enum AIApplyOutcome: Equatable, Sendable {
    case done
    case failed(String)
}
