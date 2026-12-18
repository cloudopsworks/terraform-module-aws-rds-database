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

# One run per engine family on the default credentials path (module generated password stored
# in a module owned Secrets Manager secret), plus the AWS managed path where the engine needs it

run "postgresql" {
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
      port                 = 5432
    }
  }

  assert {
    condition     = local.db_identifier == "rds-db-app-qa-unit-dev-001-euwe2"
    error_message = "Unexpected identifier ${local.db_identifier}"
  }
  assert {
    condition     = module.this.db_instance_engine == "postgres" && module.this.db_instance_port == 5432
    error_message = "Engine or port not passed to the instance"
  }
  assert {
    condition     = local.default_exported_logs == ["postgresql", "upgrade"]
    error_message = "PostgreSQL must export the postgresql and upgrade logs by default"
  }
  assert {
    condition     = length(random_password.randompass) == 1 && length(aws_secretsmanager_secret.rds) == 1
    error_message = "The module must generate and store the password"
  }
  assert {
    condition     = output.rds_secrets_credentials == "/qa/unit/dev/postgres/rds-db-app-qa-unit-dev-001-euwe2/cluster_db/master-rds-credentials"
    error_message = "Unexpected secret name ${output.rds_secrets_credentials}"
  }
}

run "mysql" {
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
      port                 = 3306
      database_name        = "orders"
      master_username      = "dbadmin"
    }
  }

  assert {
    condition     = module.this.db_instance_engine == "mysql" && module.this.db_instance_port == 3306
    error_message = "Engine or port not passed to the instance"
  }
  assert {
    condition     = module.this.db_instance_username == "dbadmin"
    error_message = "Master username not passed to the instance"
  }
  assert {
    condition     = local.default_exported_logs == ["audit", "error"]
    error_message = "MySQL must export the audit and error logs by default"
  }
  assert {
    condition     = output.rds_secrets_credentials == "/qa/unit/dev/mysql/rds-db-app-qa-unit-dev-001-euwe2/orders/master-rds-credentials"
    error_message = "Unexpected secret name ${output.rds_secrets_credentials}"
  }
  assert {
    condition     = jsondecode(aws_secretsmanager_secret_version.rds[0].secret_string).username == "dbadmin"
    error_message = "The stored credentials must carry the master username"
  }
}

# SQL Server takes no initial database name, so database_name is null. The module managed
# secret is keyed on the database name, so SQL Server keeps its credentials in the AWS
# managed secret
run "mssql_managed_password" {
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
      port                 = 1433
      database_name        = null
      managed_password     = true
      cloudwatch = {
        enabled       = true
        exported_logs = ["agent", "error"]
      }
    }
  }

  assert {
    condition     = module.this.db_instance_engine == "sqlserver-se" && module.this.db_instance_port == 1433
    error_message = "Engine or port not passed to the instance"
  }
  assert {
    condition     = local.db_name == null && !local.create_secret
    error_message = "SQL Server must run without an initial database and without the module managed secret"
  }
  assert {
    condition     = length(random_password.randompass) == 0
    error_message = "No password is generated when AWS manages it"
  }
  assert {
    condition     = output.rds_secrets_credentials == "rds!db-00000000-1111-2222-3333-444444444444"
    error_message = "Unexpected secret name ${output.rds_secrets_credentials}"
  }
}

# Without managed_password and with a null database name the generated password is not stored
# by the module: this pins the current behaviour
run "mssql_module_password_without_database" {
  command = plan

  variables {
    settings = {
      name_prefix          = "app"
      engine_type          = "sqlserver-ex"
      engine_version       = "16.00.4140.3.v1"
      family               = "sqlserver-ex-16.0"
      major_engine_version = "16.00"
      instance_size        = "db.t3.small"
      storage_size         = 20
      database_name        = null
    }
  }

  assert {
    condition     = length(random_password.randompass) == 1 && length(aws_secretsmanager_secret.rds) == 0
    error_message = "The password is generated but no module managed secret is created"
  }
  assert {
    condition     = output.rds_secrets_credentials == null && output.rds_secrets_credentials_arn == null
    error_message = "No secret outputs are expected"
  }
}
