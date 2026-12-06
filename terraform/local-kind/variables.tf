variable "cluster_name" {
  description = "kind 클러스터 이름"
  type        = string
  default     = "securekube"
}

variable "node_image" {
  description = "kind 노드 이미지. digest 까지 고정 (kind v0.33.0 릴리스 노트 기준)"
  type        = string
  default     = "kindest/node:v1.35.8@sha256:07b2536e30b803ed61d1677a79df6115f798ce64c80f9e22f6ed45afd09323c0"
}

variable "app_namespace" {
  description = "secure-app 을 배포할 네임스페이스"
  type        = string
  default     = "secure-app"
}

variable "kyverno_chart_version" {
  description = "Kyverno Helm 차트 버전 (3.10.0 = Kyverno v1.20.0)"
  type        = string
  default     = "3.10.0"
}

variable "registry_image" {
  description = "로컬 레지스트리 이미지. 태그와 digest 를 함께 고정 (registry 3.1.2)"
  type        = string
  default     = "registry:3.1.2@sha256:82f6ff4a7f982960c8aa51617fea3aabc485df6e55cce80d22deb1de36f1bc3c"
}

variable "falco_chart_version" {
  description = "Falco Helm 차트 버전 (고정)"
  type        = string
  default     = "9.2.2"
}
