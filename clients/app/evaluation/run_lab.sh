#!/usr/bin/env bash
set -euo pipefail

APP_DIR="$(cd "$(dirname "$0")/.." && pwd)"
COMPOSE_FILE="$APP_DIR/evaluation/docker-compose.yml"

cleanup() {
  docker compose -f "$COMPOSE_FILE" down --volumes --remove-orphans >/dev/null 2>&1 || true
}
trap cleanup EXIT INT TERM

docker info >/dev/null
docker compose -f "$COMPOSE_FILE" up -d --wait

cd "$APP_DIR"
LOWENSSH_INTEGRATION_CLUSTER=1 \
LOWENSSH_TEST_SSH_PORTS=22221,22222,22223 \
LOWENSSH_TEST_SSH_PASSWORD=lowenssh-lab-password \
flutter test test/cluster_probe_integration_test.dart

LOWENSSH_INTEGRATION_TYPED_ACTION=1 \
LOWENSSH_TEST_SSH_PORT=22221 \
LOWENSSH_TEST_SSH_PASSWORD=lowenssh-lab-password \
flutter test test/typed_action_integration_test.dart

echo "ProofOps 三节点实验室验收通过"
