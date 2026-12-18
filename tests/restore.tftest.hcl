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

# Instances created from a snapshot carry the master password of the snapshot, so the module
# neither generates nor stores one unless AWS is asked to manage it

run "restore_snapshot_module_password" {
  command = plan

  variables {
    settings = {
      name_prefix                 = "app"
      engine_type                 = "postgres"
      engine_version              = "16.4"
      family                      = "postgres16"
      major_engine_version        = "16"
      instance_size               = "db.t4g.medium"
      storage_size                = 20
      restore_snapshot_identifier = "rds-db-app-snapshot-001"
    }
  }

  assert {
    condition     = local.snapshot_identifier == "rds-db-app-snapshot-001"
    error_message = "The snapshot identifier must be passed through"
  }
  assert {
    condition     = !local.generate_password && length(random_password.randompass) == 0
    error_message = "No password is generated when restoring from a snapshot"
  }
  assert {
    condition     = length(aws_secretsmanager_secret.rds) == 0
    error_message = "No module managed secret when restoring from a snapshot"
  }
  assert {
    condition     = output.rds_secrets_credentials == null && output.rds_secrets_credentials_arn == null
    error_message = "Secret outputs must be null when restoring from a snapshot"
  }
}

run "restore_recovery_alias" {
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
      recovery = {
        snapshot_identifier = "arn:aws:rds:eu-west-2:123456789012:snapshot:orders-001"
      }
    }
  }

  assert {
    condition     = local.snapshot_identifier == "arn:aws:rds:eu-west-2:123456789012:snapshot:orders-001"
    error_message = "recovery.snapshot_identifier must be honoured when restore_snapshot_identifier is not set"
  }
  assert {
    condition     = length(random_password.randompass) == 0
    error_message = "No password is generated when restoring from a snapshot"
  }
}

run "restore_snapshot_managed_password" {
  command = plan

  variables {
    settings = {
      name_prefix                 = "app"
      engine_type                 = "postgres"
      engine_version              = "16.4"
      family                      = "postgres16"
      major_engine_version        = "16"
      instance_size               = "db.t4g.medium"
      storage_size                = 20
      restore_snapshot_identifier = "rds-db-app-snapshot-001"
      managed_password            = true
      managed_password_rotation   = true
    }
  }

  assert {
    condition     = output.rds_secrets_credentials == "rds!db-00000000-1111-2222-3333-444444444444"
    error_message = "The restored instance must publish the AWS managed secret"
  }
  assert {
    condition     = module.this.db_instance_secretsmanager_secret_rotation_enabled == true
    error_message = "AWS managed rotation must be enabled on the restored instance"
  }
}
