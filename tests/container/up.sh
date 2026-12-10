#!/usr/bin/env bash
# Create (or re-create) the local Podman test cluster: cc-ctl, cc-node1, cc-node2.
# Usage: tests/container/up.sh [--down]
set -euo pipefail
cd "$(dirname "$0")"
NET=cc-net
NODES=(ctl:10 node1:11 node2:12)
VOLUMES=(home projects shared)

down() {
    for n in "${NODES[@]}"; do podman rm -f -t 5 "cc-${n%%:*}" >/dev/null 2>&1 || true; done
    for v in "${VOLUMES[@]}"; do podman volume rm -f "cc-$v" >/dev/null 2>&1 || true; done
    podman network rm -f "$NET" >/dev/null 2>&1 || true
}
down
[[ ${1:-} == --down ]] && exit 0

podman build -q -t compute-cluster-test -f Containerfile . >/dev/null
podman network create --subnet 10.89.77.0/24 "$NET" >/dev/null
for v in "${VOLUMES[@]}"; do podman volume create "cc-$v" >/dev/null; done
for n in "${NODES[@]}"; do
    name=${n%%:*} ip=${n##*:}
    podman run -d --name "cc-$name" --hostname "$name" --no-hosts \
        --network "$NET" --ip "10.89.77.$ip" --systemd=always \
        --cap-add NET_ADMIN --cap-add SYS_NICE --cap-add SYS_ADMIN \
        -v "cc-home:$([[ $name == ctl ]] && echo /home || echo /fishnet/home)" \
        -v cc-projects:/projects -v cc-shared:/shared \
        compute-cluster-test >/dev/null
done
# Home directories for the test users (shared volume, so once is enough).
podman exec cc-ctl sh -c 'for u in alice bob; do install -d -o $u -g researchers -m 0700 /home/$u; done'
echo "test cluster up: cc-ctl cc-node1 cc-node2"
