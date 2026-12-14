# APM workflow test environment

A Datadog Agent with APM and Remote Configuration, plus a small Flask app (`apm-demo-app`) traced with `ddtrace`, plus a traffic generator. Everything is tagged `pmt_unit:engineering`.

```
 Mac
 ├── Lima VM "dd-agent" (Ubuntu 24.04)  ── Datadog Agent 7, host apm-workflow-vm
 │      :8126 forwarded by Lima to 127.0.0.1:8126 on the Mac
 └── Colima (Docker)
        ├── apm-demo-app      ── DD_AGENT_HOST=host.lima.internal
        └── apm-demo-traffic  ── calls the app ~1 req/s per endpoint
```

The Agent runs in a VM, not a container, because Fleet Automation's remote Agent
configuration (used to switch APM on/off remotely) only supports Agents installed
on Linux/Windows VMs.

## Agent VM (one-time setup)

```bash
limactl start --name=dd-agent --cpus=2 --memory=2 --disk=10 --tty=false template:ubuntu-24.04

# pass the API key from .env through stdin (never on a command line)
( set -a; . ./.env; set +a; printf 'DD_API_KEY=%s\nDD_SITE=%s\n' "$DD_API_KEY" "$DD_SITE" ) \
  | limactl shell dd-agent sudo sh -c 'umask 077; cat > /root/dd-install.env'
limactl shell dd-agent sudo bash -c '
  set -a; . /root/dd-install.env; set +a
  export DD_HOST_TAGS=pmt_unit:engineering DD_ENV=apm-workflow DD_REMOTE_UPDATES=true
  bash -c "$(curl -fsSL https://install.datadoghq.com/scripts/install_script_agent7.sh)"
  rm -f /root/dd-install.env'
```

Then append to `/etc/datadog-agent/datadog.yaml` in the VM and `systemctl restart datadog-agent`:

```yaml
hostname: apm-workflow-vm
remote_configuration:
  enabled: true
apm_config:
  enabled: true
  apm_non_local_traffic: true   # accept traces forwarded from the Mac / Colima
```

## Run the app

```bash
colima start                  # Docker context "colima"
limactl start dd-agent        # if the VM is stopped
cp .env.example .env          # set DD_API_KEY (only needed for the VM install / container fallback)
docker compose up -d --build
limactl shell dd-agent sudo datadog-agent status | sed -n '/^APM Agent/,/Trace Semantics/p'
```

## Tags

| Where | Setting | Effect |
|---|---|---|
| Agent (VM) | `tags: [pmt_unit:engineering]` | host tag → on **all `trace.*` metrics** and host metrics |
| Tracer (app) | `DD_TAGS=pmt_unit:engineering` | span tag → on every span |

## Remote control of APM

- **Agent APM on/off**: Fleet Automation → host `apm-workflow-vm` → Configuration → edit `apm_config.enabled` → Deploy. (Or via the Fleet Automation API.)
- **Tracer settings at runtime** (sampling rate, span tags, log injection, header tags): Software Catalog → `apm-demo-app` → Service Config → SDK & Agent Configurations.

## Demo: untagged host → monitor → Fleet disables APM → auto re-enable

```
./lab.sh untag ──► trace metrics without pmt_unit ──► monitor alerts on {{host.name}}
                                                          │
          you run the workflow (Fleet API, apm_config.enabled=false) ◄┘
                                                          │
   Fleet promotes the change (~2 min), then apm-reenabler waits 60s ──► flips APM back on locally
                                                          │
                     untagged trace metrics resume ──► monitor alerts again ──► repeat
```

1. One-time: `./lab.sh install-reenabler` (systemd service `apm-reenabler` in the VM; no keys,
   no calls to Datadog).
2. `./lab.sh untag` - the VM Agent drops its `pmt_unit` host tag; untagged trace metrics arrive in ~2 min.
3. Monitor **[APM-workflow lab] Host sending trace metrics without pmt_unit tag** (id 354306440)
   alerts per host: `sum(last_2m):sum:trace.flask.request.hits{env:apm-workflow AND NOT pmt_unit:*} by {host}.as_count() > 0`.
4. Run the workflow with the alerting host. It must send:

   ```
   POST https://api.datadoghq.com/api/v2/fleet/deployments/configure
   {"data":{"type":"deployment","attributes":{
     "filter_query":"hostname:<host>",
     "config_operations":[{"file_op":"merge-patch","file_path":"/datadog.yaml",
                           "patch":{"apm_config":{"enabled":false}}}]}}}
   ```
5. Fleet applies the change in two phases (Agent 7.86):
   - **experiment** - a full merged config is written to `/etc/datadog-agent-exp/` and the
     `datadog-agent-exp*` units run with it (APM off). They `Conflict` with `datadog-agent`, so
     restarting the normal Agent during this phase kills the experiment (= rollback).
   - **promotion** - after Fleet's health monitoring (~2 min observed) the config replaces the stable
     `/etc/datadog-agent/datadog.yaml` (a compact merged file, the commented original is replaced) and `datadog-agent` runs again, still with APM off.

   `apm-reenabler` (local, no calls to Datadog) waits for the promotion, then after
   `REENABLE_AFTER` seconds (default 60) sets `apm_config.enabled: true` in the stable
   `datadog.yaml` and restarts the Agent. `./lab.sh reenabler-logs` shows it. Fleet Automation
   then shows the host as differing from the last deployment - expected in the lab.
   Change the delay with `REENABLE_AFTER` in `.env`, then `./lab.sh install-reenabler` again.
6. `./lab.sh tag` ends the demo (restores `pmt_unit:engineering`).

## Trace metrics for monitors

- `trace.flask.request.hits{service:apm-demo-app,env:apm-workflow,pmt_unit:engineering}`
- `trace.flask.request.errors{...}`
- `trace.flask.request` (latency distribution, p50/p95/p99)

Change `ERROR_RATE` in `.env` and `docker compose up -d app` to trigger an error-rate monitor.

## Fallback: containerised Agent

No remote APM toggle, but no VM needed:

```bash
DD_AGENT_HOST=datadog-agent docker compose --profile container-agent up -d
```

## Stop

```bash
docker compose down
limactl stop dd-agent
```
