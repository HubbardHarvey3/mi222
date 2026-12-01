resource "aws_route53_zone" "site" {
  name = local.domain
  tags = local.default_tags
}

# --- Website ---

resource "aws_route53_record" "site" {
  for_each = {
    for pair in setproduct([local.domain, local.canonical], ["A", "AAAA"]) :
    "${pair[0]}-${pair[1]}" => { name = pair[0], type = pair[1] }
  }

  zone_id = aws_route53_zone.site.zone_id
  name    = each.value.name
  type    = each.value.type

  alias {
    name                   = aws_cloudfront_distribution.site.domain_name
    zone_id                = aws_cloudfront_distribution.site.hosted_zone_id
    evaluate_target_health = false
  }
}

# --- SES (copied from the Lightsail DNS zone; the form's emails depend on these) ---

locals {
  ses_dkim_tokens = [
    "dydg6m765m4o2js2gs2u3w7e4tve6yxi",
    "2wna2usdvjwrtwil6gktcx7l4ef3zd56",
    "txrznxvttm5m47mqcmwvqutmekttayhk",
  ]
}

resource "aws_route53_record" "ses_dkim" {
  for_each = toset(local.ses_dkim_tokens)

  zone_id = aws_route53_zone.site.zone_id
  name    = "${each.value}._domainkey.${local.domain}"
  type    = "CNAME"
  ttl     = 3600
  records = ["${each.value}.dkim.amazonses.com"]
}

resource "aws_route53_record" "ses_mail_from_mx" {
  zone_id = aws_route53_zone.site.zone_id
  name    = "mail.${local.domain}"
  type    = "MX"
  ttl     = 3600
  records = ["10 feedback-smtp.us-east-1.amazonses.com"]
}

resource "aws_route53_record" "ses_mail_from_spf" {
  zone_id = aws_route53_zone.site.zone_id
  name    = "mail.${local.domain}"
  type    = "TXT"
  ttl     = 3600
  records = ["v=spf1 include:amazonses.com ~all"]
}

resource "aws_route53_record" "dmarc" {
  zone_id = aws_route53_zone.site.zone_id
  name    = "_dmarc.${local.domain}"
  type    = "TXT"
  ttl     = 3600
  records = ["v=DMARC1;p=reject;rua=mailto:hcubedcoder@gmail.com"]
}

# --- Certificate (must be us-east-1 for CloudFront; provider already is) ---

resource "aws_acm_certificate" "site" {
  domain_name               = local.domain
  subject_alternative_names = [local.canonical]
  validation_method         = "DNS"
  tags                      = local.default_tags

  lifecycle {
    create_before_destroy = true
  }
}

locals {
  cert_validation = {
    for dvo in aws_acm_certificate.site.domain_validation_options : dvo.domain_name => {
      name   = dvo.resource_record_name
      record = dvo.resource_record_value
      type   = dvo.resource_record_type
    }
  }
}

# In the new zone: validates the certificate once the nameservers switch, and
# keeps renewals working afterwards.
resource "aws_route53_record" "cert_validation" {
  for_each = local.cert_validation

  allow_overwrite = true
  name            = each.value.name
  records         = [each.value.record]
  ttl             = 60
  type            = each.value.type
  zone_id         = aws_route53_zone.site.zone_id
}

resource "aws_acm_certificate_validation" "site" {
  certificate_arn         = aws_acm_certificate.site.arn
  validation_record_fqdns = [for r in aws_route53_record.cert_validation : r.fqdn]

  timeouts {
    create = "2h"
  }
}

# Point the registered domain at the new Route 53 zone. This happens EARLY in
# the apply, right after the zone has the SES and certificate-validation
# records, because the certificate can only validate once the new zone is live
# (nothing is added to the Lightsail zone). The website is unreachable from
# here until CloudFront and the www/apex alias records exist (~15-30 min,
# accepted). Email (SES DKIM/MAIL FROM/DMARC) keeps working throughout.
# (Adopts the existing registration; destroying this never deletes the domain.)
resource "aws_route53domains_registered_domain" "site" {
  domain_name = local.domain

  dynamic "name_server" {
    for_each = aws_route53_zone.site.name_servers
    content {
      name = name_server.value
    }
  }

  tags = local.default_tags

  depends_on = [
    aws_route53_record.cert_validation,
    aws_route53_record.ses_dkim,
    aws_route53_record.ses_mail_from_mx,
    aws_route53_record.ses_mail_from_spf,
    aws_route53_record.dmarc,
  ]
}

output "route53_name_servers" {
  value = aws_route53_zone.site.name_servers
}
