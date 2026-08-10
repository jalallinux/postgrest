-- ============================================================================
-- init.db.sql
--
-- راه‌اندازی اولیه نقش‌ها و دسترسی‌های PostgreSQL برای PostgREST
--
-- معماری نقش‌ها:
--
--   authenticator
--        │
--        ├── anon
--        ├── app_user
--        └── app_admin
--
-- PostgREST همیشه با نقش authenticator به PostgreSQL متصل می‌شود.
-- سپس بر اساس JWT درخواست، به یکی از roleهای بالا تغییر نقش می‌دهد.
--
-- بدون JWT:
--      authenticator -> anon
--
-- JWT با role=app_user:
--      authenticator -> app_user
--
-- JWT با role=app_admin:
--      authenticator -> app_admin
--
-- نکته:
-- authenticator خودش نباید دسترسی مستقیم به جداول برنامه داشته باشد.
-- ============================================================================

-- ============================================================================
-- 1. خواندن پسورد authenticator از Environment
-- ============================================================================
--
-- این مقدار باید در Environment کانتینر PostgreSQL وجود داشته باشد:
--
-- POSTGREST_AUTHENTICATOR_PASSWORD=...
--
-- دستور \getenv مربوط به psql است و مقدار Environment Variable را
-- داخل متغیر psql با نام authenticator_password قرار می‌دهد.
-- ============================================================================

\getenv authenticator_password POSTGREST_AUTHENTICATOR_PASSWORD
\if :{?authenticator_password}
\else
    \echo 'ERROR: POSTGREST_AUTHENTICATOR_PASSWORD is not set'
    \quit
\endif

-- ============================================================================
-- 2. ساخت role اصلی PostgREST: authenticator
-- ============================================================================
--
-- PostgREST فقط با این کاربر به PostgreSQL متصل می‌شود.
--
-- LOGIN:
--   چون PostgREST باید بتواند با این role به دیتابیس login کند.
--
-- NOINHERIT:
--   بسیار مهم است.
--   authenticator دسترسی roleهای زیرمجموعه را به صورت خودکار به ارث نمی‌برد.
--   PostgREST باید برای هر request صراحتاً SET ROLE انجام دهد.
--
-- به دلیل اینکه PostgreSQL برای CREATE ROLE عبارت IF NOT EXISTS ندارد،
-- ابتدا وجود role بررسی می‌شود.
-- ============================================================================

SELECT format(
    'CREATE ROLE authenticator LOGIN NOINHERIT PASSWORD %L',
    :'authenticator_password'
)
WHERE NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_roles
    WHERE rolname = 'authenticator'
)
\gexec

-- ============================================================================
-- 3. ساخت role کاربران ناشناس
-- ============================================================================
--
-- anon نماینده درخواست‌هایی است که JWT ندارند.
--
-- NOLOGIN:
--   این role نباید بتواند مستقیماً به PostgreSQL login کند.
--
-- این role معمولاً فقط دسترسی به اطلاعات public دارد.
-- ============================================================================

SELECT 'CREATE ROLE anon NOLOGIN'
WHERE NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_roles
    WHERE rolname = 'anon'
)
\gexec

-- ============================================================================
-- 4. ساخت role کاربران لاگین‌شده
-- ============================================================================
--
-- تمام کاربران عادی برنامه از این PostgreSQL role استفاده می‌کنند.
--
-- برای هر کاربر برنامه یک PostgreSQL role جدا نمی‌سازیم.
--
-- شناسه واقعی کاربر از JWT استخراج می‌شود، مثلاً:
--
-- {
--   "sub": "user-uuid",
--   "role": "app_user"
-- }
--
-- سپس برای محدود کردن داده هر کاربر از PostgreSQL RLS استفاده خواهیم کرد.
-- ============================================================================

SELECT 'CREATE ROLE app_user NOLOGIN'
WHERE NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_roles
    WHERE rolname = 'app_user'
)
\gexec

-- ============================================================================
-- 5. ساخت role مدیر سیستم
-- ============================================================================
--
-- app_admin برای کاربرانی است که از سمت application مدیر محسوب می‌شوند.
--
-- توجه:
-- app_admin با PostgreSQL superuser تفاوت دارد.
--
-- این role نیز NOLOGIN است و فقط از طریق authenticator قابل استفاده خواهد بود.
-- ============================================================================

SELECT 'CREATE ROLE app_admin NOLOGIN'
WHERE NOT EXISTS (
    SELECT 1
    FROM pg_catalog.pg_roles
    WHERE rolname = 'app_admin'
)
\gexec

-- ============================================================================
-- 6. اجازه تغییر role به authenticator
-- ============================================================================
--
-- PostgREST بعد از بررسی JWT چیزی مشابه این انجام می‌دهد:
--
-- SET LOCAL ROLE app_user;
--
-- برای اینکه authenticator اجازه چنین کاری داشته باشد،
-- roleهای موردنظر باید به آن GRANT شوند.
-- ============================================================================

GRANT anon TO authenticator;

GRANT app_user TO authenticator;

GRANT app_admin TO authenticator;

-- ============================================================================
-- 7. جلوگیری از دسترسی پیش‌فرض PUBLIC
-- ============================================================================
--
-- در PostgreSQL نقش مجازی PUBLIC شامل تمام کاربران دیتابیس می‌شود.
--
-- برای داشتن مدل امنیتی صریح‌تر، دسترسی عمومی به schema را حذف می‌کنیم
-- و سپس فقط roleهای موردنیاز را GRANT می‌کنیم.
--
-- توجه:
-- این بخش روی schema public اعمال می‌شود.
-- ============================================================================

REVOKE ALL ON SCHEMA public FROM PUBLIC;

-- ============================================================================
-- 8. اجازه استفاده از schema public
-- ============================================================================
--
-- USAGE اجازه می‌دهد role بتواند objectهای داخل schema را resolve کند.
--
-- USAGE به تنهایی اجازه SELECT/INSERT/UPDATE/DELETE روی جدول نمی‌دهد.
-- آن دسترسی‌ها باید جداگانه داده شوند.
-- ============================================================================

GRANT USAGE ON SCHEMA public TO anon;

GRANT USAGE ON SCHEMA public TO app_user;

GRANT USAGE ON SCHEMA public TO app_admin;

-- ============================================================================
-- 9. تنظیم دسترسی جداول موجود
-- ============================================================================
--
-- در این مرحله:
--
-- anon
--   هیچ دسترسی پیش‌فرضی به جداول ندارد.
--
-- app_user
--   هیچ دسترسی پیش‌فرضی به جداول ندارد.
--
-- app_admin
--   به جداول موجود schema public دسترسی کامل دارد.
--
-- دسترسی کاربران عادی را بعداً برای هر جدول به شکل Explicit مشخص می‌کنیم.
-- ============================================================================

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM anon;

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM app_user;

GRANT
SELECT, INSERT,
UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO app_admin;

-- ============================================================================
-- 10. Sequenceها
-- ============================================================================
--
-- ستون‌های Identity / Serial ممکن است از sequence استفاده کنند.
--
-- app_admin به sequenceهای موجود دسترسی دارد.
-- app_user فقط زمانی دسترسی خواهد گرفت که واقعاً برای یک جدول لازم باشد.
-- ============================================================================

REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM anon;

REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM app_user;

GRANT USAGE, SELECT ON ALL SEQUENCES IN SCHEMA public TO app_admin;

-- ============================================================================
-- 11. Functionها
-- ============================================================================
--
-- PostgreSQL به صورت پیش‌فرض ممکن است EXECUTE روی functionهای جدید را
-- به PUBLIC بدهد.
--
-- برای API امن بهتر است functionها نیز Explicit permission داشته باشند.
-- ============================================================================

REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;

-- ============================================================================
-- 12. Default Privileges برای جدول‌های آینده
-- ============================================================================
--
-- ALTER DEFAULT PRIVILEGES روی objectهایی اثر می‌گذارد که بعداً توسط
-- role اجراکننده این فایل (معمولاً POSTGRES_USER) ساخته شوند.
--
-- هدف:
-- هیچ جدول جدیدی تصادفاً برای anon یا app_user قابل دسترسی نباشد.
-- ============================================================================

ALTER DEFAULT PRIVILEGES IN SCHEMA public
REVOKE ALL ON TABLES
FROM PUBLIC;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
REVOKE ALL ON TABLES
FROM anon;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
REVOKE ALL ON TABLES
FROM app_user;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
GRANT
SELECT, INSERT,
UPDATE, DELETE ON TABLES TO app_admin;

-- ============================================================================
-- 13. Default Privileges برای Sequenceهای آینده
-- ============================================================================

ALTER DEFAULT PRIVILEGES IN SCHEMA public
REVOKE ALL ON SEQUENCES
FROM PUBLIC;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
REVOKE ALL ON SEQUENCES
FROM anon;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
REVOKE ALL ON SEQUENCES
FROM app_user;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
GRANT USAGE,
SELECT ON SEQUENCES TO app_admin;

-- ============================================================================
-- 14. Default Privileges برای Functionهای آینده
-- ============================================================================
--
-- هیچ function جدیدی نباید به صورت پیش‌فرض از API قابل اجرا باشد.
--
-- وقتی RPC خاصی ایجاد کردیم، دسترسی EXECUTE آن را به صورت Explicit
-- به anon یا app_user می‌دهیم.
-- ============================================================================

ALTER DEFAULT PRIVILEGES IN SCHEMA public
REVOKE
EXECUTE ON FUNCTIONS
FROM PUBLIC;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
REVOKE
EXECUTE ON FUNCTIONS
FROM anon;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
REVOKE
EXECUTE ON FUNCTIONS
FROM app_user;

ALTER DEFAULT PRIVILEGES IN SCHEMA public
GRANT
EXECUTE ON FUNCTIONS TO app_admin;

-- ============================================================================
-- 15. تابع کمکی برای گرفتن شناسه کاربر از JWT
-- ============================================================================
--
-- PostgREST اطلاعات JWT را در request.jwt.claims قرار می‌دهد.
--
-- فرض می‌کنیم JWT ما claim زیر را دارد:
--
-- {
--   "sub": "550e8400-e29b-41d4-a716-446655440000",
--   "role": "app_user"
-- }
--
-- این function مقدار sub را به صورت UUID برمی‌گرداند.
--
-- بعداً در RLS Policyها می‌توانیم بنویسیم:
--
--     user_id = public.current_user_id()
--
-- به جای اینکه expression مربوط به JWT را همه‌جا تکرار کنیم.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.current_user_id()
RETURNS uuid
LANGUAGE sql
STABLE
AS $$
    SELECT NULLIF(
        current_setting('request.jwt.claims', true)::jsonb ->> 'sub',
        ''
    )::uuid;
$$;

-- ============================================================================
-- 16. محدود کردن دسترسی function کمکی
-- ============================================================================
--
-- این function برای بررسی هویت درخواست استفاده می‌شود.
--
-- anon هم می‌تواند آن را اجرا کند، ولی چون JWT ندارد نتیجه NULL خواهد بود.
-- ============================================================================

REVOKE ALL ON FUNCTION public.current_user_id () FROM PUBLIC;

GRANT
EXECUTE ON FUNCTION public.current_user_id () TO anon,
app_user,
app_admin;

-- ============================================================================
-- 17. تابع کمکی برای خواندن role فعلی JWT
-- ============================================================================
--
-- این تابع صرفاً claim مربوط به role را از JWT برمی‌گرداند.
--
-- مثال:
--
--     app_user
--     app_admin
--
-- توجه:
-- authorization اصلی همچنان باید با PostgreSQL Role / GRANT / RLS انجام شود
-- و نباید صرفاً به مقدار یک رشته داخل JWT تکیه کرد.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.current_jwt_role()
RETURNS text
LANGUAGE sql
STABLE
AS $$
    SELECT
        current_setting('request.jwt.claims', true)::jsonb ->> 'role';
$$;

REVOKE ALL ON FUNCTION public.current_jwt_role () FROM PUBLIC;

GRANT
EXECUTE ON FUNCTION public.current_jwt_role () TO anon,
app_user,
app_admin;

-- ============================================================================
-- پایان initialization
-- ============================================================================
--
-- بعد از اجرای این فایل معماری امنیتی ما به شکل زیر خواهد بود:
--
--
--                         PostgREST
--                             │
--                             │ login
--                             ▼
--                       authenticator
--                             │
--                    JWT / بدون JWT
--                             │
--             ┌───────────────┼───────────────┐
--             │               │               │
--             ▼               ▼               ▼
--            anon          app_user        app_admin
--             │               │               │
--             └──────────── PostgreSQL ───────┘
--                             │
--                         GRANT / RLS
--
--
-- قدم بعدی:
--
-- 1. ساخت جدول users
-- 2. ساخت یک جدول نمونه مثل todos
-- 3. فعال کردن Row Level Security
-- 4. تعریف policy برای app_user
-- 5. تنظیم JWT در PostgREST
-- 6. تست anonymous / authenticated / admin request
--
-- ============================================================================