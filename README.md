# 222commission.org

Static website for the Hernandez family's mission to Guatemala, hosted on AWS and managed with Terraform. It replaced a WordPress site in December 2026.

## AWS services

| Service | Used for |
|---|---|
| **Amazon CloudFront** | Serves the site over HTTPS for `www.222commission.org` (the apex redirects to www). On the flat-rate Free plan, set up in the console |
| **CloudFront Functions** | Apex → www redirect, and `/page/` → `/page/index.html` |
| **AWS WAF** | Web ACL attached by the Free plan (managed via the console, not Terraform) |
| **Amazon S3** | Private bucket holding the site files, readable only by CloudFront (Origin Access Control) |
| **AWS Lambda** (Function URL) | Prayer-letter signup form at `/api/subscribe`, reached only through CloudFront |
| **Amazon SES** | Emails each signup to the ministry |
| **Amazon Route 53** | DNS zone and domain registration |
| **AWS Certificate Manager** | TLS certificate for the apex and www |
| **Amazon CloudWatch Logs** | Signup Lambda logs, kept 30 days |
| **AWS IAM** | Lambda role, limited to sending email from this domain and writing its logs |

Traffic alarms for the distribution live in a separate Terraform stack.

## Layout

| Path | Contents |
|---|---|
| `site/` | The static site (HTML, CSS, JS, images, prayer-letter PDFs) |
| `functions/index-rewrite.js` | CloudFront Function |
| `lambda/signup.py` | Signup form handler: honeypot, spam filter, validation, daily send cap |
| `tests/` | Lambda tests (no AWS calls) |
| `*.tf` | Terraform: `s3.tf`, `cf.tf`, `lambda.tf`, `dns.tf`, `main.tf` |

## Setup

1. Copy `terraform.tfvars.example` to `terraform.tfvars` and set the notification recipients. This file is not committed.
2. `terraform init` (state is kept in an S3 backend; see `main.tf`).

## Common tasks

- **Preview locally:** `python3 -m http.server 8222 --directory site`, then open http://127.0.0.1:8222/ (the signup form only works when deployed).
- **Add a prayer letter:** put the file in `site/letters/`, add an entry to `site/prayer-letters/index.html`, then deploy.
- **Deploy:** `terraform plan -out=tfplan`, review, then `terraform apply tfplan`. Only changed files are uploaded.
- **Run tests:** `python3 -m unittest discover -s tests -v`

Do not let Terraform change the distribution's `web_acl_id` or `price_class`: both are managed by the CloudFront Free plan.
