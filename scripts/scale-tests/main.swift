import Foundation
import CoreBluetooth

// Проверки обмена с весами (см. scripts/scale-tests.sh). Кадры весов на FFE0 —
// из обращений №1 и №2 на GitHub, MAC везде вымышленный.

@MainActor var failures = 0
@MainActor var checks = 0

@MainActor func check(_ ok: Bool, _ what: String, _ detail: @autoclosure () -> String = "") {
    checks += 1
    if !ok {
        failures += 1
        let d = detail()
        print("❌ \(what)\(d.isEmpty ? "" : " — \(d)")")
    }
}

func hex(_ s: String) -> Data { Data(s.split(separator: " ").map { UInt8($0, radix: 16)! }) }

/// Делегаты зовут ScaleManager через Task, поэтому циклу надо дать покрутиться.
@MainActor func settle(_ seconds: TimeInterval = 0.05) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }

let hello = Data([0x12, 0x0f, 0x15, 0x33, 0x22, 0x11, 0xcc, 0xbb, 0xaa, 0x38, 0x01, 0x38, 0x01, 0x11])
let helloFrame = QNProtocol.framed([UInt8](hello))
let accepted = hex("14 0b 15 00 00 01 00 00 00 00 35")
let unstable = hex("10 0b 15 1f 40 00 00 00 00 00 8f")
let stable = hex("10 0b 15 1f 40 01 01 f4 01 e0 66")

/// Весы: набор сервисов и поведение после подписки.
@MainActor
final class Scale {
    enum Mood { case healthy, chatty, silent }

    let peripheral = FakePeripheral.make()
    private(set) var writes: [(to: String, data: Data, type: CBCharacteristicWriteType)] = []
    private(set) var subscribed: [String] = []
    private var chars: [String: CBMutableCharacteristic] = [:]
    private let notify: String

    init(services: [String], mood: Mood = .healthy) {
        let wr: CBCharacteristicProperties = [.write, .writeWithoutResponse]
        let tables: [String: [(String, CBCharacteristicProperties)]] = [
            "FFF0": [("FFF1", .notify), ("FFF2", .write)],
            "FFE0": [("FFE1", .notify), ("FFE2", .indicate), ("FFE3", wr), ("FFE4", wr), ("FFE5", wr)],
        ]
        notify = services.contains("FFF0") ? "FFF1" : "FFE1"
        peripheral.onDiscoverServices = { [unowned self] asked in
            self.peripheral.foundServices = asked.map(\.uuidString).filter(services.contains).map { id in
                let s = CBMutableService(type: CBUUID(string: id), primary: true)
                s.characteristics = tables[id]!.map { uuid, props in
                    let c = CBMutableCharacteristic(type: CBUUID(string: uuid), properties: props,
                                                    value: nil, permissions: [])
                    self.chars[uuid] = c
                    return c
                }
                return s
            }
            self.peripheral.delegate?.peripheral?(self.peripheral, didDiscoverServices: nil)
        }
        peripheral.onDiscoverCharacteristics = { [unowned self] service in
            self.peripheral.delegate?.peripheral?(self.peripheral, didDiscoverCharacteristicsFor: service, error: nil)
        }
        peripheral.onNotify = { [unowned self] c in
            self.subscribed.append(c.uuid.uuidString)
            guard c.uuid.uuidString == self.notify, mood != .silent else { return }
            for _ in 0..<(mood == .chatty ? 4 : 1) { self.say(helloFrame) }
        }
        peripheral.onWrite = { [unowned self] data, c, type in
            self.writes.append((c.uuid.uuidString, data, type))
            switch data.first {
            case 0x02: self.say(accepted)
            case 0x20: [unstable, stable, stable].forEach { self.say($0) }
            default: break
            }
        }
    }

    func say(_ data: Data, on uuid: String? = nil) {
        guard let c = chars[uuid ?? notify] else { return }
        c.value = data
        peripheral.delegate?.peripheral?(peripheral, didUpdateValueFor: c, error: nil)
    }
}

/// Приложение с поддельным радио, где в эфире одни-единственные весы.
@MainActor
final class Phone {
    let central = FakeCentral.make()
    let manager: ScaleManager
    private(set) var connects = 0
    private(set) var readings: [QNProtocol.Reading] = []
    private(set) var remembered: [String] = []

    init(_ scale: Scale, reachable: Bool = true) {
        manager = ScaleManager(central: central, handshakeTimeout: 0.3)
        central.onConnect = { [unowned self] p in
            self.connects += 1
            if reachable { self.manager.centralManager(self.central, didConnect: p) }
        }
        central.onCancel = { [unowned self] p in
            self.manager.centralManager(self.central, didDisconnectPeripheral: p, error: nil)
        }
        manager.onStableReading = { [unowned self] in self.readings.append($0) }
        manager.onScaleRemembered = { [unowned self] id, _ in self.remembered.append(id) }
    }

    /// Весы проснулись: реклама доходит, только если приложение слушает.
    func hear(_ scale: Scale) {
        guard central.scanning else { return }
        manager.centralManager(central, didDiscover: scale.peripheral,
                               advertisementData: [CBAdvertisementDataLocalNameKey: "QN-Scale"], rssi: -60)
        settle()
    }

    func pair(_ scale: Scale) {
        manager.startPairing()
        hear(scale)
        manager.confirmPairing()
        settle()
    }
}

// MARK: Весы на FFE0 — обмен из обращения №1

@MainActor func newLayout() {
    do {
        let scale = Scale(services: ["FFE0"]), phone = Phone(scale)
        phone.pair(scale)
        check(scale.writes.map(\.to) == ["FFE3", "FFE4", "FFE3"], "FFE0: адреса команд", "\(scale.writes.map(\.to))")
        check(scale.writes.map { $0.data.first! } == [0x13, 0x02, 0x20], "FFE0: порядок команд")
        check(scale.writes.first?.data == hex("13 09 15 01 10 00 00 00 42"), "FFE0: кадр единиц байт в байт")
        check(scale.writes.allSatisfy { $0.type == .withResponse }, "FFE0: запись с подтверждением")
        check(scale.subscribed == ["FFE1", "FFE2"], "FFE0: подписки", "\(scale.subscribed)")
        check(phone.readings == [.init(weightKg: 80, isStable: true, impedance1: 500, impedance2: 480)],
              "FFE0: одно измерение 80,00 кг", "\(phone.readings)")
        check(phone.manager.handshake.allDone, "FFE0: все шаги отмечены")
        check(phone.manager.layout == .ffe0, "FFE0: раскладка определена")
        check(phone.manager.scaleMAC == "aa:bb:cc:11:22:33", "FFE0: MAC", phone.manager.scaleMAC ?? "nil")
        check(phone.remembered == [scale.peripheral.identifier.uuidString], "FFE0: весы запомнены")

        // Данные читаем только с основного канала.
        scale.say(QNProtocol.framed([0x10, 0x0b, 0x15, 0x27, 0x10, 0, 0, 0, 0, 0]), on: "FFE2")
        settle()
        check(phone.manager.liveWeightKg == 80, "FFE2 за вес не принимается")
    }
}

// MARK: Прежние весы на FFF0

@MainActor func oldLayout() {
    do {
        let scale = Scale(services: ["FFF0"]), phone = Phone(scale)
        phone.manager.startSearching()
        phone.hear(scale)
        check(scale.writes.map(\.to) == ["FFF2", "FFF2", "FFF2"], "FFF0: всё идёт в FFF2", "\(scale.writes.map(\.to))")
        check(scale.writes.allSatisfy { $0.type == .withResponse }, "FFF0: запись с подтверждением")
        check(scale.subscribed == ["FFF1"], "FFF0: подписка одна")
        check(phone.readings.count == 1, "FFF0: измерение одно", "\(phone.readings.count)")
        check(phone.remembered == [scale.peripheral.identifier.uuidString], "FFF0: весы запомнены без шторки")

        // Весы заснули — приложение слушает дальше и ловит следующее взвешивание.
        phone.manager.centralManager(phone.central, didDisconnectPeripheral: scale.peripheral, error: nil)
        settle()
        check(phone.central.scanning && phone.manager.failure == nil, "FFF0: после сна ищем снова")
        phone.hear(scale)
        check(phone.readings.count == 2, "FFF0: второе взвешивание", "\(phone.readings.count)")
    }

    do {
        let scale = Scale(services: ["FFE0", "FFF0"]), phone = Phone(scale)
        phone.pair(scale)
        check(phone.manager.layout == .fff0, "Оба сервиса сразу: выбираем FFF0")
    }
}

// MARK: 226F повторяет приветствие, пока не ответят (обращение №2)

@MainActor func repeatedHello() {
    do {
        let scale = Scale(services: ["FFE0"], mood: .chatty), phone = Phone(scale)
        phone.pair(scale)
        check(scale.writes.filter { $0.data.first == 0x13 }.count == 1, "На повторное приветствие отвечаем один раз")
        check(phone.manager.state == .finished, "Повторное приветствие не сбивает состояние", "\(phone.manager.state)")
    }
}

// MARK: Срывы

@MainActor func breakdowns() {
    do {
        let scale = Scale(services: []), phone = Phone(scale)
        phone.manager.knownScaleID = "прежние"
        phone.pair(scale)
        check(phone.manager.failure == .unsupported, "Чужой протокол: говорим сразу", "\(String(describing: phone.manager.failure))")
        check(phone.remembered.isEmpty && phone.manager.knownScaleID == "прежние", "Чужой протокол: прежние весы не затёрты")
        check(!phone.central.scanning, "Чужой протокол: ждём решения человека")
        phone.manager.startSearching()
        check(phone.manager.failure == .unsupported, "Возврат в приложение не прячет сообщение")

        phone.manager.knownScaleID = nil
        phone.manager.cancelPairing()
        check(phone.central.scanning && phone.manager.failure == nil, "Шторку закрыли — поиск продолжается")
        phone.hear(scale)
        check(phone.connects == 1, "К неподдерживаемым сами не возвращаемся", "\(phone.connects)")
    }

    for (what, scale, reachable) in [("весы молчат", Scale(services: ["FFE0"], mood: .silent), true),
                                     ("весы не отвечают на подключение", Scale(services: ["FFE0"]), false)] {
        let phone = Phone(scale, reachable: reachable)
        phone.pair(scale)
        check(phone.manager.failure == nil, "\(what): до срока ждём")
        settle(0.4)
        check(phone.manager.failure == .noAnswer, "\(what): по сроку сообщаем")
        phone.manager.startPairing()
        check(phone.manager.failure == nil && phone.central.scanning, "\(what): «Искать снова» работает")
    }

    do {
        let scale = Scale(services: ["FFE0"], mood: .silent), phone = Phone(scale)
        phone.manager.startSearching()
        phone.hear(scale)
        settle(0.4)
        check(phone.manager.failure == nil && phone.central.scanning, "Без шторки срыв молча возвращает к поиску")
    }

    // Весы уснули раньше, чем телефон дозвонился, а потом на них встали снова.
    do {
        let asleep = Scale(services: ["FFE0"]), phone = Phone(asleep, reachable: false)
        phone.manager.startSearching()
        phone.hear(asleep)
        settle(0.4)
        phone.central.onConnect = { [unowned phone] p in
            phone.manager.centralManager(phone.central, didConnect: p)
        }
        phone.hear(asleep)
        check(phone.readings.count == 1, "Уснули до подключения: следующее взвешивание ловим без перезапуска")
    }

    do {
        let scale = Scale(services: ["FFE0"], mood: .silent), phone = Phone(scale)
        phone.pair(scale)
        phone.manager.centralManager(phone.central, didDisconnectPeripheral: scale.peripheral, error: nil)
        settle()
        check(phone.manager.failure == .noAnswer, "Весы отключились на полпути: сообщаем")
    }

    do {
        let scale = Scale(services: ["FFE0"], mood: .silent), phone = Phone(scale)
        phone.pair(scale)
        phone.manager.cancelPairing()
        settle(0.4)
        check(phone.manager.failure == nil && phone.central.scanning, "Шторку закрыли до срыва: поиск не встаёт")
    }

    do {
        let scale = Scale(services: ["FFE0"]), phone = Phone(scale)
        phone.pair(scale)
        settle(0.5)
        check(phone.manager.state == .finished && phone.manager.failure == nil, "После удачи сторож молчит")
    }
}

MainActor.assumeIsolated {
    newLayout()
    oldLayout()
    repeatedHello()
    breakdowns()
    print(failures == 0 ? "✅ Весы: \(checks) проверок" : "Провалено \(failures) из \(checks)")
    exit(failures == 0 ? 0 : 1)
}
