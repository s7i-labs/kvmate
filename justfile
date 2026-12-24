# Everyday commands. Run `just` to list them.
set shell := ["bash", "-euo", "pipefail", "-c"]

project := "-project AMTRemote.xcodeproj -derivedDataPath build"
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

format:
    xcrun swift-format format --in-place --parallel --recursive {{ swift }}

test: generate
    xcodebuild test {{ project }} -scheme AMTRemote -destination 'platform=macOS' -quiet

build: generate
    xcodebuild build {{ project }} -scheme AMTRemote -destination 'platform=macOS' -quiet

# Builds the app and opens it
run: build
    open "build/Build/Products/Debug/AMT Remote.app"

# A pretend computer on this Mac: connect to 127.0.0.1. `just fake --plain` for one without encryption
fake *options: generate
    xcodebuild build {{ project }} -scheme fake-amt -destination 'platform=macOS' -quiet
    build/Build/Products/Debug/fake-amt {{ options }}

# Draws the windows into build/pictures, in light and dark
pictures: generate
    rm -rf build/pictures build/pictures.xcresult
    xcodebuild test {{ project }} -scheme AMTRemote -destination 'platform=macOS' -only-testing:Tests/PictureTests -resultBundlePath build/pictures.xcresult -quiet
    xcrun xcresulttool export attachments --path build/pictures.xcresult --output-path build/pictures
