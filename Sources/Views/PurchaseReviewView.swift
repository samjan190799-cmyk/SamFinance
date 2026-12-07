import SwiftUI

/// «Разбор покупок»: колода неоценённых расходов по одному.
/// Карточка идёт за пальцем: вправо — продуманная, влево — импульсивная. То же делают кнопки под карточкой,
/// поэтому жест не единственный способ (VoiceOver, моторные трудности). С «Уменьшением движения» карточка
/// не наклоняется и не улетает, а меняется проявлением.
@MainActor
struct PurchaseReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let financeService: FinanceService

    @State private var deck: PurchaseDeck
    @State private var offset: CGSize = .zero
    /// Карточка улетает: новые жесты и нажатия не принимаются
    @State private var isFlying = false
    /// Какое решение засчитается, если отпустить палец сейчас: на нём щёлкает вибрация
    @State private var armed: PurchaseKind? = nil
    /// Палец на карточке. Сбрасывается и тогда, когда система отменяет жест без onEnded
    @GestureState private var isDragging = false

    init(financeService: FinanceService, period: TimePeriodFilter = .month) {
        self.financeService = financeService
        let pending = PurchaseDeck.pending(in: financeService.transactions, period: period)
        _deck = State(initialValue: PurchaseDeck(queue: pending.map(\.id)))
    }

    var body: some View {
        NavigationStack {
            Group {
                if let transaction = lookup(deck.current) {
                    review(transaction)
                } else {
                    summary
                }
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 16)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .monoScreen()
            .navigationTitle(String(localized: "Разбор покупок"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") {
                        dismiss()
                    }
                }
            }
        }
    }

    private func lookup(_ id: UUID?) -> Transaction? {
        guard let id else { return nil }
        return financeService.transactions.first { $0.id == id }
    }

    // MARK: - Колода

    private func review(_ transaction: Transaction) -> some View {
        VStack(spacing: 16) {
            Text(String(localized: "Осталось \(deck.remaining)"))
                .font(Theme.number(15))
                .foregroundColor(Theme.textSecondary)
                .contentTransition(.numericText())
                .animation(Motion.digits, value: deck.remaining)
                .padding(.top, 8)

            GeometryReader { proxy in
                cardStack(transaction, width: proxy.size.width)
                    .frame(width: proxy.size.width, height: proxy.size.height)
            }

            Text(String(localized: "Вправо — продуманная, влево — импульсивная"))
                .font(.system(size: 13))
                .foregroundColor(Theme.textTertiary)
                .multilineTextAlignment(.center)

            decisionButtons(transaction)
            secondaryButtons
        }
    }

    private func cardStack(_ transaction: Transaction, width: CGFloat) -> some View {
        let limit = PurchaseSwipe.threshold(cardWidth: width)
        let progress = min(abs(offset.width) / limit, 1)
        return ZStack {
            // Следующая карточка выглядывает из-под верхней и подрастает по мере её увода
            if !reduceMotion, let next = lookup(deck.next) {
                card(next)
                    .scaleEffect(0.94 + 0.06 * progress)
                    .offset(y: 14 * (1 - progress))
                    .opacity(0.45 + 0.55 * Double(progress))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                    .id(next.id)
            }

            card(transaction)
                .overlay { decisionOverlay(progress: Double(progress)) }
                .rotationEffect(.degrees(reduceMotion ? 0 : Double(offset.width / 22)), anchor: .bottom)
                .offset(x: offset.width, y: reduceMotion ? 0 : offset.height * 0.25)
                .gesture(drag(transaction, width: width))
                .accessibilityElement(children: .combine)
                .accessibilityAction(named: Text(PurchaseKind.planned.title)) {
                    commit(.planned, transaction, width: width)
                }
                .accessibilityAction(named: Text(PurchaseKind.impulsive.title)) {
                    commit(.impulsive, transaction, width: width)
                }
                .accessibilityAction(named: Text(String(localized: "Пропустить"))) {
                    skip()
                }
                .id(transaction.id)
                .transition(.opacity)
        }
        .onChange(of: isDragging) { _, dragging in
            // Жест отменён системой (например, лист потянули вниз): карточка возвращается на место
            if !dragging && !isFlying && offset != .zero {
                armed = nil
                withAnimation(Motion.spring) {
                    offset = .zero
                }
            }
        }
    }

    private func card(_ transaction: Transaction) -> some View {
        VStack(spacing: 14) {
            CategoryBadge(category: transaction.category, size: 72)

            Text(CurrencyManager.shared.format(transaction.amount))
                .font(Theme.number(40, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.5)

            Text(transaction.title)
                .font(.system(size: 20, weight: .semibold))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)
                .lineLimit(2)

            VStack(spacing: 4) {
                Text(verbatim: transaction.category.displayName)
                Text(transaction.date.formatted(.dateTime.day().month(.wide).hour().minute()))
                if let source = source(of: transaction) {
                    Text(verbatim: source)
                }
            }
            .font(.system(size: 14))
            .foregroundColor(Theme.textSecondary)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: 420)
        .background(Theme.surface)
        .clipShape(RoundedRectangle(cornerRadius: 32))
        .overlay(RoundedRectangle(cornerRadius: 32).stroke(Theme.line, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 32))
    }

    /// Откуда списано: карта или наличные; у операций без счёта строки нет
    private func source(of transaction: Transaction) -> String? {
        if transaction.isCash == true {
            return String(localized: "Наличные")
        }
        guard let cardID = transaction.cardId, let card = financeService.cards.first(where: { $0.id == cardID }) else { return nil }
        return card.pickerTitle
    }

    /// Оттенок и подпись решения проступают по мере увода карточки
    @ViewBuilder
    private func decisionOverlay(progress: Double) -> some View {
        if offset.width != 0 {
            let kind: PurchaseKind = offset.width > 0 ? .planned : .impulsive
            ZStack(alignment: .top) {
                RoundedRectangle(cornerRadius: 32)
                    .fill(kind.color.opacity(0.2 * progress))
                RoundedRectangle(cornerRadius: 32)
                    .stroke(kind.color.opacity(progress), lineWidth: 3)
                Label(kind.title, systemImage: kind.icon)
                    .font(.system(size: 18, weight: .bold, design: .rounded))
                    .foregroundColor(Theme.onAccent)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 10)
                    .background(kind.color)
                    .clipShape(Capsule())
                    .padding(.top, 20)
                    .opacity(progress)
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }
    }

    private func drag(_ transaction: Transaction, width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 10)
            .updating($isDragging) { _, state, _ in
                state = true
            }
            .onChanged { value in
                guard !isFlying else { return }
                offset = value.translation
                let passed = abs(value.translation.width) >= PurchaseSwipe.threshold(cardWidth: width)
                let side: PurchaseKind? = passed ? (value.translation.width > 0 ? .planned : .impulsive) : nil
                if side != armed {
                    armed = side
                    if side != nil {
                        HapticManager.shared.selection()
                    }
                }
            }
            .onEnded { value in
                guard !isFlying else { return }
                armed = nil
                let decision = PurchaseSwipe.decision(
                    translation: value.translation,
                    predictedEnd: value.predictedEndTranslation,
                    cardWidth: width
                )
                if let decision {
                    commit(decision, transaction, width: width)
                } else {
                    withAnimation(Motion.spring) {
                        offset = .zero
                    }
                }
            }
    }

    // MARK: - Кнопки

    /// Стороны кнопок совпадают со сторонами жеста: слева импульсивная, справа продуманная
    private func decisionButtons(_ transaction: Transaction) -> some View {
        HStack(spacing: 12) {
            decisionButton(.impulsive, transaction)
            decisionButton(.planned, transaction)
        }
    }

    private func decisionButton(_ kind: PurchaseKind, _ transaction: Transaction) -> some View {
        Button {
            // Ширина карточки нужна только чтобы увести её за край экрана
            commit(kind, transaction, width: 400)
        } label: {
            Label(kind.title, systemImage: kind.icon)
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(Theme.onAccent)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(kind.color)
                .clipShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle(scale: 0.96))
    }

    private var secondaryButtons: some View {
        HStack {
            undoButton
            Spacer()
            Button {
                skip()
            } label: {
                Label(String(localized: "Пропустить"), systemImage: "arrow.right.to.line")
                    .font(.system(size: 15, weight: .medium))
                    .foregroundColor(Theme.textSecondary)
                    .frame(minHeight: 44)
            }
        }
    }

    private var undoButton: some View {
        Button {
            undo()
        } label: {
            Label(String(localized: "Вернуть"), systemImage: "arrow.uturn.backward")
                .font(.system(size: 15, weight: .medium))
                .foregroundColor(Theme.textSecondary)
                .frame(minHeight: 44)
        }
        .disabled(!deck.canUndo)
        .opacity(deck.canUndo ? 1 : 0.4)
    }

    // MARK: - Действия

    private func commit(_ kind: PurchaseKind, _ transaction: Transaction, width: CGFloat) {
        guard !isFlying, deck.current == transaction.id else { return }
        guard financeService.setPurchaseKind(kind, transactionID: transaction.id) else {
            HapticManager.shared.trigger(.error)
            withAnimation(Motion.spring) {
                offset = .zero
            }
            return
        }
        HapticManager.shared.impact(.medium)

        if reduceMotion {
            withAnimation(.easeInOut(duration: 0.2)) {
                offset = .zero
                deck.decide(kind, amount: transaction.amount)
            }
            return
        }

        isFlying = true
        withAnimation(.easeIn(duration: 0.22)) {
            offset = CGSize(width: kind == .planned ? width * 1.7 : -width * 1.7, height: offset.height)
        } completion: {
            offset = .zero
            deck.decide(kind, amount: transaction.amount)
            isFlying = false
        }
    }

    private func skip() {
        guard !isFlying else { return }
        HapticManager.shared.selection()
        withAnimation(.easeInOut(duration: 0.2)) {
            offset = .zero
            deck.skip()
        }
    }

    private func undo() {
        guard !isFlying else { return }
        var restored = deck
        guard let step = restored.undo() else { return }
        // У пропущенной карточки отметки не было, снимать нечего
        if step.kind != nil && !financeService.setPurchaseKind(nil, transactionID: step.id) {
            HapticManager.shared.trigger(.error)
            return
        }
        HapticManager.shared.impact(.light)
        withAnimation(.easeInOut(duration: 0.2)) {
            offset = .zero
            deck = restored
        }
    }

    // MARK: - Итог

    private var summary: some View {
        VStack(spacing: 16) {
            Spacer()

            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 56))
                .foregroundColor(Theme.accent)
                .accessibilityHidden(true)

            Text(deck.history.isEmpty ? String(localized: "Здесь пока нечего оценивать") : String(localized: "Всё разобрано"))
                .font(.system(size: 22, weight: .bold, design: .rounded))
                .foregroundColor(.white)
                .multilineTextAlignment(.center)

            if !deck.history.isEmpty {
                summaryRow(.impulsive)
                summaryRow(.planned)
                if deck.skippedCount > 0 {
                    Text(String(localized: "Пропущено: \(deck.skippedCount)"))
                        .font(.system(size: 14))
                        .foregroundColor(Theme.textSecondary)
                }
            }

            Spacer()

            PrimaryButton(title: String(localized: "Готово")) {
                dismiss()
            }
            if deck.canUndo {
                undoButton
            }
        }
    }

    private func summaryRow(_ kind: PurchaseKind) -> some View {
        HStack(spacing: 12) {
            TintedIconBadge(systemName: kind.icon, tint: kind.color)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundColor(.white)
                Text(String(localized: "Покупок: \(deck.count(of: kind))"))
                    .font(.system(size: 13))
                    .foregroundColor(Theme.textSecondary)
            }
            Spacer(minLength: 8)
            Text(CurrencyManager.shared.format(deck.total(of: kind)))
                .font(Theme.number(18, weight: .bold))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .padding(14)
        .monoSurface(cornerRadius: 22)
        .accessibilityElement(children: .combine)
    }
}
