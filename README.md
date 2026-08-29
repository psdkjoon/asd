# asd

**Android SDK Downloader** — a dependency-free Dart CLI that fetches Android SDK components from the [Myket](https://myket.ir) mirror (`maven.myket.ir`), bypassing `sdkmanager`.

This is a pure-Dart rewrite: no `aria2c`, `curl`, `unzip`, or `awk` — HTTP, SHA-1 checksums, and ZIP extraction are all implemented against `dart:io` / `dart:convert` / `dart:typed_data` only. The whole tool lives in a single file: `bin/asd.dart`.

## Build

```bash
dart pub get
dart compile exe bin/asd.dart -o asd

# the installer needs the asd binary fused into it first (see below)
dart run tool/embed_installer.dart asd bin/installer.dart installer_embedded.dart
dart compile exe installer_embedded.dart -o installer
```

`bin/installer.dart` ships with a placeholder in place of the payload, so compiling it directly (without the embed step) produces an installer that refuses to run. `tool/embed_installer.dart` reads the compiled `asd` binary, base64-encodes it, and substitutes it into a throwaway copy of `installer.dart` before that gets compiled — the result is a single, self-contained `installer` executable with `asd` baked in. Nothing is downloaded and there's no second file to keep track of.

Every push builds this for Linux and Windows and publishes both `asd` and `installer` as a [GitHub Release](../../releases), tagged `v<pubspec version>.r<run_number>`.

## Install

### Offline installer (recommended)

Download `installer-linux` (or `installer-windows.exe`) from the [Releases](../../releases) page. It's a single file with `asd` embedded inside it — running it writes `asd` to disk, nothing else is fetched:

```bash
chmod +x installer-linux
./installer-linux                 # installs to /usr/local/bin, re-execs itself with sudo if needed
./installer-linux ~/.local/bin    # or install somewhere you already own, no sudo required
```

On Windows, run `installer-windows.exe` (defaults to `%LOCALAPPDATA%\asd\bin`).

### Manual

Just download `asd-linux` (or `asd-windows.exe`) from Releases, rename it to `asd`, and put it anywhere on your `PATH`.

## Usage

```
asd <command> [args]
```

| Command | Description |
|---------|-------------|
| `asd <name> [version]` | Download and install an SDK component |
| `asd --list, -l [name]` | List available packages |
| `asd --installed, -i [name]` | List installed SDK components |
| `asd --remove, -rm <name>` | Remove an installed SDK component |
| `asd --fix, -f [name]` | Repair broken or missing packages |
| `asd --update, -up` | Update the package registry from remote |
| `asd --verify, -v <name>` | Verify checksum of an installed component (skipped automatically if the registry has no checksum for it) |
| `asd --help, -h` | Show help |

## Configuration

| Variable | Default | Description |
|----------|---------|--------------|
| `ANDROID_HOME` | `~/dev/Android/Sdk` | Android SDK root directory |
| `ASD_CSV` | `~/.cache/asd/myket.csv` | Path to the CSV package registry |
| `ASD_CONNECTIONS` | `8` | Parallel HTTP connections used for downloads |
| `ASD_SKIP_CHECKSUM` | unset | Set to `1` to always skip checksum verification, even if the registry has one |

## Sudo handling

`asd` never assumes it needs root. It attempts every operation as the current user first; only if the OS reports a permission error does it transparently re-launch itself with `sudo` (passing through the same arguments and your terminal, so the password prompt still works). This only happens on Linux/macOS — on Windows a permission error just tells you to re-run from an elevated terminal.

To avoid sudo entirely, point `ANDROID_HOME` and `ASD_CSV` at directories you already own:

```bash
export ASD_CSV=~/.local/share/asd/myket.csv
export ANDROID_HOME=~/.local/share/android-sdk
asd --update
```

## License

This project is licensed under the [MIT License](LICENSE).
