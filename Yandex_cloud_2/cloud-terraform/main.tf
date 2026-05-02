terraform {
  required_providers {
    yandex = {
      source  = "yandex-cloud/yandex"
      version = ">= 0.100.0"
    }
  }
}

provider "yandex" {
  zone = "ru-central1-a"
}

data "yandex_client_config" "client" {}

locals {
  folder_id   = data.yandex_client_config.client.folder_id
  pg_password = "admin_password_123"
  bucket      = "pyspark-job-storage-35" # Имя твоего существующего бакета

  # СЮДА ТЫ ВСТАВИШЬ ID ИЗ КОНСОЛИ НА ШАГЕ 2
  objstorage_endpoint_id = "" 
  transfer_enabled       = 0 # Сначала 0, после вставки ID поменяешь на 1
}

# 1. Сеть и подсеть
resource "yandex_vpc_network" "mpg_network" {
  name = "mpg-network-etl"
}

resource "yandex_vpc_subnet" "mpg_subnet-a" {
  name           = "mpg-subnet-a"
  zone           = "ru-central1-a"
  network_id     = yandex_vpc_network.mpg_network.id
  v4_cidr_blocks = ["10.129.0.0/24"]
}

# 2. Безопасность
resource "yandex_vpc_security_group" "mpg_security_group" {
  network_id = yandex_vpc_network.mpg_network.id
  name       = "mpg-security-group"
  ingress {
    protocol       = "TCP"
    port           = 6432
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    protocol       = "TCP"
    port           = 5432
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    protocol       = "ANY"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

# 3. PostgreSQL
resource "yandex_mdb_postgresql_cluster" "mpg-cluster" {
  name               = "mpg-cluster"
  environment        = "PRODUCTION"
  network_id         = yandex_vpc_network.mpg_network.id
  security_group_ids = [yandex_vpc_security_group.mpg_security_group.id]

  config {
    version = 14
    resources {
      resource_preset_id = "s2.micro"
      disk_type_id       = "network-ssd"
      disk_size          = 20
    }
  }

  host {
    zone             = "ru-central1-a"
    subnet_id        = yandex_vpc_subnet.mpg_subnet-a.id
    assign_public_ip = true
  }
}

resource "yandex_mdb_postgresql_user" "pg-user" {
  cluster_id = yandex_mdb_postgresql_cluster.mpg-cluster.id
  name       = "pg-user"
  password   = local.pg_password
}

resource "yandex_mdb_postgresql_database" "mpg-db" {
  cluster_id = yandex_mdb_postgresql_cluster.mpg-cluster.id
  name       = "db1"
  owner      = yandex_mdb_postgresql_user.pg-user.name
}

# 4. Сервисный аккаунт
resource "yandex_iam_service_account" "storage-sa" {
  folder_id = local.folder_id
  name      = "storage-sa-etl"
}

resource "yandex_resourcemanager_folder_iam_member" "sa-editor" {
  folder_id = local.folder_id
  role      = "storage.editor"
  member    = "serviceAccount:${yandex_iam_service_account.storage-sa.id}"
}

# 5. Эндпоинт-источник (PostgreSQL)
resource "yandex_datatransfer_endpoint" "mpg-source" {
  name = "mpg-source"
  settings {
    postgres_source {
      connection {
        mdb_cluster_id = yandex_mdb_postgresql_cluster.mpg-cluster.id
      }
      database = "db1"
      user     = "pg-user"
      password { raw = local.pg_password }
    }
  }
}

# 6. Сам трансфер (создастся только когда transfer_enabled = 1)
resource "yandex_datatransfer_transfer" "mpg-to-objstorage-transfer" {
  count     = local.transfer_enabled
  name      = "mpg-to-objstorage-transfer"
  source_id = yandex_datatransfer_endpoint.mpg-source.id
  target_id = local.objstorage_endpoint_id
  type      = "SNAPSHOT_ONLY"
}
