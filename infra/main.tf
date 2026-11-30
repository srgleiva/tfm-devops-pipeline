# Infraestructura del caso de estudio en Azure:
#   - un grupo de recursos,
#   - un entorno de Azure Container Apps compartido,
#   - dos aplicaciones de contenedor: preproducción (staging) y producción,
#   - una identidad gestionada con credenciales federadas para que GitHub Actions
#     despliegue mediante OIDC, sin contraseñas guardadas en GitHub.

locals {
  environments = {
    staging = {
      db_connection = var.db_connection_staging
    }
    production = {
      db_connection = var.db_connection_production
    }
  }

  tags = {
    proyecto = "tfm-devops"
    gestion  = "terraform"
  }
}

data "azurerm_client_config" "current" {}

resource "azurerm_resource_group" "main" {
  name     = "rg-${var.prefix}"
  location = var.location
  tags     = local.tags
}

resource "azurerm_container_app_environment" "main" {
  name                = "cae-${var.prefix}"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

resource "azurerm_container_app" "app" {
  for_each = local.environments

  name                         = "ca-${var.prefix}-${each.key}"
  container_app_environment_id = azurerm_container_app_environment.main.id
  resource_group_name          = azurerm_resource_group.main.name
  revision_mode                = "Single"
  tags                         = merge(local.tags, { entorno = each.key })

  secret {
    name  = "db-connection"
    value = each.value.db_connection
  }

  ingress {
    external_enabled = true
    target_port      = 8080
    transport        = "auto"

    traffic_weight {
      latest_revision = true
      percentage      = 100
    }
  }

  template {
    # Escala a cero cuando no hay tráfico: el coste en reposo es nulo.
    min_replicas = 0
    max_replicas = 1

    container {
      name   = "app"
      image  = var.image
      cpu    = 0.25
      memory = "0.5Gi"

      env {
        name        = "ConnectionStrings__db"
        secret_name = "db-connection"
      }

      liveness_probe {
        transport = "HTTP"
        port      = 8080
        path      = "/health/live"
      }

      readiness_probe {
        transport = "HTTP"
        port      = 8080
        path      = "/health/ready"
      }
    }
  }

  lifecycle {
    # La imagen la cambia el pipeline en cada despliegue; Terraform no debe revertirla.
    ignore_changes = [template[0].container[0].image]
  }
}

# Identidad que usa GitHub Actions para desplegar.
resource "azurerm_user_assigned_identity" "github" {
  name                = "id-${var.prefix}-github"
  location            = azurerm_resource_group.main.location
  resource_group_name = azurerm_resource_group.main.name
  tags                = local.tags
}

# Solo los jobs que se ejecutan en el entorno de GitHub indicado pueden obtener un token.
# Azure no admite crear a la vez dos credenciales federadas de la misma identidad,
# así que la de producción espera a la de preproducción.
resource "azurerm_federated_identity_credential" "staging" {
  name                = "github-staging"
  resource_group_name = azurerm_resource_group.main.name
  parent_id           = azurerm_user_assigned_identity.github.id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = "https://token.actions.githubusercontent.com"
  subject             = "repo:${var.github_repository}:environment:staging"
}

resource "azurerm_federated_identity_credential" "production" {
  name                = "github-production"
  resource_group_name = azurerm_resource_group.main.name
  parent_id           = azurerm_user_assigned_identity.github.id
  audience            = ["api://AzureADTokenExchange"]
  issuer              = "https://token.actions.githubusercontent.com"
  subject             = "repo:${var.github_repository}:environment:production"

  depends_on = [azurerm_federated_identity_credential.staging]
}

# Permisos mínimos: solo sobre el grupo de recursos del proyecto.
resource "azurerm_role_assignment" "github" {
  scope                = azurerm_resource_group.main.id
  role_definition_name = "Contributor"
  principal_id         = azurerm_user_assigned_identity.github.principal_id
}
