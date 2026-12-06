# 위협 모델 (1페이지)

범위: 로컬 kind 클러스터의 `secure-app`, `signed-apps` 네임스페이스. 운영 환경이 아니라 **학습용 모델**이다.

## 지키려는 것
1. 앱 워크로드와 그 데이터(Secret 포함)
2. 클러스터 제어 권한(API, etcd)
3. 배포되는 이미지의 출처 신뢰

## 공격자 가정
- 앱 컨테이너 안에서 코드를 실행하게 된 외부 공격자(앱 취약점)
- 클러스터에 제한된 권한(조회/배포 ServiceAccount)을 가진 내부 사용자나 탈취된 계정
- 이미지 공급망에 위조·변조 이미지를 밀어 넣으려는 자

## 위협별 대응 (STRIDE 중 해당되는 것만)

| 위협 | 예시 | 대응 | 남은 위험 |
|---|---|---|---|
| 권한 상승(E) | 특권 컨테이너, hostPath 로 노드 장악 | PSA restricted, Kyverno 정책 | `falco`, `kube-system` 등 예외 네임스페이스 |
| 권한 상승(E) | 와일드카드 Role, cluster-admin 연결 | Kyverno RBAC 정책, 최소 권한 Role | `apiGroups:*`, secrets 읽기, pods/exec, `admin` 연결은 못 막음 |
| 횡 이동(T/I) | 침해된 파드가 다른 파드·외부로 접속 | NetworkPolicy default-deny | `secure-app` 에만 적용, L7 미적용, 라벨은 누구나 붙일 수 있음(RBAC 로 통제) |
| 변조(T) | 서명 없는/위조 이미지 배포 | cosign 서명 + Kyverno 검증 | `signed-apps` 만 적용, 실제 앱 이미지는 미서명, 키가 로컬 |
| 정보 노출(I) | etcd 데이터·백업 유출로 Secret 노출 | Secret 암호화(aescbc) | 키가 같은 PC, KMS 아님, RBAC 로 `get secrets` 허용 시 평문 |
| 정보 노출(I) | 취약한 이미지의 알려진 CVE | Trivy 스캔 게이트, 패치 빌드 | 실제 앱은 27건 미해결, DB 시점 의존 |
| 은폐/부인(R) | 컨테이너 안 침투 행동을 모름 | Falco 탐지(셸, 민감 파일) | 알림 전송 없음, 로그만. K8s 감사 로그 미사용 |
| 서비스 거부(D) | Kyverno 가 죽으면 요청 거부 | 의도된 fail-closed | 단일 replica, 가용성 낮음 |

## 신뢰 경계와 전제
- 클러스터 관리자 인증서를 가진 사람은 정책을 끌 수 있다(신뢰한다). 인증서는 로컬 state 에 평문이다.
- 개발 PC 가 침해되면 키(cosign, 암호화), state, kubeconfig 가 모두 노출된다. 범위 밖.
- 노드 커널은 호스트와 공유된다(kind 의 특성).

## 방어 계층 요약 (예방 → 축소 → 탐지)
이미지 서명·스캔 → PSA/Kyverno(입구) → RBAC(권한) → NetworkPolicy(통신) → 읽기 전용 FS·비root(피해 축소) → Falco(탐지) → Secret 암호화(저장 데이터).
