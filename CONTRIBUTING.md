# Contributing to MintMancer

Thank you for your interest in contributing!

## License of contributions

MintMancer is licensed under GPL-3.0-or-later, with two additional permissions under section 7 of the GPL: one for combining it with the NVIDIA CUDA libraries, and one for combining it with the Microsoft Visual C++ runtime libraries. Their text is in [`LICENSE-ADDITIONAL-PERMISSION.md`](LICENSE-ADDITIONAL-PERMISSION.md).

New contributions are licensed under GPL-3.0-or-later plus both of these additional permissions. By contributing, you agree to license your contribution under these terms.

## Developer Certificate of Origin (DCO)

Every commit must be signed off to certify that you wrote it, or otherwise have the right to submit it under the project's license, as described in the [Developer Certificate of Origin 1.1](https://developercertificate.org/).

Sign off by adding the `-s` flag when committing:

```sh
git commit -s -m "Describe your change"
```

This appends a line like the following to the commit message:

```
Signed-off-by: Your Name <your.email@example.com>
```

Use your real name. Pull requests containing commits without a sign-off cannot be merged.

## Repository layout

- `app/`: the Flutter desktop App. See [`app/README.md`](app/README.md).
- `engine/`: the Python Engine. See [`engine/README.md`](engine/README.md).
- `installer/`: the Windows installer. See [`installer/README.md`](installer/README.md).

## Before opening a pull request

Run the checks listed under **Checks** in [`app/CLAUDE.md`](app/CLAUDE.md) and [`engine/CLAUDE.md`](engine/CLAUDE.md) for each side you changed. CI runs the same checks on every pull request.

Architecture boundaries, testing principles and security rules are in [`.claude/rules/`](.claude/rules/). Several of them are enforced by tests and linters.
