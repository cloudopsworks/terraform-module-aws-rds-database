##
# (c) 2021-2026
#     Cloud Ops Works LLC - https://cloudops.works/
#     Find us on:
#       GitHub: https://github.com/cloudopsworks
#       WebSite: https://cloudops.works
#     Distributed Under Apache v2.0 License
#

# Plan only tests: CI has no cloud credentials, every provider is mocked.
# Each test file carries the same mock set, OpenTofu has no shared mock file support.
mock_provider "aws" {
  mock_data "aws_region" {
    defaults = { region = "eu-west-2" }
  }
  mock_data "aws_caller_identity" {
    defaults = { account_id = "123456789012" }
  }
  mock_data "aws_partition" {
    defaults = { partition = "aws" }
  }
  mock_data "aws_iam_policy_document" {
    defaults = { json = "{\"Version\":\"2012-10-17\",\"Statement\":[]}" }
  }
  mock_data "aws_kms_alias" {
    defaults = {
      target_key_arn = "arn:aws:kms:eu-west-2:123456789012:key/aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
      target_key_id  = "aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa"
    }
  }
  mock_data "aws_kms_key" {
    defaults = { arn = "arn:aws:kms:eu-west-2:123456789012:key/bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb" }
  }
  mock_data "aws_security_group" {
    defaults = {
      id          = "sg-0123456789abcdef0"
      arn         = "arn:aws:ec2:eu-west-2:123456789012:security-group/sg-0123456789abcdef0"
      description = "Allowed client security group"
    }
  }
  mock_data "aws_sns_topic" {
    defaults = { arn = "arn:aws:sns:eu-west-2:123456789012:rds-events" }
  }
  mock_data "aws_lambda_function" {
    defaults = { arn = "arn:aws:lambda:eu-west-2:123456789012:function:rds-rotator" }
  }
  mock_resource "aws_kms_key" {
    defaults = {
      arn    = "arn:aws:kms:eu-west-2:123456789012:key/cccccccc-cccc-cccc-cccc-cccccccccccc"
      key_id = "cccccccc-cccc-cccc-cccc-cccccccccccc"
    }
  }
  # RDS fills master_user_secret when it manages the master password. Runs that model an
  # existing instance being switched to managed_password override it back to an empty list
  mock_resource "aws_db_instance" {
    defaults = {
      master_user_secret = [{
        secret_arn    = "arn:aws:secretsmanager:eu-west-2:123456789012:secret:rds!db-00000000-1111-2222-3333-444444444444-AbC123"
        kms_key_id    = "arn:aws:kms:eu-west-2:123456789012:key/dddddddd-dddd-dddd-dddd-dddddddddddd"
        secret_status = "active"
      }]
    }
  }
  mock_resource "aws_secretsmanager_secret_rotation" {
    defaults = { rotation_enabled = true }
  }
}

mock_provider "random" {
  mock_resource "random_password" {
    defaults = { result = "MockPassw0rd-Value12" }
  }
}

mock_provider "time" {}

variables {
  org = {
    organization_name = "CloudOps Works"
    organization_unit = "QA"
    environment_type  = "dev"
    environment_name  = "Unit"
  }
  vpc = {
    vpc_id       = "vpc-0123456789abcdef0"
    subnet_group = "db-subnet-group"
  }
  security_groups = {
    create = true
  }
}

# Operator customisations: naming, network access, Hoop connection output, RDS events and
# AWS Backup tagging

run "custom_name_port_and_security_group" {
  command = plan

  variables {
    settings = {
      name                 = "orders-primary"
      name_prefix          = "unused"
      engine_type          = "postgres"
      engine_version       = "16.4"
      family               = "postgres16"
      major_engine_version = "16"
      instance_size        = "db.r6g.large"
      storage_size         = 100
      storage_max_size     = 500
      port                 = 6432
      database_name        = "orders"
      master_username      = "orders_admin"
    }
    security_groups = {
      create                = true
      allow_cidrs           = ["10.20.0.0/16", "10.30.0.0/16"]
      allow_security_groups = ["app-clients"]
    }
  }

  assert {
    condition     = local.db_identifier == "orders-primary" && module.this.db_instance_identifier == "orders-primary"
    error_message = "settings.name must override the generated identifier"
  }
  assert {
    condition     = aws_security_group.this[0].name == "orders-primary-sg"
    error_message = "Unexpected security group name ${aws_security_group.this[0].name}"
  }
  assert {
    condition     = length(aws_vpc_security_group_ingress_rule.this_cidr) == 2 && aws_vpc_security_group_ingress_rule.this_cidr["10.20.0.0/16"].from_port == 6432
    error_message = "One ingress rule per CIDR on the database port is expected"
  }
  assert {
    condition     = aws_vpc_security_group_ingress_rule.this_sg["app-clients"].referenced_security_group_id == "sg-0123456789abcdef0"
    error_message = "Allowed security groups must be resolved by name"
  }
  assert {
    condition     = output.rds_secrets_credentials == "/qa/unit/dev/postgres/orders-primary/orders/master-rds-credentials"
    error_message = "Unexpected secret name ${output.rds_secrets_credentials}"
  }
  assert {
    condition     = jsondecode(aws_secretsmanager_secret_version.rds[0].secret_string).port == 6432
    error_message = "The stored credentials must carry the custom port"
  }
}

run "existing_security_group" {
  command = plan

  variables {
    settings = {
      name_prefix          = "app"
      engine_type          = "mysql"
      engine_version       = "8.0.39"
      family               = "mysql8.0"
      major_engine_version = "8.0"
      instance_size        = "db.t4g.medium"
      storage_size         = 20
    }
    security_groups = {
      create = false
      name   = "shared-rds-sg"
    }
  }

  assert {
    condition     = length(aws_security_group.this) == 0 && data.aws_security_group.this[0].name == "shared-rds-sg"
    error_message = "An existing security group must be looked up by name instead of creating one"
  }
  assert {
    condition     = output.rds_security_group_ids == ["sg-0123456789abcdef0"]
    error_message = "The existing security group must be attached"
  }
}

run "hoop_community_module_password" {
  command = plan

  variables {
    settings = {
      name_prefix          = "app"
      engine_type          = "postgres"
      engine_version       = "16.4"
      family               = "postgres16"
      major_engine_version = "16"
      instance_size        = "db.t4g.medium"
      storage_size         = 20
      hoop = {
        enabled        = true
        agent_id       = "00000000-0000-0000-0000-000000000000"
        access_control = ["dba"]
      }
    }
  }

  assert {
    condition     = output.hoop_connections.owner.subtype == "postgres" && output.hoop_connections.owner.name == "rds-db-app-qa-unit-dev-001-euwe2-ow"
    error_message = "Unexpected Hoop connection identity"
  }
  assert {
    condition     = output.hoop_connections.owner.secrets["envvar:PASS"] == "_aws:/qa/unit/dev/postgres/rds-db-app-qa-unit-dev-001-euwe2/cluster_db/master-rds-credentials:password"
    error_message = "Community Hoop must reference the module managed secret with the _aws: prefix"
  }
}

run "hoop_enterprise_managed_password" {
  command = plan

  variables {
    settings = {
      name_prefix          = "app"
      engine_type          = "mysql"
      engine_version       = "8.0.39"
      family               = "mysql8.0"
      major_engine_version = "8.0"
      instance_size        = "db.t4g.medium"
      storage_size         = 20
      managed_password     = true
      hoop = {
        enabled   = true
        agent_id  = "00000000-0000-0000-0000-000000000000"
        community = false
      }
    }
  }

  assert {
    condition     = output.hoop_connections.owner.subtype == "mysql"
    error_message = "MySQL must map to the mysql Hoop subtype"
  }
  assert {
    condition     = output.hoop_connections.owner.secrets["envvar:PASS"] == "_envs/aws#rds!db-00000000-1111-2222-3333-444444444444#password"
    error_message = "Enterprise Hoop must reference the AWS managed secret name with the _envs/aws# prefix"
  }
}

run "events_and_backup_tags" {
  command = plan

  variables {
    settings = {
      name_prefix          = "app"
      engine_type          = "postgres"
      engine_version       = "16.4"
      family               = "postgres16"
      major_engine_version = "16"
      instance_size        = "db.t4g.medium"
      storage_size         = 20
      backup = {
        enabled          = true
        schedule         = "weekly"
        retention_period = 14
      }
      events = {
        enabled        = true
        sns_topic_name = "rds-events"
        categories     = ["failure", "maintenance"]
      }
    }
  }

  assert {
    condition     = length(local.backup_tags) == 2 && local.backup_tags["aws-backup"] == "true" && local.backup_tags["aws-backup-schedule"] == "weekly"
    error_message = "AWS Backup tags must follow backup.schedule"
  }
  assert {
    condition     = aws_db_event_subscription.events[0].sns_topic == "arn:aws:sns:eu-west-2:123456789012:rds-events"
    error_message = "The SNS topic must be resolved by name"
  }
  assert {
    condition     = toset(aws_db_event_subscription.events[0].event_categories) == toset(["failure", "maintenance"])
    error_message = "Event categories must follow events.categories"
  }
}

run "events_by_topic_arn_without_backup" {
  command = plan

  variables {
    settings = {
      name_prefix          = "app"
      engine_type          = "mysql"
      engine_version       = "8.0.39"
      family               = "mysql8.0"
      major_engine_version = "8.0"
      instance_size        = "db.t4g.medium"
      storage_size         = 20
      events = {
        enabled       = true
        sns_topic_arn = "arn:aws:sns:eu-west-2:123456789012:shared-events"
      }
    }
  }

  assert {
    condition     = length(data.aws_sns_topic.events) == 0 && aws_db_event_subscription.events[0].sns_topic == "arn:aws:sns:eu-west-2:123456789012:shared-events"
    error_message = "A supplied topic ARN must be used without a lookup"
  }
  assert {
    condition     = length(local.backup_tags) == 0
    error_message = "No AWS Backup tags without backup.enabled"
  }
}
