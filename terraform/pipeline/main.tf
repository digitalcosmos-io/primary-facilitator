# One pipeline: the standing part of a test environment that is spread over the cluster's nodes.
#
# Terraform owns what stays between runs: the namespace, its quota, the mark on each node that
# takes part, and the accepted division of services among nodes. The stack of one commit is
# created and removed inside this namespace by a run, not by Terraform.
#
# Driven by `make pipeline-apply`, which writes the variables from the division the operator
# accepted in `make pipeline-plan`. State is kept per pipeline under config/local/.

terraform {
  required_version = ">= 1.5"
  required_providers {
    kubernetes = {
      source  = "hashicorp/kubernetes"
      version = "~> 2.30"
    }
  }
}

provider "kubernetes" {
  config_path = var.kubeconfig
}

locals {
  labels = {
    "primary-facilitator/part"     = "pipeline"
    "primary-facilitator/project"  = var.project
    "primary-facilitator/pipeline" = var.name
  }
  nodes = toset(var.nodes)
}

resource "kubernetes_namespace_v1" "pipeline" {
  metadata {
    name   = "primary-facilitator-${var.project}-${var.name}"
    labels = local.labels
  }
}

# A quota on requests: nothing can be created here without stating what it needs, and the
# pipeline as a whole cannot ask for more than was planned for it.
resource "kubernetes_resource_quota_v1" "pipeline" {
  metadata {
    name      = "pipeline"
    namespace = kubernetes_namespace_v1.pipeline.metadata[0].name
    labels    = local.labels
  }
  spec {
    hard = {
      "requests.cpu"    = "${var.quota_millicpu}m"
      "requests.memory" = "${var.quota_mi}Mi"
    }
  }
}

# The accepted division, where a run and the project can read it.
resource "kubernetes_config_map_v1" "placement" {
  metadata {
    name      = "placement"
    namespace = kubernetes_namespace_v1.pipeline.metadata[0].name
    labels    = local.labels
  }
  data = var.placement
}

# Marks each node that carries a part of this pipeline. Only this one label is managed; every
# other label on the node is left alone.
resource "kubernetes_labels" "member" {
  for_each    = local.nodes
  api_version = "v1"
  kind        = "Node"
  metadata {
    name = each.value
  }
  labels = {
    "primary-facilitator/pipeline.${var.name}" = var.project
  }
  field_manager = "primary-facilitator-pipeline-${var.name}"
}
