# Private registry for my app image. A plain resource, not a module: one repository is too
# simple to need one. Nodes pull from it with the node role's AmazonEC2ContainerRegistryReadOnly,
# so no image-pull secret exists in Kubernetes.
resource "aws_ecr_repository" "app" {
  # Repository = one image name; versions are tags (aws-k8s-app:0.1.0).
  name = "aws-k8s-app"

  # A pushed tag can never be overwritten: 0.1.0 always means the same image, so rollbacks are
  # trustworthy. Any change means a new version tag.
  image_tag_mutability = "IMMUTABLE"

  # Without it, terraform destroy fails while the repository still holds images, which would
  # break the destroy/rebuild cycle. The images are disposable: they are rebuilt from Git.
  force_delete = true

  # Free basic scan for known vulnerabilities (CVEs) on every push.
  image_scanning_configuration {
    scan_on_push = true
  }
}
