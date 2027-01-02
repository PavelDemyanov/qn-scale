import SwiftUI

/// Полноэкранное взвешивание: пульсирующий индикатор, живая цифра, итог.
struct LiveWeighView: View {
    @Environment(\.palette) private var palette
    @Environment(AppSettings.self) private var settings
    @Environment(ScaleManager.self) private var scale

    let items: [WeighIn]
    let onClose: () -> Void

    @State private var pulse = false

    private var isDone: Bool { scale.state == .finished }
    private var reading: QNProtocol.Reading? { scale.lastReading }

    var body: some View {
        FoldScreen { shape in
            switch shape {
            case .narrow:
                // Прокрутка — на случай, когда итог с карточкой не помещается:
                // внешний экран Duo на 200 pt ниже обычного iPhone.
                ViewThatFits(in: .vertical) {
                    column
                    ScrollView { column }
                }
                .frame(maxHeight: .infinity)
                .safeAreaInset(edge: .bottom) { closeButton.padding(.bottom, 8) }
            case .wide, .tall:
                // Раскрытый Duo: по одну сторону сгиба — что происходит и
                // цифра, по другую — итог и кнопка.
                FoldHalves {
                    VStack(spacing: 0) {
                        status
                        weight.padding(.top, 24)
                    }
                    .frame(maxHeight: .infinity)
                } trailing: {
                    VStack(spacing: 24) {
                        result
                        closeButton
                    }
                    .frame(maxWidth: 420, maxHeight: .infinity)
                }
            }
        }
        .padding(.horizontal, 24)
        .background(palette.bg.ignoresSafeArea())
        .animation(.smooth, value: scale.state)
        .animation(.smooth, value: scale.liveWeightKg)
        .onAppear { pulse = true }
    }

    private var column: some View {
        VStack(spacing: 0) {
            status
            weight.padding(.top, 24)
            result.padding(.top, 20)
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
    }

    private var status: some View {
        VStack(spacing: 0) {
            indicator
                .padding(.bottom, 24)
            Text(scale.state.caption)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(palette.fg)
            Text(scale.state.hint)
                .font(.system(size: 14))
                .multilineTextAlignment(.center)
                .foregroundStyle(palette.fg2)
                .frame(maxWidth: 280)
                .padding(.top, 6)
        }
    }

    private var weight: some View {
        HStack(alignment: .lastTextBaseline, spacing: 7) {
            Text(scale.liveWeightKg.map { Fmt.n($0) } ?? "—")
                .font(.system(size: 72, weight: .semibold))
                .tracking(-2)
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .foregroundStyle(isDone ? palette.fg : palette.fg2)
                .contentTransition(.numericText())
            Text(L("kg"))
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(palette.fg2)
        }
        .frame(height: 80)
    }

    @ViewBuilder
    private var result: some View {
        if isDone, let reading {
            resultCard(reading)
                .transition(.opacity)
        }
    }

    private var closeButton: some View {
        ActionButton(title: isDone ? L("Done") : L("Cancel"),
                     kind: isDone ? .primary : .secondary,
                     action: onClose)
    }

    private var indicator: some View {
        ZStack {
            // Кольца пульсируют только пока ждём, что на весы встанут (фаза 0).
            if scale.state.phase == 0 {
                ForEach(0..<2, id: \.self) { i in
                    Circle()
                        .stroke(palette.blue, lineWidth: 2)
                        .frame(width: 128, height: 128)
                        .scaleEffect(pulse ? 1.7 : 0.55)
                        .opacity(pulse ? 0 : 0.5)
                        .animation(.easeOut(duration: 1.9).repeatForever(autoreverses: false)
                            .delay(Double(i) * 0.95), value: pulse)
                }
            }
            Circle()
                .fill(isDone ? palette.green.opacity(0.18) : palette.seg)
                .frame(width: 82, height: 82)
            ScaleDialIcon(size: 40, lineWidth: 2)
                .foregroundStyle(isDone ? palette.green : palette.blue)
        }
        .frame(width: 128, height: 128)
    }

    private func resultCard(_ reading: QNProtocol.Reading) -> some View {
        let previous = items.count >= 2 ? items[items.count - 2] : nil
        let delta = previous.map { reading.weightKg - $0.weightKg }
        let fat = items.last?.fatPercent(for: settings.profile)

        return VStack(spacing: 0) {
            VStack(spacing: 0) {
                Row(title: L("Since last time"), minHeight: 48) {
                    Text(delta.map { L("%@ kg", Fmt.signed($0)) } ?? L("first measurement"))
                        .font(.body.weight(.semibold))
                        .monospacedDigit()
                        .foregroundStyle(delta.map { palette.delta($0) } ?? palette.fg2)
                }
                RowSeparator()
                Row(title: L("Body fat"), minHeight: 48) {
                    Text(fat.map { "\(Fmt.n($0, 1)) %" } ?? "—")
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.fg2)
                }
                RowSeparator()
                Row(title: L("Impedance"), minHeight: 48) {
                    Text(L("%d / %d Ω", reading.impedance1, reading.impedance2))
                        .font(.body.weight(.medium))
                        .monospacedDigit()
                        .foregroundStyle(palette.fg2)
                }
            }
            .card()

            Text(settings.healthEnabled ? L("Saved to Health") : L("Health is off in Settings"))
                .font(.system(size: 13))
                .foregroundStyle(palette.fg3)
                .padding(.top, 12)
        }
    }
}
