#!/bin/bash
set -euo pipefail

client_dir="$(cd "$(dirname "$0")/.." && pwd)"
version=2.10.1
sha256=1a856d2a9edb8e628de88121d7be04cf0e2167f8641650b78fca00b14244cf27
asset="Sparkle-$version.tar.xz"
destination="$client_dir/.build/Sparkle-$version"
ready() {
    [[ -f "$destination/.verified-$sha256" &&
       -x "$destination/Sparkle.framework/Sparkle" &&
       -x "$destination/bin/sign_update" && -x "$destination/bin/generate_appcast" ]]
}
if ready; then printf '%s\n' "$destination"; exit 0; fi

mkdir -p "$client_dir/.build"
staging="$(mktemp -d "$client_dir/.build/sparkle.XXXXXXXX")"
trap 'rm -rf "$staging"' EXIT
archive="${SPARKLE_ARCHIVE:-$staging/$asset}"
if [[ -z "${SPARKLE_ARCHIVE:-}" ]]; then
    curl_flags=(--fail --silent --show-error --location --proto '=https' --proto-redir '=https' --connect-timeout 10 --max-time 240)
    if ! /usr/bin/curl "${curl_flags[@]}" "https://github.com/sparkle-project/Sparkle/releases/download/$version/$asset" -o "$archive"; then
        /usr/bin/curl "${curl_flags[@]}" -H 'Accept: application/octet-stream' \
            'https://api.github.com/repos/sparkle-project/Sparkle/releases/assets/673946481' -o "$archive"
    fi
fi
actual="$(/usr/bin/shasum -a 256 "$archive")"
[[ "${actual%% *}" == "$sha256" ]] || { echo "Sparkle $version archive checksum mismatch" >&2; exit 1; }
mkdir "$staging/release"
/usr/bin/tar -xf "$archive" -C "$staging/release" ./Sparkle.framework ./bin ./LICENSE
touch "$staging/release/.verified-$sha256"
# A competing build may install the same verified release first.
/usr/bin/python3 - "$staging/release" "$destination" <<'PY'
import errno
import os
import sys

try:
    os.rename(sys.argv[1], sys.argv[2])
except OSError as error:
    if error.errno not in (errno.EEXIST, errno.ENOTEMPTY):
        raise
PY
ready || { echo "Incomplete Sparkle release in $destination" >&2; exit 1; }
printf '%s\n' "$destination"
