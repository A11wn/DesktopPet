#!/usr/bin/env bash
# Run as root: bash server/deploy.sh /srv/desktop-pet-demo-api/releases/<archive-sha256>
set -Eeuo pipefail
umask 077

die() { echo "$*" >&2; exit 1; }
[[ $EUID == 0 && $# == 1 ]] || die "Expected root and one extracted release directory"
release=$(realpath -e -- "$1")
[[ $release =~ ^/srv/desktop-pet-demo-api/releases/[0-9a-f]{64}$ ]] || die "Unexpected release location"
[[ -f $release/server/manage.py && -f $release/server/schema.sql ]] || die "Incomplete release"
unsafe=$(find "$release" \( ! -user root -o -perm /022 -o -type l \) -print -quit)
[[ -z $unsafe ]] || die "Release must be root-owned, without writable group/other bits or symlinks"
exec 9>/run/lock/desktop-pet-demo-api-deploy.lock
flock -x 9

base=/srv/desktop-pet-demo-api
current=$base/current
config=/etc/caddy/Caddyfile
unit=/etc/systemd/system/desktop-pet-demo-api.service
service=desktop-pet-demo-api.service
database=/var/lib/desktop-pet-demo-api/pet.sqlite3
[[ -f $config && ! -L $config ]] || die "Expected a regular Caddyfile"
[[ ! -e $current || -L $current ]] || die "Unexpected current release path"
systemctl is-active --quiet caddy || die "Caddy must be running"
prior_release=$(readlink "$current" || true)
was_active=0; systemctl is-active --quiet "$service" && was_active=1
was_enabled=0; systemctl is-enabled --quiet "$service" 2>/dev/null && was_enabled=1

install -d -m 0700 /var/backups/desktop-pet-demo-caddy
backup=$(mktemp -d "/var/backups/desktop-pet-demo-caddy/t23-$(date -u +%Y%m%dT%H%M%SZ)-XXXXXX")
cp -a -- "$config" "$backup/Caddyfile"
if [[ -f $unit ]]; then cp -a -- "$unit" "$backup/service"; fi
printf '%s\n' "$prior_release" > "$backup/previous-release"
# Validate inside the existing Caddyfile directory so relative imports still resolve.
candidate=$(mktemp /etc/caddy/.xuegao-t23.XXXXXX)
unit_temp=$(mktemp /etc/systemd/system/.xuegao-t23.XXXXXX)
link_dir=$(mktemp -d "$base/.switch.XXXXXX")
stack_changed=0
routes_changed=0
rollback() {
    local result=$?
    trap - EXIT HUP INT TERM
    set +e
    if [[ $result != 0 ]]; then
        echo "Deployment failed. Backup: $backup" >&2
        if [[ $routes_changed == 1 ]]; then
            cp --preserve=all -- "$backup/Caddyfile" "$candidate" &&
                mv -Tf -- "$candidate" "$config" && systemctl reload caddy ||
                echo "Caddy rollback needs attention" >&2
        fi
        if [[ $stack_changed == 1 ]]; then
            systemctl stop "$service"
            if [[ $was_enabled == 0 ]]; then systemctl disable "$service" 2>/dev/null; fi
            if [[ -n $prior_release ]]; then
                ln -sfn -- "$prior_release" "$link_dir/current" &&
                    mv -Tf -- "$link_dir/current" "$current"
            else
                rm -f -- "$current"
            fi
            if [[ -f $backup/service ]]; then
                cp --preserve=all -- "$backup/service" "$unit_temp" && mv -Tf -- "$unit_temp" "$unit"
            else
                rm -f -- "$unit"
            fi
            systemctl daemon-reload
            if [[ $was_active == 1 ]]; then systemctl start "$service"; fi
        fi
    fi
    rm -f -- "$candidate" "$unit_temp" "$link_dir/current"
    rmdir -- "$link_dir"
    exit "$result"
}
trap rollback EXIT
trap 'exit 130' HUP INT TERM

/usr/bin/python3 - "$backup/Caddyfile" "$candidate" <<'PY'
from pathlib import Path
import re
import sys

original = Path(sys.argv[1]).read_bytes()
source = original.decode()
marker = lambda name: rf"(?m)^#[ \t]+{name} XUEGAO T19-T20\b[^\n]*$"
starts = list(re.finditer(marker("BEGIN"), source))
ends = list(re.finditer(marker("END"), source))
if len(starts) != 1 or len(ends) != 1 or starts[0].end() >= ends[0].start():
    raise SystemExit("Expected a unique T19-T20 boundary")
left, right = starts[0].end(), ends[0].start()
managed = source[left:right]
routes = [
    ("memory.example.invalid", 19161, "/ /enter /timeline /keepsakes /assets/memory/* /api/memory/*"),
    ("studio.example.invalid", 19162, "/ /preview /preview/timeline /preview/keepsakes /assets/ops/* /assets/memory/* /api/admin/*"),
    ("pet-api.example.invalid", 19163, "/healthz /share /assets/sharing/* /api/pet/*"),
]
for host, fallback_port, paths in routes:
    host_pattern = rf"(?ms)^(?:https://)?{re.escape(host)}[ \t]+\{{[ \t]*\n(.*?)^\}}[ \t]*$"
    matches = list(re.finditer(host_pattern, managed))
    if len(matches) != 1:
        raise SystemExit(f"Expected one public host block for {host}")
    match = matches[0]
    section = match[1]
    prior = r"(?ms)^[ \t]*# BEGIN XUEGAO T23 ROUTE[ \t]*\n.*?^[ \t]*# END XUEGAO T23 ROUTE[ \t]*\n"
    section = re.sub(prior, "", section, count=1)
    fallback = list(re.finditer(rf"(?m)^([ \t]+)reverse_proxy 127\.0\.0\.1:{fallback_port}[ \t]*\{{[ \t]*$", section))
    if len(fallback) != 1 or "XUEGAO T23 ROUTE" in section or "127.0.0.1:19164" in section:
        raise SystemExit(f"Unexpected routing in {host}")
    indent, index = fallback[0][1], fallback[0].start()
    block = [
        "# BEGIN XUEGAO T23 ROUTE",
        f"@xuegao_api path {paths}",
        "reverse_proxy @xuegao_api 127.0.0.1:19164 {",
        "    header_up Host {http.request.host}",
        "    header_up X-Forwarded-For {http.request.remote.host}",
        "}",
        "# END XUEGAO T23 ROUTE",
    ]
    section = section[:index] + "".join(indent + line + "\n" for line in block) + section[index:]
    managed = managed[:match.start(1)] + section + managed[match.end(1):]
Path(sys.argv[2]).write_bytes((source[:left] + managed + source[right:]).encode())
PY
chown --reference="$config" "$candidate"
chmod --reference="$config" "$candidate"
caddy validate --adapter caddyfile --config "$candidate"

missing=()
/usr/bin/python3 -c 'import flask' 2>/dev/null || missing+=(python3-flask)
/usr/bin/python3 -c 'from PIL import Image,features; assert features.check("webp")' 2>/dev/null || missing+=(python3-pil)
if ! /usr/bin/python3 -m gunicorn --version >/dev/null 2>&1; then missing+=(python3-gunicorn); fi
if (( ${#missing[@]} )); then
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    if [[ ${missing[-1]} == python3-gunicorn ]] && ! apt-cache show python3-gunicorn 2>/dev/null | grep -x 'Package: python3-gunicorn' >/dev/null; then
        missing[-1]=gunicorn
    fi
    apt-get install -y --no-install-recommends "${missing[@]}"
fi
/usr/bin/python3 -m gunicorn --version
if ! getent passwd desktop-pet-demo-api >/dev/null; then
    useradd --system --user-group --home-dir /var/lib/desktop-pet-demo-api --no-create-home --shell /usr/sbin/nologin desktop-pet-demo-api
fi
install -d -o desktop-pet-demo-api -g desktop-pet-demo-api -m 0700 /var/lib/desktop-pet-demo-api
install -d -o root -g root -m 0700 /etc/desktop-pet-demo-api
chmod a+x "$base" "$base/releases"
chmod a+rx "$release" "$release/server"
find "$release/server" -type f \( -name '*.py' -o -name '*.sql' \) -exec chmod a+r {} +
find "$release/server/templates" "$release/server/web" -type d -exec chmod a+rx {} +
find "$release/server/templates" "$release/server/web" -type f -exec chmod a+r {} +
runuser -u desktop-pet-demo-api -- test -r "$release/server/schema.sql" || die "Service account cannot traverse release"
cd "$release"
XUEGAO_DATABASE="$database" /usr/bin/python3 -B -m server.manage init-access /etc/desktop-pet-demo-api
[[ $(stat -c '%u:%a' /etc/desktop-pet-demo-api/access.env) == 0:600 ]] || die "Unexpected access.env permissions"
if [[ -f $database ]]; then
    # SQLite's online backup includes committed WAL pages. Never overwrite live data on rollback.
    /usr/bin/python3 - "$database" "$backup/pet.sqlite3" <<'PY'
import sqlite3
import sys
from contextlib import closing
with closing(sqlite3.connect(f"file:{sys.argv[1]}?mode=ro", uri=True)) as db, closing(sqlite3.connect(sys.argv[2])) as snapshot:
    db.backup(snapshot)
PY
fi

cat > "$unit_temp" <<'UNIT'
[Unit]
Description=Xuegao desktop pet API
After=network.target

[Service]
User=desktop-pet-demo-api
Group=desktop-pet-demo-api
WorkingDirectory=/srv/desktop-pet-demo-api/current
EnvironmentFile=/etc/desktop-pet-demo-api/access.env
Environment=XUEGAO_DATABASE=/var/lib/desktop-pet-demo-api/pet.sqlite3
Environment=PYTHONDONTWRITEBYTECODE=1
ExecStart=/usr/bin/python3 -m gunicorn --bind 127.0.0.1:19164 --workers 2 --threads 2 --timeout 30 server:create_app()
Restart=on-failure
RestartSec=2
UMask=0077
NoNewPrivileges=true
PrivateTmp=true
ProtectHome=true
ProtectSystem=strict
StateDirectory=desktop-pet-demo-api
StateDirectoryMode=0700

[Install]
WantedBy=multi-user.target
UNIT
chmod 0644 "$unit_temp"

local_https() {
    local host=$1 path=$2
    shift 2
    curl -q --noproxy '*' --silent --show-error --max-time 8 \
        --resolve "$host:443:127.0.0.1" "$@" "https://$host$path"
}
root_host=example.invalid
api=pet-api.example.invalid
memory=memory.example.invalid
ops=studio.example.invalid
local_https "$root_host" / -f -o "$backup/root-before"
stack_changed=1
ln -s -- "$release" "$link_dir/current"
mv -Tf -- "$link_dir/current" "$current"
mv -Tf -- "$unit_temp" "$unit"
systemctl daemon-reload
systemctl restart "$service"
for ((i=0; i<25; i++)); do
    if curl -q --noproxy '*' -fsS --max-time 2 -H "Host: $api" \
            http://127.0.0.1:19164/healthz -o "$backup/health-local.json" 2>/dev/null; then break; fi
    sleep 1
done
/usr/bin/python3 -c 'import json,sys; assert json.load(open(sys.argv[1])) == {"service":"pet-api","status":"ok"}' "$backup/health-local.json"
systemctl is-active --quiet "$service"
cmp -s -- "$config" "$backup/Caddyfile" || die "Caddyfile changed during deployment"
if ! cmp -s -- "$config" "$candidate"; then
    routes_changed=1
    mv -Tf -- "$candidate" "$config"
    systemctl reload caddy
fi

check_status() {
    local host=$1 path=$2 expected=$3 result
    result=$(local_https "$host" "$path" -o /dev/null -w '%{http_code}')
    [[ $result == "$expected" ]] || die "$host $path expected $expected, got $result"
    printf 'HTTPS %s %s -> %s\n' "$host" "$path" "$result"
}
local_https "$api" /healthz -f -o "$backup/health-https.json"
/usr/bin/python3 -c 'import json,sys; assert json.load(open(sys.argv[1])) == {"service":"pet-api","status":"ok"}' "$backup/health-https.json"
check_status "$api" /api/pet/gifts/pending 401
check_status "$api" / 404
check_status "$ops" /api/admin/session 401
check_status "$ops" / 200
check_status "$ops" /preview 401
check_status "$ops" /preview/timeline 401
check_status "$ops" /api/admin/cms/draft 401
check_status "$ops" /assets/ops/index.js 200
check_status "$memory" /enter 200
check_status "$memory" /api/memory/session 401
check_status "$memory" / 200
check_status "$memory" /timeline 200
check_status "$memory" /assets/memory/memory.js 200
check_status "$memory" /api/memory/content 401
local_https "$root_host" / -f -o "$backup/root-after"
cmp -s -- "$backup/root-before" "$backup/root-after" || die "Existing root response changed"
systemctl enable "$service"
printf 'Ready: %s\nDatabase: %s\nBackup: %s\n' "$release" "$database" "$backup"
