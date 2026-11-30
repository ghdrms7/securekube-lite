# 이 폴더는 "작성 + 정적 분석" 전용이다. plan / apply 를 하지 않는다.
terraform {
  required_version = "~> 1.17.0"

  required_providers {
    aws = {
      source  = "hashicorp/aws"
      version = "6.74.0"
    }
  }
}

# 자격증명은 설정하지 않는다. validate 와 정적 분석에는 필요 없다.
provider "aws" {
  region = var.region
}
