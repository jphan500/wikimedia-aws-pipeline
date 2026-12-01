# alerts.tf: how the pipeline tells me it is unhealthy. An SNS topic emails me; metric filters
# turn the Lambdas' JSON log lines into custom metrics; four alarms watch for the failures that
# matter; a small dashboard shows pipeline health at a glance.

resource "aws_sns_topic" "alerts" {
  name = "${var.project}-alerts"
}

# AWS emails a confirmation link after the first apply. Click it, or no alerts arrive.
resource "aws_sns_topic_subscription" "email" {
  topic_arn = aws_sns_topic.alerts.arn
  protocol  = "email"
  endpoint  = var.alert_email
}

# ---- Log-derived metrics (the Lambdas log one JSON line per run) ----

resource "aws_cloudwatch_log_metric_filter" "events_ingested" {
  name           = "events-ingested"
  log_group_name = aws_cloudwatch_log_group.ingest.name
  pattern        = "{ $.events = * }"

  metric_transformation {
    name      = "EventsIngested"
    namespace = "WikiPipeline"
    value     = "$.events"
  }
}

resource "aws_cloudwatch_log_metric_filter" "silver_rows" {
  name           = "silver-rows"
  log_group_name = aws_cloudwatch_log_group.process.name
  pattern        = "{ $.silver = * }"

  metric_transformation {
    name      = "SilverRows"
    namespace = "WikiPipeline"
    value     = "$.silver"
  }
}

resource "aws_cloudwatch_log_metric_filter" "quarantined" {
  name           = "quarantined-records"
  log_group_name = aws_cloudwatch_log_group.process.name
  pattern        = "{ $.quarantined = * }"

  metric_transformation {
    name      = "QuarantinedRecords"
    namespace = "WikiPipeline"
    value     = "$.quarantined"
  }
}

# ---- Alarms ----

# Silence is the failure that produces no errors, so this alarm treats "no data" as a breach.
resource "aws_cloudwatch_metric_alarm" "ingest_no_data" {
  alarm_name          = "${var.project}-ingest-no-data"
  alarm_description   = "Fewer than 20 raw events ingested in 30 minutes: stream, schedule or Lambda is down."
  namespace           = "WikiPipeline"
  metric_name         = "EventsIngested"
  statistic           = "Sum"
  period              = 1800
  evaluation_periods  = 1
  threshold           = 20
  comparison_operator = "LessThanThreshold"
  treat_missing_data  = "breaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  #  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "ingest_errors" {
  alarm_name          = "${var.project}-ingest-errors"
  alarm_description   = "The ingest Lambda failed 3 or more times in 15 minutes."
  namespace           = "AWS/Lambda"
  metric_name         = "Errors"
  dimensions          = { FunctionName = aws_lambda_function.ingest.function_name }
  statistic           = "Sum"
  period              = 900
  evaluation_periods  = 1
  threshold           = 3
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  #  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "process_dlq_not_empty" {
  alarm_name          = "${var.project}-process-dlq-not-empty"
  alarm_description   = "A raw batch failed processing after retries and is waiting in the dead-letter queue."
  namespace           = "AWS/SQS"
  metric_name         = "ApproximateNumberOfMessagesVisible"
  dimensions          = { QueueName = aws_sqs_queue.process_dlq.name }
  statistic           = "Maximum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 1
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  #  ok_actions          = [aws_sns_topic.alerts.arn]
}

resource "aws_cloudwatch_metric_alarm" "quarantine_spike" {
  alarm_name          = "${var.project}-quarantine-spike"
  alarm_description   = "10 or more records quarantined in 5 minutes: likely schema drift or a bad upstream change."
  namespace           = "WikiPipeline"
  metric_name         = "QuarantinedRecords"
  statistic           = "Sum"
  period              = 300
  evaluation_periods  = 1
  threshold           = 10
  comparison_operator = "GreaterThanOrEqualToThreshold"
  treat_missing_data  = "notBreaching"
  alarm_actions       = [aws_sns_topic.alerts.arn]
  #  ok_actions          = [aws_sns_topic.alerts.arn]
}

# ---- Dashboard ----

resource "aws_cloudwatch_dashboard" "pipeline" {
  dashboard_name = var.project

  dashboard_body = jsonencode({
    widgets = [
      {
        type   = "metric"
        x      = 0
        y      = 0
        width  = 12
        height = 6
        properties = {
          title   = "Raw events ingested (per 5 min)"
          region  = "us-east-2"
          stat    = "Sum"
          period  = 300
          metrics = [["WikiPipeline", "EventsIngested"]]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 0
        width  = 12
        height = 6
        properties = {
          title  = "Silver rows vs quarantined (per 5 min)"
          region = "us-east-2"
          stat   = "Sum"
          period = 300
          metrics = [
            ["WikiPipeline", "SilverRows"],
            ["WikiPipeline", "QuarantinedRecords"],
          ]
        }
      },
      {
        type   = "metric"
        x      = 0
        y      = 6
        width  = 12
        height = 6
        properties = {
          title  = "Lambda errors"
          region = "us-east-2"
          stat   = "Sum"
          period = 300
          metrics = [
            ["AWS/Lambda", "Errors", "FunctionName", aws_lambda_function.ingest.function_name],
            ["AWS/Lambda", "Errors", "FunctionName", aws_lambda_function.process.function_name],
          ]
        }
      },
      {
        type   = "metric"
        x      = 12
        y      = 6
        width  = 12
        height = 6
        properties = {
          title   = "Dead-letter queue depth"
          region  = "us-east-2"
          stat    = "Maximum"
          period  = 300
          metrics = [["AWS/SQS", "ApproximateNumberOfMessagesVisible", "QueueName", aws_sqs_queue.process_dlq.name]]
        }
      },
    ]
  })
}