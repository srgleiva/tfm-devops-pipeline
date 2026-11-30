variable "subscription_id" {
  description = "Id. de la suscripción de Azure (Azure for Students)."
  type        = string
}

variable "location" {
  description = "Región de Azure. Debe estar entre las permitidas por la directiva de la suscripción."
  type        = string
  default     = "westeurope"
}

variable "prefix" {
  description = "Prefijo de los nombres de los recursos."
  type        = string
  default     = "tfm"
}

variable "github_repository" {
  description = "Repositorio de GitHub (propietario/nombre) autorizado a desplegar mediante OIDC."
  type        = string
  default     = "srgleiva/tfm-devops-pipeline"
}

variable "image" {
  description = "Imagen inicial de la aplicación. Después la actualiza el pipeline en cada despliegue."
  type        = string
  default     = "ghcr.io/srgleiva/tfm-devops-pipeline:latest"
}

variable "db_connection_staging" {
  description = "Cadena de conexión de Npgsql a la base de datos de preproducción."
  type        = string
  sensitive   = true
}

variable "db_connection_production" {
  description = "Cadena de conexión de Npgsql a la base de datos de producción."
  type        = string
  sensitive   = true
}
