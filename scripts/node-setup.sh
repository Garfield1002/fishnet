#!/bin/sh
# One-command setup of a fresh Debian 13 desktop as a compute node.
#
# Served by the controller's admin page at /setup: `make deploy` prepends
# the configuration (CONTROLLER_IP, ...). On the new desktop, as root:
#
#   wget -qO- http://<controller>:8090/setup | sh
#   wget -qO- http://<controller>:8090/setup | sh -s -- marlin   # ask for a specific fish name
#
# 1. Prepares the desktop locally (packages, admin account, controller's
#    deploy key, local users moved away from UIDs used on the controller).
#    The desktop's own /home and its users' files stay where they are: the
#    controller's /home is mounted at /fishnet/home (cluster_nfs_exports).
# 2. Opens `ssh -t` to the controller as a cluster administrator, who types
#    their password: that is the approval. The controller then adds the node
#    to its inventory and runs the normal `add-node` deployment.
#
# Safe to re-run (e.g. after a failure, or after a reinstall).
set -eu

ADMIN_NAME=clusteradmin
ADMIN_ID=900
ADMIN_HOME=/var/lib/clusteradmin
# Local human accounts are renumbered into this range (free on the controller,
# below the directory's UIDs), so they never own other people's files on NFS.
LOCAL_ID_FIRST=901
LOCAL_ID_LAST=999

say()  { printf '\n\033[1m==> %s\033[0m\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf '\033[33mWARNING:\033[0m %s\n' "$*" >&2; }
die()  { printf '\033[31mERROR:\033[0m %s\n' "$*" >&2; exit 1; }
ask()  { printf '%s ' "$1" >/dev/tty; read -r REPLY </dev/tty || REPLY=; }

check_config() {
    for v in CONTROLLER_IP CONTROLLER_NAME CONTROLLER_HOSTKEY REPO_DIR DEPLOY_PUBKEY CLUSTER_CIDR; do
        eval "[ -n \"\${$v:-}\" ]" || die "$v is not set: download this script from the admin page (http://<controller>:8090/setup)."
    done
}

check_system() {
    [ "$(id -u)" -eq 0 ] || die "run as root (su -, or sudo -i), then the same command."
    (: </dev/tty) 2>/dev/null || die "needs a terminal (the controller asks for a password)."
    [ -r /etc/os-release ] || die "unknown system (no /etc/os-release)."
    # shellcheck disable=SC1091
    . /etc/os-release
    case "${ID:-}" in
        debian|ubuntu) ;;
        *) die "only Debian (and, untested, Ubuntu) are supported, not ${PRETTY_NAME:-this system}." ;;
    esac
    if [ "${ID}" != debian ] || [ "${VERSION_ID:-}" != 13 ]; then
        warn "the cluster is configured for Debian 13; the deployment will refuse ${PRETTY_NAME:-this system}"
        warn "unless cluster_supported_distributions/_major_versions are extended on the controller,"
        warn "and every node must run a Slurm version the controller accepts."
        ask "Continue anyway? [y/N]"
        case "$REPLY" in y|Y|yes) ;; *) exit 1 ;; esac
    fi
}

install_packages() {
    say "Installing packages (openssh-server, sudo, python3)"
    export DEBIAN_FRONTEND=noninteractive
    log=/var/log/cluster-node-setup.log
    { apt-get update && apt-get install -y --no-install-recommends openssh-server sudo python3 iproute2 procps; } \
        </dev/null >"$log" 2>&1 || { tail -n 20 "$log" >&2; die "package installation failed (full log: $log)."; }
    systemctl enable --now ssh >/dev/null 2>&1 || systemctl enable --now sshd >/dev/null 2>&1 || true
}

# The controller gives every node a unique fish name (enroll-node) and sets
# the hostname. An explicit name (`| sh -s -- <name>`) is only a request:
# the controller refuses it if it is taken.
choose_name() {
    NODE=${1:-}
    [ -z "$NODE" ] || printf '%s\n' "$NODE" | grep -Eq '^[a-z][a-z0-9-]{0,62}$' \
        || die "invalid node name '$NODE' (lowercase letters, digits, '-'; starts with a letter)."
}

find_address() {
    NODE_IP=$(ip -4 -o route get "$CONTROLLER_IP" 2>/dev/null | sed -n 's/.* src \([0-9.]*\).*/\1/p')
    [ -n "$NODE_IP" ] || die "no route to the controller ($CONTROLLER_IP): is the desktop on the cluster LAN?"
    python3 -c 'import ipaddress, sys; sys.exit(ipaddress.ip_address(sys.argv[1]) not in ipaddress.ip_network(sys.argv[2]))' \
        "$NODE_IP" "$CLUSTER_CIDR" \
        || die "this desktop reaches the controller from $NODE_IP, outside the cluster LAN $CLUSTER_CIDR."
    info "cluster address: $NODE_IP"
    if ip -4 -o addr show | grep -F " $NODE_IP/" | grep -q dynamic; then
        warn "$NODE_IP comes from DHCP: reserve it for this machine in the DHCP server,"
        warn "the cluster identifies the node by this address."
    fi
}

setup_admin() {
    say "Admin account $ADMIN_NAME (home $ADMIN_HOME, key-only, passwordless sudo)"
    if id "$ADMIN_NAME" >/dev/null 2>&1; then
        [ "$(id -u "$ADMIN_NAME")" -eq "$ADMIN_ID" ] || warn "$ADMIN_NAME exists with UID $(id -u "$ADMIN_NAME") (expected $ADMIN_ID); kept."
    else
        getent passwd "$ADMIN_ID" >/dev/null && die "UID $ADMIN_ID is taken by $(getent passwd "$ADMIN_ID" | cut -d: -f1)."
        getent group "$ADMIN_ID" >/dev/null && die "GID $ADMIN_ID is taken by $(getent group "$ADMIN_ID" | cut -d: -f1)."
        groupadd -r -g "$ADMIN_ID" "$ADMIN_NAME"
        useradd -r -u "$ADMIN_ID" -g "$ADMIN_ID" -m -d "$ADMIN_HOME" -s /bin/bash -c "Cluster administration" "$ADMIN_NAME"
    fi
    # '*' = no password, but not "locked": sshd still accepts the key.
    usermod -p '*' "$ADMIN_NAME"
    home=$(getent passwd "$ADMIN_NAME" | cut -d: -f6)
    install -d -m 0700 -o "$ADMIN_NAME" -g "$(id -g "$ADMIN_NAME")" "$home/.ssh"
    printf 'from="%s" %s\n' "$CONTROLLER_IP" "$DEPLOY_PUBKEY" >"$home/.ssh/authorized_keys"
    chown "$ADMIN_NAME:$(id -g "$ADMIN_NAME")" "$home/.ssh/authorized_keys"
    chmod 0600 "$home/.ssh/authorized_keys"
    printf '%s ALL=(ALL:ALL) NOPASSWD: ALL\n' "$ADMIN_NAME" >/etc/sudoers.d/.cluster-admin.tmp
    chmod 0440 /etc/sudoers.d/.cluster-admin.tmp
    visudo -cqf /etc/sudoers.d/.cluster-admin.tmp || die "sudoers check failed."
    mv /etc/sudoers.d/.cluster-admin.tmp /etc/sudoers.d/cluster-admin
}

# Renumbering code, used now and (for logged-in users) by a boot-time unit.
RENUMBER_LIB=$(cat <<'LIB'
free_id() {  # free_id passwd|group -> first unused ID in the local range
    i=$LOCAL_ID_FIRST
    while [ "$i" -le "$LOCAL_ID_LAST" ]; do
        getent "$1" "$i" >/dev/null || { echo "$i"; return; }
        i=$((i + 1))
    done
    echo "no free ID left in $LOCAL_ID_FIRST-$LOCAL_ID_LAST" >&2
    exit 1
}
renumber_user() {  # user old-uid old-gid home
    nuid=$(free_id passwd)
    usermod -u "$nuid" "$1" 2>/dev/null || return 1   # busy: nothing changed yet
    echo "    $1: UID $2 -> $nuid"
    gname=$(getent group "$3" | cut -d: -f1)
    if [ "$gname" = "$1" ]; then   # personal group: renumber it too
        ngid=$(free_id group)
        echo "    $1: GID $3 -> $ngid"
        groupmod -g "$ngid" "$gname"
        match="( -uid $2 -o -gid $3 )"
    else                           # shared group (e.g. users): leave it
        match="-uid $2"
    fi
    # usermod -u re-owns the home directory; files elsewhere, and the
    # personal group, are fixed here.
    # shellcheck disable=SC2086
    find "$4" /var/mail /var/spool/cron /tmp /var/tmp -xdev $match 2>/dev/null |
        while IFS= read -r f; do
            chown -h "$(id -u "$1"):$(id -g "$1")" "$f" 2>/dev/null || true
        done
}
LIB
)
eval "$RENUMBER_LIB"

# Local human accounts (UID >= 1000), e.g. the one the Debian installer
# created. Their IDs move below 1000, where they cannot coincide with the
# controller's local accounts or the directory's users on the shared
# storage (NFS trusts UIDs). Name, home and files stay where they are.
fix_local_users() {
    say "Local accounts"
    PENDING=
    # A boot-time renumbering left by an earlier run is redone below if
    # still needed; kept, it would renumber an account a second time.
    if [ -e /etc/systemd/system/cluster-renumber-local-users.service ]; then
        systemctl disable cluster-renumber-local-users.service >/dev/null 2>&1 || true
        rm -f /etc/systemd/system/cluster-renumber-local-users.service /usr/local/sbin/cluster-renumber-local-users
        systemctl daemon-reload
    fi
    users=$(awk -F: '$3 >= 1000 && $3 < 60000 { print $1 }' /etc/passwd)
    [ -n "$users" ] || { info "none"; return; }
    for u in $users; do
        uid=$(id -u "$u") gid=$(id -g "$u") home=$(getent passwd "$u" | cut -d: -f6)
        # Renumbering needs the user logged out (usermod also counts the
        # su/sudo it started, hence -U): otherwise it happens at the next
        # boot, before anyone can log in.
        if pgrep -u "$uid" >/dev/null 2>&1 || pgrep -U "$uid" >/dev/null 2>&1 \
            || ! renumber_user "$u" "$uid" "$gid" "$home"; then
            info "$u is logged in: UID $uid is changed at the next boot"
            PENDING="$PENDING $u"
        fi
    done
    [ -z "$PENDING" ] || schedule_renumber
}

schedule_renumber() {
    script=/usr/local/sbin/cluster-renumber-local-users
    {
        echo '#!/bin/sh'
        echo '# Installed by the cluster node setup: renumbers local accounts that were'
        echo '# logged in during the setup, then removes itself.'
        echo 'set -eu'
        printf 'LOCAL_ID_FIRST=%s LOCAL_ID_LAST=%s\n' "$LOCAL_ID_FIRST" "$LOCAL_ID_LAST"
        printf '%s\n' "$RENUMBER_LIB"
        for u in $PENDING; do
            printf "renumber_user %s %s %s %s\n" "$u" "$(id -u "$u")" "$(id -g "$u")" "$(getent passwd "$u" | cut -d: -f6)"
        done
        echo 'systemctl disable cluster-renumber-local-users.service'
        echo "rm -f /etc/systemd/system/cluster-renumber-local-users.service $script"
    } >"$script"
    chmod 0700 "$script"
    cat >/etc/systemd/system/cluster-renumber-local-users.service <<EOF
[Unit]
Description=Renumber local accounts for the compute cluster (runs once)
Before=systemd-user-sessions.service display-manager.service
After=local-fs.target

[Service]
Type=oneshot
ExecStart=$script

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload
    systemctl enable cluster-renumber-local-users.service >/dev/null 2>&1
}

# The controller by name: its address in /etc/hosts (inside the block the
# deployment manages, which later replaces it) and its host key, published
# with this script, in the system-wide known hosts.
know_controller() {
    marker='compute-cluster hosts (managed by Ansible)'
    if ! grep -q "BEGIN $marker" /etc/hosts; then
        printf '# BEGIN %s\n%s\t%s\n# END %s\n' "$marker" "$CONTROLLER_IP" "$CONTROLLER_NAME" "$marker" >>/etc/hosts
    fi
    known=/etc/ssh/ssh_known_hosts
    touch "$known"
    others=$(grep -v "^$CONTROLLER_NAME,$CONTROLLER_IP " "$known" || true)
    printf '%s%s%s,%s %s\n' "$others" "${others:+
}" "$CONTROLLER_NAME" "$CONTROLLER_IP" "$CONTROLLER_HOSTKEY" >"$known"
    chmod 0644 "$known"
}

enroll() {
    hostkey=$(cut -d' ' -f1,2 /etc/ssh/ssh_host_ed25519_key.pub)
    say "Enrolling this desktop ($NODE_IP) on $CONTROLLER_NAME"
    login=
    while [ -z "$login" ]; do
        ask "User name on $CONTROLLER_NAME:"
        login=$(printf '%s' "$REPLY" | tr -d '[:space:]')
    done
    case "$login" in -*|*[!A-Za-z0-9._@-]*) die "invalid login '$login'." ;; esac
    # REPO_DIR is relative to the administrator's home when the repository
    # is in it (ssh runs the command from there), so no login appears here.
    # The host key travels over the authenticated connection, so the
    # controller never has to trust this desktop's key blindly.
    # shellcheck disable=SC2029
    ssh -t -o StrictHostKeyChecking=yes "$login@$CONTROLLER_NAME" \
        "$REPO_DIR/scripts/enroll-node '${NODE:--}' '$NODE_IP' '$hostkey'" </dev/tty \
        || die "enrollment failed (see above). Fix the cause and run the same command again."
}

banner() {
    cat <<'ART'
                               @@@
                                @@@@@@
               @@@@@@@@@@@        @@@@@@
              @@@@@@@@@@@@@@@@     @@@@@@@    @@
                     @@@@@@@@@@    @@@@@@@@    @@@
                       @@@@@       @@@@@@@@@   @@@@
          @@@@@@@@@    @@@@@@     @@@@@@       @@@@@
       @@@@@@@@@@@     @@@@@@@@@@@@@@@@       @@@@@@
    @@@@@@@@@@@@@@    @@@@@@@@@@@@@@@@@      @@@@@@@@  @
   @@         @@@@@@@@@@@@@@     @@@@@@@@@@@@@@@@@@@@  @@
               @@@@@@@@@@@@@     @@@@@@@@@@@@@@@@@@@   @@@
      @@@@@    @@@@@@@@@@@@@@   @@@@@@@@@@@@@@@        @@@
    @@@@@@@@@@@@@@     @@@@@@   @@@@@@@     @@        @@@@
  @@@@@@@@@@@@@@@@     @@@@@@   @@@@@@@     @@@@   @@@@@@
 @@@      @@@@@@@@@@@@           @      @@@@@@@@@@@@@@@@@
@@         @@@@@@@@@@@@@@  @@@@@@@@  @@@@@@@@@@@@@@@@@@@   @
@    @@   @@@@@@@@@@@@@@@        @   @@@@@@@@@@@@@@@@@@   @@
    @@@@@@@@@@@@@@@@@@@@@  @@@@@@@@  @@@@@@@@@@@@@@@@    @@@
   @@@@@@@@@@@@@@@@@@@           @      @@@@@@@@@@@     @@@
  @@@@      @@@@@@     @@@@@@   @@@@@@@     @@@@@     @@@@
  @@        @@@@@@     @@@@@@   @@@@@@@     @@     @@@@@@
  @    @@@@@@@@@@@@@@@@@@@@@@   @@@@@@@@@@@   @@@@@@@@@@
  @   @@@@@@@@@@@@@@@@  @@@@     @@@@@@@@@@@@@@@@@@@@@
      @@@@@@     @@@@@@   @@@@@@@@@@@@@@@@@@@@@@@@@@
      @@@@         @@@@@@     @@@@@@@@@@@@@@@@@@@@
       @@@          @@@@@@@        @@@@@@@@@@@@
        @@@          @@@@@@@@@@
                    @@@@@@@@@@@@@@@@@
       @@          @@@@@@@@@@@@@@@@@
         @@@@@@@@@@@@@@@@@@@@@@
             @@@@@@@@@@@@@
ART
    printf '\n          \033[1mfishnet: compute node setup\033[0m\n'
}

finished() {
    status=$?
    trap - EXIT
    if [ "$status" -eq 0 ]; then
        printf '\n\033[1;32m==== Setup finished: %s is a compute node of %s ====\033[0m\n' "$(hostname -s)" "$CONTROLLER_NAME"
        [ -z "${ADMIN_URL:-}" ] || printf '     It is listed on the admin page: %s\n' "$ADMIN_URL"
        if [ -n "${PENDING:-}" ]; then
            printf '\033[1;33m     Reboot this desktop now:%s renumbered at boot.\033[0m\n' "$PENDING"
        fi
    else
        printf '\n\033[1;31m==== Setup stopped (see the error above) ====\033[0m\n'
        printf '     Fix the cause and run the same command again: finished steps are skipped.\n'
    fi
    exit "$status"
}

main() {
    trap finished EXIT
    trap 'exit 130' INT TERM
    banner
    check_config
    check_system
    install_packages
    choose_name "${1:-}"
    find_address
    setup_admin
    fix_local_users
    know_controller
    enroll
}

# Everything runs from here, so a truncated download runs nothing.
main "$@"
