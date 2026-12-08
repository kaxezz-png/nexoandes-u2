# Contextos separados por nube. Ninguna credencial se escribe en el codigo.
# - AWS: credenciales temporales del Learner Lab en el perfil local
#   (~/.aws/credentials) del equipo que ejecuta el runner.
# - Azure: sesion de Azure CLI (`az login`) del alumno. El tenant del
#   instituto no permite registrar service principals (Insufficient
#   privileges), por eso el pipeline corre en un runner autoalojado.
#   La suscripcion se indica con ARM_SUBSCRIPTION_ID.

provider "aws" {
  region = var.aws_region

  # Sin "fase": los recursos heredados conservan fase=U2 y los nuevos fase=U3.
  default_tags {
    tags = local.aws_tags
  }
}

provider "azurerm" {
  features {}
}
