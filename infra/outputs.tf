# Valores que hay que copiar como variables del repositorio y de los entornos de GitHub.

output "AZURE_CLIENT_ID" {
  value = azurerm_user_assigned_identity.github.client_id
}

output "AZURE_TENANT_ID" {
  value = data.azurerm_client_config.current.tenant_id
}

output "AZURE_SUBSCRIPTION_ID" {
  value = var.subscription_id
}

output "AZURE_RESOURCE_GROUP" {
  value = azurerm_resource_group.main.name
}

output "container_apps" {
  description = "Nombre (CONTAINER_APP) y URL de cada entorno."
  value = {
    for env, app in azurerm_container_app.app : env => {
      CONTAINER_APP = app.name
      url           = "https://${app.ingress[0].fqdn}"
    }
  }
}
