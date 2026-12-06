#!/usr/bin/env bash
# Kyverno CLI 로 정책을 클러스터 없이 시험한다. (Docker 필요)
set -euo pipefail
export MSYS_NO_PATHCONV=1
cd "$(dirname "$0")/../../.."          # 리포 루트
IMG="ghcr.io/kyverno/kyverno-cli:v1.20.0@sha256:bd2b8b7c9d550ecf04e0bacaf351adce2f82ce67fd3f291075edcee7f8ab4ab4"
OUT=policies/kyverno/tests/rendered-policies.yaml
# require-signed-images 는 ImageValidatingPolicy(클러스터 시험 대상)라 제외하고 렌더링한다.
helm template kyverno-policies policies/kyverno -s templates/disallow-privileged.yaml \
  -s templates/disallow-latest-tag.yaml -s templates/require-resources.yaml -s templates/disallow-host-path.yaml \
  -s templates/disallow-wildcard-rbac.yaml -s templates/disallow-cluster-admin-binding.yaml > "$OUT"
docker run --rm -v "$(pwd -W 2>/dev/null || pwd):/work" -w /work/policies/kyverno/tests "$IMG" test .
