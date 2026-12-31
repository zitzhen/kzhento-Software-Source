#!/usr/bin/env bash
# Assemble apt metadata for the stable/main suite across all present
# architectures, sign it and export the key.
set -euo pipefail

if [[ $# -ne 3 ]]; then
  echo "Usage: publish-repo.sh <artifacts-dir> <publish-root> <gpg-key-id>" >&2
  exit 1
fi

artifacts_dir="$1"
publish_root="$2"
gpg_key_id="$3"

suite="stable"
component="main"
dists_dir="$publish_root/dists/$suite"

# Identity of the published repository. `apt policy` reports all three as
# o=<Origin>, l=<Label> and the Description of the source table, so they are how
# a user tells this repository apart from another one in the sources list, and
# they must be defined in exactly one place.
#
# They are also a contract with every client that already has the repository in
# its sources: apt caches them next to the downloaded lists and refuses to update
# a repository whose Origin or Label changed, even though the signature is still
# valid (exit code 100), until the user runs
# `apt update --allow-releaseinfo-change` once. Renaming either of them is
# therefore a migration that needs a release note. Description is never compared
# by apt and may be reworded freely, but it is derived from the label so the
# published metadata never mixes two names.
repo_origin="KzhenTo"
repo_label="kzhento-Software-Source"
repo_description="$repo_label packages"

if [[ ! -d "$artifacts_dir" ]]; then
  echo "Error: artifacts directory not found: $artifacts_dir" >&2
  exit 1
fi

tmp_dir="$(mktemp -d)"
trap 'rm -rf "$tmp_dir"' EXIT

mkdir -p "$dists_dir/$component" "$publish_root/pool/$component"
rm -f "$dists_dir/Release" "$dists_dir/InRelease" "$dists_dir/Release.gpg"

shopt -s nullglob
debs=("$artifacts_dir"/*.deb)
shopt -u nullglob

if (( ${#debs[@]} == 0 )); then
  echo "Error: no .deb files found in $artifacts_dir" >&2
  exit 1
fi

declare -A seen_archs=()
for deb in "${debs[@]}"; do
  package_name="$(dpkg-deb -f "$deb" Package)"
  package_arch="$(dpkg-deb -f "$deb" Architecture)"
  if [[ -z "$package_name" || -z "$package_arch" ]]; then
    echo "Error: cannot read Package/Architecture fields from $deb" >&2
    exit 1
  fi
  if [[ "$package_arch" != "all" ]]; then
    seen_archs["$package_arch"]=1
  fi
  if [[ "$package_name" == lib* ]]; then
    prefix="${package_name:0:4}"
  else
    prefix="${package_name:0:1}"
  fi
  target_dir="$publish_root/pool/$component/$prefix/$package_name"
  mkdir -p "$target_dir"
  cp -f "$deb" "$target_dir/"
done

# Publish indexes for every binary architecture present in the pool; if only
# Architecture: all packages exist, default to amd64 so the suite stays valid.
if (( ${#seen_archs[@]} == 0 )); then
  archs=(amd64)
else
  mapfile -t archs < <(printf '%s\n' "${!seen_archs[@]}" | sort)
fi
architectures_field="${archs[*]}"

echo "Indexing ${#debs[@]} package(s) for architecture(s): $architectures_field" >&2
(
  cd "$publish_root"
  for arch in "${archs[@]}"; do
    mkdir -p "dists/$suite/$component/binary-$arch"
    dpkg-scanpackages --arch "$arch" "pool/$component" /dev/null \
      > "dists/$suite/$component/binary-$arch/Packages"
    gzip -9c "dists/$suite/$component/binary-$arch/Packages" \
      > "dists/$suite/$component/binary-$arch/Packages.gz"
  done
)

echo "Generating Release metadata" >&2
(
  cd "$publish_root"
  apt-ftparchive \
    -o "APT::FTPArchive::Release::Origin=$repo_origin" \
    -o "APT::FTPArchive::Release::Label=$repo_label" \
    -o "APT::FTPArchive::Release::Suite=$suite" \
    -o "APT::FTPArchive::Release::Codename=$suite" \
    -o "APT::FTPArchive::Release::Architectures=$architectures_field" \
    -o "APT::FTPArchive::Release::Components=$component" \
    -o "APT::FTPArchive::Release::Description=$repo_description" \
    release "dists/$suite" > "$tmp_dir/Release"
)
cp "$tmp_dir/Release" "$dists_dir/Release"

gpg_args=(--batch --yes --pinentry-mode loopback --local-user "$gpg_key_id")
if [[ -n "${APT_GPG_PASSPHRASE:-}" ]]; then
  exec 3<<<"$APT_GPG_PASSPHRASE"
  gpg_args+=(--passphrase-fd 3)
fi

echo "Signing InRelease and Release.gpg" >&2
gpg "${gpg_args[@]}" --clearsign \
  --output "$dists_dir/InRelease" "$dists_dir/Release"
gpg "${gpg_args[@]}" --detach-sign --armor \
  --output "$dists_dir/Release.gpg" "$dists_dir/Release"
exec 3<&- 2>/dev/null || true

echo "Exporting the public key" >&2
gpg --batch --yes --armor --export "$gpg_key_id" > "$publish_root/apt-key.asc"
gpg --batch --yes --dearmor --output "$publish_root/apt-key.gpg" "$publish_root/apt-key.asc"

script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
echo "Generating browsable directory indexes" >&2
"$script_dir/generate-index.sh" "$publish_root" \
  "$repo_label · Generated $(date -u '+%Y-%m-%d %H:%M UTC')"

echo "Repository staged at $publish_root" >&2
