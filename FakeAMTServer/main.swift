import Dispatch
import FakeAMT

// The ports are fixed in AMT, so the app finds this at 127.0.0.1
let amt = try FakeAMT(httpPort: 16992, redirectionPort: 16994)
print("A fake AMT is running on 127.0.0.1. Sign in with:")
print("  user name  \(FakeAMT.username)")
print("  password   \(FakeAMT.password)")
print("Press Control-C to stop it.")
dispatchMain()
