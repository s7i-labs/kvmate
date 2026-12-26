import FakeAMT
import Foundation
import Network

/// A computer in QEMU: real firmware, screen, keyboard, mouse, serial port and power. It runs ARM
/// software, since that's what this Mac can run at full speed.
final class QEMU: Machine, @unchecked Sendable {
  struct Options {
    var disk: String?
    var disc: String?
    var size = (width: 1280, height: 800)
    /// The drive that the app offers
    var drive: @Sendable () -> FakeDrive? = { nil }
  }

  struct Problem: LocalizedError {
    let errorDescription: String?
  }

  /// Everything runs on it except reading the picture
  private let queue = DispatchQueue(label: "qemu")
  private let program: URL
  private let firmware: URL
  private let folder: URL
  private let options: Options
  /// It turned on or off
  private let onPower: @Sendable (Bool) -> Void
  private let onText: @Sendable ([UInt8]) -> Void

  private var process: Process?
  private var display: DisplayClient?
  private var serial: SocketClient?
  private var control: SocketClient?
  private var disc: BlockServer?
  private var nextStart: MachinePower.Start?

  private let lock = NSLock()
  private var shown: MachinePicture?
  var picture: MachinePicture? { lock.withLock { shown } }

  /// - Parameter folder: for its settings and sockets. The path has to be short.
  init(
    folder: URL, options: Options, onPower: @escaping @Sendable (Bool) -> Void,
    onText: @escaping @Sendable ([UInt8]) -> Void
  ) throws {
    let folders = (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":")
    guard
      let program = folders.map({ URL(filePath: "\($0)/qemu-system-aarch64") })
        .first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
    else {
      throw Problem(errorDescription: "QEMU isn't here. Start this with: just computer")
    }
    self.program = program.resolvingSymlinksInPath()
    firmware = self.program.deletingLastPathComponent().deletingLastPathComponent()
      .appending(path: "share/qemu")
    (self.folder, self.options, self.onPower, self.onText) = (folder, options, onPower, onText)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let settings = folder.appending(path: "firmware-settings.fd")
    if !FileManager.default.fileExists(atPath: settings.path) {
      try Data(contentsOf: firmware.appending(path: "edk2-arm-vars.fd")).write(to: settings)
    }
  }

  // MARK: Power

  func perform(_ change: MachinePower) {
    queue.async { [self] in
      switch change {
      case .on(let start): if process == nil { launch(start) }
      case .restart(let start): stop(thenStart: start)
      case .off: stop(thenStart: nil)
      case .shutDown, .restartProperly:
        nextStart = change == .shutDown ? nil : .usual
        control?.send(Array("{\"execute\":\"system_powerdown\"}\n".utf8))
      }
    }
  }

  private func stop(thenStart start: MachinePower.Start?) {
    guard let process else {
      if let start { launch(start) }
      return
    }
    nextStart = start
    process.terminate()
  }

  private func launch(_ start: MachinePower.Start) {
    let sockets = ["display", "serial", "control"].map { folder.appending(path: $0).path }
    for socket in sockets { try? FileManager.default.removeItem(atPath: socket) }
    disc?.stop()
    disc = nil
    if start == .image, let drive = options.drive(), let size = drive.size() {
      print("Starting from a disk image of \(size) bytes")
      disc = try? BlockServer(path: folder.appending(path: "image").path, size: size) {
        drive.read(at: $0, count: $1)
      }
    }
    let new = Process()
    new.executableURL = program
    new.currentDirectoryURL = folder
    new.standardInput = FileHandle.nullDevice
    new.arguments = arguments(start)
    new.terminationHandler = { [weak self] _ in
      guard let self else { return }
      queue.async { self.ended() }
    }
    do { try new.run() } catch {
      print("QEMU didn't start: \(error.localizedDescription)")
      return
    }
    process = new
    onPower(true)

    display = DisplayClient(path: sockets[0], queue: queue) { [weak self] picture in
      guard let self else { return }
      lock.withLock { shown = picture }
    }
    let onText = onText
    serial = SocketClient(path: sockets[1], queue: queue) { onText($0) }
    control = SocketClient(path: sockets[2], queue: queue) { _ in }
    control?.send(Array("{\"execute\":\"qmp_capabilities\"}\n".utf8))
    if start == .setup || start == .textSetup { openSetup(asText: start == .textSetup, tries: 40) }
  }

  private func arguments(_ start: MachinePower.Start) -> [String] {
    func order(_ usual: Int, onNetwork: Int) -> Int { start == .network ? onNetwork : usual }
    var arguments = [
      "-name", "KVMate test computer", "-machine", "virt", "-accel", "hvf", "-cpu", "host",
      "-smp", "4", "-m", "2048", "-run-with", "exit-with-parent=on", "-no-user-config",
      "-drive",
      "if=pflash,format=raw,readonly=on,file=\(firmware.path)/edk2-aarch64-code.fd",
      "-drive", "if=pflash,format=raw,file=firmware-settings.fd",
      "-device", "virtio-gpu-pci,xres=\(options.size.width),yres=\(options.size.height)",
      "-device", "qemu-xhci", "-device", "usb-kbd", "-device", "usb-tablet",
      "-netdev", "user,id=net",
      "-device", "virtio-net-pci,netdev=net,bootindex=\(order(3, onNetwork: 0))",
      "-display", "none", "-vnc", "unix:display", "-serial", "unix:serial,server=on,wait=off",
      "-qmp", "unix:control,server=on,wait=off",
    ]
    // QEMU reads a doubled comma as one
    func file(_ path: String) -> String {
      URL(filePath: path).standardizedFileURL.path.replacing(",", with: ",,")
    }
    // Without a drive, it starts as usual
    if start == .image, disc != nil {
      // Read over AMT's drive as QEMU asks for it
      arguments += [
        "-drive", "if=none,id=image,media=cdrom,readonly=on,format=raw,file=nbd:unix:image",
        "-device", "usb-storage,drive=image,bootindex=0",
      ]
    }
    if let disc = options.disc {
      arguments += [
        "-drive", "if=none,id=disc,media=cdrom,readonly=on,file=\(file(disc))",
        "-device", "usb-storage,drive=disc,bootindex=2",
      ]
    }
    if let disk = options.disk {
      // Changes are kept in memory only, so the file stays as it is
      arguments += [
        "-drive", "if=none,id=disk,snapshot=on,file=\(file(disk))",
        "-device", "virtio-blk-pci,drive=disk,bootindex=1",
      ]
    }
    return arguments
  }

  /// The firmware opens its setup when it sees Escape at the right moment
  private func openSetup(asText: Bool, tries: Int) {
    let current = process
    queue.asyncAfter(deadline: .now() + 0.15) { [self] in
      guard tries > 0, let current, process === current else { return }
      if asText {
        serial?.send([0x1B])
      } else {
        display?.send(key: 0xFF1B, down: true)
        display?.send(key: 0xFF1B, down: false)
      }
      openSetup(asText: asText, tries: tries - 1)
    }
  }

  private func ended() {
    display?.stop()
    serial?.stop()
    control?.stop()
    (display, serial, control, process) = (nil, nil, nil, nil)
    lock.withLock { shown = nil }
    let start = nextStart
    nextStart = nil
    if let start { launch(start) } else { onPower(false) }
  }

  // MARK: Input

  func send(key: UInt32, down: Bool) {
    queue.async { [self] in
      let shift: UInt32 = 0xFFE1
      if key == shift || key == shift + 1 { shiftIsDown = down }
      // AMT presses Shift itself for characters that need it, and QEMU leaves that to the viewer
      let needsShift = down && !shiftIsDown && Self.shifted.contains(key)
      if needsShift { display?.send(key: shift, down: true) }
      display?.send(key: key, down: down)
      if needsShift { display?.send(key: shift, down: false) }
    }
  }

  private var shiftIsDown = false
  private static let shifted = Set(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZ~!@#$%^&*()_+{}|:\"<>?".unicodeScalars.map(\.value))

  func movePointer(x: Int, y: Int, buttons: UInt8) {
    queue.async { [self] in display?.movePointer(x: x, y: y, buttons: buttons) }
  }

  func write(_ bytes: [UInt8]) { queue.async { [self] in serial?.send(bytes) } }
}

/// A connection to one of QEMU's sockets, tried again until QEMU has made it
class SocketClient: @unchecked Sendable {
  private let path: String
  private let queue: DispatchQueue
  private var connection: NWConnection?
  private var waiting: [UInt8] = []
  private var isReady = false
  private var isStopped = false
  var onData: ([UInt8]) -> Void

  init(path: String, queue: DispatchQueue, onData: @escaping ([UInt8]) -> Void) {
    (self.path, self.queue, self.onData) = (path, queue, onData)
    open()
  }

  private func open() {
    guard !isStopped else { return }
    guard FileManager.default.fileExists(atPath: path) else { return tryAgain() }
    let new = NWConnection(to: .unix(path: path), using: .tcp)
    connection = new
    new.stateUpdateHandler = { [weak self] state in
      guard let self, connection === new else { return }
      switch state {
      case .ready:
        isReady = true
        if !waiting.isEmpty { send(waiting) }
        waiting = []
        receive(new)
      case .failed, .waiting:
        new.cancel()
        if !isReady { tryAgain() }
      default: break
      }
    }
    new.start(queue: queue)
  }

  private func tryAgain() {
    queue.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.open() }
  }

  private func receive(_ connection: NWConnection) {
    connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) {
      [weak self] data, _, end, error in
      guard let self, !isStopped else { return }
      if let data { onData(Array(data)) }
      if !end, error == nil { receive(connection) }
    }
  }

  func send(_ bytes: [UInt8]) {
    guard isReady else {
      waiting += bytes
      return
    }
    connection?.send(content: Data(bytes), completion: .idempotent)
  }

  func stop() {
    isStopped = true
    connection?.cancel()
  }
}

/// Reads QEMU's display over VNC (RFB 3.8, unencrypted, on a socket in this Mac's own files)
final class DisplayClient: @unchecked Sendable {
  private enum Stage {
    case version, security, result, start, message
    case rectangles(Int)
  }

  private var stage = Stage.version
  private var buffer: [UInt8] = []
  private var picture = MachinePicture(width: 1, height: 1)
  private var isOpen = false
  private var socket: SocketClient?
  private let onPicture: (MachinePicture) -> Void

  init(path: String, queue: DispatchQueue, onPicture: @escaping (MachinePicture) -> Void) {
    self.onPicture = onPicture
    socket = SocketClient(path: path, queue: queue) { [weak self] in self?.receive($0) }
  }

  func stop() { socket?.stop() }

  func send(key: UInt32, down: Bool) {
    guard isOpen else { return }
    socket?.send([4, down ? 1 : 0, 0, 0] + pair(Int(key >> 16)) + pair(Int(key & 0xFFFF)))
  }

  func movePointer(x: Int, y: Int, buttons: UInt8) {
    guard isOpen else { return }
    socket?.send([5, buttons] + pair(x) + pair(y))
  }

  private func pair(_ value: Int) -> [UInt8] { [UInt8(value >> 8 & 255), UInt8(value & 255)] }
  private func number(_ offset: Int) -> Int { Int(buffer[offset]) << 8 | Int(buffer[offset + 1]) }

  private func receive(_ bytes: [UInt8]) {
    buffer += bytes
    while let size = step(), size > 0 { buffer.removeFirst(size) }
  }

  /// Handles one message and returns its size, or nil until all of it is here
  private func step() -> Int? {
    switch stage {
    case .version:
      guard buffer.count >= 12 else { return nil }
      socket?.send(Array("RFB 003.008\n".utf8))
      stage = .security
      return 12
    case .security:
      guard let count = buffer.first, buffer.count > Int(count) else { return nil }
      socket?.send([1])
      stage = .result
      return 1 + Int(count)
    case .result:
      guard buffer.count >= 4 else { return nil }
      socket?.send([1])
      stage = .start
      return 4
    case .start:
      guard buffer.count >= 24 else { return nil }
      let size = 24 + number(20) << 16 + number(22)
      guard buffer.count >= size else { return nil }
      picture = MachinePicture(width: number(0), height: number(2))
      // RGB565, plain rectangles, and changes of size
      socket?.send([0, 0, 0, 0, 16, 16, 0, 1, 0, 31, 0, 63, 0, 31, 11, 5, 0, 0, 0, 0])
      socket?.send([2, 0, 0, 2, 0, 0, 0, 0, 255, 255, 255, 33])
      isOpen = true
      request(everything: true)
      stage = .message
      return size
    case .message:
      switch buffer.first {
      case 0:
        guard buffer.count >= 4 else { return nil }
        stage = .rectangles(number(2))
        finish()
        return 4
      case 2: return 1
      case 3:
        guard buffer.count >= 8 else { return nil }
        let size = 8 + number(4) << 16 + number(6)
        return buffer.count >= size ? size : nil
      case nil: return nil
      default:
        print("QEMU's display sent something unknown")
        socket?.stop()
        return nil
      }
    case .rectangles(let left):
      guard buffer.count >= 12 else { return nil }
      let (x, y, width, height) = (number(0), number(2), number(4), number(6))
      var size = 12
      if number(8) == 0 {
        size += width * height * 2
        guard buffer.count >= size else { return nil }
        guard x + width <= picture.width, y + height <= picture.height else {
          socket?.stop()
          return nil
        }
        draw(x, y, width, height)
      } else {
        picture = MachinePicture(width: width, height: height)
      }
      stage = .rectangles(left - 1)
      finish()
      return size
    }
  }

  private func draw(_ x: Int, _ y: Int, _ width: Int, _ height: Int) {
    buffer.withUnsafeBufferPointer { source in
      picture.pixels.withUnsafeMutableBufferPointer { [stride = picture.width] target in
        for row in 0..<height {
          for column in 0..<width {
            let place = 12 + (row * width + column) * 2
            target[(y + row) * stride + x + column] =
              UInt16(source[place]) | UInt16(source[place + 1]) << 8
          }
        }
      }
    }
  }

  /// After the last rectangle, shows the picture and asks for the next changes
  private func finish() {
    guard case .rectangles(let left) = stage, left <= 0 else { return }
    stage = .message
    onPicture(picture)
    request(everything: false)
  }

  private func request(everything: Bool) {
    socket?.send(
      [3, everything ? 0 : 1, 0, 0, 0, 0] + pair(picture.width) + pair(picture.height))
  }
}
