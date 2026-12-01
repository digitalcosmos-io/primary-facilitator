variable "kubeconfig" {
  description = "Path of the cluster's kubeconfig on the primary."
  type        = string
}

variable "project" {
  description = "Name of the project this pipeline tests."
  type        = string
}

variable "name" {
  description = "Name of the pipeline, for example pipeline-1."
  type        = string
}

variable "nodes" {
  description = "The nodes that belong to this pipeline: those carrying a service and those left to its test runners."
  type        = list(string)
}

variable "placement" {
  description = "Service name to node name: the division the operator accepted."
  type        = map(string)
}

variable "quota_millicpu" {
  description = "CPU the pipeline may request in total: its services plus its test runners."
  type        = number
}

variable "quota_mi" {
  description = "Memory in Mi the pipeline may request in total."
  type        = number
}
