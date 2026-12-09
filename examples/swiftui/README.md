# The sample app

This is one SwiftUI app for Mac and iPhone that depends only on `Thrush`, and shows the integration [the README](../../README.md) documents. From the repository root, start the local server, which opens a real shell when the app connects.

```sh
swift run thrush-server
```

In a second terminal, build and open the Mac app.

```sh
scripts/build-app.sh sample mac && open .build/sample/mac/Thrush.app
```

Or run it in the iPhone Simulator.

```sh
scripts/build-app.sh sample simulator
xcrun simctl install booted .build/sample/simulator/Thrush.app
xcrun simctl launch booted app.thrush.sample
```

Launch either app with `-server http://host:port` to use another server. Each window keeps its shell's ID when the system restores it, so it reattaches to the shell, which the server keeps until it ends. Windows come back after Quit and Keep Windows (⌥⌘Q) on Mac and after iOS ends the app in the background. A plain Quit, or swiping the app away on iPhone, opens a new shell.
