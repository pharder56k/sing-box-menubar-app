#!/usr/bin/env bash
set -euo pipefail

# render-homebrew-cask.sh <version> <dmg-path-or-sha256> [output-path]
#
# Refreshes packaging/homebrew/Casks/sing-box-menubar.rb for a release:
# rewrites the `version` and `sha256` stanzas from the given arguments.
# - <version>        SemVer without leading "v" (e.g. 0.4.4). Defaults to ./VERSION.
# - <dmg-path-or-sha> Path to the release DMG (its sha256 is computed),
#                    or a literal 64-hex sha256 string.
# - [output-path]    Defaults to packaging/homebrew/Casks/sing-box-menubar.rb.
#
# This only renders the cask draft inside this repo; publishing happens by
# copying it into the pharder56k/homebrew-tap repo (see packaging/homebrew/README.md).

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${ROOT_DIR}"

DEFAULT_CASK="${ROOT_DIR}/packaging/homebrew/Casks/sing-box-menubar.rb"
usage() {
    echo "Usage: $0 <version> <dmg-path-or-sha256> [output-path]" >&2
}

VERSION_ARG="${1:-}"
if [[ -z "${VERSION_ARG}" ]]; then
    if [[ -f "${ROOT_DIR}/VERSION" ]]; then
        VERSION_ARG="$(tr -d '[:space:]' < "${ROOT_DIR}/VERSION")"
    fi
fi
if [[ -z "${VERSION_ARG}" ]]; then
    echo "ERROR: missing <version> argument (and no VERSION file)." >&2
    usage; exit 1
fi
VERSION_ARG="${VERSION_ARG#v}"
if [[ ! "${VERSION_ARG}" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.-]+)?$ ]]; then
    echo "ERROR: invalid semver '${VERSION_ARG}'." >&2
    exit 1
fi

SOURCE_ARG="${2:-}"
if [[ -z "${SOURCE_ARG}" ]]; then
    echo "ERROR: missing <dmg-path-or-sha256> argument." >&2
    usage; exit 1
fi

if [[ "${SOURCE_ARG}" =~ ^[0-9a-fA-F]{64}$ ]]; then
    SHA256="$(printf '%s' "${SOURCE_ARG}" | tr '[:upper:]' '[:lower:]')"
else
    if [[ ! -f "${SOURCE_ARG}" ]]; then
        echo "ERROR: DMG not found: ${SOURCE_ARG}" >&2
        exit 1
    fi
    SHA256="$(shasum -a 256 "${SOURCE_ARG}" | awk '{print $1}')"
fi

OUTPUT_PATH="${3:-${DEFAULT_CASK}}"
if [[ ! -f "${OUTPUT_PATH}" ]]; then
    echo "ERROR: template cask not found: ${OUTPUT_PATH}" >&2
    exit 1
fi

TMP_CASK="$(mktemp "${TMPDIR:-/tmp}/sing-box-menubar-cask.XXXXXX")"
trap 'rm -f "${TMP_CASK}"' EXIT

# Rewrite only the version / sha256 stanzas; everything else is preserved.
python3 - "${OUTPUT_PATH}" "${TMP_CASK}" "${VERSION_ARG}" "${SHA256}" <<'PY'
import re, sys
src, dst, version, sha256 = sys.argv[1:5]
text = open(src, encoding="utf-8").read()
text, n1 = re.subn(r'^(\s*version\s+")([^"]+)(")', rf'\g<1>{version}\g<3>', text, count=1, flags=re.M)
text, n2 = re.subn(r'^(\s*sha256\s+")([^"]+)(")', rf'\g<1>{sha256}\g<3>', text, count=1, flags=re.M)
if n1 != 1 or n2 != 1:
    sys.exit(f"ERROR: expected exactly one version and one sha256 stanza (got version={n1}, sha256={n2})")
open(dst, "w", encoding="utf-8").write(text)
print(f"rendered version={version} sha256={sha256}")
PY

chmod 0644 "${TMP_CASK}"
mv -f "${TMP_CASK}" "${OUTPUT_PATH}"
trap - EXIT

echo "==> Updated ${OUTPUT_PATH}"
echo "    version ${VERSION_ARG}"
echo "    sha256  ${SHA256}"
echo "==> Next: copy this cask into pharder56k/homebrew-tap (Casks/sing-box-menubar.rb), commit and push."
echo "    Verify with: ruby -c ${OUTPUT_PATH}"
