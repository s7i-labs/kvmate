import Dispatch
import FakeAMT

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
print("A fake AMT is running on 127.0.0.1, \(isPlain ? "not encrypted" : "encrypted").")
print("Sign in with:")
print("  user name  \(FakeAMT.username)")
print("  password   \(FakeAMT.password)")
print("Press Control-C to stop it.")
dispatchMain()
