import Foundation
import CoreBluetooth
import Observation

/// Ищет весы по Bluetooth, ведёт обмен по протоколу QN и отдаёт вес наружу.
///
/// Поддерживает обе раскладки GATT у весов QN:
/// - `FFF0` (Libra CS20C1 и др.): уведомления на FFF1, все команды на FFF2;
/// - `FFE0` (RENPHO ES-26M, Prozis Sensit Mini, 226F и др.): уведомления на FFE1,
///   команды на FFE3, установка времени `0x02` на FFE4.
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
        case failed(String)

        /// Подписи из макета: четыре фазы взвешивания.
        var caption: String {
            switch self {
            case .bluetoothOff: return L("Bluetooth is off")
            case .unauthorized: return L("No Bluetooth access")
            case .searching:    return L("Step on the scale")
            case .connecting, .negotiating: return L("Connecting…")
            case .measuring:    return L("Reading weight…")
            case .finished:     return L("Done")
            case .failed:       return L("Connection failed")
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
            case let .failed(reason): return reason
            }
        }

        var phase: Int {
            switch self {
            case .searching, .bluetoothOff, .unauthorized, .failed: return 0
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

    private(set) var state: State = .searching
    private(set) var liveWeightKg: Double?
    private(set) var lastReading: QNProtocol.Reading?
    private(set) var scaleMAC: String?
    private(set) var detectedLayout: QNProtocol.GATTLayout?
    private(set) var handshake = Handshake()
    /// Найденные, но ещё не подключённые весы — для шторки поиска.
    private(set) var candidateName: String?
    private(set) var candidateRSSI: Int?

    var onStableReading: ((QNProtocol.Reading) -> Void)?
    /// Идентификатор запомненных весов; к чужим устройствам молча не подключаемся.
    var knownScaleID: String?
    var onScaleRemembered: ((String, String?) -> Void)?

    /// В режиме подбора ждём подтверждения пользователя перед подключением.
    private(set) var pairingMode = false

    private static let connectTimeoutSeconds: TimeInterval = 12

    private var central: CBCentralManager!
    private var peripheral: CBPeripheral?
    private var candidate: CBPeripheral?
    private var commandWriteCharacteristic: CBCharacteristic?
    private var timeWriteCharacteristic: CBCharacteristic?
    private var protocolVersion = QNProtocol.defaultProtocolVersion
    private var publishedThisSession = false
    /// Результат этого взвешивания человек уже видел и закрыл. Весы в этот
    /// момент ещё не спят и продолжают слать тот же кадр, поэтому мало погасить
    /// живой вес — его нельзя принимать обратно до конца сеанса, иначе экран
    /// результата выпрыгивает во второй раз (жалоба владельца 15.08.2026).
    private var resultAcknowledged = false
    private var historyTimer: Timer?
    private var connectTimeoutTimer: Timer?

    override init() {
        super.init()
        central = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Управление

    func startSearching() {
        guard central?.state == .poweredOn else { return }
        connectTimeoutTimer?.invalidate()
        connectTimeoutTimer = nil
        publishedThisSession = false
        resultAcknowledged = false
        liveWeightKg = nil
        detectedLayout = nil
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
        candidate = nil
        candidateName = nil
        candidateRSSI = nil
        handshake = Handshake()
        disconnect()
        startSearching()
    }

    func confirmPairing() {
        guard let candidate else { return }
        pairingMode = false
        knownScaleID = candidate.identifier.uuidString
        onScaleRemembered?(candidate.identifier.uuidString, scaleMAC)
        connect(to: candidate)
    }

    func cancelPairing() {
        pairingMode = false
        candidate = nil
        candidateName = nil
        startSearching()
    }

    func forget() {
        knownScaleID = nil
        scaleMAC = nil
        disconnect()
        state = .searching
    }

    func stop() {
        central?.stopScan()
        disconnect()
        historyTimer?.invalidate()
        connectTimeoutTimer?.invalidate()
    }

    private func disconnect() {
        connectTimeoutTimer?.invalidate()
        connectTimeoutTimer = nil
        historyTimer?.invalidate()
        historyTimer = nil
        let old = peripheral
        peripheral = nil
        commandWriteCharacteristic = nil
        timeWriteCharacteristic = nil
        detectedLayout = nil
        if let old { central.cancelPeripheralConnection(old) }
    }

    private func connect(to p: CBPeripheral) {
        central.stopScan()
        peripheral = p
        p.delegate = self
        commandWriteCharacteristic = nil
        timeWriteCharacteristic = nil
        detectedLayout = nil
        handshake = Handshake()
        state = .connecting
        scheduleConnectTimeout()
        central.connect(p)
    }

    private func failConnection(_ reason: String) {
        disconnect()
        state = .failed(reason)
    }

    private func scheduleConnectTimeout() {
        connectTimeoutTimer?.invalidate()
        connectTimeoutTimer = Timer.scheduledTimer(withTimeInterval: Self.connectTimeoutSeconds, repeats: false) { [weak self] _ in
            Task { @MainActor in
                guard let self, !self.handshake.serviceFound else { return }
                self.log("таймаут подключения/поиска сервиса")
                self.failConnection(L("The scale did not respond in time. Step on it to wake it up and try again."))
            }
        }
    }

    // MARK: - Обмен

    private func send(_ data: Data, to characteristic: CBCharacteristic?, _ why: String) {
        guard let peripheral, let characteristic else { return }
        // На FFF2 есть только .write — сохраняем строго .withResponse;
        // на FFE3/FFE4 тоже выбираем .withResponse, если характеристика его поддерживает.
        let writeType: CBCharacteristicWriteType =
            characteristic.properties.contains(.write) ? .withResponse : .withoutResponse
        peripheral.writeValue(data, for: characteristic, type: writeType)
        log("→ \(data.hexString)  (\(why))")
    }

    private func handle(_ packet: QNProtocol.Packet) {
        switch packet {
        case let .hello(mac, version):
            connectTimeoutTimer?.invalidate()
            connectTimeoutTimer = nil
            scaleMAC = mac
            protocolVersion = version
            handshake.serviceFound = true
            state = .negotiating
            send(QNProtocol.configureKilograms(protocolVersion: version),
                 to: commandWriteCharacteristic,
                 "единицы = кг")
            handshake.unitsConfigured = true
            send(QNProtocol.setTime(),
                 to: timeWriteCharacteristic ?? commandWriteCharacteristic,
                 "текущее время")

        case .configurationAccepted:
            send(QNProtocol.timeSync(protocolVersion: protocolVersion),
                 to: commandWriteCharacteristic,
                 "синхронизация времени")
            handshake.timeSynced = true
            state = .measuring
            scheduleHistoryQuery()

        case let .reading(reading), let .storedReading(reading):
            handshake.streaming = true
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
                self.send(QNProtocol.historyQuery(protocolVersion: self.protocolVersion),
                          to: self.commandWriteCharacteristic,
                          "запрос истории")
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
            case .poweredOn:     startSearching()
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

            guard self.peripheral == nil else { return }
            // Если весы уже запомнены — подключаемся только к ним.
            if let known = knownScaleID, peripheral.identifier.uuidString != known { return }
            if knownScaleID == nil {
                knownScaleID = peripheral.identifier.uuidString
                onScaleRemembered?(peripheral.identifier.uuidString, nil)
            }
            connect(to: peripheral)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            guard peripheral === self.peripheral else { return }
            self.state = .negotiating
            peripheral.discoverServices(QNProtocol.supportedServiceUUIDs.map { CBUUID(string: $0) })
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didFailToConnect peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            guard peripheral === self.peripheral else { return }
            self.log("не удалось подключиться: \(error?.localizedDescription ?? "неизвестно")")
            self.failConnection(L("Could not connect to the scale. Step on it to wake it up and try again."))
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager,
                                    didDisconnectPeripheral peripheral: CBPeripheral,
                                    error: Error?) {
        Task { @MainActor in
            // Игнорируем отключение от старой сессии, которую мы сами закрыли
            // (например, по таймауту или из-за неподдерживаемого сервиса).
            guard peripheral === self.peripheral else { return }
            self.log("весы отключились")
            self.connectTimeoutTimer?.invalidate()
            self.connectTimeoutTimer = nil
            self.historyTimer?.invalidate()
            self.historyTimer = nil
            self.peripheral = nil
            self.commandWriteCharacteristic = nil
            self.timeWriteCharacteristic = nil
            self.detectedLayout = nil
            // Весы засыпают после взвешивания — сразу возвращаемся к прослушиванию
            // эфира, чтобы следующее взвешивание подхватилось само.
            self.startSearching()
        }
    }
}

// MARK: - CBPeripheralDelegate

extension ScaleManager: CBPeripheralDelegate {

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard peripheral === self.peripheral else { return }
            if let error {
                self.log("ошибка поиска сервисов: \(error.localizedDescription)")
                self.failConnection(L("This scale does not expose a supported QN Bluetooth service (FFF0 or FFE0)."))
                return
            }

            let services = peripheral.services ?? []
            // Сначала проверяем FFF0 (проверенный путь для CS20C1), затем FFE0.
            let chosen: (CBService, QNProtocol.GATTLayout)? =
                services.first(where: { $0.uuid.uuidString.uppercased() == QNProtocol.GATTLayout.fff0.serviceUUID })
                    .map { ($0, .fff0) }
                ?? services.first(where: { $0.uuid.uuidString.uppercased() == QNProtocol.GATTLayout.ffe0.serviceUUID })
                    .map { ($0, .ffe0) }

            guard let (service, layout) = chosen else {
                self.log("поддерживаемый сервис (FFF0/FFE0) не найден")
                self.failConnection(L("This scale does not expose a supported QN Bluetooth service (FFF0 or FFE0)."))
                return
            }

            self.detectedLayout = layout
            self.log("выбран сервис \(layout.rawValue)")
            peripheral.discoverCharacteristics(layout.characteristicUUIDs.map { CBUUID(string: $0) }, for: service)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didDiscoverCharacteristicsFor service: CBService,
                                error: Error?) {
        Task { @MainActor in
            guard peripheral === self.peripheral, let layout = self.detectedLayout else { return }
            if let error {
                self.log("ошибка поиска характеристик: \(error.localizedDescription)")
                self.failConnection(L("Scale Bluetooth characteristics are incomplete."))
                return
            }

            var notifyChar: CBCharacteristic?
            for characteristic in service.characteristics ?? [] {
                let uuid = characteristic.uuid.uuidString.uppercased()
                if uuid == layout.notifyUUID {
                    notifyChar = characteristic
                }
                if uuid == layout.commandWriteUUID {
                    self.commandWriteCharacteristic = characteristic
                }
                if uuid == layout.timeWriteUUID {
                    self.timeWriteCharacteristic = characteristic
                }
            }

            guard let notifyChar, self.commandWriteCharacteristic != nil else {
                self.log("не найдены нужные характеристики сервиса \(layout.rawValue)")
                self.failConnection(L("Scale Bluetooth characteristics are incomplete."))
                return
            }

            peripheral.setNotifyValue(true, for: notifyChar)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral,
                                didUpdateValueFor characteristic: CBCharacteristic,
                                error: Error?) {
        guard let data = characteristic.value else { return }
        Task { @MainActor in
            self.log("← \(data.hexString)")
            if let packet = QNProtocol.parse(data) { self.handle(packet) }
        }
    }
}

private extension Data {
    var hexString: String { map { String(format: "%02x", $0) }.joined(separator: " ") }
}
