# R-06: 공식 모듈로 만든 VPC + EKS.
# [수정 전 기준선] 입문 예제에서 흔한 "일단 접속되게" 설정을 일부러 넣은 버전이다.

locals {
  # 계정 조회(data source) 없이 쓸 수 있도록 AZ 를 직접 만든다
  azs = ["${var.region}a", "${var.region}c"]
}

module "vpc" {
  source  = "terraform-aws-modules/vpc/aws"
  version = "6.9.0"

  name = "${var.cluster_name}-vpc"
  cidr = var.vpc_cidr
  azs  = local.azs

  private_subnets = [for i, _ in local.azs : cidrsubnet(var.vpc_cidr, 4, i)]
  public_subnets  = [for i, _ in local.azs : cidrsubnet(var.vpc_cidr, 8, i + 48)]

  enable_nat_gateway = true
  single_nat_gateway = true

  # 퍼블릭 서브넷에 뜨는 인스턴스에 공인 IP 자동 할당
  map_public_ip_on_launch = true

  public_subnet_tags  = { "kubernetes.io/role/elb" = 1 }
  private_subnet_tags = { "kubernetes.io/role/internal-elb" = 1 }
}

module "eks" {
  source  = "terraform-aws-modules/eks/aws"
  version = "21.30.2"

  name               = var.cluster_name
  kubernetes_version = var.kubernetes_version

  vpc_id     = module.vpc.vpc_id
  subnet_ids = module.vpc.private_subnets

  # API 서버를 인터넷 전체에 공개
  endpoint_public_access       = true
  endpoint_public_access_cidrs = ["0.0.0.0/0"]

  # 컨트롤 플레인 로그 끔
  enabled_log_types           = []
  create_cloudwatch_log_group = false

  # Secrets 봉투 암호화 끔
  encryption_config = null
  create_kms_key    = false

  eks_managed_node_groups = {
    default = {
      instance_types = ["t3.medium"]
      min_size       = 1
      max_size       = 2
      desired_size   = 1

      # IMDSv1 허용
      metadata_options = {
        http_endpoint               = "enabled"
        http_tokens                 = "optional"
        http_put_response_hop_limit = 2
      }
    }
  }
}
