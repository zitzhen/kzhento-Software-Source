#!/usr/bin/env bash
# Tests for the repository identity in the generated Release metadata.
#
# `apt policy` reports the Release fields as `o=<Origin>,l=<Label>`, so they are
# what a user sees as the source of a package, and apt compares them against the
# values it cached on the last `apt update`. A stale value inherited from the
# upstream project is invisible until somebody reads the published InRelease;
# worse, changing it later breaks every existing client with
# "E: Repository ... changed its 'Label' value from ... to ..." until they run
# `apt update --allow-releaseinfo-change` once. Both halves are pinned here:
# the fields carry the KzhenTo identity, and publishing a Release is the only
# place that decides them.
set -euo pipefail

repo_root="$(cd -- "$(dirname -- "$0")/.." && pwd -P)"
cd "$repo_root"

script="scripts/publish-repo.sh"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

fail=0
check() {
  local description="$1"
  shift
  if "$@"; then
    echo "ok: $description"
  else
    echo "FAIL: $description" >&2
    fail=1
  fi
}

# --- the identity is not the upstream one --------------------------------
# The fork inherited `Origin: ZIT Studio` and `Label: zhento-Software-Source`
# from zitzhen/zhento-Software-Source; these strings must not come back, or the
# published repository keeps advertising another project.
check "Origin does not use the upstream name" \
  bash -c '! grep -q "Release::Origin=.*ZIT Studio" "$0"' "$script"
check "Label does not use the upstream name" \
  bash -c '! grep -q "Release::Label=zhento-Software-Source" "$0"' "$script"
check "Description does not use the upstream name" \
  bash -c '! grep -q "Release::Description=zhento-Software-Source" "$0"' "$script"

# --- the identity is defined once ----------------------------------------
# Three separate -o strings used to carry the names, so renaming two of them and
# forgetting the third was possible; the values now live in variables.
check "Origin comes from a variable" \
  grep -q 'Release::Origin=\$repo_origin' "$script"
check "Label comes from a variable" \
  grep -q 'Release::Label=\$repo_label' "$script"
check "Description comes from a variable" \
  grep -q 'Release::Description=\$repo_description' "$script"
check "the browsable index footer reuses the same label" \
  grep -q '"\$repo_label · Generated' "$script"

# --- a real Release carries those values --------------------------------
# Generate the metadata for a throwaway package and read it back the way apt
# does. The identity assignment and the apt-ftparchive invocation are lifted out
# of publish-repo.sh verbatim: re-writing the -o list here would keep passing
# while the script itself regressed. apt-ftparchive comes from apt-utils.
if ! command -v apt-ftparchive >/dev/null 2>&1; then
  echo "skip: apt-ftparchive is not installed, the Release assertions need apt-utils" >&2
  exit "$fail"
fi

mkdir -p "$tmp/pkgroot/DEBIAN" "$tmp/artifacts"
printf 'Package: demo\nVersion: 1.0\nArchitecture: amd64\nMaintainer: T <t@example.com>\nDescription: demo\n' \
  >"$tmp/pkgroot/DEBIAN/control"
dpkg-deb --build "$tmp/pkgroot" "$tmp/artifacts/demo_1.0_amd64.deb" >/dev/null 2>&1

mkdir -p "$tmp/repo/pool/main/d/demo" "$tmp/repo/dists/stable/main/binary-amd64"
cp "$tmp/artifacts/demo_1.0_amd64.deb" "$tmp/repo/pool/main/d/demo/"
(
  cd "$tmp/repo"
  dpkg-scanpackages pool/main /dev/null >dists/stable/main/binary-amd64/Packages 2>/dev/null
  gzip -9c dists/stable/main/binary-amd64/Packages \
    >dists/stable/main/binary-amd64/Packages.gz
)

# The variables are only assigned inside the script, so run the metadata block
# under the same shell rather than re-implementing the apt-ftparchive call.
awk '/^repo_origin=/,/^repo_description=/' "$script" >"$tmp/identity.sh"
# shellcheck disable=SC1090
. "$tmp/identity.sh"

# Everything from `apt-ftparchive \` to the closing `release "dists/$suite"` is
# copied as-is; only the paths it writes to stay inside the test directory.
sed -n '/apt-ftparchive \\/,/release "dists\/\$suite"/p' "$script" \
  >"$tmp/metadata-block.sh"

(
  cd "$tmp/repo"
  # The variables the block expects in publish-repo.sh; tmp_dir is where the
  # script itself would write the Release before copying it into dists/.
  suite=stable
  architectures_field=amd64
  component=main
  tmp_dir="$tmp"
  # shellcheck disable=SC1090
  . "$tmp/metadata-block.sh"
)

release_field() {
  sed -n "s/^$1: //p" "$tmp/Release" | head -1
}

check "the generated Release names KzhenTo as Origin" \
  test "$(release_field Origin)" = "KzhenTo"
check "the generated Release names kzhento-Software-Source as Label" \
  test "$(release_field Label)" = "kzhento-Software-Source"
check "the generated Description follows the label" \
  test "$(release_field Description)" = "kzhento-Software-Source packages"
# The suite, component and architecture the clients pin must survive the change.
check "the generated Release keeps the stable suite" \
  test "$(release_field Suite)" = "stable"
check "the generated Release keeps the main component" \
  test "$(release_field Components)" = "main"

exit "$fail"
