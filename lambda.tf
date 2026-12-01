# Prayer-letter signup: the form POSTs to /api/subscribe on the site, CloudFront
# forwards it to this Lambda (via its Function URL), and the Lambda emails the
# notification through SES - the same thing WPForms did.

resource "random_password" "origin_secret" {
  length  = 40
  special = false
}

data "archive_file" "signup" {
  type        = "zip"
  source_file = "${path.module}/lambda/signup.py"
  output_path = "${path.module}/.build/signup.zip"
}

data "aws_iam_policy_document" "lambda_assume" {
  statement {
    actions = ["sts:AssumeRole"]
    principals {
      type        = "Service"
      identifiers = ["lambda.amazonaws.com"]
    }
  }
}

resource "aws_iam_role" "signup" {
  name               = "222commission-signup"
  assume_role_policy = data.aws_iam_policy_document.lambda_assume.json
  tags               = local.default_tags
}

data "aws_iam_policy_document" "signup" {
  statement {
    actions   = ["ses:SendEmail"]
    resources = ["arn:aws:ses:us-east-1:${data.aws_caller_identity.current.account_id}:identity/${local.domain}"]
  }

  statement {
    actions   = ["logs:CreateLogStream", "logs:PutLogEvents"]
    resources = ["${aws_cloudwatch_log_group.signup.arn}:*"]
  }
}

resource "aws_iam_role_policy" "signup" {
  name   = "send-signup-email"
  role   = aws_iam_role.signup.id
  policy = data.aws_iam_policy_document.signup.json
}

resource "aws_cloudwatch_log_group" "signup" {
  name              = "/aws/lambda/222commission-signup"
  retention_in_days = 30
  tags              = local.default_tags
}

resource "aws_lambda_function" "signup" {
  function_name    = "222commission-signup"
  role             = aws_iam_role.signup.arn
  runtime          = "python3.13"
  handler          = "signup.handler"
  filename         = data.archive_file.signup.output_path
  source_code_hash = data.archive_file.signup.output_base64sha256
  timeout          = 10
  memory_size      = 128

  # One request at a time; a second simultaneous submit gets a 429 and the page
  # asks the visitor to try again in 5 minutes. Also keeps the in-memory daily
  # send cap (DAILY_CAP) on a single instance.
  reserved_concurrent_executions = 1

  environment {
    variables = {
      RECIPIENTS    = join(",", var.notify_recipients)
      FROM_ADDRESS  = var.notify_from
      ORIGIN_SECRET = random_password.origin_secret.result
      DAILY_CAP     = "50"
    }
  }

  # JSON format is required to set log levels. system_log_level = "WARN" drops
  # Lambda's automatic START/END/REPORT lines (3 per run), so a flood of calls
  # (e.g. straight to the Function URL, which bypasses CloudFront and WAF)
  # writes almost no logs: the 403 path prints nothing. Timeouts and crashes
  # are still logged. The handler's own print() lines (signup sent, NOT SENT,
  # cap reached) are plain stdout and are always kept.
  logging_config {
    log_format            = "JSON"
    application_log_level = "INFO"
    system_log_level      = "WARN"
    log_group             = aws_cloudwatch_log_group.signup.name
  }

  tags = local.default_tags
}

resource "aws_lambda_function_url" "signup" {
  function_name      = aws_lambda_function.signup.function_name
  authorization_type = "NONE" # protected by the CloudFront secret header instead
}

# Since Oct 2025 a public Function URL needs BOTH permissions below; the second
# is limited to calls that arrive through the Function URL.
resource "aws_lambda_permission" "url_public" {
  statement_id           = "FunctionURLAllowPublicAccess"
  action                 = "lambda:InvokeFunctionUrl"
  function_name          = aws_lambda_function.signup.function_name
  principal              = "*"
  function_url_auth_type = "NONE"
}

resource "aws_lambda_permission" "url_invoke" {
  statement_id             = "FunctionURLAllowInvokeAction"
  action                   = "lambda:InvokeFunction"
  function_name            = aws_lambda_function.signup.function_name
  principal                = "*"
  invoked_via_function_url = true
}
