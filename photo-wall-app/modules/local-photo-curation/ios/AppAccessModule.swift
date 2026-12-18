import ExpoModulesCore
import CoreBluetooth
import CoreTelephony
import Network

// This manager never scans, pairs or disconnects the provisioning manager.
// All mutable state is confined to main, including Network framework callbacks.
private final class AppAccessMonitor: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
  static let shared = AppAccessMonitor()
  private var bluetooth: CBCentralManager?
  private let cellular = CTCellularData()
  private let network = NWPathMonitor()
  private var networkState = "unknown"

  override init() {
    super.init()
    network.pathUpdateHandler = { [weak self] path in
      DispatchQueue.main.async {
        self?.networkState = path.status == .satisfied ? "available" : "unavailable"
      }
    }
    network.start(queue: DispatchQueue(label: "echo.access.network"))
  }

  func centralManagerDidUpdateState(_ central: CBCentralManager) {}

  func snapshot(checkBluetooth: Bool = true) -> [String: String] {
    dispatchPrecondition(condition: .onQueue(.main))
    // Status reads must never request consent. The provisioning manager is
    // created by the explicit Connect Device action and owns the first prompt.
    if checkBluetooth && CBManager.authorization == .allowedAlways && bluetooth == nil {
      bluetooth = CBCentralManager(delegate: self, queue: .main,
        options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }
    let authorization: String
    switch CBManager.authorization {
    case .allowedAlways: authorization = "allowed"
    case .denied: authorization = "denied"
    case .restricted: authorization = "restricted"
    default: authorization = "unknown"
    }
    let power: String
    switch bluetooth?.state {
    case .poweredOn: power = "on"
    case .poweredOff: power = "off"
    case .unsupported: power = "unsupported"
    default: power = "unknown"
    }
    let data: String
    switch cellular.restrictedState {
    case .restricted: data = "restricted"
    case .notRestricted: data = "allowed"
    default: data = "unknown"
    }
    return ["bluetooth": authorization, "power": power,
            "cellular": data, "network": networkState]
  }
}

public final class AppAccessModule: Module {
  public func definition() -> ModuleDefinition {
    Name("AppAccess")
    AsyncFunction("getNetworkStatusAsync") { () -> [String: String] in
      AppAccessMonitor.shared.snapshot(checkBluetooth: false)
    }.runOnQueue(.main)
    AsyncFunction("getStatusAsync") { () -> [String: String] in
      AppAccessMonitor.shared.snapshot()
    }.runOnQueue(.main)
  }
}
