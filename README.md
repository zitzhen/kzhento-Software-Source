# kzhento-Software-Source

This repository is a fork of
[zitzhen/zhento-Software-Source](https://github.com/zitzhen/zhento-Software-Source),
maintained for **KzhenTo**. It is the source of truth for the Debian/Ubuntu apt
repository used by KzhenTo, hosted on Cloudflare R2.

`Software.list` at the root lists upstream GitHub projects. A manually
triggered GitHub Actions workflow clones every listed project, builds `amd64`
(and opt-in `arm64`) `.deb` packages from its `debian/` directory, generates
the apt indexes, signs them with a dedicated GPG key, and syncs the result to
the R2 bucket behind the deployment's apt endpoint.

The KzhenTo apt endpoint is `https://apt.kzhento.zitzhen.cn`. The repository is
signed with key `36A6C7EDED83B296BBBC34F874F53477AD7D8AE5`; configure the
matching `APT_GPG_KEY_ID` and `APT_GPG_PRIVATE_KEY` values as described in
[Repository configuration](#repository-configuration).

## How it works

1. `scripts/parse-software-list.sh` reads `Software.list`, validates and de-duplicates entries, and `scripts/expand-build-matrix.sh` expands each entry into `amd64` (`ubuntu-latest`) and, when `arm64=true`, `arm64` (`ubuntu-26.04-arm`) build jobs.
2. `scripts/build-deb.sh` clones each upstream repository, installs its build dependencies with `mk-build-deps`, and runs `dpkg-buildpackage -b -us -uc`. An entry may pin what is built with a `#` fragment (`#tag=`, `#latest-tag`, `#branch=`); without one the upstream default branch is built. See [Pinning an upstream ref](#pinning-an-upstream-ref).
3. `scripts/publish-repo.sh` assembles `pool/main/...`, generates per-architecture `Packages` and `Packages.gz`, `Release`, `InRelease`, and `Release.gpg`, then exports the public key.
4. `scripts/collect-logs.sh` stages each package's build log into `/log/<date>-<run-id>/`, and `scripts/stage-log-index.sh` rebuilds the `/log/` listing from every run directory already in the bucket.
5. `scripts/generate-index.sh` writes a browsable `index.html` into the repository root and every subdirectory.
6. The AWS CLI syncs the published tree to Cloudflare R2. Existing bucket objects are never deleted by the workflow.

The published layout uses suite `stable`, component `main`, and architectures `amd64` (and `arm64` for entries marked `arm64=true`):

```text
index.html
dists/stable/InRelease
dists/stable/Release
dists/stable/Release.gpg
dists/stable/main/binary-amd64/Packages
dists/stable/main/binary-amd64/Packages.gz
dists/stable/main/binary-arm64/Packages
dists/stable/main/binary-arm64/Packages.gz
pool/main/<p>/<package>/<package>_<version>_<arch>.deb
log/<date>-<run-id>/<owner>-<repo>-<arch>.log
apt-key.asc
apt-key.gpg
```

## Build logs

Every publish run archives the build log of each package into its own directory,
so past runs are kept instead of being overwritten:

```text
https://apt.kzhento.zitzhen.cn/log/                                  # every run
https://apt.kzhento.zitzhen.cn/log/2026-12-01-46640252167/           # one run
https://apt.kzhento.zitzhen.cn/log/2026-12-01-46640252167/zitzhen-patchsplit-amd64.log
```

- The run directory is `<date>-<run-id>`: the current UTC date plus the numeric
  run id, produced by `scripts/log-run-dir.sh`. The date is read from the clock
  inside the script rather than passed in from the workflow, because a timestamp
  taken from an unknown `github` context field is silently substituted with an
  empty string.
- Inside a run directory the file name is `<owner>-<repo>-<arch>.log`, derived
  from the `Software.list` URL and target architecture
  (`https://github.com/zitzhen/patchsplit` -> `zitzhen-patchsplit-amd64.log` /
  `zitzhen-patchsplit-arm64.log`).
- Each log starts with the upstream URL, the requested ref, start time, runner
  and the workflow commit, and ends with the commit that was actually packaged
  (`source`), the finish time and the build's exit status, so a failed build is
  diagnosable without opening the Actions run. The `run` line links straight
  back to the workflow run that produced it.
- The log is uploaded even when the build failed (`if: always()`), which is when
  it matters most.
- Nothing is deleted from `/log/`: the sync runs without `--delete`, so
  archiving a new run never removes an old one.
- Logs are public and served with `Cache-Control: no-cache`. Never let a build
  print secrets (tokens, credentials) into them.

### Mirror in the log repository

Every publish also mirrors the same logs into
[zitzhen/KSS-build-History](https://github.com/zitzhen/KSS-build-History), which
uses the same `<date>-<run-id>/<owner>-<repo>-<arch>.log` layout:

- The README there is regenerated on every publish and carries an index of all
  archived runs, newest first, linking each run's directory and release.
- A release named after the run is created with the run's log files **and the
  `.deb` packages this run built** attached as assets, so a run can be
  downloaded without cloning. The packages are release assets only: they are
  never committed, which keeps the git history free of binaries. Each release
  starts as a draft, receives its assets, and is published last, because the
  repository has immutable releases enabled and GitHub rejects asset uploads to
  an already published release.
- Only the packages built by the run itself are attached, matching how the logs
  are archived. A run whose builds all failed still produces a release, just
  with logs and no `.deb`.
- Commits are made on `main` as `kss-software[bot]`.
- Authentication uses a GitHub App installation token minted by
  `scripts/github-app-token.sh` from the `APP_KEY` secret, so no long-lived
  personal token is involved. The job runs alongside the R2 publication, so a
  failure there never blocks an apt release.

## Browsing the repository

`https://apt.kzhento.zitzhen.cn` can be opened in a browser: the root and every
subdirectory (`pool/`, `dists/stable/`, ...) carry a generated `index.html` that
lists files and folders with sizes and modification times, like an Apache
directory listing. The indexes are uploaded with an explicit `text/html` content
type and a short `max-age`, so browsers render them instead of downloading them.

Generate them locally against any staged tree:

```bash
scripts/generate-index.sh /path/to/staged/repo
```

## Using the repository

Use the KzhenTo endpoint below:

```bash
curl -fsSL https://apt.kzhento.zitzhen.cn/apt-key.asc \
  | sudo gpg --dearmor -o /usr/share/keyrings/kzhento-apt.gpg

echo "deb [signed-by=/usr/share/keyrings/kzhento-apt.gpg] https://apt.kzhento.zitzhen.cn stable main" \
  | sudo tee /etc/apt/sources.list.d/kzhento.list

sudo apt update
```

> The repository publishes packages for `amd64` (and `arm64` for entries marked
> `arm64=true` in `Software.list`) under the `stable` suite and `main` component.

The repository signing key fingerprint is `36A6C7EDED83B296BBBC34F874F53477AD7D8AE5`.

The repository identifies itself as `Origin: KzhenTo` and
`Label: kzhento-Software-Source`. `apt policy` prints them as
`release o=KzhenTo,l=kzhento-Software-Source`, which is what tells two apt
repositories apart in a sources list.

### Updating a repository published under the old name

Early builds of this repository shipped the upstream identity
(`Origin: ZIT Studio`, `Label: zhento-Software-Source`). apt compares those
fields against the values it cached on the last `apt update` and refuses to
update a repository that changed them, even though the signature is valid:

```text
E: Repository 'https://apt.kzhento.zitzhen.cn stable Release' changed its 'Origin' value from 'ZIT Studio' to 'KzhenTo'
E: Repository 'https://apt.kzhento.zitzhen.cn stable Release' changed its 'Label' value from 'zhento-Software-Source' to 'kzhento-Software-Source'
```

If `sudo apt update` reports that after the switch, accept the new values once:

```bash
sudo apt update --allow-releaseinfo-change
```

Every later `apt update` works normally. Machines that never had the old lists
(a fresh install, or a container) are unaffected. `Pin: release o=`/`l=` rules
and unattended-upgrades `Origins-Pattern` entries that spell the old names must
be updated to the new ones.

## Building only selected repositories

The **Publish apt repository to R2** workflow has an optional `repositories`
input, so a maintainer can rebuild one or a few packages instead of the whole
manifest. Leave it empty to build every entry.

The input is a comma-separated list of repository URLs on a single line:

```text
https://github.com/zitzhen/patchsplit,https://github.com/zitzhen/calamares-settings-zhento
```

Rules enforced by `scripts/select-software.sh`:

- Surrounding spaces are ignored, a trailing `.git` or `/` is normalized, and the
  full-width comma `，` and the ideographic comma `、` are accepted, because the
  field is typed by hand;
- Every URL **must already be listed** in `Software.list`. A URL that is missing
  from the manifest (or is not a GitHub repository URL at all) fails the
  `prepare` job, so **no package is built** by that run;
- The matrix follows the manifest order, and repeated URLs are selected once.

Publishing is unaffected by the filter: the `publish` job downloads the
previously published `.deb` files from the bucket and re-indexes them together
with the packages just built, keeping only the newest version of each package and
always preferring the freshly built one. A filtered run therefore never removes
another package from the apt index. See `scripts/merge-artifacts.sh`.

## Adding a package

1. Append a `https://github.com/<owner>/<repo>` URL to `Software.list`.
2. Make sure the upstream repository contains a `debian/` directory.
3. Run the **Publish apt repository to R2** workflow manually from the Actions tab.

Manifest rules (enforced by `scripts/parse-software-list.sh`):

- One HTTPS GitHub repository URL per line, e.g.
  `https://github.com/zitzhen/patchsplit`;
- A trailing `.git` or `/` is accepted and normalized;
- An optional `#` fragment pins what is built instead of following the default
  branch: `#tag=v1.5.1`, `#latest-tag` or `#branch=dev` (see
  [Pinning an upstream ref](#pinning-an-upstream-ref));
- An optional `arm64=true` / `arm64=false` flag after whitespace controls
  whether the repository is also built on `arm64` (default `false`);
- Blank lines and lines starting with `#` are ignored; an inline `#` preceded by
  whitespace starts a comment, while a `#` attached to the URL is the fragment;
- Duplicate URLs are ignored (a warning is printed); the same URL with
  conflicting fragments or `arm64` flags is an error;
- The upstream repository **must** contain a valid `debian/` directory and
  produce an `amd64` (and, when `arm64=true`, `arm64`) `.deb`.

## Pinning an upstream ref

By default an entry follows the upstream default branch, which means a new
upstream commit — even one that does not bump `debian/changelog` — changes the
published package on the next run. To build something fixed instead, append a
fragment to the URL in `Software.list`:

```
https://github.com/zitzhen/patchsplit#tag=v1.5.1                 # that exact tag
https://github.com/zitzhen/calamares-settings-zhento#latest-tag  # the newest stable tag
https://github.com/zitzhen/kzhento-installer-prompt#branch=dev   # that exact branch
https://github.com/zitzhen/kzhento-icon                          # default branch, as before
```

These are alternatives, not a manifest: the same URL twice with two different
fragments is rejected, because one run publishes one version of a package.

Notes:

- `#tag=` and `#branch=` fail the build if the ref does not exist upstream;
  nothing falls back to the default branch, so a typo cannot quietly publish the
  wrong thing.
- `#latest-tag` is resolved when the build starts, so the package tracks upstream
  releases without editing the manifest. Prerelease tags (`alpha`, `beta`, `rc`,
  `pre`, `preview`, `dev`, `devel`, `snapshot`, `canary`, `nightly`) are skipped
  so a release candidate is never shipped as the stable package; pin `#tag=` to
  publish one deliberately. A repository with no tags at all fails the build.
- The resolved commit is recorded as `source` in the build log under `/log/`, so
  a `.deb` can be traced back to the exact upstream commit even when the entry
  tracks a moving ref.
- The **Build check** workflow builds an entry when it is new relative to the
  base revision; changing only the fragment counts as new, so a re-pinned entry
  is still validated before the next publish.

## Repository configuration

Add the following secrets and variables under **Settings -> Secrets and variables -> Actions**.

### Secrets

| Name | Description |
| --- | --- |
| `R2_ACCOUNT_ID` | Cloudflare account ID used to derive the S3 endpoint. |
| `R2_ACCESS_KEY_ID` | Access Key ID of the R2 API token. |
| `R2_SECRET_ACCESS_KEY` | Secret Access Key of the R2 API token. |
| `R2_BUCKET` | Name of the bucket serving the KzhenTo apt repository. |
| `APT_GPG_PRIVATE_KEY` | ASCII-armored private key used to sign the indexes, with fingerprint `36A6C7EDED83B296BBBC34F874F53477AD7D8AE5`; export it with `gpg --armor --export-secret-keys 36A6C7EDED83B296BBBC34F874F53477AD7D8AE5`. |
| `APT_GPG_PASSPHRASE` | Passphrase for the private key; leave empty if the key has no passphrase. |
| `APP_KEY` | Private key of the GitHub App (`6027139`, installation `188292941`) used to push the build logs into `zitzhen/KSS-build-History` and publish its releases. |

### Variables

| Name | Description |
| --- | --- |
| `APT_GPG_KEY_ID` | Signing key fingerprint used by KzhenTo: `36A6C7EDED83B296BBBC34F874F53477AD7D8AE5`. |
| `APT_REPO_URL` | Public apt endpoint used in workflow logs; default: `https://apt.kzhento.zitzhen.cn`. |

The S3 endpoint is derived as `https://${R2_ACCOUNT_ID}.r2.cloudflarestorage.com`.

## Local development

```bash
./scripts/parse-software-list.sh Software.list
./scripts/build-deb.sh https://github.com/zitzhen/patchsplit /tmp/debs
```

The test suites that the **Script checks** workflow runs on every push:

```bash
./scripts/test-build-deb-exit-status.sh   # build-deb exit statuses and logs
./scripts/test-build-logs.sh              # log naming, staging and /log/ index
./scripts/test-log-release.sh             # log repository mirror and releases
./scripts/test-repository-filter.sh       # the repositories input and merge
./scripts/test-release-metadata.sh        # Release Origin/Label/Description
./scripts/test-upstream-ref.sh            # #tag=/#latest-tag/#branch= pins
./scripts/test-multi-arch.sh              # arm64=true flag, matrix expansion and multi-arch indexing
```

Local builds need `git`, `devscripts`, `equivs`, `dpkg-dev`, and `sudo` for installing build dependencies.

## DCO and Git hooks

Every commit must carry a `Signed-off-by` trailer. The versioned hooks in
`.githooks/` add and verify it. After cloning, enable them locally:

```bash
git config core.hooksPath .githooks
```

The hooks use the local `user.name` and `user.email` Git configuration.

## License

AGPL-3.0-only. See the license header in `Software.list`.
