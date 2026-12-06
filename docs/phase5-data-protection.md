# Phase 5: etcd Secret 암호화와 정책 자동 시험

## 1. etcd 에 저장되는 Secret 암호화 (D-06)

쿠버네티스 Secret 은 base64 일 뿐 암호화가 아니고, 기본값으로 etcd 에 **평문**으로 저장된다. etcd 데이터나 백업이 새면 Secret 이 그대로 보인다.
v1 의 EKS 코드(`encryption_config`, KMS)에서 개념만 다뤘던 것을 로컬 kind 에서 실제로 켜고 비교했다.

### 적용 전후 (etcd 를 직접 읽음: `etcdctl get /registry/secrets/default/etcd-demo`)

| | etcd 에 저장된 값 | API 로 읽은 값 |
|---|---|---|
| 적용 전 | `... password SuperSecret123 ...` **평문이 그대로 보임** | `SuperSecret123` |
| 적용 후 | `k8s:enc:aescbc:v1:key1:` 뒤에 알 수 없는 바이트. `SuperSecret123` 문자열 **0건** | `SuperSecret123` (API 서버가 복호화) |

### 구현
- `random_bytes`(32바이트)로 키를 만들고, `local_sensitive_file` 이 `terraform/local-kind/.encryption/encryption-config.yaml` 에 쓴다. (`.gitignore` 로 제외)
- 이 폴더를 control-plane 노드에 마운트하고, kubeadm 패치로 kube-apiserver 에 `--encryption-provider-config` 를 준다.
- 제공자 순서: `aescbc`(쓰기·읽기), `identity`(기존 평문 데이터를 읽기 위한 것).
- 클러스터를 다시 만들어야 적용된다. 시험은 생성 직후 새 Secret 으로 했다.

### 겪은 문제
1. kubeadm 패치의 `extraArgs` 를 목록(`- name:/value:`)으로 쓰자 `kubeadm init` 이 실패했다. 같은 설정이 `kind` 명령으로는 성공해 원인을 좁혔고, Terraform 의 kind provider 가 쓰는 kubeadm 설정 형식에서는 **맵 형식**(`키: 값`)이어야 했다. 시험용 임시 클러스터로 설정만 따로 확인했다.
2. 이미지 내려받기가 6분 넘게 걸려 Helm 릴리스가 시간 초과로 `failed` 가 됐다(파드는 이후 정상). 실패한 릴리스를 `helm uninstall` 하고 `terraform apply` 를 다시 해서 해결했다.

### 한계 (정직하게)
- **키가 같은 PC 에 있다.** 설정 파일과 Terraform state 에 평문이다. 키가 etcd 와 같은 곳에 있으니 "etcd 백업 유출" 같은 일부 위협만 막는다. 운영에서는 KMS(v2 provider)로 키를 분리하고 정기 교체한다.
- `aescbc` 는 권장 순위가 낮다(KMS v2, secretbox 가 더 낫다). 학습용으로 가장 단순해 골랐다.
- Secret 이외 리소스(ConfigMap 등)는 암호화하지 않는다. 메모리 상의 값과 API 로 읽은 값은 그대로다.
- `get secrets` 권한이 있는 주체는 복호화된 값을 본다. 이 암호화는 RBAC 를 대체하지 않는다. (Phase 2)
- 기존 평문 Secret 의 재암호화(`kubectl get secrets -A -o json | kubectl replace -f -`)는 시험하지 않았다. 새 클러스터라 기존 데이터가 없었다.

## 2. 정책 자동 시험을 CI 에 추가 (D-07)

v1 의 한계였던 "CI 는 정적 검사까지"를 줄였다. `policies/kyverno/tests/run.sh` 가 Kyverno CLI(v1.20.0, 다이제스트 고정)를 Docker 로 실행해 **클러스터 없이** 정책을 시험한다.

- 대상: 정책 6개(특권, latest 태그, 리소스 제한, hostPath, 와일드카드 RBAC, cluster-admin 연결), 시험 11건(정상 통과 + 위반 거부).
- `examples/` 의 매니페스트를 그대로 입력으로 쓴다. 정책이 바뀌어 위반이 통과하면 CI 가 실패한다.
- 시험이 실제로 잡는지 확인했다: 위반 파드를 "통과"로 기대하게 바꾸면 `1 tests failed`.
- RBAC 정책은 `request.userInfo` 를 쓰므로 시험에 요청자 정보(`user-info.yaml`, 관리자)를 줘야 한다. 주지 않으면 "Want fail, got error" 로 오류가 났다.

한계: `require-signed-images`(이미지 검증)는 레지스트리와 서명이 필요해서 CLI 시험에서 제외했다(클러스터 시험, Phase 3 문서). "system: 으로 시작하는 요청자는 예외"인 경로는 시험하지 않았다.

## 3. 하지 않은 것
- kube-bench(CIS 점검): 선택 과제였고 하지 않았다. kind 는 컨트롤 플레인이 컨테이너 안이라 항목 상당수가 해당 없음일 것으로 예상하지만 **확인하지 않았다.**
