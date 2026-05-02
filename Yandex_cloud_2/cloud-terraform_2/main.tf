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
  folder_id = data.yandex_client_config.client.folder_id
  suffix    = "stass-etl-2026" 
}

# --- 1. СЕРВИСНЫЕ АККАУНТЫ ---

resource "yandex_iam_service_account" "airflow-agent" {
  name = "airflow-agent"
}

resource "yandex_iam_service_account" "metastore-agent" {
  name = "metastore-agent"
}

resource "yandex_iam_service_account" "dataproc-agent" {
  name = "dataproc-agent"
}

# --- 2. РОЛИ НА КАТАЛОГ ---

resource "yandex_resourcemanager_folder_iam_member" "airflow-roles" {
  for_each  = toset(["dataproc.editor", "vpc.user", "managed-airflow.integrationProvider", "iam.serviceAccounts.user"])
  folder_id = local.folder_id
  role      = each.key
  member    = "serviceAccount:${yandex_iam_service_account.airflow-agent.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "metastore-role" {
  for_each = toset([
    "managed-metastore.integrationProvider",
    "storage.editor"
  ])
  folder_id = local.folder_id
  role      = each.key
  member    = "serviceAccount:${yandex_iam_service_account.metastore-agent.id}"
}

resource "yandex_resourcemanager_folder_iam_member" "dataproc-roles" {
  for_each  = toset(["dataproc.agent", "dataproc.provisioner"])
  folder_id = local.folder_id
  role      = each.key
  member    = "serviceAccount:${yandex_iam_service_account.dataproc-agent.id}"
}

resource "yandex_iam_service_account_static_access_key" "sa-static-key" {
  service_account_id = yandex_iam_service_account.airflow-agent.id
  description        = "static access key for object storage"
}

# --- 3. БАКЕТЫ ---

resource "yandex_storage_bucket" "b-airflow" { 
  bucket = "airflow-dags-${local.suffix}"
  access_key = yandex_iam_service_account_static_access_key.sa-static-key.access_key
  secret_key = yandex_iam_service_account_static_access_key.sa-static-key.secret_key
}
resource "yandex_storage_bucket" "b-code"    { 
  bucket = "pyspark-code-${local.suffix}" 
  access_key = yandex_iam_service_account_static_access_key.sa-static-key.access_key
  secret_key = yandex_iam_service_account_static_access_key.sa-static-key.secret_key
}
resource "yandex_storage_bucket" "b-data"    { 
  bucket = "pyspark-data-${local.suffix}"
  access_key = yandex_iam_service_account_static_access_key.sa-static-key.access_key
  secret_key = yandex_iam_service_account_static_access_key.sa-static-key.secret_key
}
resource "yandex_storage_bucket" "b-logs"    { 
  bucket = "spark-logs-${local.suffix}"
  access_key = yandex_iam_service_account_static_access_key.sa-static-key.access_key
  secret_key = yandex_iam_service_account_static_access_key.sa-static-key.secret_key
}

# --- 4. ПРАВА НА БАКЕТЫ (GRANT ACL из твоей документации) ---

resource "yandex_storage_bucket_grant" "airflow-grant" {
  bucket = yandex_storage_bucket.b-airflow.bucket
  grant {
    id          = yandex_iam_service_account.airflow-agent.id
    permissions = ["READ"]
    type        = "CanonicalUser"
  }
}

resource "yandex_storage_bucket_grant" "code-grant" {
  bucket = yandex_storage_bucket.b-code.bucket
  grant {
    id          = yandex_iam_service_account.dataproc-agent.id
    permissions = ["READ"]
    type        = "CanonicalUser"
  }
}

resource "yandex_storage_bucket_grant" "data-grant" {
  bucket = yandex_storage_bucket.b-data.bucket
  grant {
    id          = yandex_iam_service_account.dataproc-agent.id
    permissions = ["READ", "WRITE"]
    type        = "CanonicalUser"
  }
  grant {
    id          = yandex_iam_service_account.metastore-agent.id
    permissions = ["READ", "WRITE"]
    type        = "CanonicalUser"
  }
}

resource "yandex_storage_bucket_grant" "logs-grant" {
  bucket = yandex_storage_bucket.b-logs.bucket
  grant {
    id          = yandex_iam_service_account.dataproc-agent.id
    permissions = ["READ", "WRITE"]
    type        = "CanonicalUser"
  }
}


# --- 5. СЕТЬ И NAT-ШЛЮЗ ---

resource "yandex_vpc_network" "dp-network" {
  name = "data-processing-network"
}

resource "yandex_vpc_gateway" "nat-gw" {
  name = "nat-gateway"
  shared_egress_gateway {}
}

resource "yandex_vpc_route_table" "dp-rt" {
  network_id = yandex_vpc_network.dp-network.id
  static_route {
    destination_prefix = "0.0.0.0/0"
    gateway_id         = yandex_vpc_gateway.nat-gw.id
  }
}

resource "yandex_vpc_subnet" "dp-subnet" {
  name           = "dp-subnet-a"
  zone           = "ru-central1-a"
  network_id     = yandex_vpc_network.dp-network.id
  v4_cidr_blocks = ["10.140.0.0/24"]
  route_table_id = yandex_vpc_route_table.dp-rt.id
}

# --- 6. ГРУППЫ БЕЗОПАСНОСТИ ---

resource "yandex_vpc_security_group" "metastore-sg" {
  name       = "metastore-sg"
  network_id = yandex_vpc_network.dp-network.id
  ingress {
    protocol       = "ANY"
    from_port      = 30000
    to_port        = 32767
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
  ingress {
    protocol       = "ANY"
    port           = 10256
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    protocol       = "ANY"
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
}

resource "yandex_vpc_security_group" "airflow-sg" {
  name       = "airflow-sg"
  network_id = yandex_vpc_network.dp-network.id
  ingress {
    protocol          = "ANY"
    predefined_target = "self_security_group"
  }
  egress {
    protocol          = "ANY"
    predefined_target = "self_security_group"
  }
  egress {
    protocol       = "TCP"
    port           = 443
    v4_cidr_blocks = ["0.0.0.0/0"]
  }
  egress {
    protocol          = "ANY"
    port              = 9083
    security_group_id = yandex_vpc_security_group.metastore-sg.id
  }
}

# --- 7. КЛАСТЕРЫ ---

# resource "yandex_metastore_cluster" "metastore" {
#   name               = "hive-metastore"
#   subnet_ids         = [yandex_vpc_subnet.dp-subnet.id]
#   service_account_id = yandex_iam_service_account.metastore-agent.id
#   security_group_ids = [yandex_vpc_security_group.metastore-sg.id]
#   version            = "4.0"
#
#   cluster_config = {
#     resource_preset_id = "c1-m2"
#     hive = {
#       warehouse = "s3a://${yandex_storage_bucket.b-data.bucket}/warehouse"
#     }
#   }
#
#   depends_on = [
#     yandex_resourcemanager_folder_iam_member.metastore-role,
#     yandex_storage_bucket_grant.data-grant
#   ]
# }


resource "yandex_airflow_cluster" "airflow" {
  name               = "airflow-cluster"
  admin_password     = "Admin123!Pass"
  service_account_id = yandex_iam_service_account.airflow-agent.id
  subnet_ids         = [yandex_vpc_subnet.dp-subnet.id]
  security_group_ids = [yandex_vpc_security_group.airflow-sg.id]

  webserver = {
    count              = 1
    resource_preset_id = "c1-m2"
  }

  scheduler = {
    count              = 1
    resource_preset_id = "c1-m2"
  }

  worker = {
    min_count          = 1
    max_count          = 2
    resource_preset_id = "c1-m2"
  }

  code_sync = {
    s3 = {
      bucket = yandex_storage_bucket.b-airflow.bucket
    }
  }

  airflow_config = {
    core = {
      dags_are_paused_at_creation = "true"
      load_examples               = "false"
    }
  }

  depends_on = [
    yandex_resourcemanager_folder_iam_member.airflow-roles
  ]
}

# --- 8. ВЫВОДЫ ---
output "dataproc_agent_sa_id" {
  value = yandex_iam_service_account.dataproc-agent.id
}

output "dataproc_subnet_id" {
  value = yandex_vpc_subnet.dp-subnet.id
}
