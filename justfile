# Everyday commands. Run `just` to list them.
set shell := ["bash", "-euo", "pipefail", "-c"]

# KVMATE_UNSIGNED=1 builds without the S7I Labs signing team, for everyone else
signing := if env("KVMATE_UNSIGNED", "") == "" { "" } else { " CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM=" }
project := "-project KVMate.xcodeproj -derivedDataPath build" + signing
swift := "AMTKit App AppTests ConnectionTests FakeAMT FakeAMTServer MessageTests"

_default:
    @just --list

# Makes the Xcode project from project.yml
generate:
    xcodegen generate --quiet

# Format, scan for secrets, and run every test
check: lint test

lint:
    xcrun swift-format lint --strict --parallel --recursive {{ swift }}
    kit/scan --all
    kit/workflows

format:
    xcrun swift-format format --in-place --parallel --recursive {{ swift }}

test: generate
    xcodebuild test {{ project }} -scheme KVMate -destination 'platform=macOS' -quiet

# Feeds damaged data to everything that reads from the network, for longer, and checks memory use
fuzz rounds="20": generate
    TEST_RUNNER_FUZZ_ROUNDS={{ rounds }} xcodebuild test -project KVMate.xcodeproj -derivedDataPath build/asan -scheme KVMate -destination 'platform=macOS' -only-testing:Tests/FuzzTests -enableAddressSanitizer YES -quiet

build: generate
    xcodebuild build {{ project }} -scheme KVMate -destination 'platform=macOS' -quiet

# Builds the app and opens it
run: build
    open "build/Build/Products/Debug/KVMate.app"

# A pretend computer on this Mac: connect to 127.0.0.1. Also --plain (no encryption) and --consent
fake *options: generate
    xcodebuild build {{ project }} -scheme fake-amt -destination 'platform=macOS' -quiet
    build/Build/Products/Debug/fake-amt {{ options }}

# The same with a real computer behind it, in QEMU: firmware, screen, keyboard, serial port and
# power. Also --disk or --disc with an ARM system to start, such as --disc ~/Downloads/linux.iso
computer *options: generate
    xcodebuild build {{ project }} -scheme fake-amt -destination 'platform=macOS' -quiet
    nix develop .#computer --command build/Build/Products/Debug/fake-amt --computer {{ options }}

# KVMate's connections against `just computer --plain`, which has to be running
computer-check: generate
    rm -rf build/computer-check.xcresult
    TEST_RUNNER_REAL_COMPUTER=1 xcodebuild test {{ project }} -scheme KVMate -destination 'platform=macOS' -only-testing:Tests/RealComputerTests -parallel-testing-enabled NO -collect-test-diagnostics never -resultBundlePath build/computer-check.xcresult -quiet

# Starts `just computer --plain` from a disk image for ARM, and waits for a text on its serial port
image-check image text: generate
    rm -rf build/computer-check.xcresult
    TEST_RUNNER_REAL_COMPUTER=1 TEST_RUNNER_REAL_IMAGE={{ quote(image) }} TEST_RUNNER_REAL_IMAGE_TEXT={{ quote(text) }} xcodebuild test {{ project }} -scheme KVMate -destination 'platform=macOS' -only-testing:Tests/RealComputerTests/testStartsFromADiskImage -collect-test-diagnostics never -resultBundlePath build/computer-check.xcresult -quiet

# The same with `just computer --plain --disk` and an OpenWrt image, using its serial login
openwrt-check: generate
    rm -rf build/computer-check.xcresult
    TEST_RUNNER_REAL_COMPUTER=openwrt xcodebuild test {{ project }} -scheme KVMate -destination 'platform=macOS' -only-testing:Tests/RealComputerTests/testOpenWrt -parallel-testing-enabled NO -collect-test-diagnostics never -resultBundlePath build/computer-check.xcresult -quiet

# Draws the windows into build/pictures, in light and dark
pictures: generate
    rm -rf build/pictures build/pictures.xcresult
    xcodebuild test {{ project }} -scheme KVMate -destination 'platform=macOS' -only-testing:Tests/PictureTests -resultBundlePath build/pictures.xcresult -quiet
    xcrun xcresulttool export attachments --path build/pictures.xcresult --output-path build/pictures

# The website: links, contrast and the policy's date. `kit/site preview` shows it
site-check:
    kit/site check

# The App Store text against Apple's limits
store-check:
    PYTHONPATH=kit python3 -c 'import config, listing; t = listing.read(config.load()); print(*(f"{n} {listing.size(n, t[n])}/{m}" for n, m in listing.LIMITS.items()), sep="\n"); print(*sum(listing.problems(t), []), sep="\n")'

# Photographs the app with a real computer's screen for the App Store and the website. Its windows show up for a few seconds
store-pictures: generate
    rm -rf build/store build/store.xcresult
    TEST_RUNNER_STORE_PICTURES=1 xcodebuild test {{ project }} -scheme KVMate -destination 'platform=macOS' -only-testing:Tests/StorePictureTests -parallel-testing-enabled NO -resultBundlePath build/store.xcresult -quiet
    xcrun xcresulttool export attachments --path build/store.xcresult --output-path build/store
    python3 -c 'import json, pathlib; f = pathlib.Path("build/store"); [(f / a["exportedFileName"]).rename(f / (a["suggestedHumanReadableName"].split("_")[0] + pathlib.Path(a["exportedFileName"]).suffix)) for t in json.loads((f / "manifest.json").read_text()) for a in t["attachments"]]'
    rm -f metadata/pictures/*.jpeg site/public/screens/*.png
    cp build/store/*.jpeg metadata/pictures/
    cp build/store/*.png site/public/screens/
