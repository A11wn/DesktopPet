#!/usr/bin/env bash
# Run after the API release passes its probes.
set -Eeuo pipefail
umask 077
[[ $EUID == 0 ]] || { echo 'Root is required to install the backup timer' >&2; exit 1; }
cd /srv/desktop-pet-demo-api/current
export PYTHONDONTWRITEBYTECODE=1
export XUEGAO_DATABASE=/var/lib/desktop-pet-demo-api/pet.sqlite3
export XUEGAO_MEDIA_ROOT=/var/lib/desktop-pet-demo-api/media
python=/usr/bin/python3
name=desktop-pet-demo-api-backup
units=/etc/systemd/system
exec 9>/run/lock/xuegao-install-backup.lock
flock -x 9
snapshot=$("$python" -B -m server.backup create)
"$python" -B -m server.backup verify "$snapshot"

work=$(mktemp -d "$units/.xuegao-backup.XXXXXX")
changed=0
enabled=0; systemctl is-enabled --quiet "$name.timer" 2>/dev/null && enabled=1
active=0; systemctl is-active --quiet "$name.timer" && active=1
finish() {
    local status=$?
    trap - EXIT HUP INT TERM
    set +e
    if [[ $status != 0 && $changed == 1 ]]; then
        if [[ $enabled == 0 ]]; then systemctl disable "$name.timer"; fi
        if [[ $active == 0 ]]; then systemctl stop "$name.timer"; fi
        for kind in service timer; do
            if [[ -f $work/old.$kind ]]; then
                mv -fT -- "$work/old.$kind" "$units/$name.$kind"
            else
                rm -f -- "$units/$name.$kind"
            fi
        done
        systemctl daemon-reload
        if [[ $active == 1 ]]; then systemctl restart "$name.timer"; fi
    fi
    rm -f -- "$work/$name.service" "$work/$name.timer" "$work/old.service" "$work/old.timer"
    rmdir -- "$work"
    exit "$status"
}
trap finish EXIT
trap 'exit 130' HUP INT TERM
cat > "$work/$name.service" <<'UNIT'
[Unit]
Description=Verify and retain daily private desktop pet backups
After=desktop-pet-demo-api.service

[Service]
Type=oneshot
WorkingDirectory=/srv/desktop-pet-demo-api/current
Environment=PYTHONDONTWRITEBYTECODE=1
Environment=XUEGAO_DATABASE=/var/lib/desktop-pet-demo-api/pet.sqlite3
Environment=XUEGAO_MEDIA_ROOT=/var/lib/desktop-pet-demo-api/media
ExecStart=/usr/bin/python3 -B -m server.backup create
UMask=0077
NoNewPrivileges=true
ProtectHome=true
ProtectSystem=strict
ReadWritePaths=/var/backups/desktop-pet-demo-api /var/lib/desktop-pet-demo-api
PrivateTmp=true
PrivateNetwork=true
UNIT
cat > "$work/$name.timer" <<'UNIT'
[Unit]
Description=Daily desktop pet backup

[Timer]
OnCalendar=*-*-* 03:30:00 Asia/Shanghai
Persistent=true
AccuracySec=1min

[Install]
WantedBy=timers.target
UNIT
chmod 0644 "$work/$name.service" "$work/$name.timer"
systemd-analyze verify "$work/$name.service" "$work/$name.timer"
for kind in service timer; do
    if [[ -f $units/$name.$kind ]]; then cp -a -- "$units/$name.$kind" "$work/old.$kind"; fi
done
for kind in service timer; do
    if ! cmp -s -- "$work/$name.$kind" "$units/$name.$kind"; then
        changed=1
        mv -fT -- "$work/$name.$kind" "$units/$name.$kind"
    fi
done
systemctl daemon-reload
systemctl enable --now "$name.timer"
if [[ $changed == 1 && $active == 1 ]]; then systemctl restart "$name.timer"; fi
systemctl is-active --quiet "$name.timer"
printf 'Backup verified: %s\n' "$snapshot"
systemctl list-timers --all --no-pager "$name.timer"
