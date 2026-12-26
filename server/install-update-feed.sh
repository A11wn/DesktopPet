#!/bin/bash
# Bootstrap the public, stable Sparkle feed on the existing T19 download host.
set -euo pipefail
[[ $EUID == 0 && $# == 1 && -f $1 ]] || {
    echo "Usage: sudo bash install-update-feed.sh <signed-empty-appcast.xml>" >&2
    exit 1
}
feed=$1
config=/etc/caddy/Caddyfile
download_dir=/srv/desktop-pet-demo-downloads/updates
exec 9>/run/lock/xuegao-update-feed.lock
flock 9

# Check the seed's shape. Its EdDSA signature must be verified on the release Mac.
python3 - "$feed" <<'PY'
import sys
import xml.etree.ElementTree as ET
from pathlib import Path

data = Path(sys.argv[1]).read_bytes()
channel = ET.fromstring(data).find("channel")
if (channel is None or channel.findall("item") or
        channel.findtext("link") != "https://pet-api.example.invalid/updates/appcast.xml" or
        b"<!-- sparkle-signatures:" not in data):
    sys.exit("Expected the signed empty stable appcast.")
PY

scratch=$(mktemp -d)
candidate=$(mktemp /etc/caddy/.xuegao-updates.XXXXXX)
trap 'rm -f -- "$candidate"; rm -rf -- "$scratch"' EXIT
cp -p -- "$config" "$scratch/original"
python3 - "$scratch/original" "$candidate" <<'PY'
import sys
from pathlib import Path

source, target = map(Path, sys.argv[1:])
original = source.read_bytes()
anchor = b"http://127.0.0.1:19163 {\n"
route = b"""    # BEGIN XUEGAO UPDATES
    handle_path /updates/* {
        root * /srv/desktop-pet-demo-downloads/updates
        header /appcast.xml Cache-Control "no-cache"
        file_server
    }
    # END XUEGAO UPDATES
"""
if original.count(anchor) != 1:
    sys.exit("Download host does not match the installed T19 configuration.")
if route in original[original.index(anchor):].split(b"\n}", 1)[0]:
    target.write_bytes(original)
elif b"XUEGAO UPDATES" in original:
    sys.exit("Existing updates route differs. Inspect it before installing.")
else:
    target.write_bytes(original.replace(anchor, anchor + route, 1))
PY
chown --reference="$config" "$candidate"
chmod --reference="$config" "$candidate"
caddy validate --adapter caddyfile --config "$candidate"
install -d -m 0755 "$download_dir"
# A fresh installation must never replace a feed that already offers real updates.
if [[ ! -e "$download_dir/appcast.xml" ]]; then
    seed=$(mktemp "$download_dir/.appcast.XXXXXX")
    install -m 0644 "$feed" "$seed"
    mv -T "$seed" "$download_dir/appcast.xml"
fi
if ! cmp -s "$config" "$candidate"; then
    cmp -s "$config" "$scratch/original" || { echo "Caddyfile changed, retry installation." >&2; exit 1; }
    mv -T "$candidate" "$config"
    if ! systemctl reload caddy; then
        cp -p "$scratch/original" "$candidate"
        mv -T "$candidate" "$config"
        systemctl reload caddy
        exit 1
    fi
fi
curl -fsS --max-time 10 http://127.0.0.1:19163/updates/appcast.xml -o "$scratch/served.xml"
cmp "$download_dir/appcast.xml" "$scratch/served.xml"
