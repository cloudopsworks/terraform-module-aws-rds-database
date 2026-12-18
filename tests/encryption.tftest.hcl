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
    defaults = { arn = "arn:aws:kms:eu-west-2:123456789012:key/a2176491-6240-42f4-bc4d-72994db84a0e" }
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

# Storage, CloudWatch Logs and Performance Insights encryption: no encryption, the module owned
# key, the AWS managed aws/rds key and customer managed keys by id or alias

run "unencrypted" {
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
    }
  }

  assert {
    condition     = !local.encryption_enabled && length(aws_kms_key.this) == 0
    error_message = "No key is created without encryption"
  }
  assert {
    condition     = length(data.aws_kms_key.this) == 0 && length(data.aws_kms_alias.this) == 0
    error_message = "No key is looked up without encryption"
  }
}

run "module_managed_key" {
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
      storage = {
        encryption = {
          enabled         = true
          deletion_window = 7
          rotation_period = 180
          multi_region    = true
        }
      }
    }
  }

  assert {
    condition     = local.create_kms_key && length(aws_kms_key.this) == 1
    error_message = "The module must create its own key when no key is supplied"
  }
  assert {
    condition     = aws_kms_alias.this[0].name == "alias/rds-db-app-qa-unit-dev-001-euwe2-key"
    error_message = "Unexpected alias ${aws_kms_alias.this[0].name}"
  }
  assert {
    condition     = aws_kms_key.this[0].deletion_window_in_days == 7 && aws_kms_key.this[0].rotation_period_in_days == 180 && aws_kms_key.this[0].multi_region
    error_message = "Key settings must follow storage.encryption"
  }
  assert {
    condition     = aws_kms_key.this[0].enable_key_rotation
    error_message = "Key rotation must be enabled by default"
  }
}

run "aws_managed_rds_key" {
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
      encryption = {
        enabled       = true
        kms_key_alias = "aws/rds"
      }
    }
  }

  assert {
    condition     = data.aws_kms_alias.this[0].name == "alias/aws/rds"
    error_message = "The aws/rds alias must be normalised to alias/aws/rds"
  }
  assert {
    condition     = length(aws_kms_key.this) == 0 && length(data.aws_kms_key.this) == 0
    error_message = "No key is created or looked up by id when an alias is supplied"
  }
}

run "customer_managed_key_by_id" {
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
      encryption = {
        enabled       = true
        kms_key_id    = "arn:aws:kms:eu-west-2:123456789012:key/a2176491-6240-42f4-bc4d-72994db84a0e"
        kms_key_alias = "ignored-when-id-is-set"
      }
    }
  }

  assert {
    condition     = data.aws_kms_key.this[0].key_id == "arn:aws:kms:eu-west-2:123456789012:key/a2176491-6240-42f4-bc4d-72994db84a0e"
    error_message = "The customer managed key must be looked up by id"
  }
  assert {
    condition     = length(data.aws_kms_alias.this) == 0 && length(aws_kms_key.this) == 0
    error_message = "The key id takes precedence over the alias and no key is created"
  }
}

run "customer_managed_key_by_alias_with_service_keys" {
  command = plan

  variables {
    settings = {
      name_prefix          = "app"
      engine_type          = "sqlserver-se"
      engine_version       = "16.00.4140.3.v1"
      family               = "sqlserver-se-16.0"
      major_engine_version = "16.00"
      instance_size        = "db.m6i.xlarge"
      storage_size         = 100
      database_name        = null
      managed_password     = true
      storage = {
        encryption = {
          enabled       = true
          kms_key_alias = "alias/rds-storage"
        }
      }
      cloudwatch = {
        enabled       = true
        exported_logs = ["agent", "error"]
        kms_key_id    = "arn:aws:kms:eu-west-2:123456789012:key/734924db-64bd-48f4-a308-ae0c8b44e558"
      }
      performance_insights = {
        enabled       = true
        kms_key_alias = "rds-insights"
      }
    }
  }

  assert {
    condition     = data.aws_kms_alias.this[0].name == "alias/rds-storage"
    error_message = "storage.encryption.kms_key_alias must be used when the top level block is absent"
  }
  assert {
    condition     = data.aws_kms_key.cw[0].key_id == "arn:aws:kms:eu-west-2:123456789012:key/734924db-64bd-48f4-a308-ae0c8b44e558"
    error_message = "CloudWatch Logs must use its own key"
  }
  assert {
    condition     = data.aws_kms_alias.perf[0].name == "alias/rds-insights"
    error_message = "Performance Insights must use its own alias, with the alias/ prefix added"
  }
  assert {
    condition     = length(aws_kms_key.this) == 0
    error_message = "No module key is created when keys are supplied"
  }
}
