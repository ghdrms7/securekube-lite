# Phase 1: NetworkPolicy 로 네임스페이스 통신 격리

대상: `policies/network/` (Helm 차트), 설치: `terraform/local-kind/main.tf` 의 `helm_release.network_policies`

## 1. 왜 필요한가

쿠버네티스는 기본값이 **모든 파드가 서로 통신 가능**이다. 파드 하나가 뚫리면 같은 클러스터의 다른 파드로 퍼지거나(횡 이동), 외부로 데이터를 보낼 수 있다.
PSA·Kyverno 는 "어떤 파드를 만들 수 있나"를 막고, NetworkPolicy 는 "만들어진 파드가 누구와 통신할 수 있나"를 막는다. 서로 다른 계층이다.

## 2. 구성 (secure-app 네임스페이스)

| 정책 | 대상 | 하는 일 |
|---|---|---|
| `default-deny-all` | 모든 파드 | Ingress·Egress 전부 차단 (기본값을 "막힘"으로) |
| `allow-dns-egress` | 모든 파드 | CoreDNS(kube-system, 53 포트)로 이름 조회만 허용 |
| `allow-client-to-app-ingress` | secure-app 파드 | `role=allowed-client` 파드가 8080 포트로 들어오는 것만 허용 |
| `allow-client-to-app-egress` | `role=allowed-client` 파드 | secure-app 파드의 8080 포트로 나가는 것만 허용 |

통신은 **보내는 쪽 Egress 와 받는 쪽 Ingress 를 모두 허용**해야 성립한다. 그래서 허용 규칙이 한 쌍이다.
허용 규칙은 서로 합쳐지는 방식이라, 기본 차단 위에 필요한 것만 하나씩 더한다.

## 3. 시험 결과 (로컬 kind, CNI = kindnet)

시험 파드: `policies/network/examples/` 의 `client-allowed`(라벨 `role=allowed-client`), `client-denied`(라벨 `role=other`).

| 시도 | 결과 |
|---|---|
| `client-allowed` → `http://secure-app` | **성공** (nginx 응답) |
| `client-denied` → `http://secure-app` | **타임아웃** |
| `client-allowed` → `http://example.com` | **타임아웃** |
| 정책 적용 뒤 secure-app 파드 | `1/1 Running` 유지 (헬스체크 영향 없음) |

사전 시험(임시 네임스페이스): 정책 없음=통신됨 → default-deny=타임아웃 → 허용 규칙=통신됨 → 라벨 다른 파드=타임아웃 → Egress default-deny=타임아웃.
이 시험으로 **kind 기본 CNI(kindnet)가 NetworkPolicy 를 강제함**을 확인했다. 그래서 Calico 등으로 바꾸지 않았다.

## 4. 재현

```bash
cd terraform/local-kind && terraform apply && cd ../..
kubectl --context kind-securekube -n secure-app get networkpolicy
kubectl --context kind-securekube apply -f policies/network/examples/
kubectl --context kind-securekube -n secure-app wait --for=condition=Ready pod/client-allowed pod/client-denied
kubectl --context kind-securekube -n secure-app exec client-allowed -- wget -q -T 5 -O - http://secure-app   # HTML 응답
kubectl --context kind-securekube -n secure-app exec client-denied  -- wget -q -T 5 -O - http://secure-app   # timed out
kubectl --context kind-securekube delete -f policies/network/examples/
```

Git Bash 에서는 `/dev/null` 이 `nul` 로 바뀔 수 있어 `-O -` 로 화면에 출력하고, 필요하면 `MSYS_NO_PATHCONV=1` 을 붙인다.

## 5. 한계

- **적용 범위는 `secure-app` 네임스페이스뿐**이다. `kyverno`, `kube-system` 등에는 걸지 않았다. 시스템 구성요소를 막으면 클러스터가 고장 날 수 있어 별도 설계가 필요하다.
- `client-allowed` → `example.com` 타임아웃은 egress 차단 때문으로 해석했다. **정책이 없는 상태에서 인터넷이 되는지는 대조하지 않았다.** (사전 시험에서는 내부 통신만 대조했다)
- 파드 간 L3/L4(IP·포트) 통제다. 요청 내용(L7), 암호화(mTLS)는 다루지 않는다.
- CI 는 차트 lint·렌더링·정적 스캔까지만 한다. 통신 차단 시험은 클러스터가 필요해 로컬에서 확인한다.
- kindnet 의 NetworkPolicy 구현은 실습 환경 기준이다. 운영에서는 CNI 를 별도로 선택하고 기능(예: egress FQDN, 로그)을 비교해야 한다.
- 허용된 클라이언트 라벨(`role=allowed-client`)은 같은 네임스페이스에서 파드를 만들 수 있으면 누구나 붙일 수 있다. 라벨 부여 권한은 RBAC 로 통제해야 하며, 이는 Phase 2 에서 다룬다.

## 6. 시험하며 겪은 것

- 새 네임스페이스는 `default` ServiceAccount 가 생기기 전에 파드를 만들면 거부된다. 몇 초 기다리면 해결된다.
- Service 를 만든 직후에는 엔드포인트가 갱신되기 전이라 `Connection refused` 가 났다. 정책 문제로 오해하기 쉽다. 정책을 걸기 전에 **먼저 통신이 되는지 대조**해야 한다.
