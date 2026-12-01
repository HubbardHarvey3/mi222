locals {
  s3_origin_id  = "commissionS3"
  api_origin_id = "commissionSignupLambda"
  # Function URL looks like https://abc123.lambda-url.us-east-1.on.aws/
  api_origin_domain = regex("^https://([^/]+)/?$", aws_lambda_function_url.signup.function_url)[0]
}

data "aws_cloudfront_cache_policy" "optimized" {
  name = "Managed-CachingOptimized"
}

data "aws_cloudfront_cache_policy" "disabled" {
  name = "Managed-CachingDisabled"
}

data "aws_cloudfront_origin_request_policy" "all_viewer_except_host" {
  name = "Managed-AllViewerExceptHostHeader"
}

data "aws_cloudfront_response_headers_policy" "security" {
  name = "Managed-SecurityHeadersPolicy"
}

resource "aws_cloudfront_origin_access_control" "site" {
  name                              = "222commission_oac"
  description                       = "OAC for 222commission.org"
  origin_access_control_origin_type = "s3"
  signing_behavior                  = "always"
  signing_protocol                  = "sigv4"
}

resource "aws_cloudfront_function" "index_rewrite" {
  name    = "222commission-index-rewrite"
  runtime = "cloudfront-js-2.0"
  comment = "Apex->www redirect, directory index rewrite"
  publish = true
  code    = file("${path.module}/functions/index-rewrite.js")
}

resource "aws_cloudfront_distribution" "site" {
  origin {
    domain_name              = aws_s3_bucket.site.bucket_regional_domain_name
    origin_access_control_id = aws_cloudfront_origin_access_control.site.id
    origin_id                = local.s3_origin_id
  }

  # Signup form handler. CloudFront adds a secret header the Lambda checks,
  # so calls straight to the Function URL are rejected.
  origin {
    domain_name = local.api_origin_domain
    origin_id   = local.api_origin_id

    custom_origin_config {
      http_port              = 80
      https_port             = 443
      origin_protocol_policy = "https-only"
      origin_ssl_protocols   = ["TLSv1.2"]
    }

    custom_header {
      name  = "x-origin-verify"
      value = random_password.origin_secret.result
    }
  }

  enabled             = true
  is_ipv6_enabled     = true
  http_version        = "http2and3"
  default_root_object = "index.html"
  comment             = "222 Commission - Hernandez Family"

  aliases = [local.domain, local.canonical]

  ordered_cache_behavior {
    path_pattern             = "/api/*"
    allowed_methods          = ["DELETE", "GET", "HEAD", "OPTIONS", "PATCH", "POST", "PUT"]
    cached_methods           = ["HEAD", "GET"]
    target_origin_id         = local.api_origin_id
    viewer_protocol_policy   = "https-only"
    compress                 = true
    cache_policy_id          = data.aws_cloudfront_cache_policy.disabled.id
    origin_request_policy_id = data.aws_cloudfront_origin_request_policy.all_viewer_except_host.id
  }

  default_cache_behavior {
    allowed_methods            = ["HEAD", "GET"]
    cached_methods             = ["HEAD", "GET"]
    target_origin_id           = local.s3_origin_id
    viewer_protocol_policy     = "redirect-to-https"
    compress                   = true
    cache_policy_id            = data.aws_cloudfront_cache_policy.optimized.id
    response_headers_policy_id = data.aws_cloudfront_response_headers_policy.security.id

    function_association {
      event_type   = "viewer-request"
      function_arn = aws_cloudfront_function.index_rewrite.arn
    }
  }

  # Missing objects come back from S3 as 403 (no ListBucket); show the 404 page.
  custom_error_response {
    error_code            = 403
    response_code         = 404
    response_page_path    = "/404.html"
    error_caching_min_ttl = 60
  }

  custom_error_response {
    error_code            = 404
    response_code         = 404
    response_page_path    = "/404.html"
    error_caching_min_ttl = 60
  }

  # The flat-rate Free plan (since 2026-12-01) uses all edge locations at no
  # extra cost and set this to PriceClass_All itself. If the distribution ever
  # goes back to pay-as-you-go, PriceClass_100 is the cheaper choice.
  price_class = "PriceClass_All"

  # No geo restriction: supporters and family are in Guatemala and elsewhere.
  restrictions {
    geo_restriction {
      restriction_type = "none"
    }
  }

  tags = local.default_tags

  viewer_certificate {
    minimum_protocol_version = "TLSv1.2_2021"
    acm_certificate_arn      = aws_acm_certificate_validation.site.certificate_arn
    ssl_support_method       = "sni-only"
  }

  # If this distribution is later moved to a CloudFront flat-rate plan in the
  # console, the plan attaches a WAF web ACL that can't be removed. Ignoring it
  # keeps future applies from trying (and failing) to detach it.
  lifecycle {
    ignore_changes = [web_acl_id]
  }
}

output "cloudfront_domain" {
  description = "Test the site here before the nameserver switch finishes propagating"
  value       = "https://${aws_cloudfront_distribution.site.domain_name}"
}

output "cloudfront_distribution_id" {
  value = aws_cloudfront_distribution.site.id
}
