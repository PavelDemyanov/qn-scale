import SwiftUI

/// Ручной ввод веса — когда взвесились не на своих весах или правите пропуск.
///
/// Раскладка своя, а не `Form`: у формы поля рассчитаны на длинный список, и на
/// низком экране (сложенный Duo на боку, обычный iPhone на боку) над
/// клавиатурой оставалось одно число, а дата уходила под неё.
struct ManualWeightSheet: View {
    @Environment(\.palette) private var palette
    @Environment(\.dismiss) private var dismiss
    /// Телефон на боку: у обычного iPhone между шапкой и клавиатурой всего
    /// 150 пунктов — число и отступы меньше, чтобы ничего не прокручивалось.
    @Environment(\.verticalSizeClass) private var vClass

    let lastWeight: Double?
    let onSave: (Double, Date) -> Void

    @State private var text = ""
    @State private var date = Date()
    @FocusState private var focused: Bool

    /// Высота шторки без клавиатуры — её система прибавит сама. Растёт вместе
    /// со шрифтом: подпись под датой на крупном занимает больше строк.
    @ScaledMetric(relativeTo: .footnote) private var height: CGFloat = 320

    private var compact: Bool { vClass == .compact }

    private var hint: String { lastWeight.map { Fmt.n($0) } ?? L("0.00") }

    private var weight: Double? {
        let normalized = text.replacingOccurrences(of: ",", with: ".")
        guard let value = Double(normalized), (20...300).contains(value) else { return nil }
        return value
    }

    var body: some View {
        NavigationStack {
            // Место над клавиатурой: содержимое стоит по его середине, поэтому
            // отступы сверху и снизу равны в любом положении телефона. Не
            // поместилось (крупный шрифт) — прокручивается.
            GeometryReader { proxy in
                ScrollView {
                    content
                        // Поля — как у кнопок шапки, карточка стоит ровно под
                        // ними. Со стороны колонки состояния Duo система полей
                        // уже не добавляет, и кнопка стоит вплотную к ней.
                        .padding(.leading, proxy.safeAreaInsets.leading > 0 ? 0 : 16)
                        .padding(.trailing, proxy.safeAreaInsets.trailing > 0 ? 0 : 16)
                        .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                        // Кнопки «Готово» над клавиатурой нет намеренно: система
                        // ставит её по середине экрана без колонки состояния, а
                        // не шторки, и на низком экране — прямо поверх даты. Вес
                        // подтверждает «Сохранить», а клавиатуру убирает касание
                        // мимо поля или движение вниз.
                        .contentShape(Rectangle())
                        .onTapGesture { focused = false }
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .background(palette.sheet.ignoresSafeArea())
            .navigationTitle(L("Manual weight"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(L("Cancel")) { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L("Save")) {
                        if let weight {
                            onSave(weight, date)
                            dismiss()
                        }
                    }
                    .disabled(weight == nil)
                }
            }
        }
        // ОДИН детент, и тот свой. Пара `[.medium, .large]` вела себя не так,
        // как читается: поле веса получает фокус сразу, а SwiftUI при фокусе в
        // шторке с несколькими детентами поднимает её на самый большой —
        // шторка выезжала до половины и тут же прыгала во весь экран.
        .presentationDetents([.height(height)])
        .onAppear { focused = true }
    }

    private var content: some View {
        VStack(spacing: compact ? 8 : 16) {
            weightField
            VStack(spacing: 8) {
                DatePicker(L("When"), selection: $date, in: ...Date())
                    .padding(.leading, 20)
                    .padding(.trailing, 12)
                    .padding(.vertical, 9)
                    .sheetCard(radius: 26)
                Text(L("A manual entry has no impedance, so body fat is not calculated for it."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 20)
            }
        }
        .padding(.vertical, compact ? 4 : 8)
    }

    private var weightField: some View {
        HStack(alignment: .lastTextBaseline, spacing: 7) {
            // Подсказка — только у пустого поля: иначе поле держит её ширину, и
            // короткое число («80» при подсказке «81,10») стоит не по середине.
            TextField(text.isEmpty ? hint : "", text: $text)
                .font(.system(size: compact ? 40 : 56, weight: .semibold))
                .monospacedDigit()
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .fixedSize()
                .focused($focused)
                .accessibilityLabel(L("Weight"))
                // «300,00» — самое длинное, что имеет смысл. Длиннее поле
                // растягивало бы всё окно, и дата уезжала за край.
                .onChange(of: text) { _, new in
                    if new.count > 6 { text = String(new.prefix(6)) }
                }
            Text(L("kg"))
                .font(.title3.weight(.medium))
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }
}
