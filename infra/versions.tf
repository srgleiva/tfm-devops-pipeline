terraform {
  required_version = ">= 1.9"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {}
  subscription_id = var.subscription_id

  # No registrar automáticamente todos los proveedores de recursos de Azure (decenas de ellos):
  # se registran a mano solo los que usa el proyecto (Microsoft.App y Microsoft.ManagedIdentity).
  resource_provider_registrations = "none"
}
