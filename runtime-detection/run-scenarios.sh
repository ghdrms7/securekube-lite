#!/usr/bin/env bash
# Phase 4: 시험 파드에서 공격 행동 3개를 실행하고 Falco 경고를 보여 준다.
# 사용: runtime-detection/run-scenarios.sh   (kind-securekube 컨텍스트, Falco 설치 후)
set -euo pipefail
export MSYS_NO_PATHCONV=1
K="kubectl --context kind-securekube"
cd "$(dirname "$0")"

$K apply -f examples/attack-target.yaml
$K wait --for=condition=Ready pod/attack-target --timeout=90s
sleep 5

echo "== 1. 컨테이너 안에서 셸 실행"
$K exec attack-target -- sh -c 'id'
echo "== 2. 민감 파일 읽기"
$K exec attack-target -- sh -c 'cat /etc/shadow | head -1'
echo "== 3. 읽기 전용 파일시스템에 쓰기 (커널이 막아야 함)"
$K exec attack-target -- sh -c 'echo x > /etc/evil' || true

sleep 3
echo; echo "== Falco 경고 (두 노드 파드가 같은 커널을 봐서 중복 출력됨)"
for p in $($K -n falco get pods -o name); do
  $K -n falco logs "$p" -c falco --since=2m | grep -E "Warning|Notice|Critical" | cut -c1-200
done | sort -u
echo; echo "정리: $K delete pod attack-target"
