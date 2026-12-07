# Phase 5: etcd 에 저장되는 Secret 을 AES-CBC 로 암호화한다. 키는 Terraform 이 만들어
# 리포 밖이 아닌 이 폴더의 .encryption/ (git 제외)에 설정 파일로 쓰고, 컨트롤 플레인 노드에 마운트한다.
# 한계: 키가 같은 PC 의 파일과 Terraform state 에 평문으로 있다. 운영에서는 KMS 를 쓴다.
resource "random_bytes" "etcd_encryption_key" {
  length = 32
}

resource "local_sensitive_file" "encryption_config" {
  filename = "${path.module}/.encryption/encryption-config.yaml"
  content  = <<-EOT
    apiVersion: apiserver.config.k8s.io/v1
    kind: EncryptionConfiguration
    resources:
      - resources: ["secrets"]
        providers:
          - aescbc:
              keys:
                - name: key1
                  secret: ${random_bytes.etcd_encryption_key.base64}
          - identity: {}
  EOT
}

locals {
  # 노드 컨테이너에 마운트할 containerd 레지스트리 설정 폴더 (절대 경로여야 한다)
  containerd_certs_dir = abspath("${path.module}/containerd-certs.d")
}

# R-01: kind 클러스터(control-plane 1 + worker 1) 생성
resource "kind_cluster" "this" {
  name           = var.cluster_name
  node_image     = var.node_image
  wait_for_ready = true

  depends_on = [local_sensitive_file.encryption_config]

  kind_config {
    kind        = "Cluster"
    api_version = "kind.x-k8s.io/v1alpha4"

    # Phase 3: containerd 가 /etc/containerd/certs.d 의 레지스트리별 설정(hosts.toml)을 읽게 한다.
    containerd_config_patches = [
      <<-EOT
      [plugins."io.containerd.grpc.v1.cri".registry]
        config_path = "/etc/containerd/certs.d"
      EOT
    ]

    node {
      role = "control-plane"

      # etcd 데이터 위치는 var.etcd_in_memory 로 고른다.
      #  - true : 메모리(tmpfs) /tmp/etcd. Docker 데이터가 HDD 인 PC 에서 etcd 디스크 동기화가
      #           최대 5초까지 걸려 제어 평면이 반복해서 죽었기 때문. 대가: Docker/PC 재시작 시 클러스터가 사라진다.
      #  - false: kind 기본값(노드 컨테이너 디스크, /var/lib/etcd). 재시작해도 클러스터가 남는다.
      kubeadm_config_patches = concat(
        var.etcd_in_memory ? [
          <<-EOT
          kind: ClusterConfiguration
          etcd:
            local:
              dataDir: /tmp/etcd
          EOT
        ] : [],
        [
          # Phase 5: API 서버가 Secret 을 etcd 에 쓸 때 암호화하도록 설정 파일을 읽게 한다.
          <<-EOT
        kind: ClusterConfiguration
        apiServer:
          extraArgs:
            encryption-provider-config: /etc/kubernetes/encryption/encryption-config.yaml
          extraVolumes:
            - name: encryption-config
              hostPath: /etc/kubernetes/encryption
              mountPath: /etc/kubernetes/encryption
              readOnly: true
              pathType: DirectoryOrCreate
        EOT
        ]
      )

      extra_mounts {
        host_path      = local.containerd_certs_dir
        container_path = "/etc/containerd/certs.d"
        read_only      = true
      }

      extra_mounts {
        host_path      = abspath("${path.module}/.encryption")
        container_path = "/etc/kubernetes/encryption"
        read_only      = true
      }
    }
    node {
      role = "worker" # PC 사양이 부족하면 이 블록을 지워 노드 1개로 줄인다

      extra_mounts {
        host_path      = local.containerd_certs_dir
        container_path = "/etc/containerd/certs.d"
        read_only      = true
      }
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

# Phase 3: 로컬 이미지 레지스트리. kind 가 만드는 Docker 네트워크("kind")에 붙여서
# 노드(containerd)와 파드(Kyverno 포함)가 registry.kind.local 이름으로 접속한다.
# 호스트(내 PC)에서는 127.0.0.1:5001 로 접속해 이미지를 올리고 서명한다.
provider "docker" {}

resource "docker_image" "registry" {
  name         = var.registry_image
  keep_locally = true
}

resource "docker_container" "registry" {
  name  = "kind-registry"
  image = docker_image.registry.image_id
  # Docker/PC 를 재시작해도 레지스트리가 같이 올라오게 한다. (etcd 를 디스크에 두면 클러스터는 살아남기 때문)
  restart  = "unless-stopped"
  must_run = true
  env      = ["REGISTRY_HTTP_ADDR=0.0.0.0:80"] # 이름에 포트를 쓰지 않으려고 80 으로 연다

  ports {
    internal = 80
    external = 5001
    ip       = "127.0.0.1" # 내 PC 에서만 접속 가능 (외부 노출 안 함)
  }

  networks_advanced {
    name    = "kind"
    aliases = ["registry.kind.local"]
  }

  # "kind" 네트워크는 클러스터를 만들 때 생긴다
  depends_on = [kind_cluster.this]
}

# Phase 3: 서명된 이미지만 허용하는 네임스페이스. 라벨이 있는 네임스페이스에만 검증 정책이 적용된다.
resource "kubernetes_namespace_v1" "signed" {
  metadata {
    name = "signed-apps"
    labels = {
      "pod-security.kubernetes.io/enforce"         = "restricted"
      "pod-security.kubernetes.io/enforce-version" = "v1.35"
      "securekube.io/require-signed-images"        = "true"
    }
  }
}

# Phase 4: 런타임 탐지. Falco 는 노드 커널의 시스템 호출을 eBPF 로 관찰해 이상 행동을 로그로 남긴다.
# 커널을 보려면 특권 권한과 호스트 경로가 필요해서 falco 네임스페이스만 Kyverno 의
# 특권·hostPath 정책에서 제외했다. (다른 네임스페이스에는 그대로 적용)
resource "helm_release" "falco" {
  name             = "falco"
  repository       = "https://falcosecurity.github.io/charts"
  chart            = "falco"
  version          = var.falco_chart_version
  namespace        = "falco"
  create_namespace = true
  wait             = true
  timeout          = 600

  values = [yamlencode({
    driver     = { kind = "modern_ebpf" } # 커널 모듈 빌드 없이 동작하는 드라이버
    tty        = true
    falcoctl   = { artifact = { install = { enabled = false }, follow = { enabled = false } } } # 규칙은 이미지에 포함된 것 사용(인터넷 내려받기 안 함)
    collectors = { kubernetes = { enabled = false } }
    # 사용자 규칙: 기본 규칙은 TTY 가 있는 셸만 잡아서, `kubectl exec ... -- sh -c` 같은 비대화형 실행은 놓친다.
    customRules = {
      "securekube-rules.yaml" = <<-EOT
        - rule: Shell Spawned in Container (SecureKube)
          desc: 컨테이너 안에서 셸이 실행됨. 운영 컨테이너에서는 보통 필요 없는 행동이다.
          condition: spawned_process and container and proc.name in (shell_binaries)
          output: >-
            컨테이너 안에서 셸 실행 (user=%user.name cmd=%proc.cmdline parent=%proc.pname
            container=%container.name image=%container.image.repository:%container.image.tag)
          priority: WARNING
          tags: [container, shell, securekube]
      EOT
    }
    resources = {
      requests = { cpu = "100m", memory = "256Mi" }
      limits   = { cpu = "500m", memory = "512Mi" }
    }
  })]

  depends_on = [helm_release.policies]
}
