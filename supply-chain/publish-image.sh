#!/usr/bin/env bash
# 이미지 공급망 절차: 빌드(패치) -> 취약점 검사(게이트) -> SBOM -> 로컬 레지스트리에 올림 -> 서명 -> 검증
#
# 사용:  supply-chain/publish-image.sh            패치한 이미지를 만들고 서명한다
#        supply-chain/publish-image.sh unsigned   서명하지 않은 이미지를 올린다 (거부 시험용)
#
# 필요한 환경변수 (개인키와 암호는 리포 밖에 둔다. 리포에는 공개키만 있다)
#   COSIGN_BIN      cosign 실행 파일 경로 (기본: cosign)
#   COSIGN_KEY      개인키 경로 (cosign 이 읽는 형식. Windows 의 cosign.exe 는 F:/... 처럼 쓴다)
#   COSIGN_PUB      공개키 경로
#   COSIGN_PASSWORD 개인키 암호
set -euo pipefail
export MSYS_NO_PATHCONV=1   # Git Bash 가 경로를 멋대로 바꾸지 못하게 한다

HOST_REGISTRY="${HOST_REGISTRY:-localhost:5001}"          # 내 PC 에서 보는 주소
CLUSTER_REGISTRY="${CLUSTER_REGISTRY:-registry.kind.local}" # 클러스터 안에서 보는 주소
REPO="secure-app"
COSIGN_BIN="${COSIGN_BIN:-cosign}"
HERE="$(cd "$(dirname "$0")" && pwd)"
# Windows 용 실행 파일(docker.exe, trivy.exe)에는 F:/... 형식 경로를 넘겨야 한다. (Linux/macOS 는 그대로)
mkdir -p "$HERE/sbom"
HERE_N="$(cd "$HERE" && pwd -W 2>/dev/null || pwd)"
MODE="${1:-signed}"

digest_of() { # 레지스트리에서 태그의 다이제스트를 읽는다
  curl -sI -H 'Accept: application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json, application/vnd.oci.image.manifest.v1+json, application/vnd.docker.distribution.manifest.v2+json' \
    "http://${HOST_REGISTRY}/v2/${REPO}/manifests/$1" | tr -d '\r' | awk -F': ' 'tolower($1)=="docker-content-digest"{print $2}'
}

if [ "$MODE" = "unsigned" ]; then
  # 베이스 이미지(패치 전)를 서명 없이 올린다. 서명 검증 정책이 거부해야 한다.
  SRC="$(sed -n 's/^FROM //p' "$HERE/Dockerfile")"
  docker pull "$SRC" >/dev/null
  docker tag "$SRC" "${HOST_REGISTRY}/${REPO}:unsigned-demo"
  docker push "${HOST_REGISTRY}/${REPO}:unsigned-demo" >/dev/null
  echo "서명 없는 이미지: ${CLUSTER_REGISTRY}/${REPO}@$(digest_of unsigned-demo)"
  exit 0
fi

TAG="1.31.7-patched"
echo "[1/5] 빌드 (베이스는 digest 고정, OS 패키지만 패치)"
docker build -q -t "${HOST_REGISTRY}/${REPO}:${TAG}" -f "$HERE_N/Dockerfile" "$HERE_N"

echo "[2/5] 취약점 검사: HIGH/CRITICAL 이 있으면 여기서 중단"
trivy image --skip-version-check --scanners vuln --severity HIGH,CRITICAL --exit-code 1 "${HOST_REGISTRY}/${REPO}:${TAG}"

echo "[3/5] SBOM 생성 (CycloneDX)"
trivy image --skip-version-check --format cyclonedx -o "$HERE_N/sbom/${REPO}-${TAG}.cdx.json" "${HOST_REGISTRY}/${REPO}:${TAG}" >/dev/null

echo "[4/5] 로컬 레지스트리에 올림"
docker push "${HOST_REGISTRY}/${REPO}:${TAG}" >/dev/null
DIGEST="$(digest_of "$TAG")"
[ -n "$DIGEST" ] || { echo "다이제스트를 읽지 못했습니다" >&2; exit 1; }

echo "[5/5] 서명 (다이제스트 기준) 후 검증"
# 로컬 실습이라 공개 투명성 로그(Rekor)에는 올리지 않는다.
"$COSIGN_BIN" sign --key "$COSIGN_KEY" --use-signing-config=false --tlog-upload=false --new-bundle-format=false \
  --allow-insecure-registry --yes "${HOST_REGISTRY}/${REPO}@${DIGEST}" 2>&1 | grep -v deprecated || true
"$COSIGN_BIN" verify --key "${COSIGN_PUB:-$COSIGN_KEY}" --insecure-ignore-tlog=true --allow-insecure-registry \
  "${HOST_REGISTRY}/${REPO}@${DIGEST}" >/dev/null 2>&1 && echo "서명 검증 통과"

echo
echo "서명된 이미지: ${CLUSTER_REGISTRY}/${REPO}@${DIGEST}"
