#!/usr/bin/env bash
# Lab controls for the APM-workflow demo.
#
#   ./lab.sh untag    simulate a misconfigured host: drop the pmt_unit host tag
#                     from the VM Agent, so its trace metrics arrive WITHOUT pmt_unit
#   ./lab.sh tag      restore pmt_unit:engineering
#   ./lab.sh status   show tag, APM state and traces received on the VM Agent
#   ./lab.sh install-reenabler   install the local 60s APM auto re-enable service in the VM
#   ./lab.sh reenabler-logs      show what the re-enable service did
set -euo pipefail

VM=${LIMA_VM:-dd-agent}
TAG="pmt_unit:${PMT_UNIT:-engineering}"
vm() { limactl shell "$VM" sudo bash -c "$1"; }

case "${1:-status}" in
  untag)
    vm "sed -i -E 's/^tags: .*/tags: []/' /etc/datadog-agent/datadog.yaml && systemctl restart datadog-agent"
    ( cd "$(dirname "$0")" && APP_DD_TAGS= docker compose up -d app )
    echo "pmt_unit removed from host tags (trace metrics) and from the app's span tags; visible in ~2 min." ;;
  tag)
    vm "sed -i -E \"s/^tags: .*/tags: ['$TAG']/\" /etc/datadog-agent/datadog.yaml && systemctl restart datadog-agent"
    ( cd "$(dirname "$0")" && unset APP_DD_TAGS && docker compose up -d app )
    echo "$TAG restored on host tags and span tags." ;;
  status)
    printf "app tags  : "; docker exec apm-demo-app printenv DD_TAGS || echo "(none)"
    vm 'printf "host tags : "; grep -E "^tags:" /etc/datadog-agent/datadog.yaml
        printf "APM       : "; datadog-agent config 2>/dev/null | awk "/^apm_config:/{f=1;next} f&&/^[^ ]/{exit} f&&/^  enabled:/{print \$2}"
        printf "trace svc : "; systemctl is-active datadog-agent-trace || true
        printf "reenabler : "; systemctl is-active apm-reenabler || true
        datadog-agent status 2>/dev/null | grep -m2 -E "Traces received|Spans received" || true' ;;
  install-reenabler)
    # local-only re-enable: no keys, no calls to Datadog
    cd "$(dirname "$0")"
    AFTER=$( [ -f .env ] && { grep -E '^REENABLE_AFTER=' .env || true; } | cut -d= -f2 )
    printf 'REENABLE_AFTER=%s\n' "${AFTER:-60}" \
      | limactl shell "$VM" sudo sh -c 'cat > /etc/apm-reenabler.env'
    limactl copy reenabler/apm-reenabler.sh "$VM":/tmp/apm-reenabler.sh
    limactl copy reenabler/apm-reenabler.service "$VM":/tmp/apm-reenabler.service
    vm 'install -m 755 /tmp/apm-reenabler.sh /usr/local/bin/apm-reenabler.sh
        install -m 644 /tmp/apm-reenabler.service /etc/systemd/system/apm-reenabler.service
        systemctl daemon-reload && systemctl enable --now apm-reenabler && systemctl restart apm-reenabler
        sleep 2; journalctl -u apm-reenabler -n 3 --no-pager -o cat' ;;
  reenabler-logs)
    vm 'journalctl -u apm-reenabler -n 30 --no-pager -o short-iso' ;;
  *) echo "usage: $0 {untag|tag|status|install-reenabler|reenabler-logs}" >&2; exit 1 ;;
esac
