# 도구와 provider 버전을 정확히 고정한다. (누가 실행해도 같은 결과)
terraform {
  required_version = "~> 1.17.0"

  required_providers {
    kind = {
      source  = "tehcyx/kind"
      version = "0.13.0"
    }
    helm = {
      source  = "hashicorp/helm"
      version = "3.3.0"
    }
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "3.6.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "3.9.1"
    }
    local = {
      source  = "hashicorp/local"
      version = "2.9.1"
    }
    docker = {
      source  = "kreuzwerker/docker"
      version = "4.6.0"
    }
  }

  # backend 를 지정하지 않으면 state 는 이 폴더의 로컬 파일이 된다.
}
