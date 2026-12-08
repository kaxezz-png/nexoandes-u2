variable "bucket_name" {
  description = "Nombre global del bucket de coordinacion."
  type        = string
}

variable "tags" {
  description = "Tags U3 del bucket."
  type        = map(string)
}
