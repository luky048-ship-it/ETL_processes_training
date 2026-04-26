from airflow import DAG
from airflow.operators.python import PythonOperator
from datetime import datetime, timedelta
from sqlalchemy import create_engine
import pandas as pd 
import numpy as np 

INPUT_FILE = '/opt/airflow/dags/IOT-temp.csv'
CLEAN_DATA_CACHE = '/opt/airflow/dags/cleaned_data.csv'
DATABASE_URL = "postgresql+psycopg2://airflow:airflow@postgres:5432/airflow"

def weather_transform():
    df = pd.read_csv(INPUT_FILE)
    df = df[df['out/in'] == "In"]
    df['noted_date'] = pd.to_datetime(df['noted_date'], format='%d-%m-%Y %H:%M').dt.date
    
    p05, p95 = np.percentile(df['temp'], [5, 95])
    df = df[(df['temp'] <= p95) & (df['temp'] >= p05)]
    
    df.to_csv(CLEAN_DATA_CACHE, index=False)

def full_load():
    df = pd.read_csv(CLEAN_DATA_CACHE)
    engine = create_engine(DATABASE_URL)
    df.to_sql('weather_full', engine, if_exists='replace', index=False)

def incremental_load():
    df = pd.read_csv(CLEAN_DATA_CACHE)
    df['noted_date'] = pd.to_datetime(df['noted_date']).dt.date
    
    max_date = df['noted_date'].max()
    inc_df = df[df['noted_date'] >= (max_date - timedelta(days=3))]
    
    engine = create_engine(DATABASE_URL)
    inc_df.to_sql('weather_incremental', engine, if_exists='replace', index=False)

with DAG(
    'weather_etl_final_step',
    start_date=datetime(2023, 1, 1),
    schedule_interval=None,
    catchup=False
) as dag:

    task_transform = PythonOperator(
        task_id='transform_data',
        python_callable=weather_transform
    )

    task_full = PythonOperator(
        task_id='full_load_to_postgres',
        python_callable=full_load
    )

    task_inc = PythonOperator(
        task_id='incremental_load_to_postgres',
        python_callable=incremental_load
    )

    task_transform >> [task_full, task_inc]
