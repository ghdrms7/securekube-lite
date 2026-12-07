# Phase 4: 런타임 탐지 (Falco) 와 공격 시나리오

대상: `terraform/local-kind/main.tf` 의 `helm_release.falco`, `runtime-detection/`(시험 파드, 시나리오 스크립트)
앞 단계(PSA, Kyverno, NetworkPolicy, RBAC, 서명 검증)는 **배포 전·입구**에서 막는다. 이 단계는 **이미 실행 중인 컨테이너 안에서 일어나는 행동**을 본다.

## 1. 선결 확인: Windows 위 kind 에서 Falco 가 도는가

계획 단계의 최대 위험이었다. 시험 결과 **VM 없이 그대로 동작**했다.

| 확인 | 결과 |
|---|---|
| Docker Desktop(WSL2) 커널 | `6.18.58.1-microsoft-standard-WSL2` |
| 커널 기능 | `/sys/kernel/btf/vmlinux` 있음, `CONFIG_BPF_SYSCALL=y`, `CONFIG_DEBUG_INFO_BTF=y` |
| Falco 드라이버 | `modern_ebpf` (커널 모듈 빌드 불필요). 로그: `Opening 'syscall' source with modern BPF probe` |
| 파드 상태 | 노드마다 1개씩(DaemonSet) 2개 `1/1 Running`, 재시작 0 |

그래서 Linux VM 으로 옮기지 않았다. (VM 계획은 필요 없어졌다.)

## 2. 구성

- Falco 차트 `9.2.2`(앱 0.45.2), 버전 고정. `falco` 네임스페이스. 드라이버 `modern_ebpf`.
- 규칙은 **이미지에 들어 있는 기본 규칙**을 쓴다. (`falcoctl` 의 규칙 자동 내려받기는 껐다: 인터넷 의존 제거, 버전 고정)
- 쿠버네티스 메타데이터 수집기는 껐다. 그래서 경고에 파드·네임스페이스 이름 대신 `container_id`, 컨테이너·이미지 이름이 나온다.
- 사용자 규칙 1개 추가: `Shell Spawned in Container (SecureKube)` — 컨테이너 안에서 셸 프로세스가 실행되면 경고.
  기본 규칙(`Terminal shell in container`)은 **TTY 가 있는 셸만** 잡는다. `kubectl exec ... -- sh -c '...'` 처럼 TTY 없는 실행은 놓쳐서, TTY 조건 없는 규칙을 더했다. (시험으로 확인: 기본 규칙만으로는 시나리오 1이 탐지되지 않았다.)

### Falco 가 우리 Kyverno 정책에 걸렸다
처음 설치가 거부됐다: `disallow-privileged-containers`, `disallow-host-path`, `require-resource-limits`.
Falco 는 커널을 보려면 특권 권한과 호스트 경로가 필요하다. 정책이 의도대로 작동한 것이다.
- `falco` 네임스페이스만 특권·hostPath 정책에서 제외했다(`policies/kyverno` 0.4.2). 다른 네임스페이스에는 그대로 적용된다.
- 리소스 제한 정책은 예외 없이, Falco 에 requests/limits 를 설정해서 통과시켰다.
- 의미: **보안 에이전트는 가장 강한 권한을 가진다.** Falco 가 뚫리면 노드가 뚫린다. 예외 범위를 1개 네임스페이스로 좁히고 문서로 남기는 것이 이 단계의 설계 결정이다.

## 3. 공격 시나리오 3개 (`runtime-detection/run-scenarios.sh`)

시험 파드 `attack-target`(default 네임스페이스, root 로 실행, 읽기 전용 루트 FS)에서만 실행했다.

| # | 행동 | 결과 | 막은/본 계층 |
|---|---|---|---|
| 1 | 컨테이너 안에서 셸 실행 (`kubectl exec -- sh -c id`) | 실행됨. **Falco 경고** (사용자 규칙) | **탐지**: Falco |
| 2 | 민감 파일 읽기 (`cat /etc/shadow`) | root 라서 읽힘. **Falco 경고** `Sensitive file opened for reading by non-trusted program` (기본 규칙) | **탐지**: Falco |
| 3 | 읽기 전용 루트 FS 에 쓰기 (`echo x > /etc/evil`) | `Read-only file system` 으로 **실패** | **차단**: 커널 마운트 옵션(`readOnlyRootFilesystem`). Falco 경고 없음(성공한 쓰기가 없으므로) |

대조 시험: `secure-app`(uid 10101, 읽기 전용 FS, restricted)에서 같은 시도:
쓰기는 `Read-only file system`, `/etc/shadow` 는 `Permission denied`. **같은 행동이라도 설정이 강한 파드에서는 아예 실패**한다. (셸 실행 자체는 Falco 가 경고했다.)

## 4. 공격 시나리오 ↔ 방어 계층 매핑

| 공격 시나리오 | 예방 (입구) | 피해 축소 | 탐지 (실행 중) |
|---|---|---|---|
| 특권 컨테이너로 노드 장악 | PSA restricted, Kyverno `disallow-privileged` | - | (미시험) |
| 서명 없는/변조 이미지 실행 | Kyverno `require-signed-images` (signed-apps) | - | - |
| 파드 간 횡 이동 | - | NetworkPolicy default-deny | (네트워크 이상 규칙은 미설정) |
| 과한 권한으로 다른 리소스 조작 | Kyverno RBAC 정책, 최소 권한 Role | RBAC | (K8s 감사 로그 미사용) |
| 컨테이너 안 셸로 조작 | - | 비root, 읽기 전용 FS | **Falco 사용자 규칙** |
| 민감 파일 읽기 | - | 비root 면 `Permission denied` | **Falco 기본 규칙** |
| 컨테이너 파일 변조 | - | **읽기 전용 FS (커널 차단)** | - |

## 5. 한계 (정직하게)

- **노드 2개가 같은 커널을 쓴다.** kind 노드는 컨테이너라 Falco 두 파드가 같은 호스트 커널의 모든 이벤트를 본다. 그래서 **같은 이벤트가 2번** 나오고, 한쪽 경고에는 컨테이너 이름이 `<NA>` 로 나온다(그 노드의 컨테이너 런타임에 없어서). 실제 다중 노드 클러스터에서는 노드마다 자기 이벤트만 본다.
- 경고는 **로그로만** 남는다. 알림 전송(Falcosidekick), 대시보드, 자동 대응은 만들지 않았다.
- 탐지는 **행동 후 알림**이다. 막지 못한다. 막는 것은 앞 단계(예방)와 커널 설정(읽기 전용 FS 등)이다.
- 쿠버네티스 메타데이터를 껐다. 경고에 파드 이름·네임스페이스가 없고 `container_id` 로 추적해야 한다.
- 기본 규칙의 오탐/미탐 조율(tuning)은 하지 않았다. 규칙은 이미지 버전에 묶여 있다(자동 갱신 끔).
- 시험 파드가 root 로 실행되는 것은 **일부러 약하게 만든 것**이다. `default` 네임스페이스는 PSA 가 없어 가능하다.
- (시험 당시) etcd 가 메모리라 Docker 재시작 시 클러스터가 사라졌다. 이후 Docker 디스크를 SSD 로 옮겨 해소했다(ADR-4).

## 6. 겪은 문제

1. Falco 설치가 우리 Kyverno 정책에 거부됨 → 위 2장.
2. 기본 규칙이 `kubectl exec -- sh -c` 를 못 잡음 → TTY 조건 없는 사용자 규칙 추가.
3. 같은 경고가 두 번 나옴 → 노드가 같은 커널을 공유하기 때문(5장).
4. `main.tf` 줄바꿈(CRLF/LF)이 섞이자 Terraform 이 `kind_cluster` 교체를 계획함 → 파일을 LF 로 통일하니 변경 없음. **클러스터를 교체하는 plan 은 apply 전에 반드시 읽을 것.**
