import sys

from pyspark.sql import SparkSession
from pyspark.sql.functions import col


def main():
    # 1. Создаем сессию
    spark = SparkSession.builder.appName("VacancyAnalysis").getOrCreate()

    # 2. Берем пути из аргументов (которые введем в интерфейсе Яндекса)
    input_path = sys.argv[1]
    output_path = sys.argv[2]

    # 3. ЧИТАЕМ данные
    df = spark.read.csv(input_path, header=True, inferSchema=True)

    # 4. ТРАНСФОРМАЦИЯ
    filtered_df = df.filter(col("sal_from") >= 200000)

    # 5. ЗАПИСЬ
    filtered_df.write.mode("overwrite").option("header", "true").csv(output_path)

    # 6. Закрываем сессию
    spark.stop()


if __name__ == "__main__":
    main()
