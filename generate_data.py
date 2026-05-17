import pandas as pd
from faker import Faker
import random
from datetime import datetime, timedelta

# Инициализируем Faker с русской локализацией для реалистичных имён
fake = Faker('ru_RU')
Faker.seed(42)
random.seed(42)

print("Запуск генерации данных...")

# Города (Cities)
cities_data = [
    {'city_id': 1, 'city_name': 'Москва'},
    {'city_id': 2, 'city_name': 'Санкт-Петербург'},
    {'city_id': 3, 'city_name': 'Калининград'},
    {'city_id': 4, 'city_name': 'Екатеринбург'},
    {'city_id': 5, 'city_name': 'Краснодар'}
]
df_cities = pd.DataFrame(cities_data)

# Тарифы (Tariffs)
tariffs_data = [
    {'tariff_id': 1, 'tariff_name': 'Базовый (Поминутный)', 'price_per_minute': 10.50},
    {'tariff_id': 2, 'tariff_name': 'Продвинутый (Комфорт)', 'price_per_minute': 15.00},
    {'tariff_id': 3, 'tariff_name': 'Премиум (Бизнес)', 'price_per_minute': 25.00},
    {'tariff_id': 4, 'tariff_name': 'Долгий (Часовой)', 'price_per_minute': 9.00}
]
df_tariffs = pd.DataFrame(tariffs_data)

# Клиенты (Customers) + Внедрение грязи для триггера
customers = []
for i in range(1, 1001):
    first_name = fake.first_name()
    last_name = fake.last_name()

    # Генерируем нормальные данные
    email = f"user_{i}@{fake.free_email_domain()}"
    phone = f"+79{random.randint(100000000, 999999999)}"

    # Внедряем "грязь" (примерно 2% невалидных строк)
    if i % 50 == 0:
        email = f"bad_user_{i}_at_mail.ru"  # без знака @
    elif i % 53 == 0:
        phone = f"8916{random.randint(1000000, 9999999)}"  # начинается на 8, а не +7

    reg_date = fake.date_time_between(start_date='-200d', end_date='-30d')

    customers.append({
        'customer_id': i,
        'first_name': first_name,
        'last_name': last_name,
        'email': email,
        'phone': phone,
        'registration_date': reg_date.strftime('%Y-%m-%d %H:%M:%S')
    })
df_customers = pd.DataFrame(customers)

# Cars — начальное состояние на 1 мая 2026
cars = []
models = ['Skoda Octavia', 'VW Polo', 'BMW 3er', 'Hyundai Solars', 'Audi A4']
for i in range(1, 151):
    letters = "".join(random.choices("АВЕКМНОРСТУХ", k=3))
    digits = random.randint(100, 999)
    reg_num = f"{letters[0]}{digits}{letters[1:]}77"

    cars.append({
        'car_id': i,
        'city_id': random.randint(1, 5),
        'reg_number': reg_num,
        'model': random.choice(models),
        'status': 'Доступна',
        'start_dttm': '2026-05-01 00:00:00',
        'end_dttm': '9999-12-31 00:00:00'
    })
df_cars = pd.DataFrame(cars)

# Имитация staging таблицы для обновлений SCD2
scd2_updates = []
for index, row in df_cars.sample(frac=0.15, random_state=42).iterrows():
    updated_row = row.copy()
    updated_row['status'] = 'В ремонте'
    scd2_updates.append(updated_row)
df_staging_cars = pd.DataFrame(scd2_updates)[['car_id', 'city_id', 'reg_number', 'model', 'status']]

# Поездки (Trips) за Май 2026 (~4000 строк)
trips = []
start_date_pool = datetime(2026, 5, 1)
for i in range(1, 4001):
    cust_id = random.randint(1, 1000)
    car_id = random.randint(1, 150)
    tariff_id = random.randint(1, 4)

    # Случайная дата старта в течение мая
    random_days = random.randint(0, 30)
    random_hours = random.randint(0, 23)
    random_minutes = random.randint(0, 59)
    trip_start = start_date_pool + timedelta(days=random_days, hours=random_hours, minutes=random_minutes)

    # Стандартная длительность поездки от 10 до 120 минут
    duration_minutes = random.randint(10, 120)

    # Искусственные выбросы
    if i in [500, 1500, 2500, 3500]:
        duration_minutes = random.randint(1440, 2880)  # от 1 до 2 суток!

    trip_end = trip_start + timedelta(minutes=duration_minutes)
    distance = round(duration_minutes * random.uniform(0.3, 0.7), 2)

    trips.append({
        'trip_id': i,
        'customer_id': cust_id,
        'car_id': car_id,
        'tariff_id': tariff_id,
        'start_at': trip_start.strftime('%Y-%m-%d %H:%M:%S'),
        'end_at': trip_end.strftime('%Y-%m-%d %H:%M:%S'),
        'distance': distance
    })
df_trips = pd.DataFrame(trips)

# Платежи (Payments)
payments = []
for index, trip in df_trips.iterrows():
    tariff = df_tariffs[df_tariffs['tariff_id'] == trip['tariff_id']].iloc[0]
    duration = (datetime.strptime(trip['end_at'], '%Y-%m-%d %H:%M:%S') -
                datetime.strptime(trip['start_at'], '%Y-%m-%d %H:%M:%S')).total_seconds() / 60

    amount = round(duration * float(tariff['price_per_minute']), 2)

    # Искусственные выбросы по цене
    if trip['trip_id'] in [100, 200]:
        amount = amount * 10

    payments.append({
        'payment_id': index + 1,
        'trip_id': trip['trip_id'],
        'amount': amount,
        'payment_status': random.choices(['Успешно', 'Отклонено'], weights=[0.95, 0.05])[0],
        'payment_dttm': (datetime.strptime(trip['end_at'], '%Y-%m-%d %H:%M:%S') + timedelta(minutes=1)).strftime(
            '%Y-%m-%d %H:%M:%S')
    })
df_payments = pd.DataFrame(payments)

# Сохранение в CSV
print("Сохранение файлов в папку data/...")
import os

os.makedirs('data', exist_ok=True)

df_cities.to_csv('data/cities.csv', index=False)
df_tariffs.to_csv('data/tariffs.csv', index=False)
df_customers.to_csv('data/customers.csv', index=False)
df_cars.to_csv('data/cars.csv', index=False)
df_staging_cars.to_csv('data/staging_cars.csv', index=False)
df_trips.to_csv('data/trips.csv', index=False)
df_payments.to_csv('data/payments.csv', index=False)

print("Генерация успешно завершена! Файлы готовы.")