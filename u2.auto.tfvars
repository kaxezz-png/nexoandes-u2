# Identidad heredada de U2 (no son secretos: este archivo SI se versiona).
# build_ref NO va aqui: lo entrega el pipeline con el SHA del commit.
# azure_admin_ssh_public_key NO va aqui: lo entrega el pipeline.
# Los parametros de U3 estan en u3.auto.tfvars.

x      = 7
course = "c50" # CONFIRMAR con el docente (el ejemplo de la guia usa c01)

aws_region     = "us-east-1"
azure_location = "brazilsouth"
azure_vm_size  = "Standard_D2s_v4" # Standard_B1s sin capacidad en brazilsouth
