# APM-workflow lab: missing tags on trace metrics → Workflow → Fleet disables APM

## Why this lab

Many organisations charge Datadog usage back to teams through a tag, here `pmt_unit`
(the payment unit). A host that sends APM data **without** that tag produces usage nobody
can be charged for.

This lab shows how to automate the response using only Datadog building blocks:

1. A **metric monitor** looks at the APM **trace metrics** (`trace.*`) and alerts, per host,
   when they arrive without a `pmt_unit` tag.
2. A **Datadog Workflow** (Workflow Automation) is run for the alerting host.
3. The workflow calls the **Fleet Automation API** to push a remote configuration change
   to that host's Agent: `apm_config.enabled: false`. APM is switched off with no SSH or
   config management tool.

To make the demo repeatable, a small service on the lab host turns APM back on 60 s after
Fleet applies the change. This is local to the host and makes no calls to Datadog.

Everything (monitor, workflow, dashboard) was created from Claude Code through the
**Datadog MCP server**. The prompts are [below](#creating-the-monitor-and-workflow-with-the-datadog-mcp-server).

```
 untagged trace metrics ──► Monitor (by host) ──► Workflow ──► Fleet API ──► Agent: APM off
        ▲                                                                       │
        └──────────── apm-reenabler (local, +60 s) turns APM back on ◄──────────┘
```

> **Trigger mode.** In the lab the workflow has a **manual** trigger, so the presenter
> decides when to run it, with the host name from the alert. To have the monitor run it
> automatically, add a *Monitor* trigger to the workflow and mention it in the monitor
> message: `@workflow-<workflow-handle>(hostname={{host.name}})`. See
> [Making the monitor trigger the workflow](#making-the-monitor-trigger-the-workflow).

## Lab components

A Datadog Agent with APM and Remote Configuration, plus a small Flask app (`apm-demo-app`)
traced with `ddtrace`, plus a traffic generator. Everything is tagged `pmt_unit:engineering`.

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

| Datadog object | Name | ID |
|---|---|---|
| Monitor | [APM-workflow lab] Host sending trace metrics without pmt_unit tag | `354306440` |
| Workflow | [APM-workflow lab] Disable APM on host via Fleet Automation | `b8e79623-4573-4db0-b9c3-99a9c4311f01` |
| Dashboard | [APM-workflow lab] Untagged APM → Fleet remediation flow | `drm-bas-zx8` |

## Prerequisites

**Datadog org**
- APM, Workflow Automation and Fleet Automation available in the org.
- **Remote Configuration** enabled for the org, and on the API key the Agent uses (both are
  on by default). Enabling it needs the `org_management` permission; adding the capability
  to a key needs `api_keys_write`.
- An **API key** for the Agent.
- An **application key** (or a service account key) whose role is allowed to deploy Fleet
  Automation configuration changes. The workflow uses it through a **connection**.
- If your org enforces tag policies on monitors, the monitor needs those tags (in the
  sandbox: `env` must be `prod`, `dev` or `stage`).

**Agent host**
- A **Linux or Windows VM**, not a container: remote configuration of containerised Agents
  is not supported.
- Agent installed with the install script (or Ansible etc.), with
  `remote_configuration.enabled: true`. Agents older than 7.73 also need
  `remote_updates: true`. Tested with Agent **7.86.1**.
- The host tag `pmt_unit:...` set in `datadog.yaml` (`tags:`). Trace metrics inherit the
  Agent's host tags, which is what the monitor checks.

**Mac running the lab**
- [Colima](https://github.com/abiosoft/colima) + the `docker` / `docker compose` CLI.
- [Lima](https://lima-vm.io) (`limactl`) for the Agent VM.
- Claude Code with the **Datadog MCP server** configured (see `.mcp.json`, git-ignored)
  to recreate the monitor, workflow and dashboard.

## Creating the monitor and workflow with the Datadog MCP server

The MCP server (`https://mcp.datadoghq.com/v1/mcp?toolsets=all`) lets Claude Code search
metrics, validate and create monitors, and build, validate and run workflows. These
prompts recreate the lab objects. Adjust names, tags and the connection to your org.

### 1. Monitor

```text
Using the Datadog MCP server, create a metric monitor that finds hosts sending APM trace
metrics without the pmt_unit tag.
- Query: sum(last_2m):sum:trace.flask.request.hits{env:apm-workflow AND NOT pmt_unit:*}
  by {host}.as_count() > 0
- Multi-alert by host. Name: "[APM-workflow lab] Host sending trace metrics without
  pmt_unit tag".
- Message: say which host ({{host.name}}) is sending untagged trace metrics and that APM
  will be disabled on it through Fleet Automation.
- Tags: env:dev, lab:apm-workflow, pmt_unit:engineering.
Check that the metric exists first, validate the definition before creating it, and
create it as a draft so I can review and publish it.
```

`NOT pmt_unit:*` matches every series that has no `pmt_unit` tag at all, whatever the value
would be. Replace `trace.flask.request.hits` with the `trace.<span_name>.hits` metric of
your own services.

### 2. Workflow

```text
Using the Datadog MCP server, create a workflow named "[APM-workflow lab] Disable APM on
host via Fleet Automation".
- Trigger: manual, with a string input "hostname" (default apm-workflow-vm).
  [Optional: also add a Monitor trigger so monitor 354306440 can start it.]
- One step "Disable_APM_via_Fleet": an HTTP request action
  POST https://api.datadoghq.com/api/v2/fleet/deployments/configure
  Content-Type: application/json, body:
  {"data":{"type":"deployment","attributes":{
     "filter_query":"hostname:{{ Trigger.hostname }}",
     "config_operations":[{"file_op":"merge-patch","file_path":"/datadog.yaml",
        "patch":{"apm_config":{"enabled":false}}}]}}}
- Output: the deployment id from the response (data.id).
Validate the workflow before creating it. I will attach an HTTP connection with my
Datadog API and application keys myself.
```

Then attach the connection to the HTTP step in the Workflow editor. To test without
touching the host, ask Claude to run it once with `"dry_run": true` in the body
attributes: Fleet validates the change and returns deployment id `dry-run`.

### 3. Dashboard (optional)

```text
Using the Datadog MCP server, create a dashboard that follows the flow: untagged vs
tagged trace.flask.request.hits by host, datadog.trace_agent.heartbeat by host (APM on/off),
the status of monitor 354306440, datadog.workflows.executions.completed by status, and an
audit trail stream of Fleet "datadog.yaml configuration updated" events.
```

`datadog.estimated_usage.apm_hosts` is not useful here: it counts hosts seen in the last
hour, so a few minutes with APM off doesn't change it.

### Making the monitor trigger the workflow

1. In the workflow, add a **Monitor** trigger and publish the workflow.
2. Declare `hostname` as a workflow input so the monitor can pass it.
3. In the monitor message, add `@workflow-<workflow-handle>(hostname={{host.name}})`. The
   handle is shown in the workflow's Monitor trigger settings.

From then on, every alerting host gets APM disabled without anyone running the workflow.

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
