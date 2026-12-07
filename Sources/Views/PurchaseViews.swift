import SwiftUI

extension PurchaseKind {
    /// Цвет отметки на графитовом фоне: зелёный и оранжевый из палитры
    var color: Color {
        switch self {
        case .planned: return PaletteColor.mint.color
        case .impulsive: return PaletteColor.peach.color
        }
    }

    /// Фон кнопки смахивания в списке: подпись там белая, поэтому тон темнее
    var swipeTint: Color {
        switch self {
        case .planned: return Color(hex: "#1F7A55")
        case .impulsive: return Color(hex: "#A65A12")
        }
    }
}

/// Выбор отметки покупки капсулами: «Не оценена», «Продуманная», «Импульсивная»
@MainActor
struct PurchaseKindPicker: View {
    let selected: PurchaseKind?
    let onSelect: (PurchaseKind?) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip(nil, title: String(localized: "Не оценена"), systemName: nil)
                ForEach(PurchaseKind.allCases, id: \.self) { kind in
                    chip(kind, title: kind.title, systemName: kind.icon)
                }
            }
        }
    }

    private func chip(_ kind: PurchaseKind?, title: String, systemName: String?) -> some View {
        let isSelected = selected == kind
        let fill = kind?.color ?? Theme.accent
        return Button {
            HapticManager.shared.selection()
            withAnimation(Motion.spring) {
                onSelect(kind)
            }
        } label: {
            HStack(spacing: 6) {
                if let systemName {
                    Image(systemName: systemName)
                        .font(.system(size: 13))
                }
                Text(title)
                    .font(.system(size: 14, weight: isSelected ? .semibold : .regular))
            }
            .foregroundColor(isSelected ? Theme.onAccent : .white)
            .padding(.horizontal, 14)
            .frame(height: 40)
            .background {
                if isSelected {
                    Capsule().fill(fill)
                }
            }
            .overlay(Capsule().stroke(Theme.line, lineWidth: isSelected ? 0 : 1))
            .contentShape(Capsule())
        }
        .buttonStyle(PressableButtonStyle(scale: 0.94))
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Приглашение в колоду на «Обзоре»: показывается, только когда есть что оценить
@MainActor
struct PurchaseReviewEntryCard: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        Button {
            HapticManager.shared.impact(.light)
            action()
        } label: {
            HStack(spacing: 12) {
                TintedIconBadge(systemName: "hand.draw.fill", tint: PaletteColor.peach.color)
                VStack(alignment: .leading, spacing: 2) {
                    Text(String(localized: "Разобрать покупки"))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundColor(.white)
                    Text(String(localized: "Ждут оценки: \(count)"))
                        .font(.system(size: 13))
                        .foregroundColor(Theme.textSecondary)
                        .contentTransition(.numericText())
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(Theme.textTertiary)
                    .accessibilityHidden(true)
            }
            .padding(16)
            .monoSurface(cornerRadius: 24)
            .contentShape(RoundedRectangle(cornerRadius: 24))
        }
        .buttonStyle(PressableButtonStyle(scale: 0.97))
    }
}

/// Карточка «Отчёта»: сколько денег ушло на импульсивные, продуманные и неоценённые покупки за период
@MainActor
struct PurchaseStatsCard: View {
    let stats: PurchaseStats
    /// Сколько покупок этого периода ещё можно разобрать в колоде
    let pendingCount: Int
    let onReview: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(String(localized: "Обдуманность покупок"))
                .font(.system(size: 15, weight: .semibold))
                .foregroundColor(.white)

            if stats.ratedCount == 0 {
                Text(String(localized: "Отметьте покупки, и здесь появится, сколько денег уходит на импульсивные."))
                    .font(.system(size: 14))
                    .foregroundColor(Theme.textSecondary)
            } else {
                shareBar
                VStack(spacing: 8) {
                    legendRow(String(localized: "Импульсивные"), amount: stats.impulsiveTotal, color: PurchaseKind.impulsive.color)
                    legendRow(String(localized: "Продуманные"), amount: stats.plannedTotal, color: PurchaseKind.planned.color)
                    legendRow(String(localized: "Без отметки"), amount: stats.unratedTotal, color: Theme.line)
                }
                if !stats.impulsiveCategories.isEmpty {
                    topCategories
                }
            }

            if pendingCount > 0 {
                Button {
                    HapticManager.shared.impact(.light)
                    onReview()
                } label: {
                    Text(String(localized: "Разобрать покупки: \(pendingCount)"))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundColor(Theme.onAccent)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(Theme.accent)
                        .clipShape(Capsule())
                }
                .buttonStyle(.pressable)
            }

            Text(String(localized: "Переводы и долги здесь не считаются."))
                .font(.system(size: 12))
                .foregroundColor(Theme.textTertiary)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .monoSurface(cornerRadius: 28)
    }

    /// Одна полоса на три доли; цифры под ней называют каждую, поэтому саму полосу VoiceOver пропускает
    private var shareBar: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                PurchaseKind.impulsive.color
                    .frame(width: proxy.size.width * stats.share(of: stats.impulsiveTotal))
                PurchaseKind.planned.color
                    .frame(width: proxy.size.width * stats.share(of: stats.plannedTotal))
                Theme.line
            }
        }
        .frame(height: 12)
        .clipShape(Capsule())
        .animation(Motion.spring, value: stats)
        .accessibilityHidden(true)
    }

    private func legendRow(_ title: String, amount: Double, color: Color) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 10, height: 10)
                .accessibilityHidden(true)
            Text(title)
                .font(.system(size: 14))
                .foregroundColor(.white)
            Spacer(minLength: 8)
            Text(CurrencyManager.shared.format(amount))
                .font(Theme.number(14))
                .foregroundColor(.white)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(verbatim: "\(Int((stats.share(of: amount) * 100).rounded()))%")
                .font(Theme.number(13))
                .foregroundColor(Theme.textSecondary)
                .frame(minWidth: 40, alignment: .trailing)
        }
        .accessibilityElement(children: .combine)
    }

    private var topCategories: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(String(localized: "Больше всего импульсивных"))
                .font(.system(size: 13, weight: .medium))
                .foregroundColor(Theme.textSecondary)
            ForEach(stats.impulsiveCategories.prefix(3)) { item in
                HStack {
                    Text(verbatim: Category.displayName(for: item.name))
                        .font(.system(size: 14))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    Text(CurrencyManager.shared.format(item.total))
                        .font(Theme.number(14))
                        .foregroundColor(PurchaseKind.impulsive.color)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}
