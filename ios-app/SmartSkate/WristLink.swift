import CoreBluetooth
import Foundation

/// What a wristband button press means.
///   A: play/pause      | hold = Mark
///   B: repeat section  | hold = previous section
///   C: next section    | hold = restart song
enum WristCommand {
    case playPause, mark, repeatSection, previousSection, nextSection, restartSong

    init?(button: UInt8, long: Bool) {
        switch (button, long) {
        case (0, false): self = .playPause
        case (0, true): self = .mark
        case (1, false): self = .repeatSection
        case (1, true): self = .previousSection
        case (2, false): self = .nextSection
        case (2, true): self = .restartSong
        default: return nil
        }
    }
}

/// Listens for button presses from the wristband (firmware/wrist-buttons) over Bluetooth.
/// Each press arrives as 3 bytes: button (0-2), long (0/1), a counter.
/// The counter lets us ignore a press that arrives twice.
final class WristLink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let serviceUUID = CBUUID(string: "6E400020-5A7E-4B1E-9C1D-000000000001")
    static let buttonUUID = CBUUID(string: "6E400021-5A7E-4B1E-9C1D-000000000001")

    @Published private(set) var connected = false
    @Published private(set) var status = "Wrist off"

    var onCommand: ((WristCommand) -> Void)?

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var running = false
    private var lastSequence: UInt8?

    func start() {
        running = true
        if let central {
            if central.state == .poweredOn { scan() }
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
    }

    func stop() {
        running = false
        central?.stopScan()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        connected = false
        status = "Wrist off"
    }

    private func scan() {
        guard running, let central, central.state == .poweredOn else { return }
        status = "Looking for wristband…"
        central.scanForPeripherals(withServices: [Self.serviceUUID])
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if central.state == .poweredOn { scan() }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        status = "Connecting wristband…"
        central.connect(peripheral)
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        peripheral.discoverServices([Self.serviceUUID])
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        self.peripheral = nil
        scan()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        self.peripheral = nil
        connected = false
        if running {
            status = "Wristband disconnected"
            scan()
        }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else { return }
        peripheral.discoverCharacteristics([Self.buttonUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let c = service.characteristics?.first(where: { $0.uuid == Self.buttonUUID }) else { return }
        peripheral.setNotifyValue(true, for: c)
        lastSequence = nil
        connected = true
        status = "Wrist connected"
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard let data = characteristic.value, data.count >= 3 else { return }
        let bytes = [UInt8](data)
        if bytes[2] == lastSequence { return }
        lastSequence = bytes[2]
        if let command = WristCommand(button: bytes[0], long: bytes[1] == 1) {
            onCommand?(command)
        }
    }
}
