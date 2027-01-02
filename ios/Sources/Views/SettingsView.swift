import SwiftUI
import SwiftData

/// Настройки — системный сгруппированный список: секции с заголовками и подписями,
/// родные Toggle, Stepper, DatePicker и NavigationLink вместо самодельных строк.
struct SettingsView: View {
    @Environment(\.palette) private var palette
    @Environment(AppSettings.self) private var settings
    @Environment(ScaleManager.self) private var scale
    @Environment(HealthStore.self) private var health
    @Environment(\.modelContext) private var context
    @Environment(\.pane) private var pane

    let items: [WeighIn]
    let onSearchScale: () -> Void
    let onImportHealth: () -> Void
    let onRestartOnboarding: () -> Void
    let onLoadSample: () -> Void
    let onRemoveSample: () -> Void

    private var hasSample: Bool { items.contains { $0.isSample } }

    private var stats: Stats { Stats(items: items, goal: settings.goalWeight) }

    var body: some View {
        Group {
            if pane.shape == .wide {
                // Книжкой: два списка по сторонам сгиба. Один список во всю
                // ширину разводил бы подпись и её переключатель по разным
                // половинам телефона.
                FoldColumns(fills: true) {
                    column {
                        setupSections
                        appearanceSection
                    }
                } trailing: {
                    column {
                        dataSections
                        sampleSection
                        aboutSection
                    }
                }
                .listBackdrop()
            } else {
                List {
                    setupSections
                    dataSections
                    appearanceSection
                    sampleSection
                    aboutSection
                }
                .contentMargins(.horizontal, pane.shape == .tall ? 64 : nil, for: .scrollContent)
            }
        }
        .navigationTitle(L("Settings"))
    }

    private func column<C: View>(@ViewBuilder _ sections: () -> C) -> some View {
        // Верхний отступ — свой: перед группой без заголовка система то ставит
        // 35 пунктов, то нет (после поворота ставит, при запуске нет), и левый
        // список вставал ниже правого.
        List { sections() }
            .contentMargins(.top, 0, for: .scrollContent)
            .columnList()
    }

    @ViewBuilder
    private var setupSections: some View {
        languageSection
        scaleSection
        goalSection
        chartSection
    }

    @ViewBuilder
    private var dataSections: some View {
        healthSection
        remindersSection
        profileSection
    }

    /// Пример истории — обычная функция, а не отладочный режим: пока весов
    /// нет, без него приложение выглядит пустым и понять, что оно умеет,
    /// невозможно.
    private var sampleSection: some View {
        Section {
            if hasSample {
                Button(L("Remove sample history"), role: .destructive, action: onRemoveSample)
            } else {
                Button(L("Load sample history"), action: onLoadSample)
            }
        } header: {
            Text(L("Sample history"))
        } footer: {
            Text(L("Example weigh-ins for 126 days: they show what the charts, the goal and the forecast look like before you have a scale. They are marked in the app and removed with one tap."))
        }
    }

    private var aboutSection: some View {
        Section {
            Button(L("Run setup again"), action: onRestartOnboarding)
            LabeledContent(L("Version"), value: Self.version)
        }
    }

    /// Из самой сборки: вписанный руками номер отставал с первого же выпуска.
    private static let version: String = {
        let info = Bundle.main.infoDictionary
        let number = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(number) (\(build))"
    }()

    // MARK: - Весы

    private var scaleSection: some View {
        Section {
            LabeledContent {
                HStack(spacing: 6) {
                    Circle()
                        .fill(scale.state == .measuring || scale.state == .finished
                              ? palette.green : palette.fg3)
                        .frame(width: 7, height: 7)
                    Text(stateLabel)
                }
            } label: {
                Text(settings.knownScaleID == nil ? L("No scale selected") : "Libra CS20C1")
                Text(subtitle)
            }

            Button(L("Search for scale"), action: onSearchScale)

            if settings.knownScaleID != nil {
                Button(L("Forget this scale"), role: .destructive) {
                    scale.forget()
                    settings.knownScaleID = nil
                    settings.knownScaleMAC = nil
                }
            }
        } header: {
            Text(L("Scale"))
        } footer: {
            Text(L("The scale wakes up when you step on it and falls asleep a few seconds later."))
        }
    }

    private var subtitle: String {
        if let mac = settings.knownScaleMAC ?? scale.scaleMAC { return "QN-Scale · \(mac)" }
        return settings.knownScaleID == nil ? L("Tap “Search for scale”") : "QN-Scale"
    }

    private var stateLabel: String {
        switch scale.state {
        case .measuring, .finished: return L("connected")
        case .connecting, .negotiating: return L("connecting")
        case .bluetoothOff: return L("Bluetooth off")
        case .unauthorized: return L("no access")
        case .searching: return settings.knownScaleID == nil ? L("not selected") : L("waiting")
        }
    }

    // MARK: - Цель

    private var goalSection: some View {
        @Bindable var s = settings
        return Section {
            Stepper(value: $s.goalWeight, in: 40...200, step: 0.5) {
                LabeledContent(L("Goal weight"),
                               value: settings.goalWeight,
                               format: .number.precision(.fractionLength(1)))
            }
        } header: {
            Text(L("Goal"))
        } footer: {
            Text(goalFooter)
        }
    }

    private var goalFooter: String {
        let stats = stats
        guard settings.showForecast, stats.goalDate != nil else {
            return L("The goal line will appear on the chart.")
        }
        return L("The goal line will appear on the chart; the forecast is counted from it — right now that is %@.", stats.goalDateLabel)
    }

    // MARK: - График

    private var chartSection: some View {
        @Bindable var s = settings
        return Section {
            Toggle(L("Goal line"), isOn: $s.showGoalLine)
            Toggle(L("Weight forecast"), isOn: $s.showForecast)
        } header: {
            Text(L("Chart"))
        } footer: {
            Text(L("The green dashed line is the goal, the grey one is the forecast at the current rate. Lines you turn off disappear from every chart, and turning off the forecast also hides the predicted numbers."))
        }
    }

    // MARK: - Здоровье

    /// Записи, у которых процент жира заморожен: импеданса нет, а значит и
    /// пересчитать их нельзя.
    private var frozen: [WeighIn] {
        items.filter { $0.impedance1 == 0 && $0.healthFatPercent != nil }
    }

    /// Восстанавливает импеданс из замороженного процента и стирает сам
    /// процент: дальше запись считается наравне со всеми, любой формулой.
    private func unfreeze() {
        for item in frozen {
            guard let fat = item.healthFatPercent,
                  let ohm = BodyComposition.impedanceFromWu(fatPercent: fat,
                                                            weightKg: item.weightKg,
                                                            profile: settings.profile)
            else { continue }
            item.impedance1 = ohm
            item.healthFatPercent = nil
        }
        try? context.save()
    }

    private var healthSection: some View {
        @Bindable var s = settings
        // Один раз на раздел: это перебор всей истории.
        let frozen = frozen
        return Section {
            Toggle(L("Save to Health"), isOn: $s.healthEnabled)
                .disabled(!health.isAvailable)
            Button(action: onImportHealth) {
                LabeledContent(L("Import history from Health"),
                               value: settings.importedFromHealth > 0
                                      ? Ln(settings.importedFromHealth, "record") : "")
            }
            // Строка появляется, только пока есть что чинить, и исчезает сама.
            if !frozen.isEmpty {
                Button(L("Recalculate restored records"), action: unfreeze)
            }
        } header: {
            Text(L("Health"))
        } footer: {
            Text(frozen.isEmpty
                 ? L("Weight, body fat and BMI go to Health — other apps will pick them up.")
                 : L("Weight, body fat and BMI go to Health — other apps will pick them up.") + "\n\n"
                   + L("%@ restored from Health keep the body fat that was written back then and do not follow the formula setting — hence the step in the chart. The app can recover the impedance from those numbers and count them like the rest; this only works for records this app wrote itself.", Ln(frozen.count, "record")))
        }
        .onChange(of: settings.healthEnabled) { _, on in
            if on { Task { _ = await health.requestAuthorization() } }
        }
    }

    // MARK: - Напоминания

    private var remindersSection: some View {
        @Bindable var s = settings
        return Section {
            Toggle(L("Remind me to weigh in"), isOn: $s.remindersEnabled)
            DatePicker(L("Time"), selection: reminderDate, displayedComponents: .hourAndMinute)
                .disabled(!settings.remindersEnabled)
        } header: {
            Text(L("Reminders"))
        } footer: {
            Text(L("The reminder only arrives if you haven't weighed in that day."))
        }
        .onChange(of: settings.remindersEnabled) { _, _ in rescheduleReminders() }
        .onChange(of: settings.reminderTime) { _, _ in rescheduleReminders() }
    }

    /// Время напоминания хранится строкой «8:00» — системному пикеру нужна дата.
    private var reminderDate: Binding<Date> {
        Binding {
            let parts = settings.reminderTime.split(separator: ":").compactMap { Int($0) }
            var components = DateComponents()
            components.hour = parts.first ?? 8
            components.minute = parts.count > 1 ? parts[1] : 0
            return Calendar.current.date(from: components) ?? Date()
        } set: { date in
            let c = Calendar.current.dateComponents([.hour, .minute], from: date)
            settings.reminderTime = "\(c.hour ?? 8):" + String(format: "%02d", c.minute ?? 0)
        }
    }

    private func rescheduleReminders() {
        let last = items.last?.date
        let enabled = settings.remindersEnabled
        let time = settings.reminderTime
        Task { await Reminders.reschedule(enabled: enabled, time: time, lastWeighIn: last) }
    }

    // MARK: - Профиль

    private var profileSection: some View {
        Section {
            NavigationLink {
                ProfileEditorView(items: items)
            } label: {
                LabeledContent(L("Profile"), value: profileSummary)
            }
        } footer: {
            Text(L("Height, age and sex are needed to calculate body fat from impedance."))
        }
    }

    private var profileSummary: String {
        let p = settings.profile
        return L("%d cm · %@ · %@", Int(p.heightCm), Ln(p.age, "year"), p.isMale ? L("male") : L("female"))
    }

    // MARK: - Вид

    /// Язык — ПЕРВЫМ и отдельной секцией: это не настройка приложения в один
    /// ряд с темой и напоминаниями, а то, на каком языке читается всё
    /// остальное на этом экране.
    private var languageSection: some View {
        @Bindable var s = settings
        return Section {
            Picker(L("Language"), selection: $s.language) {
                ForEach(AppLanguage.allCases) { lang in
                    Text("\(lang.flag) \(lang.title)").tag(lang)
                }
            }
            .pickerStyle(.segmented)
        }
    }

    private var appearanceSection: some View {
        @Bindable var s = settings
        return Section {
            Picker(L("Theme"), selection: $s.theme) {
                ForEach(AppTheme.allCases, id: \.self) { Text($0.title).tag($0) }
            }
            .pickerStyle(.segmented)
        } header: {
            Text(L("Appearance"))
        } footer: {
            // Переключатель компоновки уехал НА сам главный экран: выбирают её
            // глазами, сравнивая, и ходить за этим в настройки неудобно.
            Text(L("The main-screen layout is switched right on the Weight screen, above the numbers."))
        }
    }
}

/// Профиль — обычная системная форма.
struct ProfileEditorView: View {
    @Environment(AppSettings.self) private var settings
    @FocusState private var focus: Field?

    /// Нужны только чтобы показать обе оценки на последнем измерении. В
    /// онбординге истории ещё нет — там список пустой, и сравнения не будет.
    var items: [WeighIn] = []

    private enum Field { case height, calibration }

    var body: some View {
        FoldScreen { shape in
            if shape == .wide {
                // Книжкой — как и сами настройки: подпись и её значение не
                // должны оказаться по разные стороны сгиба.
                FoldColumns(fills: true) {
                    Form { bodySection }.columnList()
                } trailing: {
                    Form { fatSections }.columnList()
                }
                .listBackdrop()
            } else {
                Form {
                    bodySection
                    fatSections
                }
                .contentMargins(.horizontal, shape == .tall ? 64 : nil, for: .scrollContent)
            }
        }
        .steadyBar()
        .navigationTitle(L("Profile"))
        .navigationBarTitleDisplayMode(.inline)
        .scrollDismissesKeyboard(.immediately)
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button(L("Done")) { focus = nil }.fontWeight(.semibold)
            }
        }
    }

    private var bodySection: some View {
        @Bindable var s = settings
        return Section {
            LabeledContent(L("Height")) {
                HStack {
                    TextField(L("cm"), value: $s.profile.heightCm, format: .number)
                        .keyboardType(.decimalPad)
                        .multilineTextAlignment(.trailing)
                        .focused($focus, equals: .height)
                    Text(L("cm")).foregroundStyle(.secondary)
                }
            }
            DatePicker(L("Date of birth"), selection: $s.profile.birthDate,
                       in: ...Date(), displayedComponents: .date)
            Picker(L("Sex"), selection: $s.profile.isMale) {
                Text(L("Male")).tag(true)
                Text(L("Female")).tag(false)
            }
        } header: {
            Text(L("Body"))
        } footer: {
            Text(L("Height, age and sex are needed to calculate body fat from impedance."))
        }
    }

    @ViewBuilder
    private var fatSections: some View {
        @Bindable var s = settings
        Section {
            Picker(L("Fat formula"), selection: $s.profile.fatFormula) {
                ForEach(FatFormula.allCases) { Text($0.title).tag($0) }
            }
        } header: {
            Text(L("Formula"))
        } footer: {
            Text(formulaFooter)
        }

        Section {
            LabeledContent(L("Body fat offset")) {
                HStack {
                    TextField("0", value: $s.profile.fatCalibration, format: .number)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .focused($focus, equals: .calibration)
                    Text(L("pp")).foregroundStyle(.secondary)
                }
            }
        } header: {
            Text(L("Calibration"))
        } footer: {
            Text(L("Body fat is an estimate from impedance, not a measurement. If you have something you trust more (DXA, InBody), shift the calculation by the needed number of percentage points."))
        }
    }

    private var formulaFooter: String {
        let about = L("Both equations are made for foot-to-foot scales. Jebb: 104 men and 101 women, height 1.58–1.93 m, checked against a four-compartment model. Wu: a Taiwanese cohort averaging 173 cm — at a greater height it reads noticeably higher.")
        guard let comparison else { return about }
        return about + "\n\n" + L("On your last measurement: %@", comparison)
    }

    /// Обе оценки на последнем измерении с импедансом: выбирать вслепую между
    /// двумя фамилиями бессмысленно, а между «20 %» и «29 %» — понятно.
    private var comparison: String? {
        guard let last = items.last(where: { $0.impedance1 > 0 }) else { return nil }
        let parts = FatFormula.allCases.compactMap { formula -> String? in
            var probe = settings.profile
            probe.fatFormula = formula
            guard let value = BodyComposition.compute(weightKg: last.weightKg,
                                                      impedanceOhm: last.impedance1,
                                                      profile: probe)?.fatPercent,
                  !value.isNaN else { return nil }
            return formula.title + " — " + L("%@ %%", Fmt.n(value, 1))
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
