# R-01: kind 클러스터(control-plane 1 + worker 1) 생성
resource "kind_cluster" "this" {
  name           = var.cluster_name
  node_image     = var.node_image
  wait_for_ready = true

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    node {
      role = "control-plane"
    }
    node {
      role = "worker" # PC 사양이 부족하면 이 블록을 지워 노드 1개로 줄인다
    }
  }
}

# 아래 두 provider 는 위에서 만든 클러스터의 접속 정보를 그대로 받아 쓴다.
provider "kubernetes" {
  host                   = kind_cluster.this.endpoint
  client_certificate     = kind_cluster.this.client_certificate
  client_key             = kind_cluster.this.client_key
  cluster_ca_certificate = kind_cluster.this.cluster_ca_certificate
}

# R-01: 앱 네임스페이스. R-03: Pod Security Admission 'restricted' 를 강제한다.
resource "kubernetes_namespace_v1" "app" {
  metadata {
    name = var.app_namespace
    labels = {
      "pod-security.kubernetes.io/enforce"         = "restricted"
      "pod-security.kubernetes.io/enforce-version" = "v1.35"
    }
  }
}
