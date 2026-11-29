# Cluster manifests

What `make cluster-services` and `make cluster-registry` apply. Everything is labelled
`primary-facilitator/part=…`.

```
base/         namespace and priority classes (land > fix > new)
registry/     the image registry on the primary
job/          planned: the test-job template (docs/implementation-plan.md, stage 7)
```
