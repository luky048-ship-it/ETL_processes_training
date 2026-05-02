import datetime
import uuid

from airflow import DAG
from airflow.models import Variable
from airflow.providers.yandex.operators.yandexcloud_dataproc import (
    DataprocCreateClusterOperator,
    DataprocCreatePysparkJobOperator,
    DataprocDeleteClusterOperator,
)
from airflow.utils.trigger_rule import TriggerRule

# ТВОИ РЕАЛЬНЫЕ ДАННЫЕ
YC_DP_AZ = "ru-central1-a"
YC_DP_SUBNET_ID = "e9bdknbo5knf72v6qegr"
YC_DP_SA_ID = "ajehbm79ca37lshmdh9l"
YC_DP_METASTORE_URI = "10.140.0.32"
YC_SOURCE_BUCKET = "pyspark-code-stass-etl-2026"
YC_DP_LOGS_BUCKET = "spark-logs-stass-etl-2026"

# Получаем ключ из Airflow Variables
SSH_KEY = Variable.get("yc_ssh_key", default_var="ssh-rsa placeholder")

with DAG(
    "DATA_INGEST",
    schedule=None,
    tags=["data-processing-and-airflow"],
    start_date=datetime.datetime(2024, 1, 1),
    max_active_runs=1,
    catchup=False,
) as ingest_dag:

    # 1 этап: создание кластера
    create_spark_cluster = DataprocCreateClusterOperator(
        task_id="dp-cluster-create-task",
        cluster_name=f"tmp-dp-{uuid.uuid4()}",
        cluster_description="Временный кластер Spark",
        ssh_public_keys=SSH_KEY,
        service_account_id=YC_DP_SA_ID,
        subnet_id=YC_DP_SUBNET_ID,
        s3_bucket=YC_DP_LOGS_BUCKET,
        zone=YC_DP_AZ,
        cluster_image_version="2.1",
        # Настройки Master-ноды
        masternode_resource_preset="s2.micro",
        masternode_disk_type="network-ssd",
        masternode_disk_size=20,
        datanode_count=0,
        computenode_count=1,
        computenode_resource_preset="s2.micro",
        computenode_disk_type="network-ssd",
        computenode_disk_size=20,
        # ------------------------------
        services=["YARN", "SPARK"],
        properties={
            "spark:spark.hive.metastore.uris": f"thrift://{YC_DP_METASTORE_URI}:9083",
        },
    )

    # 2 этап: запуск задания PySpark
    poke_spark_processing = DataprocCreatePysparkJobOperator(
        task_id="dp-cluster-pyspark-task",
        main_python_file_uri=f"s3a://{YC_SOURCE_BUCKET}/scripts/create-table.py",
    )

    # 3 этап: удаление кластера
    delete_spark_cluster = DataprocDeleteClusterOperator(
        task_id="dp-cluster-delete-task",
        trigger_rule=TriggerRule.ALL_DONE,
    )

    # Связка задач
    create_spark_cluster >> poke_spark_processing >> delete_spark_cluster
