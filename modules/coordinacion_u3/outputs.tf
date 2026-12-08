# El nombre sale de la variable, pero depende del stack: los consumidores
# (instancias del Portal) esperan a que el bucket exista.
output "bucket_name" {
  value      = var.bucket_name
  depends_on = [aws_cloudformation_stack.coord]
}

output "stack_name" {
  value = aws_cloudformation_stack.coord.name
}
