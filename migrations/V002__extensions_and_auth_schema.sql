-- ============================================================================
-- V002__extensions_and_auth_schema.sql
--
-- لایه ذخیره‌سازی سیستم احراز هویت
--
-- این migration فقط ساختار را می‌سازد:
--
--   schema extensions
--   pgcrypto
--   schema auth
--   auth.users
--   auth.jwt_config   (خالی)
--
-- منطق تولید JWT و RPCهای signup/login در V003 قرار دارد.
--
-- نکته امنیتی:
-- اطلاعات حساس کاربران داخل schema خصوصی auth قرار می‌گیرد و مستقیماً
-- از طریق PostgREST expose نمی‌شود.
--
-- هیچ مقدار secret ای داخل این فایل نوشته نمی‌شود.
-- جدول auth.jwt_config خالی ساخته می‌شود و مقدار آن توسط db-secrets پر می‌شود.
-- ============================================================================

-- ============================================================================
-- 1. schema مخصوص extensionها
-- ============================================================================

CREATE SCHEMA extensions;

REVOKE ALL ON SCHEMA extensions FROM PUBLIC;

-- ============================================================================
-- 2. فعال کردن pgcrypto
-- ============================================================================
--
-- از pgcrypto برای دو کار استفاده می‌کنیم:
--
--   1. hash کردن password با bcrypt
--   2. امضای JWT با HMAC SHA-256
--
-- توجه:
-- اینجا IF NOT EXISTS واقعاً معنا دارد و صرفاً برای پنهان کردن drift نیست؛
-- ممکن است extension از قبل در image پایه فعال شده باشد.
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto WITH SCHEMA extensions;

-- ============================================================================
-- 3. schema خصوصی Authentication
-- ============================================================================
--
-- این schema در PGRST_DB_SCHEMAS قرار نمی‌گیرد.
--
-- بنابراین:
--
-- /auth/users
--
-- هیچ‌وقت endpoint عمومی نخواهد شد.
-- ============================================================================

CREATE SCHEMA auth;

REVOKE ALL ON SCHEMA auth FROM PUBLIC;

REVOKE ALL ON SCHEMA auth FROM anon;

REVOKE ALL ON SCHEMA auth FROM app_user;

REVOKE ALL ON SCHEMA auth FROM app_admin;

-- ============================================================================
-- 4. جدول کاربران
-- ============================================================================
--
-- هیچ password خامی ذخیره نمی‌شود.
--
-- role:
--
--   app_user
--   app_admin
--
-- کاربر signup شده همیشه app_user خواهد بود.
-- app_admin فقط باید توسط administrator سیستم تعیین شود.
-- ============================================================================

CREATE TABLE auth.users (
    id uuid PRIMARY KEY DEFAULT extensions.gen_random_uuid (),
    email text NOT NULL,
    password_hash text NOT NULL,
    role text NOT NULL DEFAULT 'app_user' CHECK (
        role IN ('app_user', 'app_admin')
    ),
    is_active boolean NOT NULL DEFAULT true,
    created_at timestamptz NOT NULL DEFAULT now()
);

-- ============================================================================
-- 5. email باید case-insensitive یکتا باشد
-- ============================================================================
--
-- بنابراین:
--
-- Jalal@example.com
-- jalal@example.com
--
-- دو کاربر متفاوت محسوب نمی‌شوند.
-- ============================================================================

CREATE UNIQUE INDEX users_email_lower_unique ON auth.users (lower(email));

-- ============================================================================
-- 6. هیچ API role مستقیماً به users دسترسی ندارد
-- ============================================================================

REVOKE ALL ON auth.users FROM PUBLIC;

REVOKE ALL ON auth.users FROM anon;

REVOKE ALL ON auth.users FROM app_user;

REVOKE ALL ON auth.users FROM app_admin;

-- ============================================================================
-- 7. محل نگهداری JWT Secret
-- ============================================================================
--
-- PostgREST مقدار JWT secret را از Environment می‌خواند.
--
-- Database هم برای تولید همان JWT باید همان secret را داشته باشد.
--
-- این جدول اینجا فقط ساخته می‌شود؛ مقدار آن توسط سرویس db-secrets
-- و از روی PGRST_JWT_SECRET پر می‌شود.
--
-- API roleها هیچ دسترسی مستقیمی به این جدول ندارند.
-- ============================================================================

CREATE TABLE auth.jwt_config (
    id boolean PRIMARY KEY DEFAULT true CHECK (id),
    secret text NOT NULL
);

REVOKE ALL ON auth.jwt_config FROM PUBLIC;

REVOKE ALL ON auth.jwt_config FROM anon;

REVOKE ALL ON auth.jwt_config FROM app_user;

REVOKE ALL ON auth.jwt_config FROM app_admin;

-- ============================================================================
-- 8. امنیت Default Privileges داخل auth
-- ============================================================================

ALTER DEFAULT PRIVILEGES IN SCHEMA auth
REVOKE ALL ON TABLES
FROM PUBLIC;

ALTER DEFAULT PRIVILEGES IN SCHEMA auth
REVOKE
EXECUTE ON FUNCTIONS
FROM PUBLIC;
