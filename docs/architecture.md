# Architecture

```
                         cluster LAN (192.168.1.0/24)
   ┌──────────────────────────────┐          ┌───────────────────────────┐
   │ reef  (group: controller) │          │ desktopNN (group: compute)│
   │  slurmctld        :6817      │◄────────►│  slurmd          :6818    │
   │  NFS server  /home /projects │  NFSv4   │  NFS client: /fishnet/home, │
   │              /shared         │◄────────►│  /projects, /shared       │
   │                              │          │  /scratch (local, 1777)   │
   │  munge, slurm-client (submit)│          │  munge, slurm-client      │
   │  existing workloads (not     │          │  Claude Code sessions     │
   │  managed by Slurm)           │          │  (user.slice memory cap)  │
   └──────────────────────────────┘          └───────────────────────────┘
          identities: site LDAP via SSSD on every node (same UIDs/GIDs)
```

* **Controller** (one host, inventory group `controller`): `slurmctld`, NFS
  server, submit host. It is not a compute node unless also put in
  `compute`. Interactive use of the controller continues outside Slurm.
* **Compute nodes** (group `compute`): `slurmd`, NFS client, submit host,
  hosts for Claude Code sessions.
* **Every node** can submit (`srun`, `sbatch`, `cluster-*`).

## Components and where they are configured

| Concern | Implementation | Role / file |
|---|---|---|
| Name resolution | `/etc/hosts` block with `cluster_ip` of every node | `common` |
| Time | existing chrony / systemd-timesyncd kept; chrony installed only if none active | `common` |
| Identities | site directory via SSSD (config copied from the controller, or manual join for AD/IPA); Ansible checks UIDs/GIDs, creates listed local accounts | `sssd`, `users` |
| Firewall | own nftables table `inet cluster_fw`: drops Slurm ports from non-cluster sources | `firewall` |
| Shared storage | NFSv4 exports in `/etc/exports.d/cluster.exports`, `root_squash`, host list | `nfs_server`, `nfs_client` |
| Authentication | one MUNGE key generated on the controller, copied with `no_log` | `munge` |
| Scheduler | Slurm 24.11 (Debian), `select/cons_tres`, `CR_Core_Memory`, cgroup v2 | `slurm` |
| Per-job TMPDIR | `TaskProlog` creates `/scratch/job/<id>`, `Epilog` removes it | `slurm` |
| Outside-Slurm limits | `user.slice` `MemoryHigh`/`MemoryMax` on compute nodes (`compute_user_slice_memory_*_mb`) | `slurm` |
| No sleep | suspend/hibernate targets masked on compute nodes (`compute_prevent_sleep`): a sleeping desktop is a dead node | `slurm` |
| CLI | `/usr/local/bin/cluster` + `cluster-*` symlinks, `/etc/cluster/cluster.conf` | `slurm` |
| Claude Code | managed skill + managed `CLAUDE.md` block in `/etc/claude-code` | `claude_integration` |

## Slurm design

* **Partitions** (`slurm_partitions`): `desktops` (default) and `all`. A node
  joins partitions through its `slurm_partitions_member` list (default
  `[desktops]`); `all` contains every compute node. A big-node partition
  (e.g. `bignode`) is one list entry away, should a server become a
  compute node later.
* **Weights**: lower `slurm_weight` is used first. Desktops default to 10; a
  big node should get e.g. 100 so `all` fills desktops first.
* **Hardware** is read with `slurmd -C` on each node (cached by Ansible in
  `.facts_cache`), `RealMemory` is lowered by 2 % so small kernel changes
  never drain a node. Any value can be overridden per host
  (`slurm_cpus`, `slurm_real_memory_mb`, ...).
* **Reservations**: `CoreSpecCount=slurm_reserved_cores` and
  `MemSpecLimit=slurm_reserved_memory_mb` keep cores and memory free of jobs
  for the OS, logged-in users and Claude Code.
* **Enforcement**: `proctrack/cgroup`, `task/cgroup,task/affinity`,
  `ConstrainCores`, `ConstrainRAMSpace`, `ConstrainSwapSpace` (no swap for
  jobs). A job exceeding its memory is killed (`srun` reports "Out Of Memory" and exits 1; batch jobs get state `OUT_OF_MEMORY`, script exit 137).
* **Defaults**: `DefMemPerCPU=2048`, `DefaultTime=01:00:00`,
  `MaxTime=7-00:00:00` (all variables).
* **No accounting database.** `MinJobAge=3600` keeps finished jobs visible to
  `scontrol` for an hour; `cluster-submit` also writes the exit code to
  `<log dir>/<jobid>.exit`, so status survives longer.
  *Phase 2*: add `slurmdbd` + MariaDB, set
  `AccountingStorageType=accounting_storage/slurmdbd`, then
  `PriorityType=priority/multifactor` (fair share) and QoS limits. Nothing in
  the current configuration needs to be undone for that.

**Slurm only controls processes it starts.** Programs run directly on a
node (ssh sessions, Claude Code itself, anything on reef) are invisible to
the scheduler. On compute nodes the `user.slice` cap bounds their memory;
CPU is shared by the kernel (jobs keep their cpuset).

## Storage layout

| Path | Where | Notes |
|---|---|---|
| `/home` | reef, NFS | existing home directories. Desktops mount it at `/fishnet/home` and keep their own `/home`; while a user has a job on a desktop, `/home/<user>` there is a link to `/fishnet/home/<user>` (Slurm prolog/epilog), so jobs see reef's paths |
| `/projects` | reef, NFS | `root:users 3775` (setgid, sticky): members create project dirs |
| `/shared` | reef, NFS | datasets/results; `/shared/logs/<user>` batch logs (0700), `/shared/tmp/<user>` sessions (0700) |
| `/tmp` | local | tmpfs on Debian 13 (counts against memory) |
| `/scratch` | local disk | 1777; files unused for 7 days removed; jobs get `/scratch/job/<id>` as `TMPDIR` |

In the reference setup all three exports are directories on reef's root volume.
No quotas: `cluster-run`/`cluster-submit` refuse new jobs and `make verify`
fails when an export has less than `cluster_min_free_gb` free. Prefer a
separate volume (or quotas) for `/shared` and `/projects`.
**reef is a single point of failure**: if it is down, `/home` hangs
(`hard` mounts) and no jobs can be scheduled; running jobs survive a short
slurmctld outage. Back up reef's `/home`, `/projects`, `/shared` and
`/var/lib/slurm/slurmctld`.

## Check mode

`make check` (`--check --diff`) shows every file change. What it cannot
simulate on a fresh node: package installation (so later tasks that need
`slurmd -C` fall back to Ansible hardware facts), MUNGE key generation on a
fresh controller (the key does not exist yet, so its distribution is
skipped), and service restarts. Mounting is simulated but not performed.

## Ports

| Port | Who listens | From |
|---|---|---|
| 6817/tcp | slurmctld (controller) | all cluster nodes |
| 6818/tcp | slurmd (compute) | controller, other nodes |
| 60001-63000/tcp | srun on the submit host | compute nodes |
| 2049/tcp | NFS (controller) | compute nodes (export list) |
| 22/tcp | ssh | admin machine |
