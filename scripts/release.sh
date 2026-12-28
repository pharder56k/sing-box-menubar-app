#!/usr/bin/env bash
set -euo pipefail

# release.sh <version> — build, test, package, tag, push, and publish a GitHub Release
# for the public repository https://github.com/pharder56k/sing-box-menubar-app
#
# Requirements:
#   - swift build / swift test work on this host (Command Line Tools only, no Xcode)
#   - gh CLI is installed and authenticated (public repo, no token needed for release)
#   - git working tree is clean
#
# Security: never logs or persists any API/subscription secrets; only touches the public repo.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

GH_REPO="pharder56k/sing-box-menubar-app"
DRY_RUN=0
CORE_BIN_ARG=""
HIGHLIGHTS_FILE_ARG=""
SING_BOX_VERSION="${SING_BOX_VERSION:-1.14.8}"

usage() {
    cat <<EOF
Usage: $0 <version> [options]

Arguments:
  <version>              SemVer version to release, strictly greater than the current VERSION (e.g. 0.5.0)

Options:
  --core-bin <path>      Explicit sing-box binary to bundle (highest priority)
  --highlights <path>    Optional Markdown file with curated Chinese highlights (overrides RELEASE_HIGHLIGHTS_FILE)
  --dry-run              Build & generate checksum/notes only; do NOT commit/tag/push/release
  -h, --help             Show this help

Environment:
  SING_BOX_BIN           Path to sing-box binary (lower priority than --core-bin)
  SING_BOX_VERSION       Pinned sing-box core version to download as fallback (default: ${SING_BOX_VERSION})
  RELEASE_HIGHLIGHTS_FILE Optional Markdown file with curated highlights for the GitHub Release notes
EOF
}

if [[ $# -lt 1 ]]; then
    echo "ERROR: missing <version> argument." >&2
    usage >&2
    exit 1
fi

RELEASE_VERSION="$1"
shift

while [[ $# -gt 0 ]]; do
    case "$1" in
        --core-bin)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --core-bin requires a path argument." >&2
                exit 1
            fi
            CORE_BIN_ARG="$2"
            shift 2
            ;;
        --highlights)
            if [[ $# -lt 2 ]]; then
                echo "ERROR: --highlights requires a file path argument." >&2
                exit 1
            fi
            HIGHLIGHTS_FILE_ARG="$2"
            shift 2
            ;;
        --dry-run)
            DRY_RUN=1
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "ERROR: Unknown option: $1" >&2
            usage >&2
            exit 1
            ;;
    esac
done

# ---- semver helpers (python3 is guaranteed on macOS CLT) ----

is_semver() {
    [[ "$1" =~ ^v?[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?(\+[0-9A-Za-z.-]+)?$ ]]
}

normalize_semver() {
    # Strip leading v/V and build metadata; keep prerelease.
    printf '%s' "$1" | sed -E 's/^[vV]//; s/\+.*$//'
}

semver_gt() {
    # exit 0 when $1 > $2, else 1
    python3 - "$1" "$2" <<'PY'
import sys
def parse(v):
    v = v.strip().lstrip('vV')
    main = v.split('+')[0].split('-')[0]
    return [int(x) for x in main.split('.')[:3]]
sys.exit(0 if parse(sys.argv[1]) > parse(sys.argv[2]) else 1)
PY
}

if ! is_semver "${RELEASE_VERSION}"; then
    echo "ERROR: invalid semver '${RELEASE_VERSION}'." >&2
    exit 1
fi

if [[ ! -f VERSION ]]; then
    echo "ERROR: VERSION file missing at ${ROOT_DIR}/VERSION" >&2
    exit 1
fi

CURRENT_VERSION="$(tr -d '[:space:]' < VERSION)"
if ! is_semver "${CURRENT_VERSION}"; then
    echo "ERROR: current VERSION '${CURRENT_VERSION}' is not valid semver." >&2
    exit 1
fi

if ! semver_gt "${RELEASE_VERSION}" "${CURRENT_VERSION}"; then
    echo "ERROR: new version ${RELEASE_VERSION} must be strictly greater than current VERSION ${CURRENT_VERSION}." >&2
    exit 1
fi

if ! git rev-parse --is-inside-work-tree >/dev/null 2>&1; then
    echo "ERROR: not inside a git work tree." >&2
    exit 1
fi

# Spec: require a clean tree for a real release. --dry-run only builds and
# generates artifacts locally (no commit/tag/push), so it may run on the
# current uncommitted working tree; the original VERSION is restored on exit.
if [[ "${DRY_RUN}" != "1" && -n "$(git status --porcelain)" ]]; then
    echo "ERROR: git working tree is dirty. Commit or stash changes before releasing." >&2
    git status --short >&2
    exit 1
fi

echo "==> Releasing SingBoxMenuBar v${RELEASE_VERSION} (current ${CURRENT_VERSION}, dry-run=${DRY_RUN})"

# ---- write VERSION + commit (unless already consistent) ----
# Preserve the exact bytes (including the trailing newline, which
# $(cat ...) would strip) so the dry-run restore is byte-identical.
ORIGINAL_VERSION_CONTENT="$(cat VERSION; echo x)"
ORIGINAL_VERSION_CONTENT="${ORIGINAL_VERSION_CONTENT%x}"
if [[ "$(tr -d '[:space:]' < VERSION)" != "${RELEASE_VERSION}" ]]; then
    printf '%s\n' "${RELEASE_VERSION}" > VERSION
    if [[ "${DRY_RUN}" == "0" ]]; then
        git add VERSION
        git commit -m "chore(release): v${RELEASE_VERSION}"
        echo "==> Committed VERSION bump"
    else
        echo "==> [dry-run] would write VERSION=${RELEASE_VERSION} and commit chore(release): v${RELEASE_VERSION} (VERSION restored on exit)"
    fi
else
    echo "==> VERSION already equals ${RELEASE_VERSION}; skipping commit"
fi

# Dry-run must leave the working tree untouched: restore the original VERSION
# content on any exit (success or failure) while still exercising the
# versioned packaging path with the target version.
if [[ "${DRY_RUN}" == "1" ]]; then
    restore_dry_run_version() {
        printf '%s' "${ORIGINAL_VERSION_CONTENT}" > "${ROOT_DIR}/VERSION"
    }
    trap restore_dry_run_version EXIT
fi

# ---- build & test ----
echo "==> swift build"
swift build

echo "==> swift test"
swift test

# ---- resolve sing-box core binary ----
resolve_core_bin() {
    # 1. --core-bin
    if [[ -n "${CORE_BIN_ARG}" ]]; then
        if [[ -x "${CORE_BIN_ARG}" ]]; then
            echo "${CORE_BIN_ARG}"
            return 0
        fi
        echo "ERROR: --core-bin is not an executable file: ${CORE_BIN_ARG}" >&2
        return 1
    fi
    # 2. SING_BOX_BIN env
    if [[ -n "${SING_BOX_BIN:-}" ]]; then
        if [[ -x "${SING_BOX_BIN}" ]]; then
            echo "${SING_BOX_BIN}"
            return 0
        fi
        echo "ERROR: \$SING_BOX_BIN is not an executable file: ${SING_BOX_BIN}" >&2
        return 1
    fi
    # Cache a copy under dist/.core-cache first: package-app.sh does
    # `rm -rf dist/SingBoxMenuBar.app` before assembling, so reusing the
    # bundled binary in place would delete the source mid-packaging.
    local cached="${ROOT_DIR}/dist/.core-cache/bundled-sing-box"
    if [[ -x "${cached}" ]]; then
        echo "${cached}"
        return 0
    fi
    # 3. previously bundled core (copied to the cache, never used in place)
    local bundled="${ROOT_DIR}/dist/SingBoxMenuBar.app/Contents/Resources/bundled-sing-box"
    if [[ -x "${bundled}" ]]; then
        mkdir -p "${ROOT_DIR}/dist/.core-cache"
        cp "${bundled}" "${cached}"
        chmod 0755 "${cached}"
        if command -v codesign >/dev/null 2>&1; then
            codesign --force --sign - "${cached}" >/dev/null 2>&1 || true
        fi
        echo "${cached}"
        return 0
    fi
    # 4. download from official sing-box GitHub release (macOS arm64, pinned + sha256 verified)
    download_sing_box_core
}

download_sing_box_core() {
    local ver="${SING_BOX_VERSION}"
    echo "==> No local sing-box core found; downloading sing-box v${ver} (darwin-arm64) from GitHub..." >&2

    local meta asset_url asset_digest
    meta="$(curl -fsSL -H "Accept: application/vnd.github+json" \
        -H "User-Agent: sing-box-menubar-release" \
        "https://api.github.com/repos/SagerNet/sing-box/releases/tags/v${ver}")" \
        || { echo "ERROR: failed to fetch sing-box release metadata for v${ver}" >&2; return 1; }

    read -r asset_url asset_digest <<< "$(python3 - "${meta}" <<'PY'
import json, sys
release = json.loads(sys.argv[1])
for a in release.get("assets", []):
    if a["name"].endswith("darwin-arm64.tar.gz"):
        digest = (a.get("digest") or "")
        if digest.lower().startswith("sha256:"):
            digest = digest[7:]
        print(a["browser_download_url"], digest)
        break
else:
    sys.exit("no darwin-arm64.tar.gz asset found")
PY
)" || { echo "ERROR: could not locate sing-box darwin-arm64 asset for v${ver}" >&2; return 1; }

    if [[ -z "${asset_digest}" || "${asset_digest}" == "None" ]]; then
        echo "ERROR: sing-box release asset has no sha256 digest; refusing to download unverified core." >&2
        return 1
    fi

    local workdir
    workdir="$(mktemp -d "${ROOT_DIR}/dist/.core-dl.XXXXXX")"
    local tarball="${workdir}/sing-box.tar.gz"
    curl -fsSL -o "${tarball}" "${asset_url}" || { echo "ERROR: failed to download ${asset_url}" >&2; return 1; }

    local actual
    actual="$(shasum -a 256 "${tarball}" | awk '{print $1}')"
    if [[ "${actual}" != "$(printf '%s' "${asset_digest}" | tr '[:upper:]' '[:lower:]')" ]]; then
        echo "ERROR: sing-box tarball sha256 mismatch (expected ${asset_digest}, got ${actual})." >&2
        return 1
    fi

    tar -xzf "${tarball}" -C "${workdir}"
    local extracted
    extracted="$(find "${workdir}" -type f -name 'sing-box' | head -n 1)"
    if [[ -z "${extracted}" || ! -x "${extracted}" ]]; then
        echo "ERROR: could not locate extracted sing-box binary." >&2
        return 1
    fi
    # Cache the verified binary outside the temp workdir: package-app.sh copies
    # it into the .app, so the workdir must survive until packaging is done.
    # (Intentionally not cleaned up here; it lives under dist/ and is tiny.)
    mkdir -p "${ROOT_DIR}/dist/.core-cache/${ver}"
    local cached="${ROOT_DIR}/dist/.core-cache/${ver}/sing-box"
    cp "${extracted}" "${cached}"
    chmod 0755 "${cached}"
    if command -v codesign >/dev/null 2>&1; then
        codesign --force --sign - "${cached}" >/dev/null 2>&1 || true
    fi
    rm -rf "${workdir}"
    echo "${cached}"
}

CORE_BIN="$(resolve_core_bin)" || { echo "ERROR: unable to resolve a sing-box core binary." >&2; exit 1; }

# Capture the bundled core version for release notes.
CORE_VERSION_FOR_NOTES="${SING_BOX_VERSION}"
if [[ -x "${CORE_BIN}" ]]; then
    detected_core_ver="$("${CORE_BIN}" version 2>/dev/null | head -n 1 || true)"
    if [[ -n "${detected_core_ver}" ]]; then
        CORE_VERSION_FOR_NOTES="${detected_core_ver}"
    fi
fi

echo "==> Using sing-box core: ${CORE_BIN} (${CORE_VERSION_FOR_NOTES})"

# ---- package ----
echo "==> Packaging .app + .dmg (bundle-core + dmg)"
./scripts/package-app.sh --bundle-core "${CORE_BIN}" --dmg

# ---- versioned artifacts + sha256 + release notes ----
DIST_DIR="${ROOT_DIR}/dist"
VERSIONED_DMG="${DIST_DIR}/SingBoxMenuBar-${RELEASE_VERSION}.dmg"
SHA256_FILE="${DIST_DIR}/SingBoxMenuBar-${RELEASE_VERSION}.dmg.sha256"
NOTES_FILE="${DIST_DIR}/release-notes-v${RELEASE_VERSION}.md"

echo "==> Generating versioned DMG artifact"
cp "${DIST_DIR}/SingBoxMenuBar.dmg" "${VERSIONED_DMG}"

echo "==> Generating SHA256 checksum"
( cd "${DIST_DIR}" && shasum -a 256 "SingBoxMenuBar-${RELEASE_VERSION}.dmg" ) \
    | awk -v name="SingBoxMenuBar-${RELEASE_VERSION}.dmg" '{print $1 "  " name}' \
    > "${SHA256_FILE}"

echo "==> Generating release notes"
LAST_TAG="$(git describe --tags --abbrev=0 2>/dev/null || true)"
LOG_RANGE="HEAD"
if [[ -n "${LAST_TAG}" ]]; then
    LOG_RANGE="${LAST_TAG}..HEAD"
fi

RAW_COMMIT_LOG="$(git log --oneline --no-merges "${LOG_RANGE}" 2>/dev/null || true)"
HIGHLIGHTS_SOURCE="${HIGHLIGHTS_FILE_ARG:-${RELEASE_HIGHLIGHTS_FILE:-}}"

if [[ -n "${HIGHLIGHTS_SOURCE}" && ! -r "${HIGHLIGHTS_SOURCE}" ]]; then
    echo "ERROR: highlights file not found or not readable: ${HIGHLIGHTS_SOURCE}" >&2
    exit 1
fi

GENERATED_HIGHLIGHTS=""
if [[ -n "${HIGHLIGHTS_SOURCE}" ]]; then
    GENERATED_HIGHLIGHTS="$(cat "${HIGHLIGHTS_SOURCE}")"
else
    GENERATED_HIGHLIGHTS="$(python3 - "${RAW_COMMIT_LOG}" <<'PY'
import re, sys

raw = sys.argv[1]
noise_prefixes = (
    "chore(release)",
    "chore(homebrew)",
    "fix(tests)",
    "fix(test)",
    "test(",
    "test:",
    "ci(",
    "ci:",
    "merge pull request",
    "merge branch",
)
conv_re = re.compile(r'^(feat|fix|perf|refactor|style|docs|chore|build|revert)(?:\([^)]*\))?!?\s*:\s*(.+)$', re.I)

items = []
for line in raw.splitlines():
    line = line.strip()
    if not line:
        continue
    parts = line.split(None, 1)
    if len(parts) < 2:
        continue
    subject = parts[1].strip()
    low = subject.lower()
    if any(low.startswith(p) for p in noise_prefixes):
        continue
    m = conv_re.match(subject)
    if m:
        kind_raw = m.group(1).lower()
        body = m.group(2).strip()
        tag = "新功能" if kind_raw == "feat" else ("修复" if kind_raw in ("fix", "revert") else "优化")
        if body:
            items.append(f"- [{tag}] {body}")
    else:
        items.append(f"- [优化] {subject}")

if not items:
    items.append("- [优化] 稳定性与细节维护更新")

print("\n".join(items))
PY
)"
fi

{
    echo "# SingBoxMenuBar v${RELEASE_VERSION}"
    echo ""
    echo "- 发布日期：$(date '+%Y-%m-%d')"
    echo "- 内置 sing-box 核心：${CORE_VERSION_FOR_NOTES}"
    echo ""
    echo "## 更新亮点"
    echo ""
    printf '%s\n' "${GENERATED_HIGHLIGHTS}"
    echo ""
    echo "<details>"
    echo "<summary>完整提交记录</summary>"
    echo ""
    echo '```'
    printf '%s\n' "${RAW_COMMIT_LOG}"
    echo '```'
    echo ""
    echo "</details>"
    echo ""
    echo "## 许可说明"
    echo ""
    echo "本应用内置的 sing-box 核心遵循 [GPL-3.0](https://github.com/SagerNet/sing-box/blob/dev-next/LICENSE) 许可；"
    echo "SingBoxMenuBar 自身代码见 [GitHub 仓库](https://github.com/pharder56k/sing-box-menubar-app)。"
} > "${NOTES_FILE}"

echo "==> Artifacts:"
echo "    ${VERSIONED_DMG}"
echo "    ${SHA256_FILE}"
echo "    ${NOTES_FILE}"

if [[ "${DRY_RUN}" == "1" ]]; then
    echo "==> [dry-run] Skipping commit/tag/push/release."
    exit 0
fi

# ---- tag + push ----
echo "==> Tagging v${RELEASE_VERSION}"
git tag -a "v${RELEASE_VERSION}" -m "v${RELEASE_VERSION}"

echo "==> Pushing main + tags"
git push origin main --follow-tags

# ---- GitHub Release ----
if ! command -v gh >/dev/null 2>&1; then
    echo "ERROR: gh CLI not found. Release artifacts are ready; publish manually with:" >&2
    echo "  gh release create v${RELEASE_VERSION} ${VERSIONED_DMG} ${SHA256_FILE} --title \"SingBoxMenuBar v${RELEASE_VERSION}\" --notes-file ${NOTES_FILE}" >&2
    exit 1
fi

echo "==> Creating GitHub Release v${RELEASE_VERSION}"
gh release create "v${RELEASE_VERSION}" \
    "${VERSIONED_DMG}" \
    "${SHA256_FILE}" \
    --repo "${GH_REPO}" \
    --title "SingBoxMenuBar v${RELEASE_VERSION}" \
    --notes-file "${NOTES_FILE}"

echo "==> Release complete: v${RELEASE_VERSION}"

# ---- refresh the Homebrew cask draft (does not touch VERSION) ----
if [[ -x "${ROOT_DIR}/scripts/render-homebrew-cask.sh" && -f "${VERSIONED_DMG}" ]]; then
    echo "==> Refreshing Homebrew cask draft for v${RELEASE_VERSION}"
    "${ROOT_DIR}/scripts/render-homebrew-cask.sh" "${RELEASE_VERSION}" "${VERSIONED_DMG}" || \
        echo "WARN: render-homebrew-cask.sh failed; refresh packaging/homebrew/Casks/sing-box-menubar.rb manually." >&2
    echo "==> Next: if the rendered cask changed, commit it and push it to pharder56k/homebrew-tap"
    echo "    (Casks/sing-box-menubar.rb). See packaging/homebrew/README.md."
else
    echo "==> Homebrew: run scripts/render-homebrew-cask.sh ${RELEASE_VERSION} ${VERSIONED_DMG} to refresh the cask draft."
fi
