# Contributing to account_databases

Thanks for helping. This is a small project run by one developer, so a
focused change with a clear reason is the easiest to take in.

## Before you start

Open an issue in this repository for bugs and ideas. For anything bigger
than a small fix, open one before you start, so we can agree on the
approach before you spend time on it.

## Building

Plain Dart, without Flutter. The README says how it behaves and what an app
hands it.

## Checks

```sh
dart format lib test
dart analyze
dart test
```

## Writing the change

- Match the surrounding code. Comments are plain prose about what happens
  and why, not a restatement of the code.
- A behaviour fix comes with a test that fails without it.
- Keep a pull request to one topic. The commit subject says the visible
  change; the body says the cause.

## License

By contributing you agree that your contribution is licensed under this
repository's license, MIT ([LICENSE](LICENSE)). Please sign off your commits
(`git commit -s`) to certify the
[Developer Certificate of Origin](https://developercertificate.org/).

## Security

Please don't report security problems in public issues; see
[SECURITY.md](SECURITY.md).
