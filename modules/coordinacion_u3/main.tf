# Bucket S3 privado de coordinacion del Portal U3 (bloqueo de ensayo unico,
# solicitudes de detencion y registros UTC). Distinto del backend Terraform.
# El token del operador (operator.json) NO se crea aqui: se carga fuera del
# pipeline, desde el PC del alumno (flujo autorizado por el README del Portal).

resource "aws_s3_bucket" "coord" {
  #checkov:skip=CKV_AWS_18:Bucket de laboratorio; los registros de acceso exigirian otro bucket y no aportan al ensayo.
  #checkov:skip=CKV_AWS_144:Sin replicacion entre regiones: fuera del alcance U3 (sin failover).
  #checkov:skip=CKV_AWS_145:Cifrado SSE-S3 (AES256); KMS con clave propia no es necesario en Learner Lab.
  #checkov:skip=CKV2_AWS_62:Sin notificaciones de eventos: el Portal consulta los objetos directamente.
  #checkov:skip=CKV2_AWS_61:Sin reglas de ciclo de vida: el bucket se retira por el pipeline al cerrar la unidad.
  #checkov:skip=CKV_AWS_21:Sin versionado: el bloqueo usa escritura condicional (ETag) sobre el objeto actual.
  bucket = var.bucket_name

  # Permite retirar el bucket con el destroy del pipeline (E08) despues de
  # descargar los registros sin secretos. No aplica al backend de Terraform.
  force_destroy = true

  tags = merge(var.tags, { Name = var.bucket_name })
}

resource "aws_s3_bucket_public_access_block" "coord" {
  bucket                  = aws_s3_bucket.coord.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_ownership_controls" "coord" {
  bucket = aws_s3_bucket.coord.id
  rule {
    object_ownership = "BucketOwnerEnforced"
  }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "coord" {
  bucket = aws_s3_bucket.coord.id
  rule {
    apply_server_side_encryption_by_default {
      sse_algorithm = "AES256"
    }
  }
}

# Solo trafico cifrado (HTTPS) hacia el bucket.
data "aws_iam_policy_document" "solo_tls" {
  statement {
    sid       = "DenegarSinTLS"
    effect    = "Deny"
    actions   = ["s3:*"]
    resources = [aws_s3_bucket.coord.arn, "${aws_s3_bucket.coord.arn}/*"]

    principals {
      type        = "*"
      identifiers = ["*"]
    }

    condition {
      test     = "Bool"
      variable = "aws:SecureTransport"
      values   = ["false"]
    }
  }
}

resource "aws_s3_bucket_policy" "coord" {
  bucket     = aws_s3_bucket.coord.id
  policy     = data.aws_iam_policy_document.solo_tls.json
  depends_on = [aws_s3_bucket_public_access_block.coord]
}
