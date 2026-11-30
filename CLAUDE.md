# SecureKube Lite 작업 규칙

- 목표: 1주 안에 끝내는 로컬 실습용 프로젝트. 단순하게, 주석은 한국어로 자세히.
- 클라우드 리소스는 절대 만들지 않는다. `terraform/aws-eks/` 에서는 init, validate, 정적 분석만 허용.
- AWS 자격증명을 요청하거나 사용하지 않는다.
- 비밀값·계정 ID를 코드에 넣지 않는다.
- 모든 버전은 고정한다. latest 태그 금지.
- 변경 후: terraform fmt, tflint, helm lint, checkov 실행.
- 각 작업이 끝나면 무엇을 왜 그렇게 했는지 3줄로 요약한다.
