output "cluster_name" {
  description = "생성된 kind 클러스터 이름"
  value       = kind_cluster.this.name
}

output "kube_context" {
  description = "kubectl --context 에 넣을 이름"
  value       = "kind-${kind_cluster.this.name}"
}
