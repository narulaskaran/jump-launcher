# Cross-platform conformance

Every feature added on either platform needs a stable capability ID and a decision
for **both** platforms in [the manifest](Conformance/manifest.json). Implement and
test it on each platform or mark it unsupported with a concrete reason there.
Split actions and screens that can ship independently. Review the generated
[support matrix](Conformance/SUPPORT.md) with every change.

1. Add the real registration and a native behavior test. Map the ID to that
   Swift Testing function in `SWIFT` in [check.py](Conformance/check.py). Use
   a plain `@Test func` entry point. Never expand `LEGACY_WIRING`. Those existing
   IDs have static wiring checks only. Remove an ID from that set when upgrading
   it to native coverage.
2. The portable scanner follows AppCore registrations, JumpModule declarations,
   ActionID constants and dispatch, literal actions, routes and shortcuts using
   today's Swift syntax. It is a convention check, not a Swift parser. Extend
   it and add a source mutation test before introducing another registration
   pattern. Explicitly map behavior without registration, including settings
   and algorithms. Reviewers must check for features outside the scanner.
3. Put portable examples in [cases.json](Conformance/cases.json). Keep its schema
   and native consumers in sync. Matching returns an integer or null for no
   match. Ranking uses seconds before Unix time 1700000000 and compares the full
   ordered key list. Math compares raw decimal strings or null for rejection.
   Use synthetic data only. Never send a message in tests.
4. In a Python 3.10+ virtual environment run the following from the repository root.

```sh
python3 -m pip install jsonschema==4.25.1
python3 Conformance/check.py --write
python3 Conformance/check.py
python3 -m unittest discover -s Conformance
```

Commit the regenerated matrix. On macOS 26 with Swift 6.2 or newer run
`swift test -Xswiftc -warnings-as-errors` and
`swift build -c release -Xswiftc -warnings-as-errors`.

CI skips the macOS job when none of its inputs changed. When the Swift build or
tests start reading a new path, add it to the `changes` job in
[the workflow](.github/workflows/conformance.yml).

## Linux conformance

With Docker available and Python jsonschema installed as above, run from the repository root

```sh
./Conformance/linux.sh
```

This runs validation and negative tests, then builds an ephemeral package in
the official Swift 6.2 container using a read-only checkout. The package copies
the production matcher, frecency scorer, math engine and supporting models,
plus the same ConformanceTests.swift and JSON used on macOS. No host Swift
installation is needed. Linux tests portable behavior only. Full app tests and
platform integrations still require macOS. Windows command tests require Windows.

For shared behavior, set the manifest's `fixture` to the JSON suite name.
Register its required case IDs in `FIXTURES` and its Swift test in `SWIFT`.
Use unique stable IDs for positive, boundary and rejection cases. Keep every
case in the shared loop. The matrix distinguishes shared behavior, native
tests (which may cover only part of an integration), and static wiring checks.

## Windows conformance

Use .NET 10. Run the production matcher, ranking and calculator against the
same fixtures on Linux or Windows with `dotnet run -c Release --project Windows/Tests`.
On Windows, also run `dotnet run -c Release --project Windows/NativeTests`.
This builds the WPF app and checks commands with synthetic entries, isolated
scripts and a DPAPI round trip. Destructive actions are never invoked.
Test coverage of a command may stop at its availability or confirmation UI.
Use desktop QA for OS effects, process control, clipboard capture and hotkeys.

Add a literal `Check("module.capability", assertion)` in the native test runner
for each Windows behavior. Register literal Item titles in `WINDOWS_COMMANDS`.
Review dynamic titles and integrations manually, as the scanner only recognizes
literal item registrations. Add shared fixture cases to both consumers. Both
platforms must declare every discovered ID. Unsupported features need a reason.
