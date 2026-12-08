# Lint del pipeline (control de calidad). Reglas del ruleset "terraform"
# incluido en tflint; no requiere descargar plugins.
config {
  call_module_type = "local"
}

plugin "terraform" {
  enabled = true
  preset  = "recommended"
}
