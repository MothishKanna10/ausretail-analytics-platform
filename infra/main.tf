# Terraform: provisions app_db, analytics_db (Azure SQL Databases) and the
# Blob Storage container. Built in Phase 1. Never create these resources by
# hand in the Azure portal -- always terraform apply, so setup stays
# reproducible.

terraform {
  required_version = ">= 1.5"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
    random = {
      source  = "hashicorp/random"
      version = "~> 3.6"
    }
    # Microsoft's raw-API provider. Needed because azurerm doesn't support
    # Azure SQL's free offer yet (use_free_limit -- see open PR #32055);
    # azapi talks to the REST API directly, so it always supports everything.
    azapi = {
      source  = "Azure/azapi"
      version = "~> 2.0"
    }
  }
}

provider "azurerm" {
  features {}
  subscription_id = var.subscription_id
}

provider "azapi" {
  subscription_id = var.subscription_id
}

# ---------------------------------------------------------------------------
# Variables -- values live in terraform.tfvars (gitignored, never committed)
# ---------------------------------------------------------------------------

variable "subscription_id" {
  description = "Azure subscription ID (from `az account show`)"
  type        = string
}

variable "sql_admin_login" {
  description = "Admin username for the SQL logical server"
  type        = string
  default     = "ausretail_admin"
}

variable "sql_admin_password" {
  description = "Admin password for the SQL logical server (set in terraform.tfvars)"
  type        = string
  sensitive   = true
}

variable "my_ip_address" {
  description = "Your current public IP, so local scripts can reach the databases"
  type        = string
}

variable "location" {
  description = "Azure region for all resources"
  type        = string
  default     = "australiaeast"
}

# ---------------------------------------------------------------------------
# Resource group -- one container for everything this project creates
# ---------------------------------------------------------------------------

resource "azurerm_resource_group" "main" {
  name     = "rg-ausretail"
  location = var.location
}

# ---------------------------------------------------------------------------
# Blob Storage -- the raw landing zone (bronze). Append-only by convention.
# ---------------------------------------------------------------------------

# Storage account names must be globally unique, 3-24 chars, lowercase
# alphanumeric only -- the random suffix avoids collisions with other
# Azure customers.
resource "random_string" "storage_suffix" {
  length  = 6
  special = false
  upper   = false
}

resource "azurerm_storage_account" "main" {
  name                     = "ausretail${random_string.storage_suffix.result}"
  resource_group_name      = azurerm_resource_group.main.name
  location                 = azurerm_resource_group.main.location
  account_tier             = "Standard"
  account_replication_type = "LRS" # locally-redundant: cheapest, fine for a portfolio project
}

resource "azurerm_storage_container" "raw" {
  name                  = "raw"
  storage_account_id    = azurerm_storage_account.main.id
  container_access_type = "private"
}

# ---------------------------------------------------------------------------
# SQL logical server -- hosts both databases. The server itself is free;
# billing happens per-database.
# ---------------------------------------------------------------------------

resource "azurerm_mssql_server" "main" {
  name                         = "sql-ausretail-${random_string.storage_suffix.result}"
  resource_group_name          = azurerm_resource_group.main.name
  location                     = azurerm_resource_group.main.location
  version                      = "12.0"
  administrator_login          = var.sql_admin_login
  administrator_login_password = var.sql_admin_password
  minimum_tls_version          = "1.2"
}

# Allow Azure-hosted services (e.g. GitHub Actions runners talking to Azure,
# other Azure resources) through the server firewall. 0.0.0.0 start+end is
# Azure's magic value meaning "Azure services", not "the whole internet".
resource "azurerm_mssql_firewall_rule" "allow_azure_services" {
  name             = "AllowAzureServices"
  server_id        = azurerm_mssql_server.main.id
  start_ip_address = "0.0.0.0"
  end_ip_address   = "0.0.0.0"
}

# Allow this machine, so seed/ingestion/dbt runs work locally.
resource "azurerm_mssql_firewall_rule" "allow_my_ip" {
  name             = "AllowMyIP"
  server_id        = azurerm_mssql_server.main.id
  start_ip_address = var.my_ip_address
  end_ip_address   = var.my_ip_address
}

# ---------------------------------------------------------------------------
# The two databases. Both use Azure SQL's free offer: serverless General
# Purpose, 100,000 vCore-seconds + 32 GB free per database per month.
# freeLimitExhaustionBehavior = "AutoPause" means: if the free allowance
# runs out mid-month, the database PAUSES until next month instead of
# charging the card. Deliberate choice -- this project must cost $0.
#
# Built with azapi (not azurerm) because the free offer can only be set at
# creation time and azurerm doesn't support it yet. The `body` below is the
# raw Azure REST API payload -- camelCase names come from the API itself.
# ---------------------------------------------------------------------------

# DB #1: stands in for the production OLTP system, seeded from the Kaggle CSV.
resource "azapi_resource" "app_db" {
  type      = "Microsoft.Sql/servers/databases@2023-08-01-preview"
  name      = "app_db"
  parent_id = azurerm_mssql_server.main.id
  location  = azurerm_resource_group.main.location

  body = {
    sku = {
      name     = "GP_S_Gen5" # serverless, required for the free offer; capacity below carries the "_2"
      tier     = "GeneralPurpose"
      family   = "Gen5"
      capacity = 2
    }
    properties = {
      useFreeLimit                     = true
      freeLimitExhaustionBehavior      = "AutoPause"
      autoPauseDelay                   = 60 # pause after 1h idle -- stops burning free vCore-seconds
      minCapacity                      = 0.5
      maxSizeBytes                     = 34359738368 # 32 GB
      requestedBackupStorageRedundancy = "Local"
    }
  }
}

# DB #2: the analytics warehouse. Deliberately a separate database from
# app_db to mirror the real-world OLTP / analytics separation.
resource "azapi_resource" "analytics_db" {
  type      = "Microsoft.Sql/servers/databases@2023-08-01-preview"
  name      = "analytics_db"
  parent_id = azurerm_mssql_server.main.id
  location  = azurerm_resource_group.main.location

  body = {
    sku = {
      name     = "GP_S_Gen5"
      tier     = "GeneralPurpose"
      family   = "Gen5"
      capacity = 2
    }
    properties = {
      useFreeLimit                     = true
      freeLimitExhaustionBehavior      = "AutoPause"
      autoPauseDelay                   = 60
      minCapacity                      = 0.5
      maxSizeBytes                     = 34359738368 # 32 GB
      requestedBackupStorageRedundancy = "Local"
    }
  }
}

# ---------------------------------------------------------------------------
# Outputs -- printed after `terraform apply`; used to build the .env file
# ---------------------------------------------------------------------------

output "sql_server_fqdn" {
  value = azurerm_mssql_server.main.fully_qualified_domain_name
}

output "storage_account_name" {
  value = azurerm_storage_account.main.name
}

output "raw_container_name" {
  value = azurerm_storage_container.raw.name
}
