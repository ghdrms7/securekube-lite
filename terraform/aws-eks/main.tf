# R-06: 공식 모듈로 만든 VPC + EKS.
# R-07: Checkov/Trivy 스캔 결과를 반영해 수정한 버전. 전후 비교는 docs/scan-before-after.md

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

  # 퍼블릭 서브넷에 뜬 인스턴스가 자동으로 인터넷에 노출되지 않게 한다
  map_public_ip_on_launch = false

  # VPC 기본 보안 그룹은 모든 규칙을 비운다 (실수로 붙어도 통신 불가)
  manage_default_security_group  = true
  default_security_group_ingress = []
  default_security_group_egress  = []

  # VPC Flow Logs: 침해 조사 때 "누가 어디로 통신했는지" 확인할 근거
  enable_flow_log                                 = true
  create_flow_log_cloudwatch_log_group            = true
  create_flow_log_cloudwatch_iam_role             = true
  flow_log_traffic_type                           = "ALL"
  flow_log_cloudwatch_log_group_retention_in_days = 365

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

  # API 서버는 VPC 내부에서만 접근한다. (운영 접속은 VPN·배스천 등 별도 경로 필요)
  endpoint_public_access  = false
  endpoint_private_access = true

  # 컨트롤 플레인 로그 5종 모두 보관: 누가 무슨 API 를 호출했는지 추적
  enabled_log_types                      = ["api", "audit", "authenticator", "controllerManager", "scheduler"]
  create_cloudwatch_log_group            = true
  cloudwatch_log_group_retention_in_days = 365

  # Secrets 봉투 암호화: etcd 에 저장되는 Secret 을 KMS 키로 한 번 더 암호화
  create_kms_key          = true
  enable_kms_key_rotation = true
  encryption_config       = { resources = ["secrets"] }

  eks_managed_node_groups = {
    default = {
      instance_types = ["t3.medium"]
      min_size       = 1
      max_size       = 2
      desired_size   = 1

      # IMDSv2 강제 + hop 1: 파드에서 노드의 IAM 자격증명을 훔치기 어렵게 한다
      metadata_options = {
        http_endpoint               = "enabled"
        http_tokens                 = "required"
        http_put_response_hop_limit = 1
      }
    }
  }
}
