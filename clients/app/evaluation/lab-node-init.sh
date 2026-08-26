#!/usr/bin/with-contenv bash
set -euo pipefail

mkdir -p /tmp/proofops
printf '%s\n' "${PROOFOPS_ROLE:-worker}" > /tmp/proofops/role
printf '%s\n' "${PROOFOPS_SERVICES:-none}" > /tmp/proofops/services
printf 'active\n' > /tmp/proofops/service-state
printf 'version=1\nrole=%s\n' "${PROOFOPS_ROLE:-worker}" > /tmp/proofops/app.conf
printf 'boot ok\nservice active\n' > /tmp/proofops/app.log
chown -R lowen:users /tmp/proofops

cat >/usr/local/bin/systemctl <<'EOF'
#!/bin/sh
set -eu
action="${1:-}"
[ "${2:-}" = "--" ] && shift
service="${2:-${1:-}}"
state=/tmp/proofops/service-state
case "$action" in
  is-active)
    cat "$state"
    [ "$(cat "$state")" = active ]
    ;;
  is-enabled)
    printf 'enabled\n'
    ;;
  restart|reload)
    printf 'active\n' > "$state"
    printf '%s %s\n' "$action" "$service" >> /tmp/proofops/app.log
    ;;
  stop)
    printf 'inactive\n' > "$state"
    ;;
  *)
    printf 'unsupported systemctl action: %s\n' "$action" >&2
    exit 2
    ;;
esac
EOF
chmod 755 /usr/local/bin/systemctl
