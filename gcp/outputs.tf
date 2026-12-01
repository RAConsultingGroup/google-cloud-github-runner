# Service URL of the GitHub Actions Runners manager (Cloud Run)
# https://github.com/GoogleCloudPlatform/cloud-foundation-fabric/blob/v53.0.0/modules/cloud-run-v2/README.md#outputs
output "github_runners_manager_url" {
  value = module.cloud_run_github_runners_manager.service_uri
}

# Generate Cloud Build configuration for building the manager container image
resource "local_file" "cloudbuild-github-runners-manager-config" {
  filename        = "${path.module}/cloudbuild-container.yaml"
  file_permission = "0640"
  content = templatefile("${path.module}/cloudbuild-container.template.yaml", {
    repository_url        = module.artifact-registry-container.url,
    build_service_account = module.service-account-cloud-build-github-runners.id # Not email
  })
}

# Generate shell script to trigger Cloud Build for the manager container image
resource "local_file" "cloudbuild-github-runners-manager-script" {
  filename        = "${path.module}/build-container.sh"
  file_permission = "0750"
  content = templatefile("${path.module}/build-container.template.sh", {
    region     = var.region
    project_id = module.project.project_id
    bucket     = module.gcs-github-runners-cloud-build.name
  })
}

# Trigger the build of the manager container image when relevant files change
resource "null_resource" "build-github-runners-manager-container" {
  triggers = {
    script_hash     = sha256(local_file.cloudbuild-github-runners-manager-script.content)
    config_hash     = sha256(local_file.cloudbuild-github-runners-manager-config.content)
    dockerfile_hash = sha256(file("${path.module}/../Dockerfile"))
  }

  provisioner "local-exec" {
    command = local_file.cloudbuild-github-runners-manager-script.filename
  }

  depends_on = [
    module.project,
    module.service-account-cloud-build-github-runners,
    time_sleep.wait_for_service_account_cloud_build,
    module.artifact-registry-container,
    module.gcs-github-runners-cloud-build,
  ]
}

# Generate providers.tf for GCS backend (helper for migration/setup)
resource "local_file" "terraform-providers-file-gcs" {
  filename        = "${path.module}/providers.tf.gcs"
  file_permission = "0640"
  content = templatefile("${path.module}/providers.tf.template", {
    bucket = module.gcs-github-runners-iac.name
  })
}

locals {
  # The architecture each runner image's builder needs, from the base family it bakes on.
  github_runners_image_arch = {
    for image in distinct([for runner in var.github_runners_types : runner.image]) :
    image => can(regex("arm64", try(var.github_runners_images[image].base, image))) ? "arm64" : "amd64"
  }
}

# Generate shell scripts to build GCE VM images for each runner type
resource "local_file" "github-runners-images" {
  for_each = toset(distinct([
    for runner in var.github_runners_types : runner.image
  ]))

  filename        = "${path.module}/build-image-${each.value}.sh"
  file_permission = "0750"
  content = templatefile("${path.module}/build-image.template.sh", {
    service_account             = module.service-account-compute-vm-github-runners.email
    image_name                  = each.value
    image_family                = var.github_runners_default_image[try(var.github_runners_images[each.value].base, each.value)]
    image_setup                 = base64encode(try(var.github_runners_images[each.value].setup, ""))
    startup_script_gcs          = "${module.gcs-github-runners-startup-script.url}/${google_storage_bucket_object.github-runners-startup-script.output_name}"
    machine_type                = var.github_runners_default_type[local.github_runners_image_arch[each.value]].instance_type
    disk_type                   = var.github_runners_default_type[local.github_runners_image_arch[each.value]].disk_type
    disk_size                   = var.github_runners_default_type[local.github_runners_image_arch[each.value]].disk_size
    disk_provisioned_iops       = var.github_runners_default_type[local.github_runners_image_arch[each.value]].disk_provisioned_iops
    disk_provisioned_throughput = var.github_runners_default_type[local.github_runners_image_arch[each.value]].disk_provisioned_throughput
    prewarm_images              = join(" ", var.github_runners_prewarm_images)
    zone                        = "${var.region}-${var.zone}"
    region                      = var.region
    project_id                  = module.project.project_id
    subnet                      = module.vpc-github-runners.subnet_self_links["${var.region}/subnet-github-runners-${local.region_shortnames[var.region]}"]
  })
}

# Trigger the build of GCE VM images when the build scripts change
resource "null_resource" "build-github-runners-images" {
  for_each = local_file.github-runners-images

  triggers = {
    script_hash = sha256(each.value.content)
    # The bake runs whatever startup/install.sh the builder VM downloads, so hash that too.
    # Without it, editing install.sh left the trigger unchanged: a plain apply reported
    # success while the fleet kept booting the old image, and picking the change up needed a
    # manual -replace nobody remembered to run.
    startup_script_hash = filesha256("${path.module}/startup/install.sh")
  }

  provisioner "local-exec" {
    command = each.value.filename
  }

  depends_on = [
    module.project,
    module.nat-github-runners,
    module.service-account-compute-vm-github-runners,
    time_sleep.wait_for_service_account_compute_vm,
    module.gcs-github-runners-startup-script,
    google_storage_bucket_object.github-runners-startup-script,
  ]
}
