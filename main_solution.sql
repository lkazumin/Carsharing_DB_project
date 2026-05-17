-- ============================================================================
-- ИНИЦИАЛИЗАЦИЯ И DDL СХЕМЫ
-- ============================================================================

-- УДАЛЕНИЕ ТАБЛИЦ на случай перезапуска скрипта
DROP TABLE IF EXISTS validation_errors_log CASCADE;
DROP TABLE IF EXISTS payments CASCADE;
DROP TABLE IF EXISTS trips CASCADE;
DROP TABLE IF EXISTS tariffs CASCADE;
DROP TABLE IF EXISTS cars CASCADE;
DROP TABLE IF EXISTS customers CASCADE;
DROP TABLE IF EXISTS cities CASCADE;

-- Справочник городов
CREATE TABLE cities (
    city_id SERIAL PRIMARY KEY,
    city_name VARCHAR(100) NOT NULL UNIQUE
);

-- Клиенты 
CREATE TABLE customers (
    customer_id SERIAL PRIMARY KEY,
    first_name VARCHAR(50) NOT NULL,
    last_name VARCHAR(50) NOT NULL,
    email VARCHAR(100) NOT NULL UNIQUE,
    phone VARCHAR(20) NOT NULL,
    registration_date TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- Автомобили 
CREATE TABLE cars (
    car_id INT NOT NULL,                 
    city_id INT NOT NULL REFERENCES cities(city_id),
    reg_number VARCHAR(15) NOT NULL,
    model VARCHAR(100) NOT NULL,
    status VARCHAR(30) NOT NULL,          -- Доступна, В поездке, В ремонте, На мойке
    start_dttm TIMESTAMP NOT NULL,        
    end_dttm TIMESTAMP NOT NULL,          -- Время окончания действия версии (9999-12-31 для активной)
    
    -- Составной первичный ключ для поддержки версионности
    CONSTRAINT pk_cars_scd2 PRIMARY KEY (car_id, start_dttm),
    -- Проверка, что дата конца версии позже даты начала
    CONSTRAINT chk_dates CHECK (end_dttm >= start_dttm)
);

-- Тарифы
CREATE TABLE tariffs (
    tariff_id SERIAL PRIMARY KEY,
    tariff_name VARCHAR(50) NOT NULL UNIQUE,
    price_per_minute NUMERIC(10, 2) NOT NULL CHECK (price_per_minute >= 0)
);

-- Поездки
CREATE TABLE trips (
    trip_id SERIAL PRIMARY KEY,
    customer_id INT NOT NULL REFERENCES customers(customer_id),
    car_id INT NOT NULL,                  
    tariff_id INT NOT NULL REFERENCES tariffs(tariff_id),
    start_at TIMESTAMP NOT NULL,
    end_at TIMESTAMP,
    distance NUMERIC(10, 2) CHECK (distance >= 0), 
    
    CONSTRAINT chk_trip_dates CHECK (end_at >= start_at)
);

-- Платежи
CREATE TABLE payments (
    payment_id SERIAL PRIMARY KEY,
    trip_id INT NOT NULL REFERENCES trips(trip_id) ON DELETE CASCADE,
    amount NUMERIC(10, 2) NOT NULL CHECK (amount >= 0),
    payment_status VARCHAR(20) NOT NULL,  -- Успешно, Отклонено, В обработке
    payment_dttm TIMESTAMP NOT NULL
);

-- Таблица для логирования ошибок валидации
CREATE TABLE validation_errors_log (
    log_id SERIAL PRIMARY KEY,
    error_dttm TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
    table_name VARCHAR(50) NOT NULL,
    rejected_data JSONB NOT NULL,
    error_message TEXT NOT NULL
);
-- ============================================================================
-- ТРИГГЕРЫ
-- ============================================================================

CREATE OR REPLACE FUNCTION fn_validate_customer_contacts()
RETURNS TRIGGER AS $$
BEGIN
    -- Валидация Email
    IF NEW.email !~* '^[A-Za-z0-9._%-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,4}$' THEN
        INSERT INTO validation_errors_log (table_name, rejected_data, error_message)
        VALUES (
            'customers', 
            row_to_json(NEW)::jsonb, 
            'Некорректный формат Email: ' || COALESCE(NEW.email, 'NULL')
        );
        
        RETURN NULL; 
    END IF;

    -- Валидация Телефона
    IF NEW.phone !~* '^\+7[0-9]{10}$' THEN
        INSERT INTO validation_errors_log (table_name, rejected_data, error_message)
        VALUES (
            'customers', 
            row_to_json(NEW)::jsonb, 
            'Некорректный формат телефона: ' || COALESCE(NEW.phone, 'NULL')
        );
        
        RETURN NULL; 
    END IF;

    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER trg_before_customer_insert_or_update
BEFORE INSERT OR UPDATE ON customers
FOR EACH ROW
EXECUTE FUNCTION fn_validate_customer_contacts();

-- ============================================================================
-- ТЕСТЫ ДЛЯ ТРИГЕРОВ
-- ============================================================================

-- ТЕСТ 1: Попытка вставить валидного пользователя
INSERT INTO customers (first_name, last_name, email, phone)
VALUES ('Иван', 'Иванов', 'ivan@yandex.ru', '+79991234567');

-- Проверяем, что он вставился
SELECT * FROM customers WHERE email = 'ivan@yandex.ru';


-- ТЕСТ 2: Попытка вставить кривой Email (Должна быть ошибка)
INSERT INTO customers (first_name, last_name, email, phone)
VALUES ('Петр', 'Петров', 'petr_at_mail.ru', '+79997654321');


-- ТЕСТ 3: Попытка вставить кривой телефон (Должна быть ошибка)
INSERT INTO customers (first_name, last_name, email, phone)
VALUES ('Анна', 'Сидорова', 'anna@mail.ru', '89997654321');


-- Проверяем журнал ошибок 
SELECT * FROM validation_errors_log;

-- ============================================================================
-- ИСТОРИЧНОСТЬ ДАННЫХ SCD2 
-- ============================================================================
CREATE OR REPLACE PROCEDURE pr_load_cars_scd2()
LANGUAGE plpgsql AS $$
DECLARE
    v_load_dttm TIMESTAMP;
BEGIN
    -- Берем текущее время транзакции
    v_load_dttm := transaction_timestamp();

    -- Закрываем измененные версии машин.
    -- Обновляем end_dttm для тех записей, у которых изменились данные в staging.
    -- Используем GREATEST, чтобы гарантировать, что end_dttm не станет меньше start_dttm.
    UPDATE cars c
    SET end_dttm = GREATEST(c.start_dttm, v_load_dttm - INTERVAL '1 microsecond')
    FROM staging_cars s
    WHERE c.car_id = s.car_id 
      AND c.end_dttm = '9999-12-31 00:00:00'::timestamp
      AND (c.status <> s.status OR c.model <> s.model OR c.city_id <> s.city_id);

    -- Вставляем новые версии для измененных машин и абсолютно новые авто.
    INSERT INTO cars (car_id, city_id, reg_number, model, status, start_dttm, end_dttm)
    SELECT 
        s.car_id,
        s.city_id,
        s.reg_number,
        s.model,
        s.status,
        v_load_dttm,                           -- start_dttm 
        '9999-12-31 00:00:00'::timestamp       -- end_dttm
    FROM staging_cars s
    LEFT JOIN cars c 
        ON s.car_id = c.car_id 
       AND c.end_dttm = '9999-12-31 00:00:00'::timestamp
    WHERE c.car_id IS NULL;

END;
$$;

-- ============================================================================
-- ТЕСТ SCD2 ПРОЦЕДУРЫ
-- ============================================================================

-- Добавляем город 'Москва', если его еще нет
INSERT INTO cities (city_name) VALUES ('Москва') ON CONFLICT DO NOTHING;

-- Очищаем таблицу машин перед чистым тестом
TRUNCATE TABLE cars CASCADE;

-- Создаем временную таблицу 
DROP TABLE IF EXISTS staging_cars;
CREATE TEMP TABLE staging_cars AS 
SELECT 
   100 AS car_id, 
   (SELECT city_id FROM cities WHERE city_name = 'Москва' LIMIT 1) AS city_id, -- Динамически берем реальный ID Москвы!
   'А123АА777'::varchar AS reg_number, 
   'Skoda Octavia'::varchar AS model, 
   'Доступна'::varchar AS status;

-- Запускаем процедуру первый раз (загрузка новой машины)
CALL pr_load_cars_scd2();

-- Проверяем, что машина появилась с версией до 9999 года
SELECT car_id, status, start_dttm, end_dttm FROM cars WHERE car_id = 100;


-- Имитируем изменение: машина поехала в поездку (меняем статус в staging)
UPDATE staging_cars SET status = 'В поездке' WHERE car_id = 100;

-- Запускаем процедуру второй раз 
CALL pr_load_cars_scd2();

SELECT car_id, status, start_dttm, end_dttm FROM cars WHERE car_id = 100 ORDER BY start_dttm;

-- ============================================================================
-- ЗАГРУЗКА ДАННЫХ И ИНДЕКСЫ
-- ============================================================================
TRUNCATE TABLE payments, trips, cars, customers, cities, tariffs RESTART IDENTITY CASCADE;

-- Загружаем города и тарифы 
copy cities FROM 'C:/Education/Carsharing_Project/data/cities.csv' DELIMITER ',' CSV HEADER;
copy tariffs FROM 'C:/Education/Carsharing_Project/data/tariffs.csv' DELIMITER ',' CSV HEADER;
copy cars FROM 'C:/Education/Carsharing_Project/data/cars.csv' DELIMITER ',' CSV HEADER;

-- ЗАГРУЗКА КЛИЕНТОВ (Отключаем триггер валидации)
ALTER TABLE customers DISABLE TRIGGER trg_before_customer_insert_or_update;

copy customers FROM 'C:/Education/Carsharing_Project/data/customers.csv' DELIMITER ',' CSV HEADER;

-- Включаем триггер обратно
ALTER TABLE customers ENABLE TRIGGER trg_before_customer_insert_or_update;

-- Загружаем оставшиеся связанные таблицы
copy trips FROM 'C:/Education/Carsharing_Project/data/trips.csv' DELIMITER ',' CSV HEADER;
copy payments FROM 'C:/Education/Carsharing_Project/data/payments.csv' DELIMITER ',' CSV HEADER;

CREATE INDEX IF NOT EXISTS idx_trips_start_at ON trips(start_at);

-- ============================================================================
-- АНАЛИТИЧЕСКИЙ ЗАПРОС
-- ============================================================================


WITH car_utilization AS (
    -- Считаем суммарное время в поездках для каждой машины за Май 2026
    SELECT 
        t.car_id,
        c.model,
        ci.city_name,
        SUM(EXTRACT(EPOCH FROM (t.end_at - t.start_at))) / 3600.0 AS total_trip_hours,
        744.0 AS total_available_hours -- 31 день * 24 часа
    FROM trips t
    JOIN cars c ON t.car_id = c.car_id AND c.end_dttm = '9999-12-31 00:00:00'
    JOIN cities ci ON c.city_id = ci.city_id
    WHERE t.start_at >= '2026-05-01 00:00:00' AND t.start_at < '2026-06-01 00:00:00'
    GROUP BY t.car_id, c.model, ci.city_name
),
ranked_cars AS (
    -- Ранжируем машины внутри каждого города по популярности
    SELECT 
        car_id,
        model,
        city_name,
        total_trip_hours / total_available_hours AS utilization_ratio,
        DENSE_RANK() OVER(PARTITION BY city_name ORDER BY (total_trip_hours / total_available_hours) DESC) AS car_rank_in_city
    FROM car_utilization
),
city_medians AS (
    -- Считаем медианы по городам
    SELECT 
        ci.city_name,
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM (t.end_at - t.start_at)) / 60.0) AS city_median_duration,
        PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY p.amount) AS city_median_amount
    FROM trips t
    JOIN payments p ON t.trip_id = p.trip_id
    JOIN cars c ON t.car_id = c.car_id AND c.end_dttm = '9999-12-31 00:00:00'
    JOIN cities ci ON c.city_id = ci.city_id
    WHERE t.start_at >= '2026-05-01 00:00:00' AND t.start_at < '2026-06-01 00:00:00'
    GROUP BY ci.city_name
),
customer_stats AS (
    -- Считаем средние показатели каждого клиента
    SELECT 
        t.customer_id,
        ci.city_name,
        AVG(EXTRACT(EPOCH FROM (t.end_at - t.start_at)) / 60.0) AS avg_customer_duration_min,
        AVG(p.amount) AS avg_customer_amount
    FROM trips t
    JOIN payments p ON t.trip_id = p.trip_id
    JOIN cars c ON t.car_id = c.car_id AND c.end_dttm = '9999-12-31 00:00:00'
    JOIN cities ci ON c.city_id = ci.city_id
    WHERE t.start_at >= '2026-05-01 00:00:00' AND t.start_at < '2026-06-01 00:00:00'
    GROUP BY t.customer_id, ci.city_name
)
-- Соединяем всё и приводим double precision к numeric перед ROUND
SELECT 
    cs.customer_id,
    cs.city_name,
    ROUND(cs.avg_customer_duration_min::numeric, 2) AS cust_avg_duration,
    ROUND(cm.city_median_duration::numeric, 2) AS city_med_duration, 
    ROUND(cs.avg_customer_amount::numeric, 2) AS cust_avg_amount,
    ROUND(cm.city_median_amount::numeric, 2) AS city_med_amount,
    ROUND(rc.utilization_ratio::numeric, 4) AS car_utilization_ratio,
    rc.car_rank_in_city
FROM customer_stats cs
JOIN city_medians cm ON cs.city_name = cm.city_name
JOIN ranked_cars rc ON cs.city_name = rc.city_name
WHERE cs.avg_customer_duration_min > (cm.city_median_duration * 3)  
   OR cs.avg_customer_amount > (cm.city_median_amount * 3)          
ORDER BY cs.city_name, rc.car_rank_in_city;