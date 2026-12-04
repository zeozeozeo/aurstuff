# aurstuff

AUR packages maintained by [zeozeozeo](https://aur.archlinux.org/packages?SeB=m&K=zeozeozeo),
with a daily GitHub Actions job that checks upstream and publishes updates.

| Package | Type | Upstream |
| --- | --- | --- |
| `elpaudio-mini-git` | VCS | https://codeberg.org/elpAudio/elpAudioMini |
| `freeturn-desktop-git` | VCS | https://gitlab.com/freeturn/freeturn-desktop |
| `horizon-atlas-bin` | GitHub release | https://github.com/nezbut/horizon-atlas |

## How it works

`.github/workflows/aur-update.yml` runs daily (and on manual dispatch) in an
`archlinux:base-devel` container:

1. For `vcs` packages, `makepkg --nobuild` runs `pkgver()` against upstream and
   rewrites the version if it changed.
2. For `github-release` packages, the `releases/latest` tag is compared with
   `pkgver`; on change the version is bumped and `makepkg -g -f` regenerates
   `sha256sums`.
3. `.SRCINFO` is regenerated and the package directory is mirrored to the AUR
   repository (commit + push with the `AUR_SSH_PRIVATE_KEY` secret).
4. Updated copies under `packages/` are committed back to this repository.

The AUR repos are mirrors of `packages/` in this repository; edit the files
here, not in the AUR clone. The job re-mirrors everything each run, so a
missed mirror (e.g. transient push failure) self-heals on the next run.

## Adding a package

1. Drop its `PKGBUILD`, `.SRCINFO` and auxiliary files under `packages/<name>/`.
2. Add an entry to `packages.json`:
   - `"type": "vcs"` for `-git` packages whose `pkgver()` tracks upstream.
   - `"type": "github-release", "repo": "owner/repo", "tag_prefix": "v"` for
     binary packages pinned to GitHub releases (the `source` URLs must derive
     from `pkgver`).
3. Create the AUR package if needed and push this repo.

## Local use

```sh
./scripts/update-all.sh          # update ./packages only
PUSH=1 ./scripts/update-all.sh   # update and push to the AUR
```

`PUSH=1` uses `$HOME/.ssh/aur` or the key path in `$AUR_KEY`.

## Repository secret

`AUR_SSH_PRIVATE_KEY` must contain an unencrypted private key registered on
aur.archlinux.org for the maintainer account (set with
`gh secret set AUR_SSH_PRIVATE_KEY < ~/.ssh/aur_teacrush`).

Note: GitHub disables scheduled workflows after ~60 days without repository
activity; the daily package commits normally count as activity.
