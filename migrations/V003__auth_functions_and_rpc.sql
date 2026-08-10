-- ============================================================================
-- V003__auth_functions_and_rpc.sql
--
-- لایه رفتاری سیستم احراز هویت
--
-- امکانات:
--
--   POST /rpc/signup
--   POST /rpc/login
--
-- Password:
--   با bcrypt و pgcrypto ذخیره می‌شود.
--
-- JWT:
--   با الگوریتم HS256 تولید می‌شود.
--
-- ساختار JWT:
--
-- {
--   "sub":  "UUID کاربر",
--   "role": "app_user",
--   "iat":  1234567890,
--   "exp":  1234571490
-- }
--
-- ساختار جداول این بخش در V002 ساخته شده است.
-- ============================================================================

-- ============================================================================
-- 1. helper برای Base64 URL
-- ============================================================================
--
-- JWT از Base64 معمولی استفاده نمی‌کند.
-- Base64URL باید:
--
--   +  -> -
--   /  -> _
--   =  حذف شود
--
-- همچنین newline احتمالی encode حذف می‌شود.
-- ============================================================================

CREATE FUNCTION auth.base64url(data bytea)
RETURNS text
LANGUAGE sql
IMMUTABLE
STRICT
SET search_path = pg_catalog
AS $$
    SELECT
        rtrim(
            translate(
                replace(encode(data, 'base64'), E'\n', ''),
                '+/',
                '-_'
            ),
            '='
        );
$$;

REVOKE ALL ON FUNCTION auth.base64url (bytea) FROM PUBLIC;

-- ============================================================================
-- 2. ساخت JWT با HS256
-- ============================================================================
--
-- JWT از سه بخش ساخته می‌شود:
--
-- header.payload.signature
--
-- Header:
--
-- {
--   "alg": "HS256",
--   "typ": "JWT"
-- }
--
-- Signature:
--
-- HMAC-SHA256(
--     base64url(header) + "." + base64url(payload),
--     JWT_SECRET
-- )
-- ============================================================================

CREATE FUNCTION auth.sign_jwt(payload jsonb)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, auth, extensions
AS $$
DECLARE
    header_json jsonb :=
        '{"alg":"HS256","typ":"JWT"}'::jsonb;

    encoded_header text;
    encoded_payload text;
    signing_input text;
    signature text;
    jwt_secret text;
BEGIN

    -- JWT secret خصوصی را دریافت می‌کنیم.
    SELECT c.secret
    INTO jwt_secret
    FROM auth.jwt_config AS c
    WHERE c.id = true;


    IF jwt_secret IS NULL OR length(jwt_secret) < 32 THEN
        RAISE EXCEPTION
            'JWT signing secret is missing or too short';
    END IF;


    -- Header
    encoded_header :=
        auth.base64url(
            convert_to(header_json::text, 'UTF8')
        );


    -- Payload
    encoded_payload :=
        auth.base64url(
            convert_to(payload::text, 'UTF8')
        );


    -- header.payload
    signing_input :=
        encoded_header || '.' || encoded_payload;


    -- Signature
    signature :=
        auth.base64url(
            extensions.hmac(
                signing_input,
                jwt_secret,
                'sha256'
            )
        );


    RETURN signing_input || '.' || signature;

END;
$$;

REVOKE ALL ON FUNCTION auth.sign_jwt (jsonb) FROM PUBLIC;

REVOKE ALL ON FUNCTION auth.sign_jwt (jsonb)
FROM anon, app_user, app_admin;

-- ============================================================================
-- 3. helper برای ساخت Access Token کاربر
-- ============================================================================
--
-- Token یک ساعت اعتبار دارد.
--
-- Claims:
--
-- sub
--     شناسه واقعی user
--
-- role
--     PostgreSQL role که PostgREST باید SET ROLE کند
--
-- iat
--     زمان صدور
--
-- exp
--     زمان انقضا
-- ============================================================================

CREATE FUNCTION auth.create_access_token(
    user_id uuid,
    user_role text
)
RETURNS text
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = pg_catalog, auth
AS $$
DECLARE
    issued_at bigint;
    expires_at bigint;
    payload jsonb;
BEGIN

    issued_at :=
        extract(epoch FROM now())::bigint;

    expires_at :=
        issued_at + 3600;


    payload :=
        jsonb_build_object(
            'sub', user_id::text,
            'role', user_role,
            'iat', issued_at,
            'exp', expires_at
        );


    RETURN auth.sign_jwt(payload);

END;
$$;

REVOKE ALL ON FUNCTION auth.create_access_token (uuid, text)
FROM PUBLIC;

REVOKE ALL ON FUNCTION auth.create_access_token (uuid, text)
FROM anon, app_user, app_admin;

-- ============================================================================
-- 4. Signup
-- ============================================================================
--
-- PostgREST endpoint:
--
-- POST /rpc/signup
--
-- Body:
--
-- {
--   "email": "jalal@example.com",
--   "password": "MyStrongPassword123"
-- }
--
-- توجه:
--
-- client نمی‌تواند role ارسال کند.
-- تمام signupها app_user هستند.
-- ============================================================================

CREATE FUNCTION public.signup(
    email text,
    password text,
    OUT user_id uuid,
    OUT access_token text,
    OUT token_type text,
    OUT expires_in integer
)
RETURNS record
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, extensions
AS $$
DECLARE
    normalized_email text;
    new_user auth.users%ROWTYPE;
BEGIN

    -- حذف فاصله و lowercase کردن email
    normalized_email :=
        lower(trim($1));


    -- ------------------------------------------------------------------------
    -- Validation ساده Email
    -- ------------------------------------------------------------------------

    IF normalized_email IS NULL
       OR normalized_email = ''
       OR position('@' IN normalized_email) <= 1
    THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'invalid email';
    END IF;


    -- ------------------------------------------------------------------------
    -- Validation Password
    -- ------------------------------------------------------------------------

    IF $2 IS NULL OR length($2) < 8 THEN
        RAISE EXCEPTION USING
            ERRCODE = '22023',
            MESSAGE = 'password must contain at least 8 characters';
    END IF;


    -- ------------------------------------------------------------------------
    -- جلوگیری از ثبت email تکراری
    -- ------------------------------------------------------------------------

    IF EXISTS (
        SELECT 1
        FROM auth.users AS u
        WHERE lower(u.email) = normalized_email
    ) THEN

        RAISE EXCEPTION USING
            ERRCODE = '23505',
            MESSAGE = 'email already exists';

    END IF;


    -- ------------------------------------------------------------------------
    -- ساخت User
    --
    -- crypt + gen_salt('bf') => bcrypt
    -- ------------------------------------------------------------------------

    INSERT INTO auth.users (
        email,
        password_hash,
        role
    )
    VALUES (
        normalized_email,

        extensions.crypt(
            $2,
            extensions.gen_salt('bf')
        ),

        'app_user'
    )
    RETURNING *
    INTO new_user;


    -- ------------------------------------------------------------------------
    -- تولید Access Token
    -- ------------------------------------------------------------------------

    user_id :=
        new_user.id;

    access_token :=
        auth.create_access_token(
            new_user.id,
            new_user.role
        );

    token_type :=
        'Bearer';

    expires_in :=
        3600;


    RETURN;

END;
$$;

-- ============================================================================
-- 5. Permission مربوط به Signup
-- ============================================================================
--
-- فقط anonymous user باید بتواند signup انجام دهد.
-- app_user هم در صورت نیاز می‌تواند داشته باشد، ولی در این معماری لازم نیست.
-- ============================================================================

REVOKE ALL ON FUNCTION public.signup (text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.signup (text, text) TO anon;

-- ============================================================================
-- 6. Login
-- ============================================================================
--
-- PostgREST endpoint:
--
-- POST /rpc/login
--
-- Body:
--
-- {
--   "email": "jalal@example.com",
--   "password": "MyStrongPassword123"
-- }
--
-- مراحل:
--
--   1. User بر اساس Email پیدا می‌شود.
--   2. bcrypt password بررسی می‌شود.
--   3. active بودن user بررسی می‌شود.
--   4. JWT صادر می‌شود.
-- ============================================================================

CREATE FUNCTION public.login(
    email text,
    password text,
    OUT access_token text,
    OUT token_type text,
    OUT expires_in integer
)
RETURNS record
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, auth, extensions
AS $$
DECLARE
    normalized_email text;
    found_user auth.users%ROWTYPE;
BEGIN

    normalized_email :=
        lower(trim($1));


    -- ------------------------------------------------------------------------
    -- پیدا کردن user
    -- ------------------------------------------------------------------------

    SELECT u.*
    INTO found_user
    FROM auth.users AS u
    WHERE lower(u.email) = normalized_email
    LIMIT 1;


    -- ------------------------------------------------------------------------
    -- نکته امنیتی مهم:
    --
    -- برای email اشتباه و password اشتباه یک message یکسان می‌دهیم
    -- تا attacker نتواند تشخیص دهد یک email در سیستم وجود دارد یا نه.
    -- ------------------------------------------------------------------------

    IF found_user.id IS NULL THEN

        RAISE invalid_password
        USING MESSAGE = 'invalid email or password';

    END IF;


    -- ------------------------------------------------------------------------
    -- بررسی password
    --
    -- bcrypt:
    --
    -- crypt(input_password, stored_hash) = stored_hash
    -- ------------------------------------------------------------------------

    IF extensions.crypt(
        $2,
        found_user.password_hash
    ) <> found_user.password_hash
    THEN

        RAISE invalid_password
        USING MESSAGE = 'invalid email or password';

    END IF;


    -- ------------------------------------------------------------------------
    -- بررسی فعال بودن حساب
    -- ------------------------------------------------------------------------

    IF found_user.is_active IS NOT TRUE THEN

        RAISE insufficient_privilege
        USING MESSAGE = 'user account is disabled';

    END IF;


    -- ------------------------------------------------------------------------
    -- صدور JWT
    -- ------------------------------------------------------------------------

    access_token :=
        auth.create_access_token(
            found_user.id,
            found_user.role
        );

    token_type :=
        'Bearer';

    expires_in :=
        3600;


    RETURN;

END;
$$;

-- ============================================================================
-- 7. Permission مربوط به Login
-- ============================================================================

REVOKE ALL ON FUNCTION public.login (text, text) FROM PUBLIC;

GRANT EXECUTE ON FUNCTION public.login (text, text) TO anon;
