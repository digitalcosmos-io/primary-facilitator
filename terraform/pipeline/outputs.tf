output "namespace" {
  description = "The namespace a run deploys the stack of one commit into."
  value       = kubernetes_namespace_v1.pipeline.metadata[0].name
}

output "nodes" {
  description = "The nodes that carry a part of this pipeline."
  value       = sort(local.nodes)
}
