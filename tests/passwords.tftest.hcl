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

# Credential matrix: module generated password with and without a rotation lambda, AWS managed
# password with and without Secrets Manager rotation, and an existing instance switched to the
# AWS managed password

run "module_password_default_rotation" {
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
    condition     = local.generate_password && local.create_secret
    error_message = "The module must generate and store the password by default"
  }
  assert {
    condition     = time_rotating.randompass[0].rotation_days == 90
    error_message = "The generated password must be regenerated every 90 days by default"
  }
  assert {
    condition     = local.password_wo_version == parseint(substr(sha256("MockPassw0rd-Value12"), 0, 8), 16)
    error_message = "password_wo_version must be derived from the generated password"
  }
  assert {
    condition     = length(aws_secretsmanager_secret_rotation.user) == 0 && length(data.aws_lambda_function.rotation_function) == 0
    error_message = "No Secrets Manager rotation without a rotation lambda"
  }
  assert {
    condition     = module.this.db_instance_secretsmanager_secret_rotation_enabled == null
    error_message = "No AWS managed rotation is expected"
  }
  assert {
    condition     = jsondecode(aws_secretsmanager_secret_version.rds[0].secret_string).password == "MockPassw0rd-Value12"
    error_message = "The stored credentials must carry the generated password"
  }
}

run "module_password_lambda_rotation" {
  command = plan

  variables {
    settings = {
      name_prefix                = "app"
      engine_type                = "mysql"
      engine_version             = "8.0.39"
      family                     = "mysql8.0"
      major_engine_version       = "8.0"
      instance_size              = "db.t4g.medium"
      storage_size               = 20
      rotation_lambda_name       = "rds-rotator"
      password_rotation_period   = 30
      rotation_duration          = "2h"
      password_secret_kms_key_id = "alias/secrets"
    }
  }

  assert {
    condition     = data.aws_lambda_function.rotation_function[0].function_name == "rds-rotator"
    error_message = "The rotation lambda must be looked up by name"
  }
  assert {
    condition     = aws_secretsmanager_secret_rotation.user[0].rotation_rules[0].automatically_after_days == 30 && aws_secretsmanager_secret_rotation.user[0].rotation_rules[0].duration == "2h"
    error_message = "Rotation rules must follow password_rotation_period and rotation_duration"
  }
  assert {
    condition     = time_rotating.randompass[0].rotation_days == 30
    error_message = "The generated password must follow password_rotation_period"
  }
  assert {
    condition     = aws_secretsmanager_secret.rds[0].kms_key_id == "alias/secrets"
    error_message = "The module managed secret must use password_secret_kms_key_id"
  }
}

run "managed_password_without_rotation" {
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
      managed_password     = true
    }
  }

  assert {
    condition     = !local.generate_password && length(random_password.randompass) == 0 && length(time_rotating.randompass) == 0
    error_message = "No password is generated when AWS manages it"
  }
  assert {
    condition     = length(aws_secretsmanager_secret.rds) == 0 && length(aws_secretsmanager_secret_rotation.user) == 0
    error_message = "No module managed secret when AWS manages the password"
  }
  assert {
    condition     = local.password_wo_version == null
    error_message = "No write-only password version when AWS manages the password"
  }
  assert {
    condition     = output.rds_secrets_credentials == "rds!db-00000000-1111-2222-3333-444444444444"
    error_message = "The secret name must be the ARN resource segment without the random suffix"
  }
  assert {
    condition     = output.rds_secrets_credentials_arn == "arn:aws:secretsmanager:eu-west-2:123456789012:secret:rds!db-00000000-1111-2222-3333-444444444444-AbC123"
    error_message = "The secret ARN must be the RDS managed secret"
  }
  assert {
    condition     = module.this.db_instance_secretsmanager_secret_rotation_enabled == null
    error_message = "No rotation is expected"
  }
}

run "managed_password_with_rotation" {
  command = plan

  variables {
    settings = {
      name_prefix                = "app"
      engine_type                = "postgres"
      engine_version             = "16.4"
      family                     = "postgres16"
      major_engine_version       = "16"
      instance_size              = "db.t4g.medium"
      storage_size               = 20
      managed_password           = true
      managed_password_rotation  = true
      password_rotation_period   = 30
      password_secret_kms_key_id = "arn:aws:kms:eu-west-2:123456789012:key/dddddddd-dddd-dddd-dddd-dddddddddddd"
    }
  }

  assert {
    condition     = module.this.db_instance_secretsmanager_secret_rotation_enabled == true
    error_message = "AWS managed rotation must be enabled"
  }
  assert {
    condition     = output.rds_secrets_credentials == "rds!db-00000000-1111-2222-3333-444444444444"
    error_message = "Unexpected secret name ${output.rds_secrets_credentials}"
  }
}

# Phase 1 of enabling the AWS managed password on an existing instance. The provider plans
# master_user_secret from prior state, an empty list, until RDS creates the secret. The plan
# must succeed with null secret outputs instead of failing on a lookup without an ARN
run "managed_password_existing_instance_phase_1" {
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
      managed_password     = true
      hoop = {
        enabled  = true
        agent_id = "00000000-0000-0000-0000-000000000000"
      }
    }
  }

  override_resource {
    target = module.this.module.db_instance.aws_db_instance.this
    values = {
      master_user_secret = []
    }
  }

  assert {
    condition     = output.rds_secrets_credentials == null && output.rds_secrets_credentials_arn == null
    error_message = "Secret outputs must be null until RDS creates the secret"
  }
  assert {
    condition     = output.hoop_connections.owner.secrets["envvar:USER"] == "_aws::username"
    error_message = "Hoop references must degrade to an empty secret name until RDS creates the secret"
  }
}
