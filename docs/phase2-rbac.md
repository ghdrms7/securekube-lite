# Phase 2: RBAC 최소 권한과 위험 권한 거부 정책

대상: `policies/rbac/`(Role·RoleBinding), `policies/kyverno/templates/disallow-wildcard-rbac.yaml`, `disallow-cluster-admin-binding.yaml`
설치: `terraform/local-kind/main.tf` 의 `helm_release.rbac`, `helm_release.policies`

## 1. 왜 필요한가

RBAC 는 "누가 무엇을 할 수 있나"를 정한다. 권한이 넓으면 계정 하나가 뚫렸을 때 피해가 커진다.
Phase 1 의 NetworkPolicy 는 통신을, 이 단계는 **API 호출 권한**을 줄인다. 또 Phase 1 의 `role=allowed-client` 라벨 같은 값을 누가 붙일 수 있는지도 결국 RBAC 로 통제한다.

## 2. 구성 (secure-app 네임스페이스)

로컬에는 사람 계정이 없어서 **ServiceAccount 로 역할을 흉내**냈다. 실제 운영에서는 사용자·그룹에 연결한다.

| 계정 | Role | 의도 |
|---|---|---|
| `app-viewer` | pods, pods/log, services, configmaps, deployments, replicasets 의 조회 | 상태 확인만 |
| `app-deployer` | viewer 권한 + deployments 의 update·patch | 이미지 교체·개수 조정 |
| `secure-app` (앱) | 없음 | 앱은 API 를 호출하지 않는다 (토큰도 마운트 안 함) |

일부러 넣지 않은 것: `secrets`, `pods/exec`, 생성·삭제, `roles`·`rolebindings`(스스로 권한을 올리는 경로), ClusterRoleBinding(범위는 이 네임스페이스뿐).

## 3. 권한표 (`kubectl auth can-i --as=system:serviceaccount:secure-app:<계정> -n secure-app`)

| 동작 | viewer | deployer | 앱 SA |
|---|:-:|:-:|:-:|
| pods 조회 / 로그 | yes | yes | no |
| secrets 읽기 | no | no | no |
| 컨테이너 접속 (pods/exec) | no | no | no |
| deployment 수정 (patch) | no | **yes** | no |
| deployment 생성 / 삭제 | no | no | no |
| role / rolebinding 만들기 | no | no | no |
| 다른 네임스페이스(kube-system) pods 조회 | no | - | - |

## 4. Kyverno 정책 2개

| 정책 | 거부하는 것 |
|---|---|
| `disallow-wildcard-rbac` | Role/ClusterRole 의 `verbs` 또는 `resources` 에 `*` |
| `disallow-cluster-admin-binding` | `cluster-admin` 을 RoleBinding/ClusterRoleBinding 으로 연결 |

**예외는 이름이 아니라 요청한 주체로 판단한다.** `system:` 으로 시작하는 주체(API 서버, 컨트롤러)의 요청만 건너뛴다.
처음에는 "역할 이름이 `system:` 으로 시작하면 예외"로 만들었는데, 이름은 요청자가 정하는 값이라 `system:evil` 이라고 짓기만 해도 와일드카드 Role 이 통과했다(시험으로 확인). 그래서 요청자 신원(`request.userInfo.username`)으로 바꿨다.

시험 결과 (`--dry-run=server`):

| 시도 | 결과 |
|---|---|
| `good-role` (조회 전용) | 허용 |
| `bad-wildcard-role` | 거부 |
| `bad-cluster-admin-binding` | 거부 |
| 관리자가 `system:evil` 이름 + 와일드카드 Role | **거부** (수정 후) |
| 관리자가 `system:evil` 그룹에 cluster-admin 연결 | **거부** (수정 후) |
| `--as=system:apiserver` 로 같은 요청 | 허용 (예외 동작 확인) |

## 5. 정책이 막지 못하는 것 (시험으로 확인)

아래는 `--dry-run=server` 에서 **모두 통과**했다. 이 정책 2개는 "와일드카드"와 "cluster-admin 연결"만 본다.

- `apiGroups: ["*"]` 만 와일드카드인 Role
- `secrets` 전체 읽기 Role (와일드카드 없음)
- `pods/exec` 허용 Role
- `cluster-admin` 이 아닌 `admin` ClusterRole 을 일반 사용자에 연결

실무에서는 위 항목도 정책 대상이다. 정책을 더 늘릴지는 범위와 오탐 비용을 보고 정한다.

## 6. 정적 분석

Trivy 가 `app-deployer` 에서 `KSV-0048`(MEDIUM, deployments 수정 가능)을 지적했다. 정당한 지적이다. 이미지를 바꿔 워크로드를 실행할 수 있기 때문이다.
배포 담당의 목적이 배포이므로 **위험 수용**으로 두고(`.trivyignore.yaml`, 경로 한정), 실행되는 파드는 PSA `restricted` 와 Kyverno 가 입구에서 제한하게 했다. 생성·삭제·secrets·exec 는 주지 않았다.
Checkov 는 렌더링한 매니페스트에서 실패 항목이 없었다.

## 7. 재현

```bash
cd terraform/local-kind && terraform apply && cd ../..
kubectl --context kind-securekube -n secure-app get sa,role,rolebinding
kubectl --context kind-securekube auth can-i get secrets --as=system:serviceaccount:secure-app:app-viewer -n secure-app    # no
kubectl --context kind-securekube auth can-i patch deployments.apps --as=system:serviceaccount:secure-app:app-deployer -n secure-app   # yes
kubectl --context kind-securekube apply --dry-run=server -f policies/kyverno/examples/    # good 2개 허용, bad 6개 거부
```

## 8. 겪은 문제 (정직하게 기록)

1. **etcd 디스크 지연으로 제어 평면이 반복해서 죽었다.**
   Docker 데이터가 HDD 에 있는 PC 에서 etcd 로그에 `slow fdatasync` 가 최대 5.4초로 찍혔고(정상은 수 ms), API 서버가 500 을 내며 scheduler, controller-manager, Kyverno 가 계속 재시작했다. CPU·메모리는 여유가 있었다.
   조치: etcd 데이터 경로를 메모리(tmpfs) `/tmp/etcd` 로 옮기는 kubeadm 패치를 Terraform 에 넣고 클러스터를 다시 만들었다. 이후 모든 파드가 재시작 0회, 지연 경고 0건이었다.
   대가: Docker 나 PC 를 재시작하면 클러스터 상태가 사라진다. `terraform apply` 로 다시 만든다. 실습용 선택이며 운영에서는 하지 않는다.
   **후속(2026-12-07):** Docker 디스크 이미지를 SSD 로 옮긴 뒤에는 etcd 를 디스크에 두어도 지연 경고가 없어 메모리 설정을 기본값에서 뺐다(변수 `etcd_in_memory`, 기본 `false`). 경위는 `docs/adr.md` ADR-4.
2. **Kyverno 가 죽으면 관련 요청이 전부 실패한다.** 웹훅의 `failurePolicy` 가 `Fail` 이고 컨트롤러가 1개라서, Kyverno 가 응답하지 못하는 동안 정책 대상 리소스(파드, RBAC) 생성이 `failed calling webhook` 으로 거부됐다. 안전한 방향(fail-closed)이지만 가용성은 낮다.
3. **실패한 Helm 릴리스가 남아 같은 이름으로 재설치가 막혔다** (`cannot re-use a name that is still in use`). `helm uninstall` 로 실패 릴리스만 지우고 다시 적용했다.
4. **API 가 불안정하면 `terraform destroy` 가 상태를 읽다가 실패한다.** 클러스터 안 리소스는 클러스터와 함께 사라지므로 `terraform state rm` 으로 상태에서만 제거한 뒤 클러스터를 삭제했다.

## 9. 한계

- 역할을 ServiceAccount 로 흉내 냈다. 실제 사용자 인증(OIDC 등)과 그룹 연동은 다루지 않았다.
- 정책은 위 5장의 일부 위험 권한만 본다. 이미 존재하는 Role 을 점검하는 기능(감사)은 쓰지 않는다.
- 관리자(`kubernetes-admin`)는 정책의 적용 대상이지만, 관리자 인증서를 가진 사람이 Kyverno 자체를 끄거나 수정하는 것은 막지 못한다. 그 인증서는 로컬 state 에 평문으로 있다.
- API 감사 로그(누가 언제 무엇을 호출했나)는 켜지 않았다. 켜는 것은 선택 과제다.
