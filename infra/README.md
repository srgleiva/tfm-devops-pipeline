# Infraestructura (Terraform)

Crea en Azure el entorno de ejecución de preproducción y producción:

- Grupo de recursos `rg-tfm`.
- Entorno de Azure Container Apps `cae-tfm` y dos aplicaciones: `ca-tfm-staging` y `ca-tfm-production`
  (escalan a cero cuando no hay tráfico).
- Identidad gestionada `id-tfm-github` con credenciales federadas: GitHub Actions obtiene un token
  de Azure mediante OIDC solo desde los entornos `staging` y `production` del repositorio, sin
  contraseñas guardadas en GitHub. Tiene el rol *Contributor* limitado al grupo de recursos.

Las bases de datos de la aplicación (preproducción y producción) y la de métricas están en Neon
(PostgreSQL gestionado); sus cadenas de conexión se pasan como variables sensibles.

## Uso

```powershell
cd infra
copy terraform.tfvars.example terraform.tfvars   # y rellenarlo
az login
terraform init
terraform plan
terraform apply
terraform output
```

El estado de Terraform se guarda en local (`terraform.tfstate`, excluido de Git).
