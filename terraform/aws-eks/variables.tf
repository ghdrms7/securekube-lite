variable "region" {
  description = "리전 (코드 작성·스캔용. 실제로 생성하지 않는다)"
  type        = string
  default     = "ap-northeast-2"
}

variable "cluster_name" {
  description = "EKS 클러스터 이름"
  type        = string
  default     = "securekube-eks"
}

variable "kubernetes_version" {
  description = "EKS 쿠버네티스 버전"
  type        = string
  default     = "1.35"
}

variable "vpc_cidr" {
  description = "VPC 주소 대역"
  type        = string
  default     = "10.0.0.0/16"
}
