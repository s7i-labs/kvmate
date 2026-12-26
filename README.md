# KVMate

A free Mac app for computers with Intel AMT. See and control their screen, even in BIOS setup, and turn them on, off or
restart them, even when Windows or Linux doesn't work.

![KVMate's main window, with a list of computers and the last picture of one computer's screen](site/public/screens/status-light.png)

```bash
brew install --cask s7i-labs/tap/kvmate
```

It needs macOS 15 or later, and a computer that has AMT: [how to check, and set it up](https://kvmate.s7i.dev/setup).

It talks straight to AMT with Apple's own frameworks: no account, no analytics, no third-party packages.

## Credits

KVMate wouldn't exist without these projects, all under the Apache License 2.0:

- **[MeshCommander](https://github.com/Ylianst/MeshCommander)** and **[MeshCentral](https://github.com/Ylianst/MeshCentral)**,
  by Ylian Saint-Hilaire at Intel. KVMate began as a port of MeshCommander, and the code that talks to AMT is written in
  Swift after theirs.
- **[QuMesh](https://github.com/benmcollins/QuMesh)**, by Ben Collins: a native console for macOS, Windows and Linux.
  Several features and fixes here follow its ideas.
- **[OpenLAMT](https://github.com/Srv-02/OpenLAMT)**, by Michael Mayer: an AMT app for macOS, Windows and Linux. Its
  careful measurements showed how to offer a disk image as a CD drive.

If you need Windows or Linux, look at those. [NOTICE](NOTICE) has the details.

## Build it

You need a Mac with Xcode 27, and [just](https://github.com/casey/just) and [XcodeGen](https://github.com/yonaskolb/XcodeGen).
`nix develop` or `brew install just xcodegen` gets both. Then turn off our signing, and open the app:

```bash
export KVMATE_UNSIGNED=1
just run
```

You don't need a computer with AMT. The app has a demo, and `just fake` starts a pretend computer to connect to.

| Task | Command |
| --- | --- |
| Lint, scan for secrets and test | `just check` |
| Build and open the app | `just run` |
| Start a pretend computer (`--plain` has no encryption, `--consent` asks for a code) | `just fake` |
| The same with QEMU behind it, so its screen, keyboard, serial port and power are real | `just computer` |
| Try the app's connections against `just computer --plain` | `just computer-check` |
| Send damaged data to everything that reads from the network | `just fuzz` |
| Draw the windows into build/pictures | `just pictures` |
| See the website | `kit/site preview` |

`just fake` prints the sign-in for it. Connect to 127.0.0.1.

## Find your way

| Folder | What it has |
| --- | --- |
| `AMTKit` | The protocols, with no interface: digest sign-in, WS-Management (port 16993, or 16992 without encryption), the redirection port (16995, or 16994) and the screen's RFB |
| `App` | The windows, and `Library`, `ComputerModel` and `ScreenModel` behind them. `Demo.swift` is the pretend computer inside the app |
| `FakeAMT`, `FakeAMTServer` | Plays the computer, for the tests and for `just fake` |
| `MessageTests`, `ConnectionTests`, `AppTests` | Messages alone, the client against the fake, and the app's own logic |
| `site`, `policy`, `metadata` | The website, the privacy policy and the App Store page |
| `kit` | Scripts for the checks, the website and releases |

`project.yml` makes the Xcode project.

The app has an MCP server for assistants on the same Mac: `screenshot`, `wait_for_screen` and `status`. They only look.
`AssistantTools` is what they can do, and `AssistantServer` is who gets in. It's off until turned on in Settings.

## License

[Apache License 2.0](LICENSE). The name KVMate and its icon stand for this app, so please give your own version another
name. Intel and Intel vPro are trademarks of Intel Corporation. KVMate isn't made or endorsed by Intel.
