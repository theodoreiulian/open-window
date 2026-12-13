# Contributing to Open Window

Thanks for helping. Bug reports, game test results and pull requests are all
welcome.

## Build and test

```sh
swift build
swift test
```

Building the Wine runtime is slower and needs Xcode; see
[runtime/BUILD_DEPS.md](runtime/BUILD_DEPS.md). After a runtime change, run
`runtime/smoke-test.sh`. To build the app, run `scripts/bundle-app.sh`.

## Ground rules

[ARCHITECTURE.md](ARCHITECTURE.md) is the contract every change follows. The
rules that matter most:

- **Files on the Mac.** Open Window writes only to the paths listed in
  ARCHITECTURE.md §3. `scripts/footprint-check.sh` checks this.
- **Apple's D3DMetal is never committed or bundled.** Users import it from their
  own Game Porting Toolkit download.
- **No proprietary CrossOver code.** Work from Wine's open source, plain-text
  configuration and observed behaviour only. Don't decompile, copy or
  redistribute CrossOver's proprietary parts.
- **No personal data.** Keep account names, Steam or Ubisoft IDs and home-folder
  paths out of code, docs, test fixtures and logs. Write `~` instead of a full
  home path.

## Pull requests

1. Branch from `main` and keep each pull request to one topic.
2. Describe what changed and how you tested it. The template has a checklist.
3. CI builds the package and runs the tests on macOS. It must pass before a
   change lands on `main`.

Contributions are accepted under the project's [MIT License](LICENSE).
