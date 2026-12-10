# Releasing

A release is made on the maintainer's Mac with one command. It is not built in CI, so no signing key leaves that Mac.

```sh
scripts/release.sh 1.2.0             # build, sign, notarise; leaves build/release/Headroom.dmg and Headroom.zip
scripts/release.sh 1.2.0 --publish   # the same, then tags v1.2.0 on main and publishes it on GitHub
```

## What the script does

| Step | How |
|---|---|
| Build | `scripts/bundle.sh` for arm64 and x86_64, with the version from the command line |
| Sign | Developer ID, the hardened runtime and a timestamp, on the app and on the command line tool inside it |
| Notarise the app | `notarytool submit --wait`, then the ticket is stapled to the app |
| Package | `Headroom.zip`, and `Headroom.dmg` with a link to Applications and the app's icon on the volume |
| Notarise the image | The image is signed, notarised and stapled too |
| Check | `codesign --verify`, `spctl --assess` on both, and `SHA256SUMS` |
| Publish (`--publish`) | Only from a clean checkout of `origin/main`: `gh release create v1.2.0` with generated notes |

The file names carry no version, so `releases/latest/download/Headroom.dmg` always points at the newest one.

## Setting it up once

| Need | How |
|---|---|
| A Developer ID Application certificate | From an Apple Developer account, in the login keychain. `SIGN_IDENTITY` names it. |
| A notarytool profile | `xcrun notarytool store-credentials "<name>"`. `NOTARY_PROFILE` names it. |
| `gh` | Signed in with rights to create releases |

The defaults in `scripts/release.sh` are the maintainer's. To release a fork, set both variables.

## Versions

`major.minor.patch`. The app's version is the one given to the script; its build number is the number of commits.
