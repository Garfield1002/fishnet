#!/usr/bin/env bash
# Acceptance test 17 on the Podman cluster: add a fresh node3 using only
# an inventory entry and the add-node playbook, then run a job on it.
set -euo pipefail
cd "$(dirname "$0")/../.."
STATE=tests/container/.state
rm -rf "$STATE/inventory" && mkdir -p "$STATE"
cp -rL tests/container/inventory "$STATE/inventory"
cat >>"$STATE/inventory/hosts.yml" <<'YAML'
        node3: {ansible_host: cc-node3, cluster_ip: 10.89.77.13}
YAML
podman rm -f -t 5 cc-node3 >/dev/null 2>&1 || true
podman run -d --name cc-node3 --hostname node3 --no-hosts --network cc-net --ip 10.89.77.13 \
    --systemd=always --cap-add NET_ADMIN --cap-add SYS_NICE --cap-add SYS_ADMIN \
    -v cc-home:/fishnet/home -v cc-projects:/projects -v cc-shared:/shared compute-cluster-test >/dev/null
ANSIBLE_FACT_CACHING_CONNECTION=.facts_cache/test \
    ansible-playbook -i "$STATE/inventory" playbooks/add-node.yml -e node=node3
podman exec -u alice -w /shared/tmp cc-node1 cluster-run -w node3 -- hostname
