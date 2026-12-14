import Foundation

@main struct PrinterCheck {
  static func main() {
    func make(_ id: String, _ paused: Bool = false, _ preferred: Bool = false) -> Printer {
      Printer(
        id: id, name: id, isDefault: preferred, paused: paused, accepting: true,
        reportedOffline: false, network: true)
    }
    let hp = make("HP_Smart_Tank_510_series")
    let other = make("Other")
    let stopped = make("Paused", true, true)
    let list = [stopped, other, hp]
    precondition(Printer.preferred(list, saved: "") == hp.id)
    precondition(Printer.preferred(list, saved: other.id) == other.id)
    precondition(Printer.preferred([stopped, other], saved: "") == other.id)
    precondition(Printer.preferred([other], saved: hp.id) == hp.id)
    precondition(Printer.preferred([], saved: "").isEmpty)
    precondition(!stopped.available && hp.available)
    precondition(
      DeviceState(3) == .ready && DeviceState(4) == .printing && DeviceState(5) == .stopped)
    precondition(
      DeviceState(6) == .refusing && DeviceState(0) == .unknown && DeviceState(-1) == .unreachable)
    print("PASS 队列优先级、记忆选择、队列移除与 IPP 状态")
    guard CommandLine.arguments.contains("--live") else { return }
    let printers = PrinterService.list()
    for p in printers {
      print(p.id, p.name, p.queueStatus, "default", p.isDefault, "IPP", p.network)
    }
    let id = Printer.preferred(printers, saved: "")
    if let p = printers.first(where: { $0.id == id }) {
      print("selected", p.title, PrinterService.probe(p).label)
    }
  }
}
