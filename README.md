# fishnet

**Turn an existing Linux server and a handful of ordinary Debian desktops
into a Slurm cluster, with one command per desktop.**

fishnet is a set of Ansible roles, a few small scripts and a web page. The
server keeps doing what it already does and becomes the Slurm controller and
NFS server; each desktop becomes a compute node while staying someone's
desktop (its own `/home`, its own users, a reserved slice of CPU and memory).
Every node gets a fish name. Claude Code gets a skill and a launcher so that
agents can decide by themselves to run expensive commands on the cluster.

Documentation: **[the fishnet site](https://garfield1002.github.io/fishnet/)**
(an illustrated walkthrough of the design) and the pages in [docs/](docs/).

```sh
# on a fresh Debian 13 desktop, as root: that's the whole node setup
wget -qO- http://192.168.1.4:8090/setup | sh
```

```sh
# then, from any node
cluster-status
cluster-run --cpus 8 --mem 16G -- python experiment.py
cluster-submit --cpus 4 --time 02:00:00 -- ./long-job.sh
```

* Architecture and design decisions: [docs/architecture.md](docs/architecture.md)
* Adding / removing / draining nodes: [docs/adding-nodes.md](docs/adding-nodes.md)
* Security model and known limitations: [docs/security.md](docs/security.md)
* Troubleshooting and rollback: [docs/troubleshooting.md](docs/troubleshooting.md)
* Illustrated, interactive overview (one self-contained page): `make docs` builds [docs/site/cluster.html](docs/site/cluster.html) from `docs/site/{index.html,site.css,site.js}`

## Overview

The examples use `reef` (`192.168.1.4`) for the controller and
`192.168.1.0/24` for the LAN.

| Host | Role |
|---|---|
| `reef`, an existing server (Debian 13) | `slurmctld`, NFS server, submit host, admin page. **Not a compute node**: whoever uses it keeps using it directly. |
| desktops (Debian 13) | `slurmd` compute nodes, NFS clients, submit hosts, Claude Code hosts |

Partitions: `desktops` (default) and `all` (every compute node, lowest
`Weight` first). Slurm 24.11 from Debian, `select/cons_tres`, cgroup v2
CPU and memory enforcement, no accounting database (yet).

**Slurm only controls jobs it starts.** Anything run directly on a machine
(ssh sessions, Claude Code itself, all existing work on the controller) is
outside its allocations.

## Repository

```
ansible.cfg  Makefile  requirements.yml
inventory/   hosts.example.yml, site.example.yml,
             group_vars/all/defaults.yml (all tunables; your site.yml overrides them),
             group_vars/compute.yml, enrolled.yml (git-ignored, written by enroll-node)
names/       fish.txt: node names
playbooks/   discover.yml deploy.yml add-node.yml verify.yml
roles/       common sssd users firewall munge nfs_server nfs_client slurm claude_integration
             admin_ui
scripts/     cluster (+ cluster-status/run/submit/job/claude symlinks), cluster-admin (admin page),
             node-setup.sh, enroll-node (one-command node setup)
claude/      CLAUDE.md (managed block) and skills/cluster-compute/SKILL.md
tests/       test_cli.py (offline), acceptance.sh (on the cluster), container/ (Podman test cluster)
docs/        Markdown docs, and the site published on GitHub Pages
```

## Prerequisites

* Admin machine: the controller itself (simplest; the one-command setup
  expects it) with Python 3 and
  `pipx install --include-deps ansible-core && pipx inject --include-apps ansible-core ansible-lint yamllint`,
  then `make deps` (installs the `ansible.posix` collection).
* SSH access with sudo to every node (`make` asks for your sudo password with sudo's usual prompt; `ASK_BECOME=` skips it).
* All nodes on **Debian 13**, on one LAN. Users must have the same UID/GID
  everywhere: either a site directory (desktops get the controller's SSSD
  configuration automatically; plain LDAP only, AD/IPA need a manual join),
  or local accounts declared in `cluster_local_users`.
* Desktops keep their own `/home` and local users: the controller's `/home` is
  mounted at `/fishnet/home`, and `/home/<user>` points there only while that
  user has a job on the desktop (see [adding-nodes](docs/adding-nodes.md)).

### Network

All nodes must reach each other on the cluster LAN:

| Port | To | From |
|---|---|---|
| 6817/tcp | controller (slurmctld) | all nodes |
| 6818/tcp | compute nodes (slurmd) | controller, other nodes |
| 60001-63000/tcp | every submit host (srun) | compute nodes |
| 2049/tcp | controller (NFSv4) | compute nodes |
| 8090/tcp | controller (admin page, setup script) | LAN |
| 22/tcp | all nodes | admin machine |

The playbooks add an nftables table that *drops* Slurm ports from
non-cluster sources; they never open ports. If a host already filters input
(e.g. a default-drop policy), allow the ports above there.

## Configuration

```sh
cp inventory/hosts.example.yml inventory/hosts.yml            # git-ignored
cp inventory/site.example.yml inventory/group_vars/all/site.yml  # git-ignored
$EDITOR inventory/hosts.yml                    # the controller: name, cluster_ip, ansible_user
$EDITOR inventory/group_vars/all/site.yml      # cluster name, LAN, identity checks, shared group
```

Every tunable, with its default, is in `inventory/group_vars/all/defaults.yml`
(and `group_vars/compute.yml` for per-desktop reservations); override any of
them in `site.yml`. Nothing about hostnames, addresses, users or CPU counts is
hard-coded: hardware comes from `slurmd -C`, and everything else from the
inventory. Your site's files are git-ignored, so the repository stays generic.

## Deployment

```sh
make lint          # yamllint, ansible-lint, shellcheck
make discover      # read-only report per host in discovery/
make check         # --check --diff: shows every change, changes nothing
make deploy        # apply (idempotent; re-run after any inventory change)
make verify        # connectivity, identities, MUNGE, node registration, shared files
make test-acceptance   # as an ordinary user on a cluster node: real jobs
```

What `make deploy` changes on the **controller**: installs `munge`,
`slurmctld`, `slurm-client`, `nftables` (package only); creates `/projects`,
`/shared` (if missing) and `/etc/exports.d/cluster.exports` followed by
`exportfs -ra` (existing exports untouched, nfsd not restarted); adds a block
to `/etc/hosts`; adds the `inet cluster_fw` nftables table; installs
`/usr/local/bin/cluster*`, `/etc/cluster/`, `/etc/claude-code/...` and the
`cluster-admin` service. It does not touch existing users, `/home` contents,
`/etc/exports`, other firewall tables or user-slice limits.

`--check` cannot fully simulate a fresh install (packages not yet present,
MUNGE key not yet generated); see [architecture](docs/architecture.md#check-mode).

### Adding the next desktop

One command, as root on a freshly installed Debian 13 desktop on the cluster LAN:

```sh
wget -qO- http://192.168.1.4:8090/setup | sh                 # gets a random free fish name
wget -qO- http://192.168.1.4:8090/setup | sh -s -- marlin     # or ask for one
```

Every node gets a unique fish name, which becomes its hostname: a random
free one from [`names/fish.txt`](names/fish.txt) (1083 names, from the Fish
theme of [nerdy-naming-schemes](https://github.com/apertamono/nerdy-naming-schemes)),
or your own list in `cluster_node_names`. The script prepares the desktop,
then logs in to the controller as an administrator (your password is the
approval) and runs the deployment. `make deploy` generates the script and
serves it from the admin page; re-run it after changing the controller's
address. Details and the manual route: [docs/adding-nodes.md](docs/adding-nodes.md).

Drain for maintenance: `sudo scontrol update nodename=X state=drain reason=...`,
resume with `state=resume`.

## Admin page

`http://<controller>:8090/` (any machine on the cluster LAN, no login):
nodes with free CPU/memory, every user's jobs, partitions, the fish names in
use, and the command that adds a desktop. It also acts: drain/resume nodes,
cancel/hold/release/requeue any job, close/open partitions. Each action is
listed on the page (with the client's address) and logged in
`journalctl -u cluster-admin`. `/setup` on the same server is the desktop
setup script.

It is `scripts/cluster-admin` (Python standard library only), installed on
the controller by `make deploy` (the `admin_ui` role) as
`cluster-admin.service`, running as the `slurm` user (a Slurm operator, not
root). Settings: `cluster_admin_*` in `inventory/group_vars/all/defaults.yml`
(`cluster_admin_ui: false` disables it, and with it the one-command setup).
Anyone who can open it can cancel anyone's jobs: see
[security](docs/security.md).

## User onboarding

Nothing to do per user if they are in the site directory: their account and
`/home` already exist on every node. Users who should create directories in
`/projects` and `/shared` must be in `cluster_shared_group`.
To use Claude Code on a desktop, install it once as the user
(`curl -fsSL https://claude.ai/install.sh | bash`); it lands in the shared
`~/.local/bin` and works on every node.

## Running workloads

Run from a directory on shared storage (`/home`, `/projects`, `/shared`).

```sh
cluster-status                                    # nodes, free CPU/memory, my jobs (--json)

cluster-run --cpus 4 --mem 8G -- pytest            # synchronous, like running it locally
cluster-run -p all --cpus 8 --mem 16G -- python experiment.py
cluster-run -w desktop01 -- hostname               # a specific node
cluster-run --pty -- bash                          # interactive shell on a node

cluster-submit --cpus 8 --mem 16G --time 02:00:00 -- python experiment.py
# {"job_id": "17", "stdout": "/shared/logs/me/17.out", "stderr": ..., "exit_file": ...}
cluster-submit --array 0-9 -- python sweep.py --seed '$SLURM_ARRAY_TASK_ID'   # see note
cluster-job wait 17          # waits (gentle polling), exits with the job's exit code
cluster-job status 17        # JSON: state, exit_code, per-task details
cluster-job logs 17 [--err] [-n 50]
cluster-job cancel 17
cluster-job list
```

* Arguments are passed verbatim (no shell evaluation). For array jobs, read
  `$SLURM_ARRAY_TASK_ID` *inside* your program, or wrap explicitly:
  `cluster-submit --array 0-9 -- sh -c 'python sweep.py --seed "$SLURM_ARRAY_TASK_ID"'`.
* Defaults: 1 CPU, 2G, 1 h (`cluster-run`) / 4 h (`cluster-submit`).
  `OMP_NUM_THREADS` etc. are set to `--cpus`.
* Only an allow-list of environment variables is exported into jobs; API keys
  and tokens stay local. Add variables with `--env NAME`.
* Arguments pointing to `/tmp`, `/scratch` and other node-local paths are
  refused (`--allow-local-paths` to override); the working directory must be
  shared. Nothing ever silently runs locally.
* Exit code 125 = the wrapper refused or Slurm rejected the request before the
  command ran (message on stderr). `cluster-run` asks Slurm to validate the
  request (`sbatch --test-only`) before `srun`, so impossible requests
  (too much memory, too long for the partition) also give 125.
* New jobs are refused when shared storage has less than
  `cluster_min_free_gb` (default 20 GB) free: when the exports live on the
  controller's root volume, a full `/shared` would fill its `/`.
* Inside jobs `$TMPDIR` is private node-local scratch, deleted at job end.
* **`cluster-run` makes the job see this machine's local endpoints**, so a
  program behaves as if it ran here:
  * every listening Unix socket you own (tmux, gpg/ssh agents, editor servers under
    `/tmp` or `/run/user`, sockets in your home) is at the same path in the
    job, connected back to the real one;
  * every TCP port you listen on locally answers on the job's `localhost`
    (the job gets a private `localhost`, with normal access to the LAN and
    the internet through `pasta`); ports the job opens on its `localhost`
    appear on this machine's `localhost`;
  * `/home` in the job is the controller's (on a desktop it is otherwise at
    `/fishnet/home`), so `getcwd()` and resolved paths match.

  It works through a second Slurm step of the same job (authenticated by
  Slurm, no SSH keys). What is forwarded is decided when the job starts.
  `-v` lists what could not be forwarded; `--isolated` turns it off for one
  job, `CLUSTER_FORWARD=0` in `/etc/cluster/cluster.conf` for everyone.
  Not for `cluster-submit` (nothing stays running here to answer), not for
  bulk data. Inside the job, `sudo`/setuid programs do not work and groups
  other than your primary one show as `nogroup` (they still apply to files).
* Standard Slurm works as well: `srun`, `sbatch`, `salloc`, `squeue`, `scancel`.

## Claude Code

```sh
cluster-claude [claude arguments...]
```

starts `claude` as you, with a private (0700) session directory
`/shared/tmp/$USER/claude-XXXX` exported as `CLUSTER_SESSION_DIR` and
`CLAUDE_CODE_TMPDIR`. Files written there are visible to jobs on every node.
`TMPDIR` is left alone, so local tools keep fast local temp space. Jobs
started with `cluster-run`/`cluster-submit` from the session are tagged with
it (Slurm `--comment`); on exit the directory is removed unless such a job,
or any job whose working directory or command mentions it, is still queued
or running (then `cluster-claude --cleanup` later; it never removes a
session that is still running on any node). Existing
authentication, settings and permissions are used unchanged.

Every node also gets, organisation-wide:

* the skill `/etc/claude-code/.claude/skills/cluster-compute/SKILL.md`
  (when to offload work, how to size requests, filesystem rules, how to
  report results);
* a short block in `/etc/claude-code/CLAUDE.md` with the essential rules, so
  they apply even when the skill is not loaded.

Limitations:

* `CLAUDE_CODE_TMPDIR` only moves Claude Code's own temp files (into a
  `claude-<uid>/` subdirectory); tools use the normal, node-local `/tmp`.
  That is why the skill tells Claude to put job inputs explicitly under
  `$CLUSTER_SESSION_DIR` (the wrappers refuse `/tmp` paths in arguments).
* If you enable Claude Code's sandbox, Slurm commands need network access to
  the controller (TCP 6817, and srun's port range); allow them in *your*
  settings (e.g. exclude `srun`, `sbatch`, `squeue`, `cluster-*` from the
  sandbox). The deployment does not change sandbox settings.
* A session's Unix sockets and localhost services reach `cluster-run` jobs
  (see "Running workloads"), not `cluster-submit` batch jobs; its background
  processes stay on the machine where Claude runs.
* `~/.claude` lives on the shared `/home`; several sessions on several
  nodes share it. Use separate working directories or git worktrees per
  concurrent agent.

## Tests

| What | How | Where |
|---|---|---|
| CLI quoting, env filter, local-path refusal, batch script, exit files | `make test-unit` | anywhere, no Slurm needed |
| Full deployment, idempotency, verify, acceptance (Podman, 3 containers) | `make test-container-up test-container` | admin machine with rootless Podman |
| Infrastructure checks 1-5 | `make verify` | real cluster |
| Job checks 6-16 | `make test-acceptance` | real cluster, as a normal user |
| Claude skill discovery / remote job | see `tests/claude-session.md` | real cluster |

## Rollback

See [docs/troubleshooting.md](docs/troubleshooting.md#rollback): every
changed configuration file has a timestamped backup; cluster pieces live in
separate files (`/etc/exports.d/cluster.exports`, `inet cluster_fw`,
marked blocks) and can be removed without affecting the rest of the system.

## Known security limitations

Root on any node can impersonate any user towards Slurm (shared MUNGE key)
and NFS (AUTH_SYS). Only onboard machines administered by the cluster
administrators. Details: [docs/security.md](docs/security.md).

## Phase 2 (not implemented)

slurmdbd + accounting, fair share and QoS; Apptainer; central identity
management beyond SSSD; monitoring history (e.g. prometheus-node-exporter; the admin page shows only the current state); automated node provisioning; a Slurm MCP server.

## License

[MIT](LICENSE). The fish names come from
[nerdy-naming-schemes](https://github.com/apertamono/nerdy-naming-schemes)
(MIT).
