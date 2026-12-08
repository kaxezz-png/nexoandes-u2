# Bucket S3 privado de coordinacion del Portal U3 (bloqueo de ensayo unico,
# solicitudes de detencion y registros UTC). Distinto del backend Terraform.
# El token del operador (operator.json) NO se crea aqui: se carga fuera del
# pipeline, desde el PC del alumno (flujo autorizado por el README del Portal).
#
# Restriccion del Learner Lab: la SCP de la cuenta deniega
# s3:GetBucketObjectLockConfiguration, que el recurso aws_s3_bucket del
# provider AWS consulta en cada lectura (el apply fallo con AccessDenied).
# Por eso el bucket se declara en Terraform mediante un stack de
# CloudFormation: sigue siendo IaC desplegada por el pipeline, pero la
# lectura del estado la hace CloudFormation sobre el stack.

resource "aws_cloudformation_stack" "coord" {
  #checkov:skip=CKV_AWS_124:Sin notificaciones SNS del stack; el pipeline registra el resultado del apply.
  name = "${var.bucket_name}-stack"

  template_body = jsonencode({
    AWSTemplateFormatVersion = "2010-09-09"
    Description              = "NexoAndes U3 - bucket privado de coordinacion del Portal (gestionado por Terraform)"
    Resources = {
      Bucket = {
        Type           = "AWS::S3::Bucket"
        DeletionPolicy = "Delete"
        Properties = {
          BucketName = var.bucket_name
          BucketEncryption = {
            ServerSideEncryptionConfiguration = [
              { ServerSideEncryptionByDefault = { SSEAlgorithm = "AES256" } }
            ]
          }
          PublicAccessBlockConfiguration = {
            BlockPublicAcls       = true
            BlockPublicPolicy     = true
            IgnorePublicAcls      = true
            RestrictPublicBuckets = true
          }
          OwnershipControls = {
            Rules = [{ ObjectOwnership = "BucketOwnerEnforced" }]
          }
        }
      }
      # Solo trafico cifrado (HTTPS) hacia el bucket.
      SoloTls = {
        Type = "AWS::S3::BucketPolicy"
        Properties = {
          Bucket = { Ref = "Bucket" }
          PolicyDocument = {
            Version = "2012-10-17"
            Statement = [{
              Sid       = "DenegarSinTLS"
              Effect    = "Deny"
              Principal = "*"
              Action    = "s3:*"
              Resource = [
                { "Fn::GetAtt" = ["Bucket", "Arn"] },
                { "Fn::Join" = ["", [{ "Fn::GetAtt" = ["Bucket", "Arn"] }, "/*"]] },
              ]
              Condition = { Bool = { "aws:SecureTransport" = "false" } }
            }]
          }
        }
      }
    }
    Outputs = {
      BucketName = { Value = { Ref = "Bucket" } }
      BucketArn  = { Value = { "Fn::GetAtt" = ["Bucket", "Arn"] } }
    }
  })

  tags = merge(var.tags, { Name = var.bucket_name })
}
