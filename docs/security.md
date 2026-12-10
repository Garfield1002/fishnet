# Security model

Trusted administrative cluster, multiple unprivileged researchers. All
nodes are administered by the same people. This design is **not** suitable
for independently administered or untrusted machines.

## What is protected, and how

| Asset | Protection |
|---|---|
| MUNGE key | generated once on the controller (`/dev/urandom`), copied by Ansible with `no_log`, `munge:munge 0400`, never in Git or logs. In transit it passes through the Ansible control machine: memory, plus a short-lived temporary file in the admin's `~/.ansible/tmp` (removed after the copy). The same holds for `sssd.conf` (may contain the LDAP bind password) and SSSD TLS keys, so run Ansible only from an administrator-controlled machine |
| Slurm ports | own nftables table drops 6817/6818/srun ports from non-cluster sources |
| NFS | exported only to listed cluster IPs, `root_squash`, `sec=sys`; `/home` permissions unchanged |
| Jobs | cgroup v2 limits on CPUs and memory, time limits, no swap |
| Job environment | allow-list of variables; API keys/tokens not exported unless asked with `--env` |
| Logs / sessions | `/shared/logs/<user>` and `/shared/tmp/<user>` are `0700`; the CLI refuses to use them unless they are real directories owned by the user, because their parents are world-writable and could be pre-created by someone else (if that happens: an admin removes the impostor directory) |
| Admin vs users | only sudoers run Ansible / `scontrol update`; users get no new privileges |

## Known limitations (read these)

1. **MUNGE is a shared secret.** Anyone with root on *any* node can read the
   key and forge credentials for any user, i.e. run jobs as anyone on every
   node. Root on one node = root-equivalent on the whole cluster.
2. **NFS AUTH_SYS trusts the client.** The server believes the UID the client
   sends. Root on a client node can `su` to any UID and read/write that
   user's files on `/home`, `/projects`, `/shared`. `root_squash` only stops
   *root* itself. Exports are on the same filesystem (reef's root volume);
   with `no_subtree_check` a malicious client root could also guess file
   handles outside the exported directories. Kerberos (`sec=krb5p`) would fix
   this but is out of scope for Phase 1.
3. **A stolen or spoofed cluster IP** gets NFS and Slurm access. Keep the
   cluster LAN physically/administratively controlled.
4. **Processes outside Slurm are not limited by Slurm.** Claude Code, ssh
   sessions and anything on reef run outside allocations. On compute nodes
   `user.slice` is capped at `slurm_reserved_memory_mb` (tunable:
   `compute_user_slice_memory_*_mb`); CPU is not capped.
5. **Users can read each other's jobs** in `squeue` (Slurm default); job
   *output* stays private in `/shared/logs/<user>`.
6. Other NFS exports already on the controller (`/etc/exports`) are
   unrelated to the cluster and left unchanged, whatever their options.

## Admin page

The admin page (`http://<controller>:8090/`) has **no login**, by choice:
the cluster LAN is trusted. Anyone who can reach it can drain nodes, close
partitions and cancel, hold or requeue **any user's** jobs. It cannot run
commands, read files or change the deployment (no root: it runs as `slurm`).

What limits it:

* it listens only on the controller's cluster address, and answers only
  clients from `cluster_network_cidr` (plus `cluster_admin_extra_networks`)
  and loopback;
* it answers only requests addressed to the controller's own names or
  address (`Host` header), so a web page cannot reach it through DNS
  rebinding;
* actions need a custom request header, which browsers never send across
  sites without the server's consent (it never gives it): a web page opened
  on a LAN machine cannot make that browser act here;
* every action is listed on the page and in `journalctl -u cluster-admin`
  with the client's address.

To put a login in front of it, set `cluster_admin_extra_networks: []`, bind
it to loopback with `--listen 127.0.0.1:8090` (systemd drop-in) and proxy it
from a web server that asks for a login (e.g. nginx with `auth_pam`). The
setup script at `/setup` contains only public information (addresses,
public keys, a path).

## Rules for onboarding a node

* Only machines whose root is held by the cluster administrators.
* Directory (SSSD) identities; never local accounts that collide with
  directory or reef-local UIDs.
* Keep `unattended-upgrades` on; upgrade Slurm on all nodes together
  (controller first; Debian keeps one major version per release).

## Claude Code

* `cluster-claude` runs as the invoking user, refuses root, and does not
  change user or project settings, permissions or sandboxing.
* The managed skill/CLAUDE.md instruct Claude not to bypass Slurm, cancel
  other users' jobs, change infrastructure or run privileged commands without
  explicit approval. These are instructions, not enforcement: the actual
  boundaries are Unix permissions and Slurm.
* Credentials (`ANTHROPIC_API_KEY`, OAuth tokens in `~/.claude`) stay on the
  shared `/home` with the user's file permissions; they are not exported into
  jobs by the wrappers. Raw `srun`/`sbatch` export the full environment
  (Slurm default) - another reason to prefer the wrappers.

## Rotating the MUNGE key

```sh
# as root on the controller (stops all authentication briefly; drain first)
rm /etc/munge/.cluster-key
make deploy        # regenerates the key and redistributes it, restarts munge
```
