# Build KaiTerm for iPhone and iPad

The build uses the [shared library](https://github.com/kaiterm-dev/app-shared-library), which must be checked out next to this repository:

```sh
git clone https://github.com/kaiterm-dev/app-ios.git
git clone https://github.com/kaiterm-dev/app-shared-library.git shared-library
cd app-ios
```

## Requirements

- Xcode 27 with an iOS simulator runtime.
- An Apple account in Xcode to install the app on your own device.

The app links three frameworks in `../shared-library/apple`. Build them once before the first build, as described in the iPhone and iPad section of the shared library's [BUILD.md](https://github.com/kaiterm-dev/app-shared-library/blob/master/BUILD.md#iphone-and-ipad).

## Run

Open `KaiTerm.xcodeproj`, select the KaiTerm scheme and an iPhone or iPad, then run the app. For your own device, first choose your team under Signing & Capabilities and change the bundle identifier to one of your own.

To build for the simulator from the command line:

```sh
xcodebuild -project KaiTerm.xcodeproj -scheme KaiTerm -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -skipPackagePluginValidation build
```

`-skipPackagePluginValidation` lets the SwiftTerm package run its build plugin without a prompt.

## Test

```sh
python3 tests/hidden-output.py
```
