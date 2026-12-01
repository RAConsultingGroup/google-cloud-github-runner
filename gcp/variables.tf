# Google Cloud APIs to enable for the project
variable "apis" {
  description = "List of Google Cloud APIs to be enable"
  type        = list(string)
  default = [
    "artifactregistry.googleapis.com",
    "cloudbuild.googleapis.com",
    "cloudresourcemanager.googleapis.com",
    "compute.googleapis.com",
    "iam.googleapis.com",
    "logging.googleapis.com",
    "orgpolicy.googleapis.com",
    "run.googleapis.com",
    "cloudscheduler.googleapis.com",
    "secretmanager.googleapis.com",
    "storage.googleapis.com",
  ]
}

# Google Cloud project ID where resources will be created
variable "project_id" {
  description = "Existing Google Cloud project ID"
  type        = string
  nullable    = false

  # https://cloud.google.com/resource-manager/docs/creating-managing-projects#before_you_begin
  validation {
    # Must be 6 to 30 characters in length.
    # Can only contain lowercase letters, numbers, and hyphens.
    # Must start with a letter.
    # Cannot end with a hyphen.
    condition     = can(regex("^[a-z][a-z0-9-]{4,28}[a-z0-9]$", var.project_id))
    error_message = "Invalid Google Cloud project ID!"
  }
}

# Google Cloud region for deploying resources
variable "region" {
  description = "Google Cloud region name"
  type        = string
  default     = "us-central1"
  nullable    = false

  validation {
    # [0-9]+ not [0-9]: regions numbered 10+ exist (e.g. europe-west10).
    condition     = can(regex("^[a-z][-a-z]+[0-9]+$", var.region))
    error_message = "Invalid Google Cloud region name!"
  }

}

# Zone suffix (a-f) within the region
variable "zone" {
  description = "Google Cloud zone suffix"
  type        = string
  default     = "b"
  nullable    = false

  validation {
    condition     = contains(["a", "b", "c", "d", "e", "f"], var.zone)
    error_message = "Zone suffix must be one of: a, b, c, d, e, f."
  }
}

# Zone suffixes for runner VMs. Empty keeps the single-zone behavior of var.zone.
# Multiple zones spread runner VMs so a Spot capacity crunch in one zone only
# affects a fraction of jobs. All zones are within var.region (instance
# templates are regional).
variable "zones" {
  description = "Google Cloud zone suffixes to spread GitHub Actions runner VMs across; empty uses var.zone only"
  type        = list(string)
  default     = []
  nullable    = false

  validation {
    condition     = alltrue([for z in var.zones : contains(["a", "b", "c", "d", "e", "f"], z)])
    error_message = "Zone suffixes must be one of: a, b, c, d, e, f."
  }

  validation {
    condition     = length(var.zones) == length(distinct(var.zones))
    error_message = "Zone suffixes must be unique."
  }
}

# Webhooks alone lose jobs: GitHub never retries a failed delivery (GCE quota error, saturated
# manager). The reconciler, called by Cloud Scheduler every minute, retries those deliveries, keeps
# the warm pool and deletes runner VMs nothing will use. Needs the app installed on an organization.
variable "github_runners_reconcile" {
  description = "Run the every-minute reconcile pass (webhook retries, warm pool, cleanup of unused runner VMs)"
  type        = bool
  default     = false
}

variable "github_runners_reconcile_region" {
  description = "Region for the reconcile Cloud Scheduler job; blank uses var.region. Set it when var.region has no Cloud Scheduler"
  type        = string
  default     = ""
  nullable    = false
}

variable "github_runner_org" {
  description = "GitHub organization whose runners the reconcile pass manages; required when github_runners_reconcile is true"
  type        = string
  default     = ""
  nullable    = false

  validation {
    condition     = !var.github_runners_reconcile || var.github_runner_org != ""
    error_message = "github_runner_org must be set when github_runners_reconcile is true."
  }
}

# Idle runners kept ready per runs-on label, by UTC hour on weekdays (none on weekends), so jobs
# skip the VM boot. Each idle runner costs a running VM; size it from queue data, not by guess.
variable "github_runners_warm_pool" {
  description = "Warm pool size per runner label: 24 hourly sizes (UTC, weekdays). Needs github_runners_reconcile."
  type        = map(list(number))
  default     = {}
  nullable    = false

  validation {
    condition     = alltrue([for sizes in values(var.github_runners_warm_pool) : length(sizes) == 24])
    error_message = "Each github_runners_warm_pool entry needs exactly 24 hourly sizes."
  }
}

variable "github_runner_group" {
  description = "GitHub Actions runner group name passed to the Cloud Run service; blank disables --runnergroup"
  type        = string
  default     = ""
  nullable    = false
}

variable "github_runners_internal_cidr" {
  description = "The Internal IP Range used for the GitHub Actions Runners"
  type        = string
  default     = "100.64.0.0/16"
  nullable    = false

  validation {
    condition     = can(cidrnetmask(var.github_runners_internal_cidr)) && can(regex("^([0-9]{1,3}\\.){3}[0-9]{1,3}/[0-9]{1,2}$", var.github_runners_internal_cidr))
    error_message = "The value must be a valid IPv4 CIDR range."
  }
}

# Minimum number of Cloud Run instances for the GitHub Actions Runners manager application
# Unfortunately, the Cloud Run cold start time is slow and often exceeds 30 seconds.
# GitHub expects a response to webhook requests in under 10 seconds!
# https://docs.github.com/en/webhooks/using-webhooks/best-practices-for-using-webhooks#respond-within-10-seconds
# Therefore, we always have to have one instance running and cannot scale to 0.
variable "github_runners_manager_min_instance_count" {
  description = "GitHub Actions Runners manager app min. instance count (a minimum of one Cloud Run instance is required to avoid GitHub webhook timeout!)"
  type        = number
  default     = 1

  validation {
    condition     = var.github_runners_manager_min_instance_count >= 1
    error_message = "Minimum instance count must be larger than or equal 1 to avoid GitHub webhook timeout!"
  }
}

# Maximum number of Cloud Run instances for the GitHub Actions Runners manager application
variable "github_runners_manager_max_instance_count" {
  description = "GitHub Actions Runners manager app maximum instance count (Max. number of Cloud Run instances)"
  type        = number
  default     = 1

  validation {
    condition     = var.github_runners_manager_max_instance_count >= var.github_runners_manager_min_instance_count
    error_message = "Maximum instance count must be larger than or equal to github_runners_manager_min_instance_count."
  }
}

# Maximum runtime for GitHub Actions runner VMs before Compute Engine force-deletes them
variable "github_runners_max_run_duration" {
  description = "Maximum runtime in seconds for GitHub Actions runner VMs before termination"
  type        = number
  default     = (86400 * 5) + 300

  validation {
    condition     = var.github_runners_max_run_duration > 0
    error_message = "Maximum run duration must be greater than 0 seconds."
  }
}

variable "github_runners_prewarm_images" {
  description = "Container images baked into the runner VM image so jobs find them in the local store instead of pulling them. Space-joined into VM metadata and rendered into the bake script, so entries are restricted to the image-reference charset."
  type        = list(string)
  default     = []

  validation {
    # Space and comma separate metadata; the rest keeps shell metacharacters out of the
    # generated bake script, where the list is interpolated into a gcloud argument.
    condition     = alltrue([for i in var.github_runners_prewarm_images : can(regex("^[A-Za-z0-9][A-Za-z0-9._/:@-]*$", i))])
    error_message = "Prewarm image references may only contain letters, digits and . _ / : @ - and must start with a letter or digit."
  }
}

# Without an external IP all runner internet traffic (package downloads, image
# pulls) flows through Cloud NAT, which bills a per-GB data processing fee on
# both directions. With an external IP the same downloads are free ingress and
# the NAT fee disappears; inbound stays blocked by the VPC firewall, which only
# allows SSH via IAP.
variable "github_runners_external_ip" {
  description = "Attach an ephemeral external IP to GitHub Actions runner VMs so internet traffic bypasses Cloud NAT and its per-GB data processing fee"
  type        = bool
  default     = false
}

# Spot VMs are 60-91% cheaper than on-demand, but Compute Engine may preempt
# them, which fails the GitHub Actions job running on the VM. Acceptable for
# CI jobs that can be re-run.
variable "github_runners_spot" {
  description = "Provision GitHub Actions runner VMs as Spot VMs (cheaper, may be preempted mid-job)"
  type        = bool
  default     = false
}

variable "github_runners_images" {
  description = "Runner images beyond the defaults, by name. Each bakes the default install on its base, one of github_runners_default_image's keys, then runs its setup script as root. A runner type picks one by naming it in its image field."
  type = map(object({
    base  = string
    setup = string
  }))
  default = {}

  validation {
    condition     = alltrue([for name in keys(var.github_runners_images) : can(regex("^[a-z][a-z0-9-]*$", name))])
    error_message = "Image names may only contain lowercase letters, digits and hyphens, and must start with a letter: they name the GCE image family."
  }

  validation {
    condition     = alltrue([for name in keys(var.github_runners_images) : !contains(keys(var.github_runners_default_image), name)])
    error_message = "Image names must differ from github_runners_default_image's keys: a reused name would bake its setup into every runner type on that default image."
  }

  validation {
    condition     = alltrue([for image in values(var.github_runners_images) : contains(keys(var.github_runners_default_image), image.base)])
    error_message = "Each image's base must be a key of github_runners_default_image."
  }
}

# Map of default VM images for GitHub Actions Runners by architecture
variable "github_runners_default_image" {
  description = "Default GitHub Actions Runners images (family images) for different CPU architectures"
  type        = map(string)
  default = {
    ubuntu-2404-lts-arm64 = "projects/ubuntu-os-cloud/global/images/family/ubuntu-2404-lts-arm64"
    ubuntu-2404-lts-amd64 = "projects/ubuntu-os-cloud/global/images/family/ubuntu-2404-lts-amd64"
    ubuntu-2204-lts-arm64 = "projects/ubuntu-os-cloud/global/images/family/ubuntu-2204-lts-arm64"
    ubuntu-2204-lts-amd64 = "projects/ubuntu-os-cloud/global/images/family/ubuntu-2204-lts" # Without "-amd64" suffix
  }

  validation {
    condition = alltrue([
      for key, value in var.github_runners_default_image :
      can(regex("projects/.*/images/family/.*", value))
    ])
    error_message = "All image_family URIs must contain 'projects/' and 'images/family/'."
  }

  validation {
    condition = alltrue([
      for key, value in var.github_runners_default_image :
      can(regex("^[a-zA-Z0-9-]+$", key))
    ])
    error_message = "Keys must only contain letters, numbers, and hyphens."
  }
}

# Default instance types for building runner images by CPU architecture
variable "github_runners_default_type" {
  description = "Default GitHub Actions Runners instance types for different CPU architectures"
  type = object({
    amd64 = object({
      instance_type               = string
      disk_type                   = string
      disk_size                   = number
      disk_provisioned_iops       = number
      disk_provisioned_throughput = number
    })
    arm64 = object({
      instance_type               = string
      disk_type                   = string
      disk_size                   = number
      disk_provisioned_iops       = number
      disk_provisioned_throughput = number
    })
  })
  default = {
    amd64 = {
      instance_type               = "e2-standard-4"
      disk_type                   = "pd-ssd"
      disk_size                   = 10
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
    }
    arm64 = {
      instance_type               = "c4a-standard-4"
      disk_type                   = "hyperdisk-balanced"
      disk_size                   = 10
      disk_provisioned_iops       = 3060
      disk_provisioned_throughput = 155
    }
  }

  validation {
    condition = alltrue([
      for value in values(var.github_runners_default_type) :
      can(regex("^[a-zA-Z0-9-]+$", value.instance_type))
    ])
    error_message = "Instance type values must only contain letters, numbers, and hyphens."
  }

  validation {
    condition = alltrue([
      for value in values(var.github_runners_default_type) :
      contains(["pd-ssd", "pd-balanced", "hyperdisk-balanced"], value.disk_type)
    ])
    error_message = "Disk type must be either 'pd-ssd', 'pd-balanced' or 'hyperdisk-balanced'."
  }

  validation {
    condition = alltrue([
      for value in values(var.github_runners_default_type) :
      value.disk_size >= 10
    ])
    error_message = "Disk size must be larger than or equal to 10 GB."
  }

  validation {
    condition = alltrue([
      for value in values(var.github_runners_default_type) :
      value.disk_type != "hyperdisk-balanced" || (value.disk_provisioned_iops > 3000 && value.disk_provisioned_throughput > 140)
    ])
    error_message = "For hyperdisk-balanced, disk_provisioned_iops must be larger than 3000 and disk_provisioned_throughput must be larger than 140."
  }
}

# List of GitHub Actions runner configurations with instance specs
variable "github_runners_types" {
  description = "GitHub Actions Runners instance types for different CPU architectures"
  type = list(object({
    name                        = string
    instance_type               = string
    vcpu                        = number
    memory                      = number
    disk_type                   = string
    disk_size                   = number
    disk_provisioned_iops       = number
    disk_provisioned_throughput = number
    image                       = string
    arch                        = string
  }))
  # Similar to https://docs.github.com/en/enterprise-cloud@latest/actions/reference/runners/larger-runners
  default = [
    {
      name                        = "dependabot"
      instance_type               = "e2-medium"
      vcpu                        = 2
      memory                      = 4
      disk_type                   = "pd-ssd"
      disk_size                   = 50
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-slim"
      instance_type               = "e2-medium"
      vcpu                        = 2
      memory                      = 4
      disk_type                   = "pd-ssd"
      disk_size                   = 15
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-latest"
      instance_type               = "e2-standard-4"
      vcpu                        = 4
      memory                      = 16
      disk_type                   = "pd-ssd"
      disk_size                   = 25
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-24-04"
      instance_type               = "e2-standard-4"
      vcpu                        = 4
      memory                      = 16
      disk_type                   = "pd-ssd"
      disk_size                   = 25
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-24-04-2core"
      instance_type               = "e2-standard-2"
      vcpu                        = 2
      memory                      = 8
      disk_type                   = "pd-ssd"
      disk_size                   = 75
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-24-04-4core"
      instance_type               = "e2-standard-4"
      vcpu                        = 4
      memory                      = 16
      disk_type                   = "pd-ssd"
      disk_size                   = 150
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-24-04-8core"
      instance_type               = "e2-standard-8"
      vcpu                        = 8
      memory                      = 32
      disk_type                   = "pd-ssd"
      disk_size                   = 300
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-24-04-16core"
      instance_type               = "e2-standard-16"
      vcpu                        = 16
      memory                      = 64
      disk_type                   = "pd-ssd"
      disk_size                   = 600
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-24-04-32core"
      instance_type               = "e2-standard-32"
      vcpu                        = 32
      memory                      = 128
      disk_type                   = "pd-ssd"
      disk_size                   = 1200
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-24-04-64core"
      instance_type               = "e2-standard-64"
      vcpu                        = 64
      memory                      = 256
      disk_type                   = "pd-ssd"
      disk_size                   = 2040
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-24-04-96core"
      instance_type               = "n2d-standard-96"
      vcpu                        = 96
      memory                      = 384
      disk_type                   = "pd-ssd"
      disk_size                   = 2040
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-24-04-128core"
      instance_type               = "n2d-standard-128"
      vcpu                        = 128
      memory                      = 512
      disk_type                   = "pd-ssd"
      disk_size                   = 2040
      disk_provisioned_iops       = 0
      disk_provisioned_throughput = 0
      image                       = "ubuntu-2404-lts-amd64"
      arch                        = "amd64"
    },
    {
      name                        = "gcp-ubuntu-slim-arm"
      instance_type               = "c4a-standard-1"
      vcpu                        = 1
      memory                      = 4
      disk_type                   = "hyperdisk-balanced"
      disk_size                   = 15
      disk_provisioned_iops       = 3090
      disk_provisioned_throughput = 162
      image                       = "ubuntu-2404-lts-arm64"
      arch                        = "arm64"
    },
    {
      name                        = "gcp-ubuntu-latest-arm"
      instance_type               = "c4a-standard-4"
      vcpu                        = 4
      memory                      = 16
      disk_type                   = "hyperdisk-balanced"
      disk_size                   = 25
      disk_provisioned_iops       = 3150
      disk_provisioned_throughput = 177
      image                       = "ubuntu-2404-lts-arm64"
      arch                        = "arm64"
    },
    {
      name                        = "gcp-ubuntu-24-04-arm"
      instance_type               = "c4a-standard-4"
      vcpu                        = 4
      memory                      = 16
      disk_type                   = "hyperdisk-balanced"
      disk_size                   = 25
      disk_provisioned_iops       = 3150
      disk_provisioned_throughput = 177
      image                       = "ubuntu-2404-lts-arm64"
      arch                        = "arm64"
    },
    {
      name                        = "gcp-ubuntu-24-04-2core-arm"
      instance_type               = "c4a-standard-2"
      vcpu                        = 2
      memory                      = 8
      disk_type                   = "hyperdisk-balanced"
      disk_size                   = 75
      disk_provisioned_iops       = 3450
      disk_provisioned_throughput = 252
      image                       = "ubuntu-2404-lts-arm64"
      arch                        = "arm64"
    },
    {
      name                        = "gcp-ubuntu-24-04-4core-arm"
      instance_type               = "c4a-standard-4"
      vcpu                        = 4
      memory                      = 16
      disk_type                   = "hyperdisk-balanced"
      disk_size                   = 150
      disk_provisioned_iops       = 3900
      disk_provisioned_throughput = 365
      image                       = "ubuntu-2404-lts-arm64"
      arch                        = "arm64"
    },
    {
      name                        = "gcp-ubuntu-24-04-8core-arm"
      instance_type               = "c4a-standard-8"
      vcpu                        = 8
      memory                      = 32
      disk_type                   = "hyperdisk-balanced"
      disk_size                   = 300
      disk_provisioned_iops       = 4800
      disk_provisioned_throughput = 590
      image                       = "ubuntu-2404-lts-arm64"
      arch                        = "arm64"
    },
    {
      name                        = "gcp-ubuntu-24-04-16core-arm"
      instance_type               = "c4a-standard-16"
      vcpu                        = 16
      memory                      = 64
      disk_type                   = "hyperdisk-balanced"
      disk_size                   = 600
      disk_provisioned_iops       = 6600
      disk_provisioned_throughput = 1040
      image                       = "ubuntu-2404-lts-arm64"
      arch                        = "arm64"
    },
    {
      name                        = "gcp-ubuntu-24-04-32core-arm"
      instance_type               = "c4a-standard-32"
      vcpu                        = 32
      memory                      = 128
      disk_type                   = "hyperdisk-balanced"
      disk_size                   = 1200
      disk_provisioned_iops       = 10200
      disk_provisioned_throughput = 1940
      image                       = "ubuntu-2404-lts-arm64"
      arch                        = "arm64"
    },
    {
      name                        = "gcp-ubuntu-24-04-64core-arm"
      instance_type               = "c4a-standard-64"
      vcpu                        = 64
      memory                      = 256
      disk_type                   = "hyperdisk-balanced"
      disk_size                   = 2040
      disk_provisioned_iops       = 15240
      disk_provisioned_throughput = 2400
      image                       = "ubuntu-2404-lts-arm64"
      arch                        = "arm64"
    },
    {
      name                        = "gcp-ubuntu-24-04-72core-arm"
      instance_type               = "c4a-standard-72"
      vcpu                        = 72
      memory                      = 288
      disk_type                   = "hyperdisk-balanced"
      disk_size                   = 2040
      disk_provisioned_iops       = 15240
      disk_provisioned_throughput = 2400
      image                       = "ubuntu-2404-lts-arm64"
      arch                        = "arm64"
    },
  ]

  validation {
    condition = alltrue([
      for config in var.github_runners_types :
      config.vcpu > 0 && config.memory > 0 && config.disk_size >= 10
    ])
    error_message = "All vcpu and memory values must be greater than 0, and disk_size must be larger than or equal to 10."
  }

  validation {
    condition = alltrue([
      for config in var.github_runners_types :
      can(regex("(^dependabot$|^gcp-[a-zA-Z0-9-]+$)", config.name))
    ])
    error_message = "All names must start with 'gcp-' or must be named 'dependabot' and only contain letters, numbers and hyphens."
  }

  validation {
    condition = length([
      for config in var.github_runners_types : config.name
      ]) == length(distinct([
        for config in var.github_runners_types : config.name
    ]))
    error_message = "All instance names must be unique."
  }

  validation {
    condition = alltrue([
      for config in var.github_runners_types :
      can(regex("^[a-zA-Z0-9-]+$", config.instance_type))
    ])
    error_message = "All instance_type values must only contain letters, numbers, and hyphens."
  }

  validation {
    condition = alltrue([
      for config in var.github_runners_types :
      contains(["pd-ssd", "pd-balanced", "hyperdisk-balanced"], config.disk_type)
    ])
    error_message = "Disk type must be either 'pd-ssd', 'pd-balanced' or 'hyperdisk-balanced'."
  }

  validation {
    condition = alltrue([
      for config in var.github_runners_types :
      config.disk_type != "hyperdisk-balanced" || (config.disk_provisioned_iops > 3000 && config.disk_provisioned_throughput > 140)
    ])
    error_message = "For hyperdisk-balanced, disk_provisioned_iops must be larger than 3000 and disk_provisioned_throughput must be larger than 140."
  }

  validation {
    condition = alltrue([
      for config in var.github_runners_types :
      contains(concat(keys(var.github_runners_default_image), keys(var.github_runners_images)), config.image)
    ])
    error_message = "All image values must exist as keys in github_runners_default_image or github_runners_images."
  }

  validation {
    condition = alltrue([
      for config in var.github_runners_types :
      contains(["amd64", "arm64"], config.arch)
    ])
    error_message = "All arch values must be either 'amd64' or 'arm64'."
  }
}
