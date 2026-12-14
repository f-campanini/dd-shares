#!/usr/bin/env bash
# Runs inside the Agent VM. Lab helper only - no calls to Datadog.
#
# Fleet Automation applies a config change in two phases:
#   1. experiment: full merged config in /etc/datadog-agent-exp, run by the
#      datadog-agent-exp* units (they Conflict with datadog-agent);
#   2. promotion: after health monitoring, the config becomes the stable
#      /etc/datadog-agent/datadog.yaml and datadog-agent runs again.
# This watcher never touches the experiment (that would roll the deployment
# back). Once the STABLE Agent runs with apm_config.enabled: false for
# REENABLE_AFTER seconds, it sets enabled: true in the stable datadog.yaml
# and restarts the Agent. Fleet will then show the host as drifted - expected.
set -uo pipefail
AFTER=${REENABLE_AFTER:-60}
POLL=${POLL_INTERVAL:-10}
MAIN=/etc/datadog-agent/datadog.yaml

experiment_running() { systemctl is-active --quiet datadog-agent-exp; }
stable_apm() {   # value of apm_config.enabled in the stable datadog.yaml (empty if unset)
  python3 - "$MAIN" <<'PY'
import sys, yaml
d = yaml.safe_load(open(sys.argv[1])) or {}
v = (d.get("apm_config") or {}).get("enabled")
print("" if v is None else str(v).lower())
PY
}

echo "watching APM: re-enable ${AFTER}s after Fleet promotes apm_config.enabled=false (poll ${POLL}s)"
disabled_since=""; exp_logged=""
while true; do
  if experiment_running; then
    [[ -z $exp_logged ]] && { echo "Fleet experiment running - waiting for promotion"; exp_logged=1; }
    disabled_since=""
  elif [[ $(stable_apm) == "false" ]] && systemctl is-active --quiet datadog-agent; then
    exp_logged=""
    if [[ -z $disabled_since ]]; then disabled_since=$(date +%s); echo "APM disabled in stable config (promoted)"; fi
    if (( $(date +%s) - disabled_since >= AFTER )); then
      sed -i -E '/^apm_config:/,/^[^ #]/ s/^(  enabled:) *false/\1 true/' "$MAIN"
      if [[ $(stable_apm) == "true" ]]; then
        systemctl restart datadog-agent && echo "set apm_config.enabled: true in $MAIN, Agent restarted - APM enabled again"
      else
        echo "could not flip apm_config.enabled in $MAIN; retrying"
      fi
      disabled_since=""
    fi
  else
    exp_logged=""; disabled_since=""
  fi
  sleep "$POLL"
done
