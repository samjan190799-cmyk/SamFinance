import SwiftUI

/// Перечисление временных интервалов для точного фильтра дат и трат
public enum TimePeriodFilter: String, CaseIterable, Identifiable {
    case today = "Сегодня"
    case week = "Неделя"
    case month = "Месяц"
    case allTime = "Всё время"

    public var id: String { rawValue }

    /// Название периода на языке приложения
    var title: String {
        switch self {
        case .today: return String(localized: "Сегодня")
        case .week: return String(localized: "Неделя")
        case .month: return String(localized: "Месяц")
        case .allTime: return String(localized: "Всё время")
        }
    }

    /// Входит ли дата в период: сегодня, последние 7 или 30 дней, всё время
    func contains(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> Bool {
        switch self {
        case .today:
            return calendar.isDateInToday(date)
        case .week:
            let start = calendar.date(byAdding: .day, value: -7, to: now) ?? now
            return date >= start
        case .month:
            let start = calendar.date(byAdding: .day, value: -30, to: now) ?? now
            return date >= start
        case .allTime:
            return true
        }
    }
}

/// Тип операции нужен как идентификатор для показа листа «Новая операция»
extension TransactionType: Identifiable {
    public var id: String { rawValue }
}

/// Раздел «Обзор»: лаймовая карточка баланса, быстрые действия, траты за неделю, главные категории и последние операции.
@MainActor
struct DashboardView: View {
    let financeService: FinanceService
    /// Переход в раздел «Отчёт» по нажатию на графики
    var onOpenReport: () -> Void = {}

    @State private var addSheetType: TransactionType? = nil
    @State private var isShowingSettingsSheet = false
    @State private var isShowingAllTransactions = false
    @State private var isShowingSavings = false
    @State private var isShowingPurchaseReview = false
    /// Подтверждение обнуления общего баланса
    @State private var isConfirmingZeroBalance = false

    // Распознавание СМС из буфера обмена: только по кнопке «Из СМС», иначе iOS каждый раз спрашивала бы разрешение на вставку
    @State private var detectedBatchTransactions: [ParsedSMSTransaction] = []
    @State private var clipboardMessage: String? = nil

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                headerView
                    .appearAnimation(order: 0)
                balanceCard
                    .appearAnimation(order: 1)
                // Реклама Яндекса: на всю ширину экрана, поэтому отрицательное поле вместо полей контента
                AdBannerSection(placement: .dashboard)
                    .padding(.horizontal, -20)
                quickActions
                    .appearAnimation(order: 1)
                smsSection
                WeekSpendingCard(financeService: financeService, onTap: onOpenReport)
                    .padding(.top, 16)
                    .appearAnimation(order: 2)
                TopCategoriesRow(financeService: financeService, onTap: onOpenReport)
                    .padding(.top, 16)
                    .appearAnimation(order: 3)
                // Колода «Разбор покупок». Стоит ниже графиков: кнопкам нельзя быть вплотную к рекламному баннеру
                purchaseReviewSection
                SavingsPreviewCard(financeService: financeService) {
                    isShowingSavings = true
                }
                .padding(.top, 28)
                .appearAnimation(order: 4)
                recentTransactionsSection
                    .appearAnimation(order: 5)
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 24)
        }
        .scrollIndicators(.hidden)
        .monoScreen()
        .sheet(item: $addSheetType) { type in
            AddTransactionView(financeService: financeService, initialType: type)
        }
        .sheet(isPresented: $isShowingSettingsSheet) {
            SettingsView(financeService: financeService)
        }
        .sheet(isPresented: $isShowingAllTransactions) {
            TransactionsView(financeService: financeService)
        }
        .sheet(isPresented: $isShowingSavings) {
            SavingsView(financeService: financeService)
        }
        .sheet(isPresented: $isShowingPurchaseReview) {
            PurchaseReviewView(financeService: financeService, period: .month)
        }
    }

    // MARK: - Разбор покупок
    /// Покупки за 30 дней без отметки; когда оценивать нечего, блока нет
    @ViewBuilder
    private var purchaseReviewSection: some View {
        let count = PurchaseDeck.pending(in: financeService.transactions, period: .month).count
        if count > 0 {
            PurchaseReviewEntryCard(count: count) {
                isShowingPurchaseReview = true
            }
            .padding(.top, 16)
            .appearAnimation(order: 4)
        }
    }

    // MARK: - Шапка
    private var headerView: some View {
        HStack(spacing: 8) {
            Text("Обзор")
                .font(.system(size: 28, weight: .bold, design: .rounded))
                .foregroundColor(.white)
            Spacer()
            MonoCircleButton(systemName: "plus", label: String(localized: "Новая операция"), filled: true) {
                HapticManager.shared.impact(.light)
                addSheetType = .expense
            }
            MonoCircleButton(systemName: "gearshape", label: String(localized: "Настройки")) {
                HapticManager.shared.impact(.light)
                isShowingSettingsSheet = true
            }
        }
        .padding(.top, 8)
    }

    // MARK: - Карточка баланса
    private var monthIncome: Double {
        financeService.transactions
            .filter { $0.type == .income && TimePeriodFilter.month.contains($0.date) }
            .reduce(0.0) { $0 + $1.amount }
    }

    private var monthExpense: Double {
        financeService.transactions
            .filter { $0.type == .expense && TimePeriodFilter.month.contains($0.date) }
            .reduce(0.0) { $0 + $1.amount }
    }

    private var balanceCard: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Баланс")
                Spacer()
                Text(Date.now, format: .dateTime.month(.wide))
                if !financeService.cards.isEmpty || abs(financeService.cashBalance) > 0.005 {
                    balanceMenu
                }
            }
            .font(.system(size: 14, weight: .medium))

            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(CurrencyManager.shared.formatNumber(financeService.totalBalance))
                    .font(Theme.number(48, weight: .bold))
                    .tracking(-1.5)
                    .lineLimit(1)
                    .minimumScaleFactor(0.5)
                    // Цифры баланса перетекают при каждой новой операции
                    .contentTransition(.numericText(value: financeService.totalBalance))
                    .animation(Motion.digits, value: financeService.totalBalance)
                Text(CurrencyManager.shared.currentCurrency.symbol)
                    .font(Theme.number(24, weight: .bold))
            }
            .padding(.top, 6)

            accountSplit
                .padding(.top, 10)

            BalanceSparkline(financeService: financeService)
                .frame(height: 40)
                .padding(.top, 12)

            HStack(spacing: 8) {
                balancePill("+\(CurrencyManager.shared.format(monthIncome))")
                balancePill("−\(CurrencyManager.shared.format(monthExpense))")
                Spacer(minLength: 0)
                Text("за 30 дней")
                    .font(.system(size: 12))
                    .opacity(0.7)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .padding(.top, 12)
        }
        .foregroundColor(Theme.onAccent)
        .padding(22)
        .background(Theme.accent)
        .clipShape(RoundedRectangle(cornerRadius: 32))
        .padding(.top, 20)
        .confirmationDialog(
            String(localized: "Обнулить баланс?"),
            isPresented: $isConfirmingZeroBalance,
            titleVisibility: .visible
        ) {
            Button(String(localized: "Обнулить"), role: .destructive) {
                HapticManager.shared.trigger(.success)
                withAnimation(Motion.spring) {
                    _ = financeService.zeroTotalBalance()
                }
            }
        } message: {
            Text(String(localized: "Баланс всех незамороженных карт и наличных станет 0. Доходы, расходы и копилки не изменятся."))
        }
    }

    /// Меню в углу карты баланса: обнулить общий баланс (с подтверждением)
    private var balanceMenu: some View {
        Menu {
            Button(role: .destructive) {
                isConfirmingZeroBalance = true
            } label: {
                Label(String(localized: "Обнулить баланс"), systemImage: "arrow.counterclockwise")
            }
            .disabled(abs(financeService.totalBalance) < 0.005)
        } label: {
            Image(systemName: "ellipsis")
                .font(.system(size: 15, weight: .bold))
                .frame(width: 32, height: 24)
                .contentShape(Rectangle())
        }
        .accessibilityLabel(String(localized: "Действия с балансом"))
    }

    /// Из чего сложен баланс: карты и наличные
    private var accountSplit: some View {
        HStack(spacing: 8) {
            accountPill(systemName: "creditcard.fill", title: String(localized: "Карты"), value: financeService.cardsBalance)
            accountPill(systemName: "banknote.fill", title: String(localized: "Наличные"), value: financeService.cashBalance)
            Spacer(minLength: 0)
        }
    }

    private func accountPill(systemName: String, title: String, value: Double) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemName)
                .font(.system(size: 11, weight: .bold))
            Text(title)
                .font(.system(size: 12))
                .opacity(0.75)
            Text(CurrencyManager.shared.format(value))
                .font(.system(size: 13, weight: .semibold))
                .monospacedDigit()
                .contentTransition(.numericText(value: value))
                .animation(Motion.digits, value: value)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .layoutPriority(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(Theme.onAccent.opacity(0.12))
        .clipShape(Capsule())
    }

    private func balancePill(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 13, weight: .semibold))
            .monospacedDigit()
            .contentTransition(.numericText())
            .animation(Motion.digits, value: text)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .layoutPriority(1)
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.onAccent.opacity(0.12))
            .clipShape(Capsule())
    }

    // MARK: - Быстрые действия
    /// Четыре главных действия с подписями под карточкой баланса: что можно сделать, видно без поиска по значкам
    private var quickActions: some View {
        HStack(spacing: 8) {
            quickAction(String(localized: "Расход"), systemName: "minus", tint: .coral) {
                addSheetType = .expense
            }
            quickAction(String(localized: "Доход"), systemName: "plus", tint: .mint) {
                addSheetType = .income
            }
            quickAction(String(localized: "Из СМС"), systemName: "doc.on.clipboard", tint: .sky) {
                scanClipboard()
            }
            quickAction(String(localized: "Отчёт"), systemName: "chart.bar.fill", tint: .sun) {
                onOpenReport()
            }
        }
        .padding(.top, 16)
    }

    private func quickAction(_ title: String, systemName: String, tint: PaletteColor, action: @escaping () -> Void) -> some View {
        Button {
            HapticManager.shared.impact(.light)
            action()
        } label: {
            VStack(spacing: 8) {
                Image(systemName: systemName)
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(Theme.onAccent)
                    .frame(width: 52, height: 52)
                    .background(tint.color)
                    .clipShape(Circle())
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .foregroundColor(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressableButtonStyle(scale: 0.92))
        .accessibilityLabel(title)
    }

    // MARK: - Распознанные СМС
    @ViewBuilder
    private var smsSection: some View {
        if !detectedBatchTransactions.isEmpty {
            smsBanner
                .padding(.top, 16)
                .transition(.move(edge: .top).combined(with: .opacity).combined(with: .scale(scale: 0.96, anchor: .top)))
        } else if let clipboardMessage {
            Text(clipboardMessage)
                .font(.system(size: 13))
                .foregroundColor(Theme.textSecondary)
                .padding(.top, 14)
                .transition(.opacity.combined(with: .offset(y: -6)))
        }
    }

    private var smsBanner: some View {
        let count = detectedBatchTransactions.count
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(count > 1 ? String(localized: "Найдено СМС в буфере: \(count)") : String(localized: "Найдена СМС в буфере"))
                    .font(.system(size: 12))
                    .foregroundColor(Theme.textSecondary)
                Text(smsSummary)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundColor(.white)
                    .lineLimit(1)
            }

            Spacer(minLength: 8)

            Button {
                HapticManager.shared.impact(.light)
                withAnimation {
                    detectedBatchTransactions = []
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(Theme.textSecondary)
                    .frame(width: 44, height: 44)
            }
            .accessibilityLabel("Скрыть")

            Button {
                addDetectedTransaction()
            } label: {
                Text(count > 1 ? String(localized: "Записать все") : String(localized: "Записать"))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundColor(Theme.onAccent)
                    .padding(.horizontal, 18)
                    .frame(height: 44)
                    .background(Theme.accent)
                    .clipShape(Capsule())
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .monoSurface(cornerRadius: 22)
    }

    private var smsSummary: String {
        if detectedBatchTransactions.count > 1 {
            let total = detectedBatchTransactions.reduce(0.0) { $0 + $1.amount }
            return String(localized: "Всего на сумму: \(CurrencyManager.shared.format(total))")
        }
        guard let parsed = detectedBatchTransactions.first else { return "" }
        let sign = parsed.type == .income ? "+" : "−"
        return "\(parsed.title) · \(sign)\(CurrencyManager.shared.format(parsed.amount))"
    }

    // MARK: - Последние операции
    private var recentTransactionsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            MonoSectionHeader(
                title: String(localized: "Последние операции"),
                trailing: String(localized: "Все"),
                onTrailingTap: { isShowingAllTransactions = true }
            )

            if financeService.reviewCount > 0 {
                Button {
                    HapticManager.shared.impact(.light)
                    isShowingAllTransactions = true
                } label: {
                    Text("Проверить категории: \(financeService.reviewCount)")
                        .font(.system(size: 14, weight: .medium))
                        .foregroundColor(Theme.accent)
                        .frame(minHeight: 44, alignment: .leading)
                }
            }

            if financeService.transactions.isEmpty {
                Text("Операций пока нет. Добавьте первую кнопкой «+», из СМС или через ИИ.")
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textSecondary)
                    .padding(.vertical, 12)
            } else {
                ForEach(Array(financeService.transactions.prefix(5).enumerated()), id: \.element.id) { index, transaction in
                    transactionRow(transaction)
                        .appearAnimation(delay: 0.25 + Double(index) * Motion.stagger)
                        .transition(.opacity.combined(with: .move(edge: .top)))
                }
            }
        }
        .padding(.top, 28)
    }

    private func transactionRow(_ transaction: Transaction) -> some View {
        let isIncome = transaction.type == .income
        let sign = isIncome ? "+" : "−"
        let time = transaction.date.formatted(.dateTime.day().month(.abbreviated))
        return VStack(spacing: 0) {
            HStack(spacing: 12) {
                CategoryBadge(category: transaction.category)

                VStack(alignment: .leading, spacing: 2) {
                    Text(transaction.title)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(verbatim: "\(transaction.category.displayName) · \(time)")
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textSecondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text("\(sign)\(CurrencyManager.shared.format(transaction.amount))")
                    .font(Theme.number(16))
                    .foregroundColor(isIncome ? Theme.accent : .white)
            }
            .frame(minHeight: 64)
            MonoDivider()
        }
    }

    // MARK: - Буфер обмена

    /// Проверка буфера по нажатию кнопки «Из СМС»: к буферу приложение обращается только здесь
    private func scanClipboard() {
        let text = UIPasteboard.general.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let batch = text.isEmpty ? [] : SMSParser.parseBatch(text: text)
        guard !batch.isEmpty else {
            showClipboardMessage(String(localized: "В буфере нет банковских СМС"))
            return
        }
        withAnimation(Motion.spring) {
            detectedBatchTransactions = batch
        }
    }

    private func showClipboardMessage(_ message: String) {
        withAnimation(Motion.spring) {
            clipboardMessage = message
        }
        Task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation(Motion.spring) {
                clipboardMessage = nil
            }
        }
    }

    private func addDetectedTransaction() {
        // Карта, баланс, дубли и категория обрабатываются автоматически
        let summary = AutomationService.shared.ingestAll(detectedBatchTransactions)

        HapticManager.shared.trigger(.success)
        UIPasteboard.general.string = ""

        withAnimation {
            detectedBatchTransactions = []
        }
        showClipboardMessage(String(summary.text.prefix(1)).uppercased() + String(summary.text.dropFirst()))
    }
}
