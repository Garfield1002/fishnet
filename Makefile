# Convenience targets. Nothing is deployed unless you run `make deploy`
# (or add-node) explicitly. Privilege escalation asks for your sudo password
# (scripts/with-sudo-password) unless ASK_BECOME is set: empty (no password,
# e.g. passwordless sudo) or Ansible options such as --become-password-file F.
ANSIBLE_ARGS ?=
ASK_BECOME   ?= ask
# Hand-written hosts, plus nodes added by the one-command setup (enroll-node).
INVENTORY    ?= inventory/hosts.yml $(wildcard inventory/enrolled.yml)
# Key the controller uses to reach clusteradmin on enrolled nodes.
DEPLOY_KEY   ?= $(HOME)/.ssh/cluster_deploy_ed25519
PLAYBOOK      = $(if $(filter ask,$(ASK_BECOME)),scripts/with-sudo-password) \
                ansible-playbook $(addprefix -i ,$(INVENTORY)) \
                $(if $(wildcard $(DEPLOY_KEY)),--private-key $(DEPLOY_KEY)) \
                $(filter-out ask,$(ASK_BECOME)) $(ANSIBLE_ARGS)
TEST_INV      = tests/container/inventory
TEST_ENV      = ANSIBLE_FACT_CACHING_CONNECTION=.facts_cache/test
# ansible-core 2.22 imports cryptography's DSA support on every run (no DSA key
# is used here: all keys are ed25519); cryptography 51 warns it will remove it.
# Drop this once `pipx upgrade ansible-core` brings a release without the import.
# Upstream: https://github.com/ansible/ansible/issues/88014
export PYTHONWARNINGS = ignore:DSA is deprecated

# A failing command on the left of a pipe (ansible-playbook | tee) must fail the target.
SHELL         := /bin/bash
.SHELLFLAGS   := -o pipefail -c

.PHONY: help deps discover lint check deploy verify status add-node test-unit \
        test-acceptance test-container test-container-up test-container-down docs

help:
	@grep -E '^[a-z-]+:.*## ' $(MAKEFILE_LIST) | awk -F':.*## ' '{printf "  %-22s %s\n", $$1, $$2}'

deps: ## Install Ansible collections into ./collections
	ansible-galaxy collection install -r requirements.yml -p collections

discover: ## Read-only discovery of all inventory hosts -> discovery/<host>.txt
	$(PLAYBOOK) playbooks/discover.yml

lint: ## yamllint, ansible-lint, shellcheck, Python checks
	yamllint .
	ansible-lint playbooks roles
	shellcheck tests/acceptance.sh tests/container/up.sh scripts/enroll-node scripts/with-sudo-password
	shellcheck -s sh scripts/node-setup.sh
	python3 -m py_compile scripts/cluster scripts/cluster-admin
	@if command -v claude >/dev/null; then claude plugin validate claude/skills; else echo 'claude not installed: skill validation skipped'; fi

check: ## Dry run of the deployment (--check --diff), changes nothing
	$(PLAYBOOK) playbooks/deploy.yml --check --diff

deploy: ## Deploy / update the cluster (idempotent)
	$(PLAYBOOK) playbooks/deploy.yml --diff

verify: ## Infrastructure acceptance checks (read-only, plus one marker file)
	$(PLAYBOOK) playbooks/verify.yml

add-node: ## Add compute node(s) already in the inventory: make add-node NODE=desktop02
	@test -n "$(NODE)" || { echo "usage: make add-node NODE=<inventory name>"; exit 2; }
	$(PLAYBOOK) playbooks/add-node.yml -e node=$(NODE)

status: ## Cluster status (needs a cluster node: run here or via ssh)
	cluster-status

test-unit: ## Offline tests of the cluster CLI
	python3 -m unittest -v tests/test_cli.py

test-acceptance: ## Job-level acceptance tests (run as a normal user on a cluster node, in /shared/tmp)
	cd /shared/tmp && bash $(CURDIR)/tests/acceptance.sh

test-container-up: ## Create the local Podman test cluster (3 containers)
	tests/container/up.sh

test-container-down: ## Remove the local Podman test cluster
	tests/container/up.sh --down

test-container: ## Deploy to the Podman cluster, check idempotency, run all tests there
	$(TEST_ENV) ansible-playbook -i $(TEST_INV) playbooks/deploy.yml
	$(TEST_ENV) ansible-playbook -i $(TEST_INV) playbooks/deploy.yml | tee .facts_cache/test-idempotency.log
	@grep -qE 'changed=0 +unreachable=0 +failed=0' .facts_cache/test-idempotency.log && \
	  ! grep -E '(changed|unreachable|failed)=[1-9]' .facts_cache/test-idempotency.log && echo "IDEMPOTENT: OK"
	$(TEST_ENV) ansible-playbook -i $(TEST_INV) playbooks/verify.yml
	podman cp tests/acceptance.sh cc-node1:/shared/tmp/acceptance.sh
	podman exec cc-node1 chmod 0644 /shared/tmp/acceptance.sh   # podman cp keeps the checkout's mode
	podman exec -u alice -w /shared/tmp cc-node1 bash /shared/tmp/acceptance.sh --desktop node1

docs: ## Build docs/site/cluster.html (one self-contained page) and check its links
	python3 docs/site/build.py
