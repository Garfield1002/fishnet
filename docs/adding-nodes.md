# Adding (and removing) a compute node

Only machines administered by the cluster administrators may join (see
[security.md](security.md)): root on any node can impersonate any user on the
shared storage and in Slurm.

## One-command setup (recommended)

`make deploy` publishes the setup script on the controller's admin page
(`http://<controller>:8090/setup`, generated from `scripts/node-setup.sh`;
deploy again after changing the controller's address or moving the
repository). It also creates the deploy key `~/.ssh/cluster_deploy_ed25519`
of whoever runs it, if missing.

Install Debian 13 on the desktop (any user name, any hostname: it is
replaced; a desktop environment is fine), plug it into the cluster LAN, then as root
(`su -`, or `sudo -i`):

```sh
wget -qO- http://192.168.1.4:8090/setup | sh
```

Every node gets a unique **fish name**, chosen by reef at random among the
names of [`names/fish.txt`](../names/fish.txt) (1083 of them, from albacore
to zingel) not used by any host in the inventory; set `cluster_node_names`
to use your own list. A machine enrolled again
from the same address keeps its name. To ask for a particular name:
`... | sh -s -- marlin` (refused if taken; for a known address this renames
the node). The script:

1. installs `openssh-server`, `sudo`, `python3`;
2. finds the desktop's cluster address (warns if it comes
   from DHCP: reserve it);
3. creates `clusteradmin` (UID 900, home `/var/lib/clusteradmin`, no
   password, passwordless sudo) with reef's deploy key
   (`~/.ssh/cluster_deploy_ed25519` of whoever ran `make deploy`),
   accepted only from reef's address;
4. renumbers every local account (UID ≥ 1000, e.g. the installer's user)
   into 901-999, so it cannot coincide with reef's local accounts (1000,
   1001, ...) on the shared storage. Names, homes and files stay where they
   are. Accounts that are logged in are renumbered at the next boot, before
   logins: **reboot once after the setup**;
5. runs `ssh -t <admin>@reef scripts/enroll-node <name> <ip> <host key>`.
   You type your user name on reef (shown), then your password (hidden).
   That is the approval: the script is public on the LAN and contains no
   login name, but only an administrator can enroll a machine. The
   deployment then asks for your sudo password (hidden). `enroll-node` records the node
   in `inventory/enrolled.yml`, pins the host key it received in
   `~/.ssh/known_hosts`, and runs `make add-node` (section 2 below).

If anything fails, fix the cause and run the same command again. Re-running
it after a reinstall re-enrolls the node under the same name. Per-node
settings (`slurm_weight`, reservations, ...) go in
`inventory/host_vars/<name>.yml`, then `make deploy`.

Ubuntu: the preparation works, but the deployment refuses anything other than
Debian 13 (`cluster_supported_distributions`), and every node must run a
Slurm version the controller accepts.

## 1. Manual preparation of the desktop (once, ~30 min)

What the one-command setup automates, for machines you prefer to prepare by hand.

1. Install **Debian 13 (trixie)**, amd64, minimal + SSH server. Use the same
   release as the rest of the cluster so Slurm versions match.
2. **Admin account.** The desktop keeps its own `/home` (reef's is
   mounted at `/fishnet/home`):

   ```sh
   # as root on the desktop
   useradd -m -d /var/lib/clusteradmin -s /bin/bash -G sudo clusteradmin
   passwd clusteradmin
   ```

   **Avoid local UIDs that clash with directory or reef-local accounts**
   (reef has local users with UIDs 1000, 1001, 1007, 20582, 20915): give the
   admin a UID such as 900 (`useradd -u 900 ...`) or remove the installer user.
3. Set a static address (or DHCP reservation) on the cluster LAN and the
   short hostname you will use in the inventory (`hostnamectl hostname desktop02`).
4. **Join the site directory (SSSD).** Normally automatic: the `sssd` role
   copies reef's configuration during `make add-node` (plain LDAP only).
   If the play stops saying a per-host join is needed (AD/IPA/keytab), or
   with `cluster_sssd_copy: false`, do it by hand exactly like reef:

   ```sh
   # on the desktop, as root
   apt install sssd sssd-ldap libnss-sss libpam-sss     # sssd-ad / sssd-krb5 if reef's config uses them
   # copy reef's /etc/sssd/sssd.conf (root-only: it may contain bind
   # credentials; copy it as root over ssh, never through Git or a shared dir),
   # plus any CA certificate it references (ldap_tls_cacert)
   chmod 600 /etc/sssd/sssd.conf && systemctl restart sssd
   getent passwd <your-login>      # same UID/GID as on reef
   ```

   `nsswitch.conf` needs `sss` for passwd/group (the Debian package adds it).
   Do **not** enable `pam_mkhomedir`: home directories come from reef.
   Do not create directory users locally.
5. Install your SSH key for the admin account:
   `ssh-copy-id clusteradmin@<desktop-ip>` from the admin machine, and
   `ssh clusteradmin@<desktop-ip> sudo true` must work.

## 2. Inventory and deployment

Add the node under `compute` in `inventory/hosts.yml`:

```yaml
    compute:
      hosts:
        desktop02:
          ansible_host: 192.168.1.52
          cluster_ip: 192.168.1.52
          # optional: slurm_weight, slurm_reserved_cores, slurm_reserved_memory_mb
```

Then, from the repository:

```sh
make check                 # optional: see what would change everywhere
make add-node NODE=desktop02
```

`add-node` runs pre-flight checks on the new node, the full (idempotent)
deployment on every host (the export list and `slurm.conf` change on all of
them; daemons restart, running jobs are not affected) and `verify.yml`.
It stops without changing the node's storage if `/fishnet/home`, `/projects`
or `/shared` are not empty, or if directory users do not resolve. The
desktop's own `/home` is never touched, except for the `/home/<user>` links
the Slurm prolog creates for the users with a job there (removed after their
last job; a local directory of the same name is left alone and used as is).

Finally, as an ordinary user on any node: `cluster-status` and
`cluster-run -w desktop02 -- hostname`.

## Limitations of a desktop as a node

* **It never sleeps.** A sleeping desktop is a dead node for Slurm (GNOME and
  its login screen suspend after ~15-20 min idle), so the deployment masks
  the sleep, suspend and hibernate targets (`compute_prevent_sleep`). Whoever
  sits at the desktop can't put it to sleep either: the power menu, the idle
  timer and a closed lid do nothing (the screen still blanks and locks). The
  gentler alternative, not set up yet, is Slurm's power saving: desktops
  sleep when they have no jobs and Slurm wakes them by Wake-on-LAN when a job
  needs them. That needs Wake-on-LAN enabled in each desktop's BIOS.
  To let one desktop sleep anyway, set `compute_prevent_sleep: false` in its
  `inventory/host_vars/<name>.yml` and unmask by hand
  (`systemctl unmask sleep.target suspend.target hibernate.target hybrid-sleep.target suspend-then-hibernate.target`).

## Populated mount point

The playbook never mounts over a directory that contains data
(`/fishnet/home`, `/projects`, `/shared`). Move that data away, or, if it must
be on the shared storage, copy it deliberately as root on reef with
`rsync -aHAX`, check ownership, then delete the local copy. Re-run
`make add-node`.

## Maintenance (drain) and removal

```sh
# on the controller, as root
scontrol update nodename=desktop02 state=drain reason="maintenance"   # no new jobs; running jobs finish
squeue -w desktop02                                                     # wait until empty
# ... maintenance, reboot ...
scontrol update nodename=desktop02 state=resume
```

To remove a node permanently: drain it, wait for its jobs, delete it from
the inventory (`hosts.yml`, or `enrolled.yml` for enrolled nodes), `make deploy` (regenerates `slurm.conf` and the NFS export
list everywhere), then on the node: `systemctl disable --now slurmd munge`,
remove the NFS lines from `/etc/fstab` and unmount.

## Changing hardware

After a RAM/CPU change, refresh the cached facts and redeploy:
`make deploy` (hardware is re-read with `slurmd -C` on every run).
