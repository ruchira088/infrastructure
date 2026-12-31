resource "aws_iam_openid_connect_provider" "home" {
  url            = local.issuer
  client_id_list = ["sts.amazonaws.com"]
  depends_on     = [aws_route53_record.issuer]
}

output "provider_arn" {
  value = aws_iam_openid_connect_provider.home.arn
}

variable "enable_probe" {
  type        = bool
  default     = false
  description = "Temporarily allow one service account to assume a role with no permissions attached."
}

resource "aws_iam_role" "probe" {
  count = var.enable_probe ? 1 : 0
  name  = "home-k3s-oidc-probe"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Federated = aws_iam_openid_connect_provider.home.arn }
      Action    = "sts:AssumeRoleWithWebIdentity"
      Condition = {
        StringEquals = {
          "${local.host}:aud" = "sts.amazonaws.com"
          "${local.host}:sub" = "system:serviceaccount:oidc-test:probe"
        }
      }
    }]
  })
}

output "probe_role_arn" {
  value = one(aws_iam_role.probe[*].arn)
}
