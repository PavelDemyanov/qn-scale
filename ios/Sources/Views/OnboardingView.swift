import SwiftUI

/// Первый запуск: весы, профиль, цель. Те же три шага, что в макете,
/// но списки не декоративные — их можно править прямо здесь.
struct OnboardingView: View {
    @Environment(\.palette) private var palette
    @Environment(AppSettings.self) private var settings

    let sheetHeight: CGFloat
    let onFinish: () -> Void

    @State private var step = 0
    @State private var editingProfile = false
    @State private var searchingScale = false

    var body: some View {
        @Bindable var s = settings

        FoldScreen { shape in
            switch shape {
            case .narrow:
                // Прокрутка нужна внешнему экрану Duo и крупному шрифту:
                // третий шаг там выше экрана, а кнопки обязаны быть видны.
                ScrollView {
                    VStack(alignment: .leading, spacing: 24) {
                        intro
                        card
                    }
                    .padding(.top, 45)
                    .padding(.bottom, 16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .scrollBounceBehavior(.basedOnSize)
                .safeAreaInset(edge: .bottom) { controls }
            case .wide:
                FoldHalves {
                    intro
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                        .padding(.trailing, 16)
                } trailing: {
                    VStack(spacing: 28) {
                        card
                        controls
                    }
                    .frame(maxHeight: .infinity)
                }
            case .tall:
                FoldHalves {
                    intro.frame(maxWidth: 480, maxHeight: .infinity, alignment: .leading)
                } trailing: {
                    VStack(spacing: 28) {
                        card
                        Spacer(minLength: 0)
                        controls
                    }
                    .frame(maxWidth: 480)
                    .padding(.vertical, 16)
                }
            }
        }
        .padding(.horizontal, 24)
        .background(palette.bg.ignoresSafeArea())
        .animation(.smooth, value: step)
        .sheet(isPresented: $editingProfile) {
            ProfileEditorView().environment(settings)
                // У колонок раскрытого экрана своего фона нет, а без него
                // просвечивал бы этот шаг.
                .presentationBackground(palette.sheet)
        }
        .sheet(isPresented: $searchingScale, onDismiss: { if step == 0 { step = 1 } }) {
            ConnectSheet()
                .presentationDetents([.height(sheetHeight)])
                .presentationCornerRadius(22)
        }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(L("STEP %d OF 3", step + 1))
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(palette.blue)
                .padding(.bottom, 14)
            Text(title)
                .font(.system(size: 30, weight: .bold))
                .foregroundStyle(palette.fg)
            Text(bodyText)
                .font(.body)
                .lineSpacing(3)
                .foregroundStyle(palette.fg2)
                .padding(.top, 12)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var card: some View {
        if step == 1 { profileCard }
        if step == 2 { goalCard }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            HStack(spacing: 7) {
                ForEach(0..<3, id: \.self) { i in
                    Circle()
                        .fill(i == step ? palette.blue : palette.fg3)
                        .frame(width: 7, height: 7)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.bottom, 22)

            ActionButton(title: buttonTitle) {
                switch step {
                case 0: searchingScale = true
                case 1: step = 2
                default: finish()
                }
            }

            // `contentShape` обязателен: без него у текстовой кнопки нажимаются
            // только сами буквы, а расширенная рамка остаётся мёртвой. Это и
            // запирало человека без весов на первом шаге.
            Button(L("Skip")) { finish() }
                .font(.system(size: 15))
                .foregroundStyle(palette.fg2)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
                .padding(.top, 8)
        }
    }

    private func finish() {
        settings.onboardingDone = true
        Task {
            await Reminders.reschedule(enabled: settings.remindersEnabled,
                                       time: settings.reminderTime, lastWeighIn: nil)
        }
        onFinish()
    }

    private var title: String {
        switch step {
        case 0: return L("Let's find your scale")
        case 1: return L("A few numbers about you")
        default: return L("Goal and reminder")
        }
    }

    private var bodyText: String {
        switch step {
        case 0: return L("Step on the scale and stay near your phone. The app will remember it and connect on its own next time.")
        case 1: return L("Height, date of birth and sex are needed to calculate body fat from impedance.")
        default: return L("The goal shows up as a line on the chart, and a push arrives at the chosen time if you haven't weighed in that day.")
        }
    }

    private var buttonTitle: String {
        switch step {
        case 0: return L("Search for scale")
        case 1: return L("Next")
        default: return L("Start")
        }
    }

    private var profileCard: some View {
        Button { editingProfile = true } label: {
            VStack(spacing: 0) {
                onbRow(L("Height"), L("%d cm", Int(settings.profile.heightCm)))
                RowSeparator()
                onbRow(L("Date of birth"), settings.profile.birthDate.formatted(.dateTime.day().month().year()))
                RowSeparator()
                onbRow(L("Sex"), settings.profile.isMale ? L("Male") : L("Female"))
            }
            .card(radius: 20)
        }
        .buttonStyle(.plain)
    }

    private var goalCard: some View {
        @Bindable var s = settings
        return VStack(spacing: 0) {
            Row(title: L("Goal weight"), minHeight: 48) {
                HStack(spacing: 12) {
                    Text(L("%@ kg", Fmt.n(settings.goalWeight, 1)))
                        .monospacedDigit()
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(palette.fg2)
                    // Системный шаговик вместо самодельных «−» и «+»:
                    // те же 0,5 кг, но с автоповтором и озвучкой VoiceOver.
                    Stepper(L("Goal weight"), value: $s.goalWeight, in: 40...200, step: 0.5)
                        .labelsHidden()
                }
            }
            RowSeparator()
            Row(title: L("Reminder"), minHeight: 48) {
                Toggle("", isOn: $s.remindersEnabled)
                    .labelsHidden()
                    .accessibilityLabel(L("Reminder"))
                    .tint(palette.green)
            }
            RowSeparator()
            Row(title: L("Save to Health"), minHeight: 48) {
                Toggle("", isOn: $s.healthEnabled)
                    .labelsHidden()
                    .accessibilityLabel(L("Save to Health"))
                    .tint(palette.green)
            }
        }
        .card(radius: 20)
    }

    private func onbRow(_ label: String, _ value: String) -> some View {
        Row(title: label, minHeight: 48) {
            HStack(spacing: 8) {
                Text(value)
                    .monospacedDigit()
                    .foregroundStyle(palette.fg2)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
        }
    }
}
