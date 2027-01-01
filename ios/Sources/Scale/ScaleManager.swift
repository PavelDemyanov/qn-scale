import Foundation
import CoreBluetooth
import Observation

/// Ищет весы по Bluetooth, ведёт обмен по протоколу QN и отдаёт вес наружу.
///
/// Ищем по сервису FFE0 — его рекламируют все такие весы, — а характеристики берём
/// из того сервиса, который найдётся после подключения: FFF0 или FFE0
/// (см. `QNProtocol.Layout`).
@Observable
@MainActor
final class ScaleManager: NSObject {

    enum State: Equatable {
        case bluetoothOff
        case unauthorized
        case searching
        case connecting
        case negotiating
        case measuring
        case finished

        /// Подписи из макета: четыре фазы взвешивания.
        var caption: String {
            switch self {
            case .bluetoothOff: return L("Bluetooth is off")
            case .unauthorized: return L("No Bluetooth access")
            case .searching:    return L("Step on the scale")
            case .connecting, .negotiating: return L("Connecting…")
            case .measuring:    return L("Reading weight…")
            case .finished:     return L("Done")
            }
        }

        var hint: String {
            switch self {
            case .bluetoothOff: return L("Turn on Bluetooth in Control Center")
            case .unauthorized: return L("Allow Bluetooth access in iOS Settings")
            case .searching:    return L("The scale wakes up when you step on it")
            case .connecting, .negotiating: return L("Handshaking with the scale over the QN protocol")
            case .measuring:    return L("Do not step off until the number settles")
            case .finished:     return L("Measurement saved to History")
            }
        }

        var phase: Int {
            switch self {
            case .searching, .bluetoothOff, .unauthorized: return 0
            case .connecting, .negotiating: return 1
            case .measuring: return 2
            case .finished: return 3
            }
        }
    }

    /// Шаги рукопожатия — их показывает шторка поиска весов.
    struct Handshake: Equatable {
        var serviceFound = false
        var unitsConfigured = false
        var timeSynced = false
        var streaming = false

        var allDone: Bool { serviceFound && unitsConfigured && timeSynced && streaming }
    }

    /// Почему не вышло подключиться из шторки подбора.
    enum Failure: Equatable {
        /// Знакомого сервиса у весов нет: протокол какой-то другой.
        case unsupported
        /// Весы замолчали на полпути: уснули, далеко или заняты другим приложением.
        case noAnswer
    }

    private(set) var state: State = .searching
    private(set) var liveWeightKg: Double?
    private(set) var lastReading: QNProtocol.Reading?
    private(set) var scaleMAC: String?
    private(set) var handshake = Handshake()
    /// Найденные, но ещё не подключённые весы — для шторки поиска.
    private(set) var candidateName: String?
    private(set) var candidateRSSI: Int?
    /// Раскладка подключённых весов — известна, как только найден сервис.
    private(set) var layout: QNProtocol.Layout?
    /// Пока не `nil`, сами ничего не ищем: ждём, что человек решит в шторке.
    private(set) var failure: Failure?

    var onStableReading: ((QNProtocol.Reading) -> Void)?
    /// Идентификатор запомненных весов; к чужим устройствам молча не подключаемся.
    var knownScaleID: String?
    var onScaleRemembered: ((String, String?) -> Void)?

    /// В режиме подбора ждём подтверждения пользователя перед подключением.
    private(set) var pairingMode = false

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var candidate: CBPeripheral?
    private var characteristics: [String: CBCharacteristic] = [:]
    private var protocolVersion = QNProtocol.defaultProtocolVersion
    private var publishedThisSession = false
    /// Результат этого взвешивания человек уже видел и закрыл. Весы в этот
    /// момент ещё не спят и продолжают слать тот же кадр, поэтому мало погасить
    /// живой вес — его нельзя принимать обратно до конца сеанса, иначе экран
    /// результата выпрыгивает во второй раз (жалоба владельца 15.08.2026).
    private var resultAcknowledged = false
    private var historyTimer: Timer?

    /// Подключение начато из шторки и ещё не удалось: о срыве надо сказать
    /// человеку, а не молча искать заново.
    private var pairingAttempt = false
    /// Весы без знакомого сервиса. Сами к ним больше не подключаемся, иначе
    /// получится бесконечный круг: нашли, подключились, отказались, нашли.
    private var unsupportedIDs: Set<UUID> = []
    /// Сторож рукопожатия. Своих таймаутов у CoreBluetooth нет, и без него
    /// «Подключаюсь» висело вечно (обращение №1 на GitHub).
    private var watchdog: Timer?
    private let handshakeTimeout: TimeInterval

    /// Параметры нужны проверкам (scripts/scale-tests): там вместо радио подделка.
    init(central: CBCentralManager? = nil, handshakeTimeout: TimeInterval = 15) {
        self.handshakeTimeout = handshakeTimeout
        super.init()
        self.central = central ?? CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Управление

    func startSearching() {
        guard failure == nil, central?.state == .poweredOn else { return }
        publishedThisSession = false
        resultAcknowledged = false
        liveWeightKg = nil
        handshake = Handshake()
        state = .searching
        central.scanForPeripherals(withServices: [CBUUID(string: QNProtocol.advertisedServiceUUID)],
                                   options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }

    /// Человек закрыл экран результата. Сеанс на этом кончается: живой вес
    /// гаснет и больше не принимается, пока весы не заснут и не проснутся
    /// снова. Звать здесь `startSearching()` нельзя — он сбрасывает признак
    /// показанного результата, и тот же кадр открывает экран заново.
    func dismissLiveResult() {
        liveWeightKg = nil
        resultAcknowledged = true
    }

    /// Режим подбора: показываем найденные весы и ждём нажатия «Подключить».
    func startPairing() {
        pairingMode = true
        pairingAttempt = false
        failure = nil
        unsupportedIDs.removeAll()
        clearCandidate()
        handshake = Handshake()
        disconnect()
        startSearching()
    }

    /// Запоминаем весы не здесь, а когда они представятся: иначе неудачная
    /// попытка затирала бы прежние, рабочие.
    func confirmPairing() {
        guard let candidate else { return }
        pairingMode = false
        pairingAttempt = true
        connect(to: candidate)
    }

    /// Шторку закрыли. Начатое подключение пусть доходит само, но сообщать
    /// о его срыве уже некому.
    func cancelPairing() {
        pairingAttempt = false
        guard pairingMode else { return }
        pairingMode = false
        failure = nil
        clearCandidate()
        startSearching()
    }

    func forget() {
        knownScaleID = nil
        scaleMAC = nil
        disconnect()
        state = .searching
        startSearching()
    }

    func stop() {
        central?.stopScan()
        historyTimer?.invalidate()
        if pairingAttempt { fail(.noAnswer) } else { disconnect() }
    }

    private func clearCandidate() {
        candidate = nil
        candidateName = nil
        candidateRSSI = nil
    }

    /// Разрываем связь сами. Ответный `didDisconnect` на это не реагирует,
    /// поэтому вернуться к поиску — забота того, кто вызвал.
    private func disconnect() {
        stopWatchdog()
        if let peripheral { central.cancelPeripheralConnection(peripheral) }
        peripheral = nil
        characteristics = [:]
        layout = nil
    }

    private func connect(to p: CBPeripheral) {
        central.stopScan()
        peripheral = p
        p.delegate = self
        state = .connecting
        startWatchdog()
        central.connect(p)
    }

    // MARK: - Срывы

    private func startWatchdog() {
        stopWatchdog()
        watchdog = Timer.scheduledTimer(withTimeInterval: handshakeTimeout, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.watchdog != nil else { return }
                self.log("рукопожатие не уложилось в срок")
                self.fail(.noAnswer)
            }
        }
    }

    private func stopWatchdog() {
        watchdog?.invalidate()
        watchdog = nil
    }

    /// Весы ответили как надо: дальше срываться нечему, вес придёт, когда встанут.
    private func handshakeSucceeded() {
        stopWatchdog()
        pairingAttempt = false
    }

    private func fail(_ reason: Failure) {
        if reason == .unsupported, let peripheral { unsupportedIDs.insert(peripheral.identifier) }
        disconnect()
        guard pairingAttempt else { return startSearching() }
        pairingAttempt = false
        pairingMode = true
        clearCandidate()
        handshake = Handshake()
        failure = reason
        if central.state == .poweredOn { state = .searching }
    }

    private func connectionLost(_ p: CBPeripheral) {
        guard p === peripheral else { return }
        log("весы отключились")
        // Весы засыпают после взвешивания — сразу возвращаемся к прослушиванию
        // эфира, чтобы следующее взвешивание подхватилось само.
        if pairingAttempt { fail(.noAnswer) } else { disconnect(); startSearching() }
    }

    // MARK: - Обмен

    private func send(_ data: Data, _ why: String) {
        guard let peripheral, let layout, let opcode = data.first,
              let characteristic = characteristics[layout.characteristic(forOpcode: opcode)]
        else { return }
        // С подтверждением везде, где оно есть: записи «без ответа» весы
        // с FFF2 молча теряют.
        peripheral.writeValue(data, for: characteristic,
                              type: characteristic.properties.contains(.write) ? .withResponse : .withoutResponse)
        log("→ \(data.hexString)  (\(why))")
    }

    private func handle(_ packet: QNProtocol.Packet) {
        switch packet {
        case let .hello(mac, version):
            // Часть весов повторяет приветствие, пока им не ответят. Отвечаем один
            // раз: повтор пришёл бы уже посреди настройки.
            guard !handshake.unitsConfigured else { return }
            scaleMAC = mac
            protocolVersion = version
            if let id = peripheral?.identifier.uuidString {
                knownScaleID = id
                onScaleRemembered?(id, mac)
            }
            state = .negotiating
            send(QNProtocol.configureKilograms(protocolVersion: version), "единицы = кг")
            handshake.unitsConfigured = true
            send(QNProtocol.setTime(), "текущее время")

        case .configurationAccepted:
            send(QNProtocol.timeSync(protocolVersion: protocolVersion), "синхронизация времени")
            handshake.timeSynced = true
            handshakeSucceeded()
            state = .measuring
            scheduleHistoryQuery()

        case let .reading(reading), let .storedReading(reading):
            handshake.streaming = true
            handshakeSucceeded()
            // Пока сеанс не закрыт человеком — показываем вес живьём.
            if !resultAcknowledged { liveWeightKg = reading.weightKg }
            guard reading.isStable, !publishedThisSession else { return }
            publishedThisSession = true
            historyTimer?.invalidate()
            lastReading = reading
            state = .finished
            onStableReading?(reading)

        case .other:
            break
        }
    }

    /// Если живого веса нет — через несколько секунд спросим сохранённое измерение.
    private func scheduleHistoryQuery() {
        historyTimer?.invalidate()
        historyTimer = Timer.scheduledTimer(withTimeInterval: 8, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.publishedThisSession else { return }
                self.send(QNProtocol.historyQuery(protocolVersion: self.protocolVersion), "запрос истории")
            }
        }
    }

    private func log(_ message: String) {
        #if DEBUG
        print("[Весы] \(message)")
        #endif
    }
}

// MARK: - CBCentralManagerDelegate

extension ScaleManager: CBCentralManagerDelegate {

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            switch central.state {
            case .poweredOn:
                state = .searching
                startSearching()
            case .unauthorized:  state = .unauthorized
            default:             state = .bluetoothOff
            }
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDiscover peripheral: CBPeripheral,
                                    advertisementData: [String: Any],
                                    rssi RSSI: NSNumber) {
        let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        Task { @MainActor in
            // Имя есть не в каждом пакете рекламы, поэтому пускаем и безымянные:
            // фильтр по сервису FFE0 уже отсекает всё лишнее.
            guard name.isEmpty || name == QNProtocol.deviceName else { return }

            if pairingMode {
                guard candidate == nil else { return }
                candidate = peripheral
                candidateName = name.isEmpty ? QNProtocol.deviceName : name
                candidateRSSI = RSSI.intValue
                central.stopScan()
                return
            }

            guard self.peripheral == nil, !unsupportedIDs.contains(peripheral.identifier) else { return }
            // Если весы уже запомнены — подключаемся только к ним.
            if let known = knownScaleID, peripheral.identifier.uuidString != known { return }
            connect(to: peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            guard peripheral === self.peripheral else { return }
            self.state = .negotiating
            peripheral.discoverServices(QNProtocol.Layout.known.map { CBUUID(string: $0.service) })
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in self.connectionLost(peripheral) }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in self.connectionLost(peripheral) }
    }
}

// MARK: - CBPeripheralDelegate

extension ScaleManager: CBPeripheralDelegate {

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard peripheral === self.peripheral else { return }
            let services = peripheral.services ?? []
            guard let layout = QNProtocol.Layout.pick(from: services.map(\.uuid.uuidString)),
                  let service = services.first(where: { $0.uuid.uuidString == layout.service })
            else {
                // С ошибкой — оборвалась связь, без неё — у весов другой протокол.
                self.fail(error == nil ? .unsupported : .noAnswer)
                return
            }
            self.log("раскладка \(layout.service)")
            self.layout = layout
            peripheral.discoverCharacteristics(layout.characteristics.map { CBUUID(string: $0) }, for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        Task { @MainActor in
            guard peripheral === self.peripheral, let layout = self.layout else { return }
            for characteristic in service.characteristics ?? [] {
                self.characteristics[characteristic.uuid.uuidString] = characteristic
            }
            guard let notify = self.characteristics[layout.notify],
                  self.characteristics[layout.commands] != nil,
                  self.characteristics[layout.time] != nil
            else {
                self.fail(error == nil ? .unsupported : .noAnswer)
                return
            }
            self.handshake.serviceFound = true
            // Подписка — последней: в ответ на неё весы сразу здороваются.
            peripheral.setNotifyValue(true, for: notify)
            if let indicate = layout.indicate.flatMap({ self.characteristics[$0] }) {
                peripheral.setNotifyValue(true, for: indicate)
            }
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        guard let data = characteristic.value else { return }
        let source = characteristic.uuid.uuidString
        Task { @MainActor in
            guard peripheral === self.peripheral else { return }
            self.log("← \(source) \(data.hexString)")
            guard source == self.layout?.notify, let packet = QNProtocol.parse(data) else { return }
            self.handle(packet)
        }
    }
}

private extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined(separator: " ") }
}
