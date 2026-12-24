# KVMate

A Mac app to manage a computer through Intel AMT: see its state, see and control its screen, and turn it
on, off or restart it, even when its system or network doesn't work.

It talks straight to AMT with Apple's own frameworks: no account, no third-party packages.

## Work on it

You need a Mac with Xcode, and Nix. Start with `nix develop`, then:

| Task                                    | Command      |
| --------------------------------------- | ------------ |
| Lint, scan for secrets and test         | `just check` |
| Build and open the app                  | `just run`   |
| Start a pretend computer to connect to  | `just fake`  |
| Draw the windows into build/pictures    | `just pictures` |
| Format                                  | `just format` |
| Check the website, or see it            | `just site-check`, `kit/site preview` |
| Build what Homebrew installs            | `kit/homebrew build` |
| Measure the App Store text              | `just store-check` |
| Take the store and website pictures     | `just store-pictures` |

`just fake` prints the sign-in for it. Connect to 127.0.0.1. `just fake --plain` has no encryption,
and `just fake --consent` asks for a code. `just computer` is the same with QEMU behind it, so its screen, keyboard,
serial port and power are real. `just computer-check` tries the app's connections against `just computer --plain`.
What comes next is in [docs/PLAN.md](docs/PLAN.md).

| Folder | What it has |
| --- | --- |
| `AMTKit` | The protocols, with no interface: digest sign-in, WS-Management (port 16993, or 16992 without encryption), the redirection port (16995, or 16994) and the screen's RFB |
| `App` | The windows, and `Library`, `ComputerModel` and `ScreenModel` behind them. `Demo.swift` is the pretend computer inside the app |
| `FakeAMT` | Plays the computer, for the tests and for `just fake` |
| `MessageTests`, `ConnectionTests`, `AppTests` | Messages alone, the client against the fake, and the app's own logic |

`project.yml` makes the Xcode project.

## Assistants

The app has an MCP server for assistants on this Mac: `screenshot`, `wait_for_screen` and `status`, which only look.
Turn it on in Settings, which also has the command for Claude Code. `AssistantTools` is what they can do, and
`AssistantServer` is who gets in.

## Limits today

- **Encryption depends on the computer.** The app uses it whenever it's offered, and firmware 16.1 and later
  accepts nothing else. Older computers may only offer unencrypted connections: the app asks first. Tested
  on one real computer, with AMT 16.1.42.
- Consent codes, and the clean Shut Down and Restart, are tested with the fake only.
- Keys go by their place on a US keyboard, and text is typed as on one.

## Where it came from

`apps/amt-remote` in a private repository. The protocol code is
ported from MeshCommander and MeshCentral: see [Notice.txt](App/Notice.txt). The license and notice ship
inside the app, under Help, Acknowledgements.
