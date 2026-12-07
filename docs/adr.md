# 설계 결정 기록 (ADR)

형식: 상황 → 결정 → 대안 → 결과(대가). 날짜는 결정 시점.

## ADR-1. 클러스터는 로컬 kind, EKS 는 코드만 (2026-12)
- 상황: 비용 0, 계정 노출 위험 0 이 조건.
- 결정: 실행은 kind, EKS 코드는 `init/validate`와 정적 분석만.
- 대안: 실제 EKS (비용·자격증명 위험).
- 결과: 클라우드 고유 기능(IRSA, KMS, 실제 CNI)은 실습하지 못했다. 문서에 명시.

## ADR-2. 정책 엔진은 Kyverno CEL 정책(ValidatingPolicy)
- 상황: Kyverno 1.20 에서 `ClusterPolicy` 는 deprecated.
- 결정: `ValidatingPolicy`, `ImageValidatingPolicy`(policies.kyverno.io/v1) 사용.
- 대안: OPA Gatekeeper, `ClusterPolicy`.
- 결과: 최신 방식이지만 자료가 적고 CLI 시험에 `isValidatingPolicy` 지정 등 차이가 있다.

## ADR-3. 정책 예외는 이름이 아니라 요청한 주체로 판단
- 상황: 처음에 "Role 이름이 `system:` 이면 예외"로 만들었더니 `system:evil` 이름으로 우회됐다(시험으로 확인).
- 결정: `request.userInfo.username` 이 `system:` 으로 시작할 때만 예외.
- 결과: 요청자가 정할 수 없는 값을 기준으로 삼는다. 관리자 인증서 소지자는 여전히 정책 자체를 수정할 수 있다(한계).

## ADR-4. etcd 위치: 처음엔 메모리(tmpfs), Docker 데이터를 SSD 로 옮긴 뒤 디스크로 환원
- 상황: Docker 데이터가 HDD 인 PC 에서 etcd fdatasync 가 최대 5.4초, 제어 평면이 반복 종료.
- 1차 결정: etcd 데이터 경로를 `/tmp/etcd`(메모리)로. 대가는 Docker/PC 재시작 때마다 클러스터가 사라져 `terraform apply` 를 다시 하는 것.
- 2차 결정(2026-12-07): Docker Desktop 의 디스크 이미지 위치(`CustomWslDistroDir`)를 HDD(F:)에서 SSD(D:)로 옮기고, 변수 `etcd_in_memory` 기본값을 `false` 로 환원.
- 확인: 새 클러스터에서 `slow fdatasync` 0건(HDD 때 최대 5.4초), 파드 재시작 0회. Docker Desktop 을 재시작해도 노드 Ready, 시험용 Secret 유지.
- 주의: 느렸던 원인은 프로젝트 폴더가 아니라 **Docker 가상 디스크의 위치**였다. 프로젝트만 SSD 로 옮겨서는 해결되지 않는다.
- 대안: 노드 수 축소(효과 없음), `etcd_in_memory=true` 로 되돌리기(HDD 환경).

## ADR-5. NetworkPolicy 는 kindnet 그대로 사용
- 상황: CNI 교체(Calico/Cilium) 전에 kindnet 이 정책을 강제하는지 시험.
- 결정: 임시 네임스페이스에서 default-deny→허용→차단을 확인해 kindnet 유지.
- 결과: 간단하지만 egress FQDN, 로그 같은 고급 기능은 없다.

## ADR-6. 이미지 서명 검증은 `signed-apps` 네임스페이스에만 적용
- 상황: `secure-app` 에 걸면 앱 이미지가 레지스트리에 먼저 있어야 해서 한 번의 `terraform apply` 로 구성할 수 없다(부트스트랩).
- 결정: 라벨 `securekube.io/require-signed-images=true` 인 네임스페이스에만 적용하고 단계적 확대 방식으로 설명.
- 결과: 실제 앱은 아직 서명되지 않은 공식 이미지를 쓴다. 가장 큰 미완 항목.

## ADR-7. 서명은 Rekor 없이 로컬 키로, 검증은 `insecureIgnoreTlog`
- 결정: 투명성 로그를 쓰지 않고 키 쌍으로 서명·검증.
- 결과: 서명 시점의 제3자 증명이 없다. 운영에서는 keyless(OIDC)+Rekor 또는 KMS 키.

## ADR-8. Falco: modern eBPF, 기본 규칙 + 사용자 규칙 1개, `falco` 네임스페이스만 정책 예외
- 상황: 계획의 최대 위험(Windows 에서 동작 여부). 시험 결과 WSL2 커널(BTF)에서 동작.
- 결정: VM 없이 진행. 특권·hostPath 정책에서 `falco` 네임스페이스만 제외. TTY 없는 셸을 잡는 규칙 추가.
- 결과: 보안 에이전트가 가장 강한 권한을 가진다. 노드가 커널을 공유해 경고가 중복된다.

## ADR-9. Secret 암호화는 aescbc + 로컬 키 (KMS 아님)
- 결정: 학습용으로 가장 단순한 aescbc. 키는 Terraform 이 생성, git 제외 폴더에 저장.
- 결과: 키가 etcd 와 같은 PC 에 있다. 운영은 KMS v2.

## ADR-10. 클러스터 없는 정책 시험(Kyverno CLI)을 CI 에 포함, 이미지 스캔은 CI 에서 제외
- 결정: 정책 회귀 시험은 결정적이라 CI 에 넣고, 취약점 DB 는 매일 바뀌어 CI 를 불안정하게 하므로 로컬에서만 한다.
- 결과: CI 는 클러스터를 띄우지 않는다. 통신 차단·서명 검증·Falco 는 로컬 시험이다.
