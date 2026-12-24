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
print("A fake AMT is running on 127.0.0.1, \(isPlain ? "not encrypted" : "encrypted").")
print("Sign in with:")
print("  user name  \(FakeAMT.username)")
print("  password   \(FakeAMT.password)")
print("Press Control-C to stop it.")
dispatchMain()
