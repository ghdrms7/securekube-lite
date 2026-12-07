# Phase 3: 이미지 공급망 보안 (스캔, SBOM, 서명, 서명 검증)

대상: `supply-chain/`(Dockerfile, 게시 스크립트, 예제), `policies/kyverno/templates/require-signed-images.yaml`
설치: `terraform/local-kind/main.tf` 의 `docker_container.registry`, `kubernetes_namespace_v1.signed`, `helm_release.policies`

## 1. 무엇을 막으려는가

PSA·Kyverno(워크로드 정책)는 "파드가 어떤 설정이어야 하나"를 검사하지만, **그 이미지가 누가 만든 것인지**는 모른다.
이미지가 중간에 바뀌거나(태그 덮어쓰기), 출처를 알 수 없는 이미지가 들어오면 파드 설정이 완벽해도 위험하다. 그래서 다음 흐름을 만들었다.

```
공식 이미지(digest 고정) → 패치 빌드 → Trivy 취약점 검사(게이트) → SBOM 생성
   → 로컬 레지스트리에 push → cosign 서명(다이제스트 기준) → 검증
                                                    ↓
              Kyverno ImageValidatingPolicy: 서명된 이미지만 signed-apps 에서 실행
```

## 2. 구성 요소

| 요소 | 내용 |
|---|---|
| 로컬 레지스트리 | `registry:3.1.2`(digest 고정) 컨테이너를 Terraform 이 kind 네트워크에 붙인다. 클러스터 안에서는 `registry.kind.local`, 내 PC 에서는 `127.0.0.1:5001` |
| 노드 설정 | containerd `config_path` + `containerd-certs.d/registry.kind.local/hosts.toml` 을 노드에 마운트 (HTTP 허용) |
| 이미지 | `supply-chain/Dockerfile`: 공식 nginx-unprivileged 를 digest 로 고정하고 `apk upgrade` 로 OS 패키지만 패치 |
| 서명 | cosign v3.1.6, 키 쌍은 로컬 생성. **개인키·암호는 리포 밖**, 리포에는 공개키만(`policies/kyverno/values.yaml`) |
| 검증 정책 | `ImageValidatingPolicy` `require-signed-images`. 라벨 `securekube.io/require-signed-images=true` 인 네임스페이스(`signed-apps`)에만 적용 |

## 3. 결과

### 취약점 검사 (Trivy 0.76.2, HIGH/CRITICAL, 2026-12-06 기준)

| 이미지 | CRITICAL | HIGH | 수정 버전이 있는 것 |
|---|---:|---:|---:|
| 공식 `nginx-unprivileged:1.31.7-alpine` (Alpine 3.24.2) | 1 | 26 | 27 / 27 |
| 패치 빌드 (`apk upgrade` 후) | 0 | 0 | - |

- 공식 이미지의 `1.31.7-alpine` 이 이미 최신 태그였고 같은 다이제스트였다. **태그를 올려서는 해결할 수 없어서** 베이스를 고정한 채 OS 패키지만 패치해 빌드했다. 취약 패키지는 libxml2(7), libexpat(4), libxslt(3), OpenSSL(4) 등이다.
- "0건"은 **HIGH/CRITICAL 만 센 결과이고 검사 시점의 취약점 DB 기준**이다. MEDIUM 이하와 이후 공개될 취약점은 포함하지 않는다.
- 실행 사용자는 베이스와 같은 uid 101(nginx)이고, 차트의 `runAsUser: 10101` 로도 정상 기동했다.

### SBOM

CycloneDX 1.7, 구성요소 72개(OS 1, 라이브러리 71). 생성은 스크립트가 하며 **리포에는 올리지 않는다.** 패키지 메타데이터에 제3자 작성자의 이메일이 들어 있기 때문이다. (`supply-chain/sbom/` 은 `.gitignore`)

### 서명 검증 정책 시험 (`--dry-run=server`, `signed-apps` 네임스페이스)

| 시도 | 결과 | Kyverno 로그의 사유 |
|---|---|---|
| 서명한 패치 이미지 | **허용** | - |
| 서명 없는 이미지 (내 레지스트리) | **거부** | `no signatures found` |
| 서명 없는 이미지 (Docker Hub 원본) | **거부** | `no signatures found` |
| 다른 키로 서명한 이미지 | **거부** | `no matching signatures: invalid signature` |
| 라벨 없는 `default` 네임스페이스의 Docker Hub 이미지 | 허용 (정책 대상 아님) | - |

서명한 이미지는 **실제로 파드로 생성**해 노드가 내 레지스트리에서 받아 기동되는 것까지 확인했다. (`1/1 Running`, uid 10101, nginx 응답)

## 4. 재현

```bash
cd terraform/local-kind && terraform apply && cd ../..       # 클러스터 + 레지스트리 + 정책

# 키 만들기 (한 번만, 리포 밖에). cosign 은 별도로 설치한다.
cosign generate-key-pair                                    # cosign.key(비공개), cosign.pub
# cosign.pub 내용을 policies/kyverno/values.yaml 에 넣고 Chart.yaml version 을 올린 뒤 terraform apply

export COSIGN_BIN=cosign COSIGN_KEY=<개인키 경로> COSIGN_PUB=<공개키 경로> COSIGN_PASSWORD=<암호>
supply-chain/publish-image.sh                               # 빌드 → 검사 → SBOM → push → 서명 → 검증
# 마지막 줄의 "서명된 이미지: registry.kind.local/secure-app@sha256:..." 값을 아래에 쓴다

sed "s|IMAGE_PLACEHOLDER|<위 이미지>|" supply-chain/examples/signed-pod.yaml | kubectl --context kind-securekube apply --dry-run=server -f -   # 허용
supply-chain/publish-image.sh unsigned                      # 서명 없는 이미지를 올리고 주소 출력
sed "s|IMAGE_PLACEHOLDER|<서명 없는 이미지>|" supply-chain/examples/unsigned-pod.yaml | kubectl --context kind-securekube apply --dry-run=server -f -   # 거부
```

Git Bash + Windows 의 cosign.exe, docker.exe, trivy.exe 는 `/f/...` 형식 경로를 읽지 못한다. 키 경로는 `F:/...` 로 쓴다.

## 5. 설계 결정과 이유

- **레지스트리 호스트명을 `registry.kind.local` 로 한 이유:** (1) 점이 없는 이름(`kind-registry/…`)은 Docker 가 Docker Hub 사용자 이름으로 해석한다. (2) 포트가 붙은 이름(`…:5000`)은 containerd 설정 폴더 이름에 `:` 가 필요한데 Windows 파일명에 쓸 수 없다. 그래서 점이 있고 포트가 없는 이름을 Docker 네트워크 별칭으로 만들었다.
- **서명 대상은 태그가 아니라 다이제스트:** 태그는 같은 이름으로 다른 이미지를 올려 덮어쓸 수 있다.
- **검증 정책을 `signed-apps` 한 네임스페이스에만 건 이유:** `secure-app` 네임스페이스에 바로 걸면 앱 이미지가 내 레지스트리에 먼저 올라가 있어야 클러스터가 처음부터 만들어진다. 한 번의 `terraform apply` 흐름을 지키려고 범위를 나눴다. 운영에서도 네임스페이스 단위로 단계적으로 확대하는 방식이 흔하다.
- **투명성 로그(Rekor) 검증을 껐다(`insecureIgnoreTlog: true`):** 로컬 실습이라 서명을 공개 로그에 올리지 않았다. 대가는 서명이 언제 누구에 의해 만들어졌는지 제3자가 확인할 근거가 없다는 것이다. 처음에는 이 설정이 없어서 올바르게 서명한 이미지도 `offline verification failed` 로 거부됐다.

## 6. 한계 (정직하게)

- **`secure-app` 의 실제 앱 이미지는 아직 Docker Hub 의 공식 이미지(취약점 27건)다.** 서명·패치 이미지는 `signed-apps` 시험 파드에서만 쓴다. 앱 차트를 내 레지스트리 이미지로 바꾸려면 레지스트리 준비 순서(부트스트랩) 문제를 풀어야 한다. 다음 개선 과제다.
- 키 관리가 단순하다. 개인키는 암호로 보호하지만 암호를 같은 PC 의 파일로 두었다. 키 교체·폐기·HSM/KMS·keyless(OIDC) 서명은 다루지 않았다.
- 레지스트리가 HTTP 이고 인증이 없다. `127.0.0.1` 에만 열고 로컬 Docker 네트워크에서만 쓴다. 운영에서는 TLS 와 접근 통제가 필요하다.
- `apk upgrade` 는 빌드 시점의 저장소 상태를 따르므로 **같은 Dockerfile 로 다른 날 빌드하면 결과가 달라진다.** 재현성은 결과 이미지의 다이제스트를 서명하는 것으로 확보한다.
- `docker push` 가 멀티 플랫폼 이미지 중 현재 플랫폼 하나만 올려 다이제스트가 원본과 달라졌다. (원본 `b5047b9…` → `c3bcf3d…`) 서명은 올라간 이미지의 다이제스트에 한 것이다.
- Kyverno 는 admission 시점에 서명을 확인한다. **이미 실행 중인 파드는 다시 검사하지 않는다.** 레지스트리에 접속하지 못하면 검증이 실패해 파드 생성이 거부된다. (fail-closed)
- CI 는 정적 검사까지만 한다. 이미지 스캔은 취약점 DB 가 매일 바뀌어 CI 가 불안정해질 수 있어 넣지 않았고, 서명 검증과 클러스터 시험은 로컬에서 확인한다.
- (시험 당시) Docker 데이터가 HDD 라 etcd 를 메모리에 두어, Docker 를 재시작하면 클러스터가 반쪽 상태가 되고 레지스트리도 중지됐다. 지금은 etcd 가 디스크이고 레지스트리에 `restart=unless-stopped` 를 걸어 재시작 후에도 올라온다. 단 레지스트리 컨테이너를 다시 만들었다면 `publish-image.sh` 를 다시 실행한다.

## 7. 겪은 문제

1. 올바르게 서명한 이미지가 거부됨 → 서명을 로그에 올리지 않았는데 Kyverno 가 로그 항목을 요구. `ctlog.insecureIgnoreTlog` 로 해결. (Kyverno 로그의 `offline verification failed` 에서 단서)
2. 파드 안에서 레지스트리 접속 시험이 실패 → 레지스트리 문제가 아니라 Phase 1 의 default-deny 가 `secure-app` 네임스페이스의 외부 통신을 막고 있었다. 정책이 없는 네임스페이스에서 다시 시험.
3. cosign v3 가 기본값으로 투명성 로그를 요구 → 오프라인용 옵션(`--use-signing-config=false --tlog-upload=false`)과 구형 서명 형식(`--new-bundle-format=false`)을 지정. Kyverno 1.20 은 이 형식으로 검증이 되는 것을 시험으로 확인.
4. Windows 용 실행 파일에 `/f/...` 경로를 넘겨 실패 (cosign, docker build) → `F:/...` 형식으로.
5. SBOM 에 제3자 이메일 → 리포에서 제외.
6. 시험 도중 Docker 재시작으로 etcd(메모리)가 비어 클러스터가 반쪽 상태가 됨 → `terraform apply -replace=kind_cluster.this` 로 교체.
