# Task 5 -- health signal for the deployed application.
#
# Signal: a Route 53 health check that requests /healthz on the NodePort
# every 30 s from several AWS locations. Route 53 publishes the result as
# AWS/Route53 HealthCheckStatus (1 = healthy, 0 = unhealthy) once a minute,
# in us-east-1 only, so the alarm period is 60 s.

resource "aws_route53_health_check" "app" {
  fqdn              = var.app_health_check_fqdn
  port              = var.node_port
  type              = "HTTP"
  resource_path     = "/healthz"
  request_interval  = 30
  failure_threshold = 3

  tags = merge(local.common_tags, {
    Name = "${var.project}-healthz"
  })
}

# Customer-managed key so the alarm topic is encrypted (tfsec
# aws-sns-enable-topic-encryption / aws-sns-topic-encryption-use-cmk), with a
# policy that lets CloudWatch publish to the encrypted topic.
resource "aws_kms_key" "alerts" {
  description         = "${var.project} alarm topic encryption"
  enable_key_rotation = true

  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Sid       = "AccountAdmin"
        Effect    = "Allow"
        Principal = { AWS = "arn:aws:iam::${data.aws_caller_identity.current.account_id}:root" }
        Action    = "kms:*"
        Resource  = "*"
      },
      {
        Sid       = "AllowCloudWatchAlarms"
        Effect    = "Allow"
        Principal = { Service = "cloudwatch.amazonaws.com" }
        Action    = ["kms:Decrypt", "kms:GenerateDataKey*"]
        Resource  = "*"
      }
    ]
  })

  tags = local.common_tags
}

resource "aws_sns_topic" "alerts" {
  name              = "${var.project}-alerts"
  kms_master_key_id = aws_kms_key.alerts.arn

  tags = local.common_tags
}

resource "aws_sns_topic_subscription" "email" {
  count     = var.alarm_email == "" ? 0 : 1
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alarm_email
}

resource "aws_cloudwatch_metric_alarm" "app_unhealthy" {
  alarm_name        = "${var.project}-healthz-failing"
  alarm_description = "acs730-web /healthz on the NodePort has been failing for 2 of the last 3 minutes."

  namespace   = "AWS/Route53"
  metric_name = "HealthCheckStatus"
  dimensions = {
    HealthCheckId = aws_route53_health_check.app.id
  }

  statistic           = "Minimum"
  period              = 60 # Route 53 publishes HealthCheckStatus every minute
  evaluation_periods  = 3
  datapoints_to_alarm = 2
  comparison_operator = "LessThanThreshold"
  threshold           = 1

  # No data means the checker cannot report on the app at all: treat as down.
  treat_missing_data = "breaching"

  alarm_actions = [aws_sns_topic.alerts.arn]
  ok_actions    = [aws_sns_topic.alerts.arn]

  tags = local.common_tags
}

output "alerts_topic_arn" {
  description = "SNS topic the health alarm notifies."
  value       = aws_sns_topic.alerts.arn
}
