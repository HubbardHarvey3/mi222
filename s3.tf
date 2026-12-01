resource "aws_s3_bucket" "site" {
  bucket = local.domain
  tags   = local.default_tags
}

resource "aws_s3_bucket_public_access_block" "site" {
  bucket                  = aws_s3_bucket.site.id
  block_public_acls       = true
  block_public_policy     = true
  ignore_public_acls      = true
  restrict_public_buckets = true
}

data "aws_iam_policy_document" "s3_policy" {
  statement {
    actions   = ["s3:GetObject"]
    resources = ["${aws_s3_bucket.site.arn}/*"]

    principals {
      type        = "Service"
      identifiers = ["cloudfront.amazonaws.com"]
    }

    condition {
      test     = "StringEquals"
      variable = "AWS:SourceArn"
      values   = [aws_cloudfront_distribution.site.arn]
    }
  }
}

resource "aws_s3_bucket_policy" "oac_readonly" {
  bucket = aws_s3_bucket.site.id
  policy = data.aws_iam_policy_document.s3_policy.json
}

# --- Site content: everything under ./site is uploaded on apply ---

locals {
  site_dir = "${path.module}/site"

  mime_types = {
    html = "text/html; charset=utf-8"
    css  = "text/css; charset=utf-8"
    js   = "text/javascript; charset=utf-8"
    png  = "image/png"
    jpg  = "image/jpeg"
    jpeg = "image/jpeg"
    webp = "image/webp"
    svg  = "image/svg+xml"
    ico  = "image/x-icon"
    pdf  = "application/pdf"
    txt  = "text/plain; charset=utf-8"
    xml  = "application/xml"
  }

  site_files = fileset(local.site_dir, "**")
}

resource "aws_s3_object" "site" {
  for_each = local.site_files

  bucket       = aws_s3_bucket.site.id
  key          = each.value
  source       = "${local.site_dir}/${each.value}"
  etag         = filemd5("${local.site_dir}/${each.value}")
  content_type = lookup(local.mime_types, lower(regex("[^.]+$", each.value)), "application/octet-stream")

  # HTML/CSS/JS revalidate quickly so edits show up; images and letters cache for a day.
  cache_control = can(regex("\\.(html|css|js)$", each.value)) ? "public, max-age=300" : "public, max-age=86400"

  tags = local.default_tags
}
