variable "subscription_id" {
  description = "Id. de la suscripción de Azure (Azure for Students)."
  type        = string
}

variable "location" {
  description = "Región de Azure. Debe estar entre las permitidas por la directiva de la suscripción."
  type        = string
  default     = "francecentral"
}

variable "prefix" {
  description = "Prefijo de los nombres de los recursos."
  type        = string
  default     = "tfm"
}

variable "github_oidc_subject_prefix" {
  description = <<-EOT
    Inicio del campo "subject" del token OIDC que emite GitHub para este repositorio.
    GitHub incluye el identificador numérico del propietario y del repositorio
    (propietario@id/repositorio@id), lo que evita que otro repositorio con el mismo nombre
    pueda suplantarlo. Se ve en el registro del paso azure/login ("subject claim").
  EOT
  type        = string
  default     = "repo:srgleiva@231062947/tfm-devops-pipeline@1470498297"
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
