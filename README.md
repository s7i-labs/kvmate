# AMT Remote

A Mac app to manage the homelab server through Intel AMT: see its state, see and control its
screen, and turn it on, off or restart it, even when NixOS or its network doesn't work.

It talks straight to AMT with Apple's own frameworks. There is no relay and no other dependency.

## Install

On a Mac with Xcode:

```bash
bazel run -c opt //apps/amt-remote:install
```

This builds the app, signs it with your Apple Development certificate and copies it to
`~/Applications`. Run it again to update. Without a certificate it is signed ad hoc, and the
Keychain asks again after every update.

## Use

1. Enter the server's address and the AMT user name and password. The
   password can stay in the Mac's Keychain, and is stored nowhere else.
2. **Open Remote Screen** shows the screen. The first time, macOS asks to allow access to the
   local network.
3. With two displays connected, AMT may first ask which one to show: F1 switches, and Enter
   accepts.

| To do this                         | Use                                                                   |
| ---------------------------------- | --------------------------------------------------------------------- |
| Watch without touching anything    | View Only                                                             |
| Send F1 to F12, Esc, Insert or Del | Keys, or the keyboard (hold fn for the F keys)                        |
| Send Ctrl-Alt-Del                  | Its button. Linux restarts when it gets this.                         |
| Fill the screen                    | The green window button. Move the pointer to the top for the toolbar. |
| Open BIOS setup                    | Power, Restart into BIOS Setup                                        |
| Turn on a remote screen that's off | Turn On Remote Screen, in the main window. It changes AMT's settings. |

- **Power actions act like the physical buttons.** NixOS isn't shut down first. The app asks
  before each one.
- **The connection isn't encrypted.** The password itself isn't sent, but others on the network
  could see the screen and what is typed.
- **It works from home only**, since the way in from outside goes through the server itself.
- When the server restarts, the screen connects again by itself.
- Command shortcuts stay with the Mac, and keys go by their place on a US keyboard.

## Work on it

| Task                         | Command                                                           |
| ---------------------------- | ----------------------------------------------------------------- |
| Test                         | `bazel test //apps/amt-remote/...`                                |
| Format                       | `xcrun swift-format -i -r apps/amt-remote`                        |
| Try the app without a server | `bazel run //apps/amt-remote:fake-amt`, then connect to 127.0.0.1 |

- `AMTKit` has the protocols and no interface: digest sign-in, WS-Management (port 16992), the
  redirection port (16994) and the screen's RFB. `ScreenSession` and `RedirectionHandshake` take
  bytes in and give bytes back, so tests need no network.
- `App` has the windows.
- `FakeAMT` plays the server, for `connection_test` and for `fake-amt`.

These targets need macOS, so Bazel skips them on a Linux runner. **CI doesn't build or
test this app**: run its tests on a Mac before you merge a change.

The protocol code is ported from MeshCommander and MeshCentral. See [NOTICE](NOTICE).
