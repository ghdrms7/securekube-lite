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

      # etcd 데이터를 메모리(tmpfs)인 /tmp 에 둔다. Docker 데이터가 HDD 에 있는 PC 에서는
      # etcd 의 디스크 동기화가 최대 5초까지 걸려 제어 평면이 반복해서 죽었다.
      # 대가: Docker 나 PC 를 재시작하면 클러스터 상태가 사라진다. terraform apply 로 다시 만든다.
      kubeadm_config_patches = [
        <<-EOT
        kind: ClusterConfiguration
        etcd:
          local:
            dataDir: /tmp/etcd
        EOT
      ]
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

provider "helm" {
  kubernetes = {
    host                   = kind_cluster.this.endpoint
    client_certificate     = kind_cluster.this.client_certificate
    client_key             = kind_cluster.this.client_key
    cluster_ca_certificate = kind_cluster.this.cluster_ca_certificate
  }
}

# R-04: Kyverno 설치. 로컬 실습이라 컨트롤러는 배포 시 검사에 필요한 admission 하나만 1개 실행한다.
resource "helm_release" "kyverno" {
  name             = "kyverno"
  repository       = "https://kyverno.github.io/kyverno/"
  chart            = "kyverno"
  version          = var.kyverno_chart_version
  namespace        = "kyverno"
  create_namespace = true
  wait             = true
  timeout          = 600

  values = [yamlencode({
    # 차트 기본값은 kube-public, kube-node-lease 도 검사에서 빼므로 그 필터를 해제한다.
    config = {
      resourceFiltersExclude = ["[*/*,kube-public,*]", "[*/*,kube-node-lease,*]"]
    }
    admissionController  = { replicas = 1 }
    backgroundController = { enabled = false } # 기존 리소스 변경·생성 기능 (미사용)
    cleanupController    = { enabled = false } # 정리 정책 (미사용)
    reportsController    = { enabled = false } # 기존 리소스 점검 보고서 (미사용)
  })]
}

# R-05: 정책은 로컬 차트로 설치한다. Kyverno 의 CRD 가 먼저 있어야 한다.
resource "helm_release" "policies" {
  name      = "kyverno-policies"
  chart     = "${path.module}/../../policies/kyverno"
  namespace = helm_release.kyverno.namespace
  wait      = true
}

# R-04: 앱 설치. 정책이 먼저 적용된 상태에서 배포되도록 순서를 건다.
resource "helm_release" "secure_app" {
  name      = "secure-app"
  chart     = "${path.module}/../../helm/secure-app"
  namespace = kubernetes_namespace_v1.app.metadata[0].name
  wait      = true
  timeout   = 300

  depends_on = [helm_release.policies]
}

# Phase 1: secure-app 네임스페이스의 통신을 기본 차단하고 DNS 와 허용된 클라이언트만 연다.
# 앱이 먼저 떠 있어야 "차단 후에도 앱이 정상인지" 확인할 수 있어 앱 뒤에 둔다.
resource "helm_release" "network_policies" {
  name      = "network-policies"
  chart     = "${path.module}/../../policies/network"
  namespace = kubernetes_namespace_v1.app.metadata[0].name
  wait      = true

  depends_on = [helm_release.secure_app]
}

# Phase 2: 역할별 최소 권한(조회 전용, 배포 전용). Kyverno RBAC 정책이 먼저 켜진 뒤에 만든다.
# 이 Role 들이 정책(와일드카드 금지)을 통과하는지도 함께 확인된다.
resource "helm_release" "rbac" {
  name      = "rbac"
  chart     = "${path.module}/../../policies/rbac"
  namespace = kubernetes_namespace_v1.app.metadata[0].name
  wait      = true

  depends_on = [helm_release.policies]
}
