resource "random_id" "run" { byte_length = 4 }
resource "random_password" "db" {
  length  = 32
  special = false
}
locals {
  prefix           = "hw10-${random_id.run.hex}"
  zones            = { a = "us-central1-a", b = "us-central1-b", listener = "us-central1-a" }
  web              = toset(["a", "b"])
  files            = setunion(toset([for f in fileset(path.module, "app/*") : f if endswith(f, ".py") || endswith(f, ".txt")]), toset(["client/http-client", "checks.sh"]))
  revision         = sha256(join("", [for f in sort(tolist(local.files)) : filesha256("${path.module}/${f}")]))
  web_account      = "serviceAccount:${google_service_account.vm["web"].email}"
  listener_account = "serviceAccount:${google_service_account.vm["listener"].email}"
}
resource "google_service_account" "vm" {
  for_each   = toset(["web", "listener"])
  account_id = "${local.prefix}-${each.key}"
}
resource "google_project_iam_member" "web" {
  for_each = toset(["roles/logging.logWriter", "roles/cloudsql.client"])
  project  = var.project
  role     = each.key
  member   = local.web_account
}
resource "google_storage_bucket" "bucket" {
  for_each                    = toset(["code", "logs"])
  name                        = "${var.project}-${local.prefix}-${each.key}"
  location                    = "US-CENTRAL1"
  uniform_bucket_level_access = true
  public_access_prevention    = "enforced"
  force_destroy               = true
  soft_delete_policy { retention_duration_seconds = 0 }
}
resource "google_storage_bucket_object" "file" {
  for_each = local.files
  bucket   = google_storage_bucket.bucket["code"].name
  name     = "${local.revision}/${basename(each.key)}"
  source   = "${path.module}/${each.key}"
}
resource "google_storage_bucket_iam_member" "code" {
  for_each = google_service_account.vm
  bucket   = google_storage_bucket.bucket["code"].name
  role     = "roles/storage.objectViewer"
  member   = "serviceAccount:${each.value.email}"
}
resource "google_storage_bucket_iam_member" "input" {
  bucket = var.input_bucket
  role   = "roles/storage.objectViewer"
  member = local.web_account
}
resource "google_storage_bucket_iam_member" "logs" {
  bucket = google_storage_bucket.bucket["logs"].name
  role   = "roles/storage.objectUser"
  member = local.listener_account
}
resource "google_pubsub_topic" "errors" { name = "${local.prefix}-forbidden" }
resource "google_pubsub_subscription" "listener" {
  name  = "${local.prefix}-sub"
  topic = google_pubsub_topic.errors.id
}
resource "google_pubsub_topic_iam_member" "send" {
  topic  = google_pubsub_topic.errors.name
  role   = "roles/pubsub.publisher"
  member = local.web_account
}
resource "google_pubsub_subscription_iam_member" "receive" {
  subscription = google_pubsub_subscription.listener.name
  role         = "roles/pubsub.subscriber"
  member       = local.listener_account
}
resource "google_sql_database_instance" "db" {
  name                = "${local.prefix}-sql"
  region              = "us-central1"
  database_version    = "POSTGRES_16"
  deletion_protection = false
  settings {
    edition                     = "ENTERPRISE"
    tier                        = "db-f1-micro"
    availability_type           = "ZONAL"
    disk_size                   = 10
    disk_autoresize             = false
    deletion_protection_enabled = false
    backup_configuration {
      enabled                        = false
      point_in_time_recovery_enabled = false
    }
    ip_configuration { ipv4_enabled = true }
  }
}
resource "google_sql_database" "app" {
  deletion_policy = "ABANDON"
  name            = "hw10"
  instance        = google_sql_database_instance.db.name
}
resource "google_sql_user" "app" {
  name            = "hw10"
  instance        = google_sql_database_instance.db.name
  password        = random_password.db.result
  deletion_policy = "ABANDON"
}
resource "google_secret_manager_secret" "db" {
  secret_id = "${local.prefix}-password"
  replication {
    auto {}
  }
}
resource "google_secret_manager_secret_version" "db" {
  secret      = google_secret_manager_secret.db.id
  secret_data = random_password.db.result
}
resource "google_secret_manager_secret_iam_member" "read" {
  secret_id = google_secret_manager_secret.db.secret_id
  role      = "roles/secretmanager.secretAccessor"
  member    = local.web_account
}
