locals {
  host   = "oidc.home.ruchij.com"
  issuer = "https://${local.host}"
  keys   = jsondecode(file("${path.module}/jwks.json")).keys
  documents = {
    ".well-known/openid-configuration" = {
      issuer                                = local.issuer
      jwks_uri                              = "${local.issuer}/openid/v1/jwks"
      response_types_supported              = ["id_token"]
      subject_types_supported               = ["public"]
      id_token_signing_alg_values_supported = ["RS256"]
    }
    "openid/v1/jwks" = {
      keys = [for k in local.keys : { kid = k.kid, use = k.use, alg = k.alg, kty = k.kty, n = k.n, e = k.e }]
    }
  }
}

data "aws_route53_zone" "public" {
  name         = "ruchij.com."
  private_zone = false
}

resource "aws_acm_certificate" "issuer" {
  provider          = aws.edge
  domain_name       = local.host
  validation_method = "DNS"
  lifecycle {
    create_before_destroy = true
  }
}

resource "aws_route53_record" "validation" {
  zone_id = data.aws_route53_zone.public.zone_id
  name    = one(aws_acm_certificate.issuer.domain_validation_options).resource_record_name
  type    = one(aws_acm_certificate.issuer.domain_validation_options).resource_record_type
  records = [one(aws_acm_certificate.issuer.domain_validation_options).resource_record_value]
  ttl     = 60
}

resource "aws_acm_certificate_validation" "issuer" {
  provider                = aws.edge
  certificate_arn         = aws_acm_certificate.issuer.arn
  validation_record_fqdns = [aws_route53_record.validation.fqdn]
}

resource "aws_s3_bucket" "issuer" {
  bucket_prefix = "home-k3s-oidc-"
}

resource "aws_s3_bucket_public_access_block" "issuer" {
  bucket                  = aws_s3_bucket.issuer.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

resource "aws_s3_bucket_versioning" "issuer" {
  bucket = aws_s3_bucket.issuer.id
  versioning_configuration {
    status = "Enabled"
  }
}

resource "aws_s3_object" "document" {
  for_each      = local.documents
  bucket        = aws_s3_bucket.issuer.id
  key           = each.key
  content       = jsonencode(each.value)
  content_type  = "application/json"
  cache_control = "public, max-age=300"
  depends_on    = [aws_s3_bucket_versioning.issuer]
  lifecycle {
    precondition {
      condition = length(local.keys) > 0 && length(local.keys) <= 100 && length(distinct(local.keys[*].kid)) == length(local.keys) && alltrue([
        for k in local.keys : k.alg == "RS256" && k.use == "sig" && k.kty == "RSA" && k.n != "" && k.e != "" && k.kid != ""
      ])
      error_message = "Expected 1-100 RSA signing keys with unique key IDs."
    }
  }
}

resource "aws_cloudfront_origin_access_control" "issuer" {
  name                              = local.host
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

resource "aws_cloudfront_distribution" "issuer" {
  enabled         = true
  aliases         = [local.host]
  is_ipv6_enabled = true
  origin {
    domain_name              = aws_s3_bucket.issuer.bucket_regional_domain_name
    origin_id                = "discovery"
    origin_access_control_id = aws_cloudfront_origin_access_control.issuer.id
  }
  default_cache_behavior {
    target_origin_id       = "discovery"
    viewer_protocol_policy = "https-only"
    allowed_methods        = ["GET", "HEAD"]
    cached_methods         = ["GET", "HEAD"]
    cache_policy_id        = data.aws_cloudfront_cache_policy.optimized.id
  }
  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }
  viewer_certificate {
    acm_certificate_arn      = aws_acm_certificate_validation.issuer.certificate_arn
    ssl_support_method       = "sni-only"
    minimum_protocol_version = "TLSv1.2_2021"
  }
}

resource "aws_s3_bucket_policy" "issuer" {
  bucket = aws_s3_bucket.issuer.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Effect    = "Allow"
      Principal = { Service = "cloudfront.amazonaws.com" }
      Action    = "s3:GetObject"
      Resource  = [for path in keys(local.documents) : "${aws_s3_bucket.issuer.arn}/${path}"]
      Condition = { StringEquals = { "AWS:SourceArn" = aws_cloudfront_distribution.issuer.arn } }
    }]
  })
  depends_on = [aws_s3_bucket_public_access_block.issuer]
}

resource "aws_route53_record" "issuer" {
  for_each = toset(["A", "AAAA"])
  zone_id  = data.aws_route53_zone.public.zone_id
  name     = local.host
  type     = each.key
  alias {
    name                   = aws_cloudfront_distribution.issuer.domain_name
    zone_id                = aws_cloudfront_distribution.issuer.hosted_zone_id
    evaluate_target_health = false
  }
  depends_on = [aws_s3_bucket_policy.issuer, aws_s3_object.document]
}
