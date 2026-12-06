terraform {
  required_version = ">= 1.6, < 2.0"
  required_providers {
    google = {
      source  = "hashicorp/google"
      version = "6.45.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "3.7.2"
    }
  }
}
variable "project" { type = string }
variable "input_bucket" { type = string }
provider "google" {
  project = var.project
  region  = "us-central1"
}
