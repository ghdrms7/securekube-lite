"""PreToolUse 훅: 과금이 생길 수 있는 명령을 실행 전에 차단한다.

- aws CLI 실행
- terraform/aws-eks 에서의 plan / apply / destroy / import
  (명령에 경로가 있거나, 현재 작업 폴더가 aws-eks 인 경우)

실수를 막는 안전장치이며 완전한 보안 경계는 아니다.
진짜 방어선은 "PC 에 AWS 자격증명을 두지 않는 것"이다.
"""

import json
import re
import sys

data = json.load(sys.stdin)
command = data.get("tool_input", {}).get("command", "")
cwd = data.get("cwd", "")

# 명령 시작 위치(줄 처음, ; & | ( 뒤)에 오는 aws 실행 파일
runs_aws = re.search(r"(^|[;&|(\n])\s*aws(\.exe|\.cmd)?\s", command)

touches_eks = "aws-eks" in command or "aws-eks" in cwd
changes_infra = re.search(
    r"\bterraform(\.exe)?\b[^;&|\n]*\s(plan|apply|destroy|import)\b", command
)

if runs_aws or (touches_eks and changes_infra):
    # 종료 코드 2 = 도구 호출 차단, stderr 내용이 Claude 에게 전달된다.
    print(
        "차단: 클라우드 리소스 생성 금지. aws-eks 에서는 init/validate/정적 분석만 허용합니다.",
        file=sys.stderr,
    )
    sys.exit(2)
