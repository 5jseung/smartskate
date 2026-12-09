import CoreBluetooth
import Foundation

/// Bluetooth link to the stand's ESP32 (firmware/stand-pan).
/// Sends one byte, the pan speed (-100...100, + = turn right), 20 times a second.
/// Also receives the IR remote's buttons, which the stand passes on.
/// The stand stops by itself if it hears nothing for 300 ms, so if the app closes or
/// crashes the motor stops.
final class StandLink: NSObject, ObservableObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    static let serviceUUID = CBUUID(string: "6E400010-5A7E-4B1E-9C1D-000000000001")
    static let panUUID = CBUUID(string: "6E400011-5A7E-4B1E-9C1D-000000000001")
    static let remoteUUID = CBUUID(string: "6E400012-5A7E-4B1E-9C1D-000000000001")

    @Published private(set) var connected = false
    @Published private(set) var status = "Stand off"
    @Published private(set) var sending = 0

    /// Hold-to-turn buttons. Wins over tracking while held.
    var jog = 0
    /// Flip if the stand turns the wrong way.
    var reversed = false
    /// A remote button was pressed (called on the main thread).
    var onRemote: ((RemoteCommand) -> Void)?
    private var lastRemoteSeq: UInt8?

    private var auto = 0
    private var autoTime = Date.distantPast

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var pan: CBCharacteristic?
    private var timer: Timer?
    private var running = false

    /// Speed from tracking. Goes back to 0 if tracking stops sending (e.g. Vision got stuck).
    func setAuto(_ speed: Int) {
        auto = speed
        autoTime = Date()
    }

    func start() {
        running = true
        if let central {
            if central.state == .poweredOn { scan() }
        } else {
            central = CBCentralManager(delegate: self, queue: .main)
        }
        timer?.invalidate()
        let t = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            self?.send()
        }
        RunLoop.main.add(t, forMode: .common)   // keeps sending while you drag a slider
        timer = t
    }

    func stop() {
        jog = 0
        auto = 0
        send()
        running = false
        timer?.invalidate()
        timer = nil
        central?.stopScan()
        if let p = peripheral { central?.cancelPeripheralConnection(p) }
        peripheral = nil
        pan = nil
        connected = false
        status = "Stand off"
    }

    private func scan() {
        guard running, let central, central.state == .poweredOn else { return }
        status = "Looking for stand…"
        central.scanForPeripherals(withServices: [Self.serviceUUID])
    }

    private func send() {
        let fresh = Date().timeIntervalSince(autoTime) < 0.4
        var v = jog != 0 ? jog : (fresh ? auto : 0)
        v = max(-100, min(100, v))
        if reversed { v = -v }
        if v != sending { sending = v }
        guard let p = peripheral, let pan, p.state == .connected else { return }
        let byte = UInt8(bitPattern: Int8(v))
        p.writeValue(Data([byte]), for: pan, type: .withoutResponse)
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn: scan()
        case .poweredOff: status = "Bluetooth is off"
        case .unauthorized: status = "Bluetooth not allowed (Settings > SmartSkate)"
        default: status = "Bluetooth not ready"
        }
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        central.stopScan()
        self.peripheral = peripheral
        peripheral.delegate = self
        status = "Connecting…"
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
        pan = nil
        connected = false
        if running {
            status = "Stand disconnected"
            scan()
        }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else { return }
        peripheral.discoverCharacteristics([Self.panUUID, Self.remoteUUID], for: service)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        pan = service.characteristics?.first { $0.uuid == Self.panUUID }
        if let remote = service.characteristics?.first(where: { $0.uuid == Self.remoteUUID }) {
            lastRemoteSeq = nil
            peripheral.setNotifyValue(true, for: remote)
        }
        if pan != nil {
            connected = true
            status = "Stand connected"
        }
    }

    /// Remote button: 2 bytes, the command code and a counter (so a press that arrives twice counts once).
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == Self.remoteUUID,
              let data = characteristic.value, data.count >= 2 else { return }
        let bytes = [UInt8](data)
        if bytes[1] == lastRemoteSeq { return }
        lastRemoteSeq = bytes[1]
        if let command = RemoteCommand(code: bytes[0]) { onRemote?(command) }
    }
}
