# SecureKube (Lite → Deep)

Terraform 으로 로컬 Kubernetes(kind) 클러스터를 만들고, **예방 → 피해 축소 → 탐지** 방어 계층을 코드로 쌓은 뒤 각 계층을 공격 시도로 시험한 개인 실습 프로젝트입니다.
`terraform apply` 한 번으로 클러스터, 로컬 레지스트리, Kyverno 정책, Falco, 앱, etcd Secret 암호화까지 올라옵니다.

> **운영 경험이 아니라 로컬 실습입니다.** 클라우드 리소스는 만들지 않았고(비용 0원, AWS 자격증명 미사용), AWS EKS 코드는 작성하고 정적 분석만 했습니다.
> 코드는 AI 코딩 도구(Claude Code)로 작성했고, 시험 명령은 직접 실행해 결과를 확인했습니다. 시험하지 못한 것과 한계는 각 문서와 아래 "한계"에 적었습니다.

## 한눈에 보기

| 계층 | 구현 | 시험으로 확인한 것 | 문서 |
|---|---|---|---|
| 입구 통제 | Pod Security Admission `restricted` + Kyverno 정책 7개 | 위반 매니페스트가 정책별 메시지로 거부됨 | 아래 "정책 차단 확인" |
| 통신 | NetworkPolicy default-deny + 허용 규칙 | 허용 라벨은 접속, 그 외와 외부 접속은 타임아웃 | [phase1](docs/phase1-network-policy.md) |
| 권한 | 조회/배포 역할 분리, 와일드카드·cluster-admin 거부 정책 | `kubectl auth can-i` 권한표, 위반 RBAC 거부 | [phase2](docs/phase2-rbac.md) |
| 공급망 | 패치 빌드, Trivy 스캔, SBOM, cosign 서명, 서명 검증 정책 | HIGH/CRITICAL 27건 → 0건, 서명 없는 이미지 거부 | [phase3](docs/phase3-supply-chain.md) |
| 런타임 탐지 | Falco(eBPF) + 사용자 규칙 | 셸 실행·민감 파일 읽기 탐지, 읽기 전용 FS 쓰기는 커널이 차단 | [phase4](docs/phase4-runtime-detection.md) |
| 데이터 보호 | etcd Secret 암호화(aescbc) | etcd 를 직접 읽어 평문 → 암호문 확인 | [phase5](docs/phase5-data-protection.md) |
| 자동화 | GitHub Actions: 정적 분석 + Kyverno CLI 정책 시험 11건 | 클러스터 없이 통과·거부 검증 | 아래 "CI" |

설계 결정 10건: [docs/adr.md](docs/adr.md) · 위협 모델: [docs/threat-model.md](docs/threat-model.md) · 공격↔방어 매핑표: [phase4 문서 4장](docs/phase4-runtime-detection.md)

## 문제를 풀며 배운 것 (사례)

- **정책 예외 우회:** 예외를 "Role 이름이 `system:` 으로 시작"으로 만들었더니 `system:evil` 이름으로 우회됐다. 요청한 주체(`request.userInfo`)로 판단하도록 고쳤다.
- **etcd 지연:** Docker 데이터가 HDD 에 있을 때 `fdatasync` 가 최대 5.4초 걸려 제어 평면이 반복해서 죽었다. 원인은 프로젝트 폴더가 아니라 **Docker 가상 디스크의 위치**였고, SSD 로 옮기자 지연 경고 0건, 재시작 후에도 클러스터가 유지됐다. ([ADR-4](docs/adr.md))
- **보안 에이전트가 내 정책에 거부됨:** Falco 가 특권·hostPath 정책에 걸렸다. 예외를 해당 네임스페이스 1개로 제한하고 위험을 기록했다.
- **Helm provider 의 변경 감지:** 로컬 차트의 파일 내용은 감지하지 못하고 `version` 문자열만 본다. 되돌릴 때도 버전을 바꿔야 한다.
- **정적 분석 사각지대:** Checkov 가 놓친 항목(Secrets 암호화 꺼짐, Flow Logs)을 Trivy 로 교차 확인했다.

## 구성

```mermaid
flowchart LR
  subgraph PC["내 PC (Docker)"]
    TF["terraform apply<br/>(local-kind)"] --> K["kind 클러스터"]
    TF --> HR["helm_release"]
    HR --> KY["Kyverno + 정책 7개"]
    HR --> APP["secure-app<br/>(namespace: PSA restricted)"]
    REQ["파드 배포 요청"] --> PSA["Pod Security Admission"] --> KY
    KY -->|준수| APP
    KY -->|위반| DENY["거부 메시지"]
  end
  subgraph CODE["코드 + 정적 분석만 (생성 안 함)"]
    EKS["terraform/aws-eks<br/>VPC + EKS"] --> SCAN["Checkov · Trivy"]
  end
```

위 그림의 정책 검사 순서는 개념도입니다. `secure-app` 네임스페이스에는 두 통제가 모두 걸립니다.

| 통제 | 적용 범위 | 막는 것 |
|---|---|---|
| 차트 보안 기본값 | secure-app | non-root, 읽기 전용 루트 FS, 권한 상승 금지, capability 전부 제거, seccomp, 리소스 제한, SA 토큰 미마운트 |
| Pod Security Admission `restricted` | `secure-app` 네임스페이스 | root 실행, 권한 상승, capability 미제거 등 (쿠버네티스 내장) |
| Kyverno 정책 | 시스템 네임스페이스(`kube-system`, `kyverno`, `local-path-storage`) 제외 전체 | 특권 컨테이너, latest/태그 생략, CPU·메모리 requests/limits 누락, hostPath |

차트의 values 는 사용자가 바꿀 수 있으므로 **차트는 기본값일 뿐이고, 강제는 admission 단계의 PSA 와 Kyverno 가 합니다.**
단, Kyverno 워크로드 정책 4개가 차트의 모든 설정을 강제하지는 않습니다. `runAsNonRoot` 같은 항목은 PSA 라벨이 있는 네임스페이스에서만 강제됩니다.

## 저장소 구조

```text
terraform/local-kind/   실제 실행: kind 클러스터 + 네임스페이스 + helm_release
terraform/aws-eks/      작성·스캔 전용: VPC + EKS (apply 하지 않음)
helm/secure-app/        직접 만든 차트
policies/kyverno/       정책 7개(워크로드 4 + RBAC 2 + 이미지 서명 1, 로컬 차트) + examples/ 위반·정상 매니페스트
policies/network/       NetworkPolicy 4개(default-deny + DNS + 허용 클라이언트) + examples/
policies/rbac/          역할별 최소 권한(조회 전용, 배포 전용) Role·RoleBinding
supply-chain/           이미지 패치 빌드·스캔·SBOM·서명 스크립트, Dockerfile, 서명 검증 예제
docs/                   스캔 전후 비교표, 스캔 원본, 스크린샷
.github/workflows/      CI
.claude/                AI 도구 작업 시 aws 명령·EKS apply 차단 설정
```

## 고정한 버전

| 대상 | 버전 |
|---|---|
| Terraform / kind / Helm | 1.17.2 / 0.33.0 / 4.3.2 |
| 노드 이미지 | `kindest/node:v1.35.8` (digest 고정) |
| provider: kind / helm / kubernetes / aws | 0.13.0 / 3.3.0 / 3.6.0 / 6.74.0 (`.terraform.lock.hcl`) |
| Kyverno 차트 | 3.10.0 (Kyverno v1.20.0) |
| 앱 이미지 | `nginxinc/nginx-unprivileged:1.31.7-alpine` (digest 고정) |
| 모듈: vpc / eks | 6.9.0 / 21.30.2 |
| tflint / Trivy / Checkov | 0.66.0 / 0.76.2 / 3.4.11 |
| kubectl | 1.36.1 |
| Falco 차트 / 로컬 레지스트리 / cosign | 9.2.2 / registry 3.1.2 / v3.1.6 |
| Kyverno CLI(CI 정책 시험) | v1.20.0 (다이제스트 고정) |

## 실행 방법

### 준비

- Docker Desktop (또는 Rancher Desktop), 메모리 8GB 이상 권장. Docker Desktop 은 대기업 업무용이면 유료 라이선스 대상입니다.
- Windows 설치 예시 (설치 후 터미널을 새로 엽니다):

```powershell
winget install -e --id Hashicorp.Terraform --version 1.17.2
winget install -e --id Kubernetes.kind --version 0.33.0
winget install -e --id Helm.Helm --version 4.3.2
winget install -e --id Kubernetes.kubectl --version 1.36.1
```

> 예전 Docker Toolbox 를 쓴 PC 는 `DOCKER_HOST` 등 `DOCKER_*` 환경변수가 남아 Docker 연결이 실패할 수 있습니다. 해당 변수를 해제하세요.

### 올리기 (명령 한 번)

```bash
cd terraform/local-kind
terraform init
terraform apply        # 클러스터 → Kyverno → 정책 → secure-app
cd ../..
```

측정값: 노드 이미지가 이미 있는 PC 에서 apply 약 6분. 처음에는 이미지 다운로드만큼 더 걸립니다.

### 확인

모든 kubectl 명령에 `--context kind-securekube` 를 붙입니다. 다른 클러스터가 kubeconfig 에 있어도 실수로 건드리지 않기 위해서입니다.

```bash
kubectl --context kind-securekube get nodes
kubectl --context kind-securekube get pods -n secure-app
kubectl --context kind-securekube exec -n secure-app deploy/secure-app -- id    # uid=10101
kubectl --context kind-securekube get validatingpolicies                        # READY true
```

### 정책 차단 확인

`--dry-run=server` 는 admission 검사를 모두 거치지만 리소스를 만들지 않습니다.

```bash
kubectl --context kind-securekube apply --dry-run=server -f policies/kyverno/examples/
```

기대 결과: `good-*` 2개(파드, Role)는 허용, `bad-*` 6개는 각각 다른 정책 메시지로 거부됩니다.
(`bad-*` 가 거부되므로 이 명령의 종료 코드는 0 이 아닙니다. 정상입니다.)

위반 예제는 PSA 라벨이 없는 `default` 네임스페이스를 씁니다. `secure-app` 에서는 PSA 가 먼저 거부해 Kyverno 동작을 확인하기 어렵습니다.

### 지우기

```bash
cd terraform/local-kind
terraform destroy
kind get clusters      # securekube 가 없어야 정상
```

kind 는 클러스터를 만들 때 kubectl 현재 컨텍스트를 바꾸고, 지우면 비워 둡니다. 원래 쓰던 컨텍스트는 `kubectl config use-context <이름>` 으로 되돌립니다.

### 차트나 정책을 고친 뒤

Terraform 의 helm provider 는 **로컬 차트의 파일 내용 변경을 감지하지 못했습니다.** `values.yaml` 만 고치면 `No changes` 가 나옵니다. 해당 `Chart.yaml` 의 `version` 을 올린 뒤 apply 하세요.

## 네트워크 격리 (Phase 1)

`secure-app` 네임스페이스는 NetworkPolicy 로 **들어오고 나가는 통신을 기본 차단**하고, DNS 와 `role=allowed-client` 파드의 접속만 허용합니다.
허용된 클라이언트는 앱에 접속되고, 라벨이 다른 파드와 외부 접속은 타임아웃이 납니다. 시험 결과·재현 명령·한계: [docs/phase1-network-policy.md](docs/phase1-network-policy.md)

## 권한 최소화 (Phase 2)

`secure-app` 네임스페이스에 조회 전용(`app-viewer`)과 배포 담당(`app-deployer`) 역할을 만들고, 앱 계정에는 아무 권한도 주지 않았습니다.
Kyverno 정책 2개가 와일드카드(`*`) 권한과 `cluster-admin` 연결을 거부합니다. 권한표, 정책이 **막지 못하는 것**, 겪은 문제: [docs/phase2-rbac.md](docs/phase2-rbac.md)

## 이미지 공급망 (Phase 3)

공식 nginx 이미지에서 HIGH/CRITICAL 취약점 27건(전부 수정 버전 있음)이 나와, 베이스를 고정한 채 OS 패키지만 패치해 빌드하고 **0건**으로 만든 뒤 cosign 으로 서명했습니다.
Kyverno 이미지 검증 정책이 `signed-apps` 네임스페이스에서 **서명된 이미지만** 허용합니다. 서명이 없거나 다른 키로 서명된 이미지는 거부됩니다.
시험 결과, 설계 결정, **한계**(실제 앱 이미지는 아직 공식 이미지): [docs/phase3-supply-chain.md](docs/phase3-supply-chain.md)

## 런타임 탐지 (Phase 4)

Falco(modern eBPF)를 Terraform 으로 설치했습니다. Windows 의 Docker(WSL2) 커널에서 VM 없이 동작함을 확인했습니다.
시험 파드에서 셸 실행과 민감 파일 읽기는 **탐지**(사용자 규칙 1개 추가), 읽기 전용 파일시스템 쓰기는 **커널이 차단**했습니다.
Falco 가 우리 Kyverno 정책(특권·hostPath)에 거부된 일, 노드가 같은 커널을 공유해 경고가 중복되는 한계, 공격↔방어 매핑표: [docs/phase4-runtime-detection.md](docs/phase4-runtime-detection.md)

## 데이터 보호와 품질 (Phase 5)

etcd 에 저장되는 Secret 을 aescbc 로 암호화하고, etcd 를 직접 읽어 **평문 → 암호문**으로 바뀌는 것을 확인했습니다. 키가 같은 PC 에 있는 한계는 문서에 적었습니다.
Kyverno CLI 로 정책 11건을 **클러스터 없이** 시험하는 단계를 CI 에 추가했습니다. 결정 기록과 위협 모델: [docs/phase5-data-protection.md](docs/phase5-data-protection.md), [docs/adr.md](docs/adr.md), [docs/threat-model.md](docs/threat-model.md)

## EKS 코드 스캔

`init`, `validate`, 정적 분석만 합니다. AWS 자격증명이 필요 없습니다.

| 도구 | 수정 전 | 수정 후 | 사유 기록 예외 적용 후 |
|---|---:|---:|---:|
| Trivy | 12 | 1 | 0 |
| Checkov | 10 | 8 | 0 |

수정 전 코드는 **실습용으로 일부러 취약하게 만든 기준선**입니다. 항목별 설명, 남긴 항목의 사유, 재현 명령: [docs/scan-before-after.md](docs/scan-before-after.md)

## CI

push·PR 마다 [ci.yml](.github/workflows/ci.yml) 이 실행합니다.
`terraform fmt` · `validate` · `tflint` · `helm lint` · `helm template` · Checkov(Terraform, 렌더링한 매니페스트) · Trivy.
권한은 `contents: read` 만 주고, 액션은 커밋 SHA 로 고정했습니다. Kyverno CLI 정책 시험(클러스터 없이)은 CI 에서 하고, 클러스터가 필요한 통신 차단·서명 검증·Falco 시험은 로컬에서 확인합니다.

## 스크린샷

### 1. 노드 Ready

![kubectl get nodes 결과: control-plane 과 worker 노드가 Ready](docs/screenshots/01-nodes-ready.png)

### 2. 파드 Running, root 가 아닌 사용자

![secure-app 파드가 1/1 Running 이고 컨테이너 사용자는 uid 10101](docs/screenshots/02-pod-running.png)

### 3. 정책 차단

정상 파드는 허용되고, 위반 매니페스트 4개는 각각 다른 정책 메시지로 거부됩니다.

![Kyverno 정책 4개가 READY 이고 위반 매니페스트 4개가 거부된 화면](docs/screenshots/03-policy-denied.png)

### 4. CI 통과

![GitHub Actions 에서 terraform, helm, security-scan 작업이 성공](docs/screenshots/04-ci-green.png)

## 배운 점

- 차트의 보안 설정은 values 로 끌 수 있다. 강제하려면 admission 단계(PSA, Kyverno)가 필요하다.
- `readOnlyRootFilesystem` 을 켜면 앱이 쓰는 경로를 알아야 한다. nginx 는 `/tmp` 만 `emptyDir` 로 열었다.
- Kyverno 1.20 에서 `ClusterPolicy` 는 deprecated 라서 CEL 기반 `ValidatingPolicy` 로 작성했다.
- latest 금지 정책은 `:latest` 문자열만 보면 부족하다. 태그 생략, 포트가 있는 레지스트리 주소, `latest@digest` 도 따져야 한다.
- CRD 를 쓰는 리소스는 클러스터가 없으면 `kubernetes_manifest` 로 plan 할 수 없다. 정책을 로컬 차트로 묶어 `helm_release` 로 설치했다.
- 정책 예외를 리소스 "이름"으로 정하면 요청자가 이름만 바꿔 우회한다. 요청한 주체로 판단해야 한다.
- 예방(입구 통제)과 탐지(Falco)는 다르다. 탐지는 막지 못하고, 보안 에이전트 자체가 가장 강한 권한을 가진다.
- 읽기 전용 파일시스템과 비root 는 공격 행동을 실패시키는 가장 값싼 방어였다.
- Secret 은 base64 일 뿐이다. etcd 를 직접 읽어 평문을 확인하고 암호화를 켜서 비교했다.
- 시험하지 않은 정책은 믿을 수 없다. 위반이 통과하도록 기대값을 바꿔 시험이 실패하는지까지 확인했다.
- 스캐너 하나만 믿으면 안 된다. 이 코드에서 Checkov 는 Secrets 암호화 꺼짐을 놓치고, Flow Logs 가 없는데 통과시켰다.

## 한계

- `.claude/` 의 차단 훅은 실수 방지용이며 우회할 수 있습니다. 예: `terraform test`(기본 동작이 apply), `refresh`, 경로를 와일드카드·변수로 쓴 명령, `env aws ...`. `python` 이 없으면 차단되지 않습니다. 실제 방어선은 PC 와 리포에 AWS 자격증명을 두지 않는 것입니다.
- etcd 는 기본적으로 노드 디스크에 둡니다(재시작 후에도 클러스터 유지). Docker 데이터가 HDD 에 있는 PC 에서는 etcd 가 느려 제어 평면이 반복해서 죽었으므로, 그런 환경에서는 `terraform apply -var etcd_in_memory=true` 로 메모리(`/tmp/etcd`)에 둘 수 있습니다. 이 경우 Docker 나 PC 를 재시작하면 클러스터가 사라집니다. (경위: docs/adr.md ADR-4, docs/phase2-rbac.md)
- 로컬 실습 환경입니다. 운영 환경의 가용성(HA), 원격 state, 접근 통제는 다루지 않습니다.
- EKS 코드는 실제로 생성해 본 적이 없습니다. API 서버를 비공개로 두었으므로 실제 사용하려면 VPC 내부 접속 경로가 더 필요합니다.
- 로컬 state 파일에는 클러스터 관리자 인증서가 평문으로 들어 있어 Git 에서 제외했습니다.
- Kyverno 는 admission controller 1개만 실행합니다. 기존 리소스를 점검하는 보고서 기능은 껐습니다.
- 확장 후보: 실제 앱 이미지를 서명 이미지로 전환(부트스트랩 해결), KMS 연동, Falco 알림(Falcosidekick), K8s 감사 로그, kube-bench, 환경별 values, Argo CD.
