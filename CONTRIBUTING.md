# Contributing to Loadvian

Thank you for helping. Loadvian is a small, safety-first project; these rules keep it that way.

## Before you start

- For anything larger than a bug fix or a doc correction, open an issue first so we can agree on scope.
- Read [docs/security-model.md](docs/security-model.md). Changes must never weaken filesystem safety, exclusive leasing or authorization: nothing may delete files, erase or create simulators, signal processes Loadvian did not start, or let an agent approve its own request.
- No new third-party dependencies without prior discussion. Loadvian uses only Apple frameworks.

## Development setup

Requirements: Apple silicon, macOS 26+, Xcode with the Swift 6 toolchain.

```sh
swift build -j 2
swift test -j 2 --parallel --num-workers 2   # or run only the affected targets: swift test --filter PolicyKitTests
scripts/build-app.sh                         # ad-hoc signed local app in build/Loadvian.app
```

Use limited parallelism (`-j 2`) on machines with 16 GB of memory. Tests use recorded fixtures and a `--test-namespace` daemon with `synthetic-` devices; they must never boot, erase or modify real simulators.

## Conventions

- Swift 6 with strict concurrency; one module per responsibility (see [docs/architecture.md](docs/architecture.md)).
- External tools only through `KnownCommand` + `CommandRunner` (argv arrays, timeouts), never shell strings.
- Memory is `phys_footprint`; never sum RSS. Unknown measurements stay unknown, never zero.
- User-facing strings are localized in English and Turkish (String Catalogs). CLI arguments, JSON keys, error codes and MCP schemas stay English.
- Code, comments, docs and commit messages are in English. Keep docs concise and label claims as verified, assumption or proposal.

## Pull requests

- One focused change per pull request, with tests for behaviour changes.
- Run the tests for the targets you touched and say which ones in the PR description.
- Fill in the pull request template, including the safety checklist.
- By contributing you agree that your contribution is licensed under the [MIT License](LICENSE).

Please follow the [Code of Conduct](CODE_OF_CONDUCT.md). Questions about the project or the community: info@onemsoft.com.
