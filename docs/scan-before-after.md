# EKS Terraform 정적 분석: 수정 전후 비교

대상: `terraform/aws-eks/` (VPC + EKS, 공식 모듈). **AWS 에 생성한 적 없음** (plan·apply 미실행, 자격증명 미사용).

> **수정 전 기준선은 실습용으로 일부러 취약하게 만든 코드다.** 입문 예제에서 흔한 편의 설정
> (API 전체 공개, 로그·Secrets 암호화 끔, IMDSv1 허용 등)을 명시적으로 넣었다.
> 공식 모듈의 기본값은 이보다 안전하다. (커밋 `R-06` = 수정 전, `R-07` = 수정 후)

도구: Checkov 3.4.11 (Docker 이미지), Trivy 0.76.2 (`--skip-check-update`: 바이너리 내장 규칙 사용). 원본 출력: [`scan-results/`](scan-results/)

## 1. 발견 건수

| 도구 | 수정 전 | 수정 후 (예외 미적용) | 수정 후 (사유 기록한 예외 적용) |
|---|---:|---:|---:|
| Trivy | **12** (Critical 3, High 3, Medium 6) | **1** (Critical 1) | **0** |
| Checkov | **10** (+ 검사 1개 내부 오류) | **8** | **0** |

- 두 도구의 건수는 같은 문제를 각자 센 것이라 합산하지 않는다.
- Trivy 의 로그 항목 5건은 로그 유형 5종을 각각 센 것이다.
- Checkov 는 같은 코드에서도 "통과" 건수가 실행마다 달라졌다(수정 후 305~312). 3회 반복에서 **실패 건수와 항목은 같아** 실패 건수만 비교한다.

## 2. 고친 항목

| 문제 | Trivy | Checkov | 수정 내용 | 위험 |
|---|---|---|---|---|
| API 서버 퍼블릭 공개 | AWS-0040 | CKV_AWS_39 | `endpoint_public_access = false` | 인터넷 어디서나 API 서버에 접속 시도 가능 |
| 공개 대역 `0.0.0.0/0` | AWS-0041 | CKV_AWS_38 | 위와 동일 | 접속 출발지 제한 없음 |
| Secrets 암호화 미설정 | AWS-0039 | (평가 안 함) | KMS 키 생성 + `encryption_config`, 키 교체 | 저장 데이터 보호 계층 부족 |
| 컨트롤 플레인 로그 꺼짐 (5건) | AWS-0038 | (CKV_AWS_37 내부 오류) | 로그 5종, 365일 보관 | 사고 시 API 호출 추적 불가 |
| 퍼블릭 서브넷 공인 IP 자동 할당 (2건) | AWS-0164 | CKV_AWS_130 | `map_public_ip_on_launch = false` | 의도치 않은 인터넷 노출 |
| VPC Flow Logs 없음 | AWS-0178 | (**통과로 오판**) | Flow Logs ALL, 365일 보관 | 네트워크 침해 조사 근거 부재 |

스캐너가 지적하지 않았지만 함께 고친 것: 노드 **IMDSv2 강제, hop limit 1** (파드가 노드 IAM 자격증명을 가져가는 경로 축소), VPC 기본 보안 그룹을 빈 규칙으로 명시(모듈 기본값과 같아 동작 변화는 없음).

## 3. 남긴 항목과 사유

설정 파일: [`.checkov.yaml`](../.checkov.yaml), [`.trivyignore.yaml`](../.trivyignore.yaml)

| ID | 건수 | 판단 | 사유 |
|---|---:|---|---|
| AWS-0104 (노드 egress 전체 허용) | 1 | 위험 수용 | 노드가 이미지 pull·AWS API 호출에 외부 통신이 필요. 운영이라면 VPC 엔드포인트와 egress 방화벽으로 좁힌다 |
| CKV_TF_1 (모듈을 커밋 해시로 고정) | 3 | 위험 수용 | 레지스트리 버전은 정확히 고정함. 단, `.terraform.lock.hcl` 은 모듈을 잠그지 않으므로 해시 고정보다 약하다. 3건 중 1건은 EKS 모듈 내부의 KMS 모듈 호출 |
| CKV_AWS_58 (Secrets 암호화) | 1 | 오탐 | EKS 모듈 `main.tf` 의 `dynamic "encryption_config"` 가 `resources=["secrets"]` 와 KMS 키를 넣는다. Checkov 가 해석하지 못함 |
| CKV2_AWS_5 (미부착 보안 그룹) | 3 | 오탐 | `node` 보안 그룹은 launch template 의 `vpc_security_group_ids` 로 부착된다. 나머지 2건은 생성되지 않는다 (관리형 노드 그룹용은 규칙을 주지 않아 `count` 0, self-managed 는 `for_each` 가 비어 있음) |
| CKV2_AWS_12 (기본 보안 그룹) | 1 | 오탐 | VPC 모듈의 `aws_default_security_group` 을 ingress/egress 빈 값으로 관리한다 |

차트 스캔의 예외: `CKV2_K8S_6`(NetworkPolicy, 선택 범위 제외), `KSV-0125`(신뢰 레지스트리, digest 고정으로 위험 수용).

## 4. 배운 점: 스캐너 하나만 믿으면 안 된다

수정 전 코드에서 Checkov 는

- Secrets 암호화를 끈 것을 **보고하지 않았고**,
- 로그 검사(`CKV_AWS_37`)는 **내부 오류**로 결과가 없었고,
- Flow Logs 를 켜지 않았는데 VPC flow logging 검사(`CKV2_AWS_11`)를 **통과**시켰다.

Trivy 는 세 가지를 모두 잡았다. 반대로 `CKV_AWS_130` 처럼 둘 다 잡는 항목도 있다.
"0건"은 "안전"이 아니라 "이 도구의 이 규칙에는 걸리지 않음"이다. 그래서 CI 에서 두 도구를 함께 돌리고, 예외는 모듈 소스를 확인해 사유를 남겼다.

주의: Checkov 예외는 전체에 적용되므로, 나중에 같은 ID 의 실제 문제가 생겨도 가려진다. 예를 들어 `CKV_AWS_58` 예외는 암호화를 끄는 실수까지 가릴 수 있어 Trivy `AWS-0039` 에 의존한다.

## 5. 수정 후 구성의 대가

- API 서버가 비공개라 `kubectl` 은 VPC 내부(VPN, 배스천, SSM 등)에서만 가능하다. 이 코드에는 그 접속 경로가 없으므로, 실제로 생성한다면 추가해야 한다.
- 365일 로그 보관, KMS 키, NAT Gateway 는 실제 생성 시 비용이 든다.
- 정적 분석과 `validate` 까지만 했으므로 **실제 AWS 에서 동작하는지는 검증하지 않았다.**

## 6. 재현 명령 (리포 루트, Git Bash)

```bash
terraform -chdir=terraform/aws-eks init -backend=false
terraform -chdir=terraform/aws-eks validate

# Checkov (Windows 직접 설치본은 모듈 내부를 검사하지 못해 Docker 이미지를 쓴다)
MSYS_NO_PATHCONV=1 docker run --rm -v "$(pwd -W):/src:ro" -w /src bridgecrew/checkov:3.4.11 \
  --config-file .checkov.yaml -d terraform/aws-eks --framework terraform \
  --download-external-modules true --external-modules-download-path /tmp/mods --compact --quiet

# Trivy (모듈에 딸린 examples/ 는 배포 대상이 아니라 제외)
trivy config --skip-check-update --skip-dirs "**/examples" --ignorefile .trivyignore.yaml terraform/aws-eks
```

예외 미적용 결과를 보려면 Checkov 는 `--config-file` 을 빼고 `-w /tmp -d /src/terraform/aws-eks` 로 실행하고, Trivy 는 `--ignorefile` 을 뺀다.
macOS·Linux 에서는 `$(pwd -W)` 대신 `$(pwd)` 를 쓴다.
