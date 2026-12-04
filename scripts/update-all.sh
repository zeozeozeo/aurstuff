#!/usr/bin/env bash
# Check every package in packages.json for upstream updates and apply them.
#
#   ./scripts/update-all.sh            update ./packages/* only
#   PUSH=1 ./scripts/update-all.sh     also mirror ./packages/* to the AUR
#
# Requires: bash, git, jq, curl, makepkg (Arch).
# PUSH=1 requires a working SSH key for aur@aur.archlinux.org, either
# $HOME/.ssh/aur (CI) or the path in $AUR_KEY (local).
set -euo pipefail

root=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
push=${PUSH:-0}

# Keep all makepkg artifacts (extracted trees, VCS clone caches, package
# tarballs) outside the package directories that get committed to git/AUR.
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
export BUILDDIR="$scratch/build" SRCDEST="$scratch/srcdest"
mkdir -p "$BUILDDIR" "$SRCDEST"

log() { printf '==> %s\n' "$*"; }
die() { printf 'error: %s\n' "$*" >&2; exit 1; }

pkgver_of() { sed -n 's/^pkgver=//p' "$1/PKGBUILD"; }

# Rewrite .SRCINFO from PKGBUILD and drop build artifacts.
finalize() {
  local dir=$1
  ( cd "$dir" && makepkg --printsrcinfo > .SRCINFO )
  rm -rf "$dir/src" "$dir/pkg" "$dir"/*.pkg.tar.zst
}

# Recompute pkgver via pkgver() and regenerate .SRCINFO.
# Returns 0 when the version changed, 1 when already current.
update_vcs() {
  local dir=$1 name=$2 before after
  before=$(pkgver_of "$dir")
  log "[$name] running pkgver() (current: $before)"
  local out
  if ! out=$( cd "$dir" && makepkg --nobuild --nodeps --noconfirm 2>&1 ); then
    printf '%s\n' "$out" >&2
    die "makepkg --nobuild failed for $name"
  fi
  after=$(pkgver_of "$dir")
  finalize "$dir"
  if [[ $before == "$after" ]]; then
    log "[$name] up to date: $after"
    return 1
  fi
  log "[$name] $before -> $after"
  return 0
}

# Update pkgver to the latest GitHub release and regenerate checksums.
# Returns 0 when the version changed, 1 when already current.
update_github_release() {
  local dir=$1 name=$2 repo=$3 prefix=$4 before after tag version sums
  before=$(pkgver_of "$dir")
  tag=$(curl -fsSL "https://api.github.com/repos/$repo/releases/latest" |
    jq -r 'select(.draft == false and .prerelease == false) | .tag_name')
  [[ -n $tag && $tag != null ]] || die "no release found for $repo"
  version=${tag#"$prefix"}
  [[ $version != "$tag" ]] || die "release tag '$tag' lacks prefix '$prefix'"
  if [[ $version == "$before" ]]; then
    log "[$name] up to date: $before"
    return 1
  fi
  log "[$name] $before -> $version ($tag)"
  sed -i "s/^pkgver=.*/pkgver=$version/" "$dir/PKGBUILD"
  sums=$( cd "$dir" && makepkg -g -f --nodeps 2>/dev/null )
  [[ -n $sums ]] || die "failed to generate checksums for $name"
  SUMS=$sums perl -0777 -i -pe 's/sha256sums=\(.*?\)/$ENV{SUMS}/s' "$dir/PKGBUILD"
  finalize "$dir"
  return 0
}

# Mirror the package directory into the live AUR repository and push.
sync_aur() {
  local name=$1 dir=$2 aur="$root/.aur/$name"
  rm -rf "$aur"
  log "[$name] cloning AUR repo"
  git clone -q "ssh://aur@aur.archlinux.org/$name.git" "$aur" ||
    die "failed to clone AUR repo for $name"
  # Replace everything except the AUR repo metadata with our copy.
  find "$aur" -mindepth 1 -maxdepth 1 ! -name .git -exec rm -rf {} +
  shopt -s dotglob nullglob
  local entry base
  for entry in "$dir"/*; do
    base=$(basename "$entry")
    case $base in
      src|pkg|.git|*.pkg.tar.zst) continue ;;
    esac
    cp -a "$entry" "$aur/"
  done
  shopt -u dotglob nullglob
  if git -C "$aur" diff --quiet -- && [[ -z $(git -C "$aur" ls-files --others --exclude-standard) ]]; then
    log "[$name] AUR already up to date"
    return 0
  fi
  git -C "$aur" add -A
  git -C "$aur" -c user.name="zeozeozeo" -c user.email="goonox35@proton.me" \
    commit -q -m "upgpkg: $(pkgver_of "$dir")"
  local branch
  branch=$(git -C "$aur" symbolic-ref --short HEAD)
  if ! git -C "$aur" push -q origin "HEAD:$branch"; then
    log "[$name] push rejected, rebasing on AUR head"
    git -C "$aur" pull -q --rebase origin "$branch"
    git -C "$aur" push -q origin "HEAD:$branch"
  fi
  log "[$name] pushed to AUR"
}

if [[ $push == 1 ]]; then
  export GIT_SSH_COMMAND="ssh -i ${AUR_KEY:-$HOME/.ssh/aur} -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=yes"
fi

[[ -f $root/packages.json ]] || die "packages.json not found next to scripts/"
[[ -d $root/packages ]] || die "packages/ not found next to scripts/"

changed=()
while IFS=$'\t' read -r name type repo prefix; do
  dir="$root/packages/$name"
  [[ -f $dir/PKGBUILD ]] || die "missing $dir/PKGBUILD"
  case $type in
    vcs)
      if update_vcs "$dir" "$name"; then changed+=("$name"); fi
      ;;
    github-release)
      [[ -n $repo && -n $prefix ]] || die "$name: github-release needs repo and tag_prefix"
      if update_github_release "$dir" "$name" "$repo" "$prefix"; then changed+=("$name"); fi
      ;;
    *)
      die "$name: unknown type '$type'"
      ;;
  esac
  if [[ $push == 1 ]]; then
    sync_aur "$name" "$dir"
  fi
done < <(jq -r '.packages | to_entries[] | [.key, .value.type, (.value.repo // ""), (.value.tag_prefix // "")] | @tsv' "$root/packages.json")

if (( ${#changed[@]} )); then
  log "updated: ${changed[*]}"
else
  log "all packages up to date"
fi
