# Helping with KVMate

## Tell us how it works on your computer

This helps most. Open an issue with the computer's model, its AMT version (on the app's AMT page), what you tried, and
what happened. Leave out passwords, serial numbers and addresses, and check pictures of the screen for them too.

Something that could let someone in belongs in [a private report](SECURITY.md), not an issue.

## Change the code

For more than a small fix, open an issue first, so nobody's work is wasted. The [README](README.md) says how to build it.
Before you send a pull request, run `just format`, then `just check`.

- **No packages.** The app uses only what comes with macOS.
- **Inside the App Sandbox**, because it's also meant for the Mac App Store.
- **Every change to a computer asks first**, and what comes from the network is treated as damaged until checked. New code
  that reads it gets a test, and a place in `FuzzTests`.
- **Assistants only look.** They get no way to type, change power, see a password or change AMT.
- **The website and policy match the app.** A change to what the app saves or sends changes `policy/` too.
- **Code from elsewhere** needs a license that fits Apache 2.0. Say where it came from beside the code and in `NOTICE`.

What you send is under the [Apache License 2.0](LICENSE), as its section 5 says.

## Checks on pull requests

They run on GitHub's own machines, with no secrets, and wait for our approval if you're new here. `kit/workflows` keeps
it that way.
