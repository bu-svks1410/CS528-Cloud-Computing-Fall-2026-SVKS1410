resource "google_compute_network" "net" {
  name                            = local.prefix
  auto_create_subnetworks         = false
  delete_default_routes_on_create = false
}
resource "google_compute_subnetwork" "sub" {
  name          = local.prefix
  network       = google_compute_network.net.id
  ip_cidr_range = "10.87.0.0/24"
}
resource "google_compute_address" "ip" {
  for_each = toset(["lb", "listener"])
  name     = "${local.prefix}-${each.key}"
}
resource "google_compute_firewall" "ssh" {
  name          = "${local.prefix}-iap"
  network       = google_compute_network.net.id
  source_ranges = ["35.235.240.0/20"]
  allow {
    protocol = "tcp"
    ports    = ["22"]
  }
}
resource "google_compute_firewall" "http" {
  name          = "${local.prefix}-http"
  network       = google_compute_network.net.id
  target_tags   = ["hw10-web"]
  source_ranges = ["35.191.0.0/16", "209.85.152.0/22", "209.85.204.0/22", "130.211.0.0/22", "${google_compute_address.ip["listener"].address}/32", google_compute_subnetwork.sub.ip_cidr_range]
  allow {
    protocol = "tcp"
    ports    = ["8080"]
  }
}
resource "google_compute_instance" "vm" {
  for_each     = local.zones
  name         = "${local.prefix}-${each.key}"
  zone         = each.value
  machine_type = "e2-small"
  tags         = each.key == "listener" ? [] : ["hw10-web"]
  boot_disk {
    auto_delete = true
    initialize_params {
      image = "ubuntu-os-cloud/ubuntu-2404-lts-amd64"
      size  = 10
      type  = "pd-standard"
    }
  }
  network_interface {
    subnetwork = google_compute_subnetwork.sub.id
    access_config {
      nat_ip = each.key == "listener" ? google_compute_address.ip["listener"].address : null
    }
  }
  service_account {
    email  = google_service_account.vm[each.key == "listener" ? "listener" : "web"].email
    scopes = ["cloud-platform"]
  }
  metadata_startup_script = join("\n", [
    "#!/bin/bash",
    "set -eu",
    "install -d -m 755 /opt/hw10",
    "cat >/opt/hw10/config <<'CONFIG'",
    "PROJECT_ID=${var.project}",
    "BUCKET_NAME=${var.input_bucket}",
    "RUN_ID=${local.prefix}",
    "ZONE=${each.value}",
    "ROLE=${each.key}",
    "CODE=${google_storage_bucket.bucket["code"].name}",
    "LOGS=${google_storage_bucket.bucket["logs"].name}",
    "TOPIC_ID=${google_pubsub_topic.errors.name}",
    "SUB=${google_pubsub_subscription.listener.name}",
    "SQL=${google_sql_database_instance.db.connection_name}",
    "SECRET=${google_secret_manager_secret.db.secret_id}",
    "LB=${google_compute_address.ip["lb"].address}",
    "FILES='${join(" ", sort([for f in local.files : basename(f)]))}'",
    "REV=${local.revision}",
    "CONFIG",
    file("${path.module}/startup.sh")
  ])
  depends_on = [google_storage_bucket_object.file, google_storage_bucket_iam_member.code, google_storage_bucket_iam_member.input, google_storage_bucket_iam_member.logs, google_project_iam_member.web, google_sql_database.app, google_sql_user.app, google_secret_manager_secret_version.db, google_secret_manager_secret_iam_member.read, google_pubsub_topic_iam_member.send, google_pubsub_subscription_iam_member.receive]
}
resource "google_compute_instance_group" "web" {
  for_each  = local.web
  name      = "${local.prefix}-group-${each.key}"
  zone      = local.zones[each.key]
  instances = [google_compute_instance.vm[each.key].self_link]
  network   = google_compute_network.net.id
}
resource "google_compute_region_health_check" "web" {
  name                = "${local.prefix}-health"
  check_interval_sec  = 2
  timeout_sec         = 2
  healthy_threshold   = 2
  unhealthy_threshold = 2
  http_health_check {
    port         = 8080
    request_path = "/healthz"
  }
}
resource "google_compute_region_backend_service" "web" {
  name                  = "${local.prefix}-backend"
  protocol              = "TCP"
  load_balancing_scheme = "EXTERNAL"
  health_checks         = [google_compute_region_health_check.web.id]
  session_affinity      = "NONE"
  dynamic "backend" {
    for_each = google_compute_instance_group.web
    content {
      group          = backend.value.self_link
      balancing_mode = "CONNECTION"
    }
  }
}
resource "google_compute_forwarding_rule" "http" {
  name            = "${local.prefix}-http"
  ip_address      = google_compute_address.ip["lb"].address
  ip_protocol     = "TCP"
  ports           = ["8080"]
  backend_service = google_compute_region_backend_service.web.id
}
output "prefix" { value = local.prefix }
output "address" { value = google_compute_address.ip["lb"].address }
output "project" { value = var.project }
output "input_bucket" { value = var.input_bucket }
