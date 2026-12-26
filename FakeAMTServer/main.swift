import Dispatch
import FakeAMT
import Foundation

// The ports are fixed in AMT, so the app finds this at 127.0.0.1
let isPlain = CommandLine.arguments.contains("--plain")
let wantsConsent = CommandLine.arguments.contains("--consent")
let amt =
  isPlain
  ? try FakeAMT(httpPort: 16992, redirectionPort: 16994)
  : try FakeAMT(httpPort: 16993, redirectionPort: 16995, identity: try FakeIdentity.make())
if wantsConsent {
  amt.withState { $0.objects["IPS_OptInService"] = [("OptInRequired", "1"), ("OptInState", "0")] }
  print("The code on its display is \(FakeAMT.consentCode).")
}
// Such as --size 3840x2160. --small holds no larger picture than AMT before 16.1 does.
let arguments = CommandLine.arguments
if let index = arguments.firstIndex(of: "--size"), index + 1 < arguments.count {
  let size = arguments[index + 1].split(separator: "x").compactMap { Int($0) }
  if size.count == 2, size.allSatisfy({ (64...8192).contains($0) }) {
    amt.withState { $0.screenSize = (size[0], size[1]) }
  } else {
    print("--size needs a width and height, such as 3840x2160.")
  }
}
if arguments.contains("--small") {
  amt.withState {
    $0.pictureLimit = 9_216_000
    $0.version = "15.0.45"
  }
}
// A real computer behind it, in QEMU
var machine: QEMU?
if arguments.contains("--computer") {
  func value(_ name: String) -> String? {
    arguments.firstIndex(of: name).flatMap {
      arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil
    }
  }
  var options = QEMU.Options(disk: value("--disk"), disc: value("--disc"))
  options.drive = { amt.withState { $0.drive } }
  if value("--size") != nil { options.size = amt.withState { $0.screenSize } }
  do {
    let new = try QEMU(
      folder: URL(filePath: "build/computer"), options: options,
      onPower: { amt.powerChanged(isOn: $0) }, onText: { amt.sendToConsoles($0) })
    machine = new
    amt.withState {
      $0.machine = new
      // It has one display, and nothing for Windows to repair
      $0.objects["IPS_ScreenSettingData"] = [("IsActive", "true")]
      $0.objects["AMT_BootCapabilities"] = [
        ("BIOSSetup", "true"), ("ForcePXEBoot", "true"), ("SOL", "true"), ("IDER", "true"),
      ]
    }
    new.perform(.on(.usual))
  } catch {
    print(error.localizedDescription)
    exit(1)
  }
}
print("A fake AMT is running on 127.0.0.1, \(isPlain ? "not encrypted" : "encrypted").")
print("Sign in with:")
print("  user name  \(FakeAMT.username)")
print("  password   \(FakeAMT.password)")
print("Press Control-C to stop it.")
dispatchMain()
