-- ============================================================================
-- 03-todos.sql
--
-- جدول نمونه Todo برای تست Authorization با:
--
--   JWT
--   PostgreSQL Roles
--   GRANT
--   Row Level Security (RLS)
--
-- هدف:
--
-- کاربر A:
--   ✓ Todo خودش را ببیند
--   ✓ Todo برای خودش بسازد
--   ✓ Todo خودش را تغییر دهد
--   ✓ Todo خودش را حذف کند
--
--   ✗ Todo کاربر B را نبیند
--   ✗ Todo کاربر B را تغییر ندهد
--   ✗ Todo برای کاربر B نسازد
--
-- ---------------------------------------------------------------------------
-- JWT:
--
-- {
--   "sub": "USER_UUID",
--   "role": "app_user"
-- }
--
-- تابع public.current_user_id() که در 01-init.sql ساخته شد،
-- مقدار sub را از JWT استخراج می‌کند.
-- ============================================================================

-- ============================================================================
-- 1. ساخت جدول todos
-- ============================================================================

CREATE TABLE IF NOT EXISTS public.todos (

-- شناسه Todo
id uuid PRIMARY KEY DEFAULT extensions.gen_random_uuid (),

-- مالک Todo
--
-- نکته مهم:
-- مقدار این ستون توسط Client تعیین نمی‌شود.
-- به صورت خودکار از JWT گرفته می‌شود.
user_id uuid NOT NULL DEFAULT public.current_user_id (),

-- عنوان Todo
title text NOT NULL,

-- توضیحات اختیاری
description text,

-- وضعیت انجام
completed boolean NOT NULL DEFAULT false,

-- زمان ایجاد
created_at timestamptz NOT NULL DEFAULT now(),

-- زمان آخرین تغییر
updated_at timestamptz NOT NULL DEFAULT now(),

-- عنوان خالی قبول نمی‌کنیم.
CONSTRAINT todos_title_not_empty
        CHECK (length(trim(title)) > 0)
);

-- ============================================================================
-- 2. Foreign Key به auth.users
-- ============================================================================
--
-- هر Todo حتماً باید متعلق به یک User واقعی باشد.
-- ============================================================================

DO $$
BEGIN

    IF NOT EXISTS (
        SELECT 1
        FROM pg_constraint
        WHERE conname = 'todos_user_id_fkey'
          AND conrelid = 'public.todos'::regclass
    ) THEN

        ALTER TABLE public.todos
        ADD CONSTRAINT todos_user_id_fkey
        FOREIGN KEY (user_id)
        REFERENCES auth.users(id)
        ON DELETE CASCADE;

    END IF;

END;
$$;

-- ============================================================================
-- 3. Index
-- ============================================================================
--
-- RLS دائماً روی user_id فیلتر می‌کند.
--
-- بنابراین index روی user_id مهم است.
-- ============================================================================

CREATE INDEX IF NOT EXISTS todos_user_id_idx ON public.todos (user_id);

-- برای queryهایی مثل:
--
-- GET /todos?completed=eq.false

CREATE INDEX IF NOT EXISTS todos_user_completed_idx ON public.todos (user_id, completed);

-- ============================================================================
-- 4. updated_at trigger
-- ============================================================================
--
-- هر بار Todo تغییر کند updated_at خودکار تغییر می‌کند.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.set_updated_at()
RETURNS trigger
LANGUAGE plpgsql
SET search_path = pg_catalog
AS $$
BEGIN

    NEW.updated_at = now();

    RETURN NEW;

END;
$$;

REVOKE ALL ON FUNCTION public.set_updated_at () FROM PUBLIC;

DROP TRIGGER IF EXISTS todos_set_updated_at ON public.todos;

CREATE TRIGGER todos_set_updated_at
BEFORE UPDATE
ON public.todos
FOR EACH ROW
EXECUTE FUNCTION public.set_updated_at();

-- ============================================================================
-- 5. حذف دسترسی‌های پیش‌فرض
-- ============================================================================

REVOKE ALL ON public.todos FROM PUBLIC;

REVOKE ALL ON public.todos FROM anon;

REVOKE ALL ON public.todos FROM app_user;

-- ============================================================================
-- 6. دسترسی app_user
-- ============================================================================
--
-- app_user اجازه CRUD دارد.
--
-- اما:
--
-- GRANT به تنهایی مشخص نمی‌کند کدام Row قابل دسترسی است.
--
-- محدودیت Rowها را RLS تعیین خواهد کرد.
-- ============================================================================

GRANT SELECT, INSERT, UPDATE, DELETE ON public.todos TO app_user;

-- ============================================================================
-- 7. دسترسی app_admin
-- ============================================================================
--
-- admin اجازه CRUD روی تمام Todoها دارد.
-- ============================================================================

GRANT SELECT, INSERT, UPDATE, DELETE ON public.todos TO app_admin;

-- ============================================================================
-- 8. فعال کردن Row Level Security
-- ============================================================================

ALTER TABLE public.todos ENABLE ROW LEVEL SECURITY;

-- ============================================================================
-- 9. اجباری کردن RLS
-- ============================================================================
--
-- این گزینه باعث می‌شود owner جدول هم در حالت عادی تحت RLS قرار گیرد.
--
-- PostgreSQL superuser همچنان می‌تواند RLS را bypass کند.
-- ============================================================================

ALTER TABLE public.todos FORCE ROW LEVEL SECURITY;

-- ============================================================================
-- 10. Policy مربوط به SELECT
-- ============================================================================
--
-- app_user فقط Rowهایی را می‌بیند که:
--
-- todos.user_id == JWT.sub
-- ============================================================================

DROP POLICY IF EXISTS todos_select_own ON public.todos;

CREATE POLICY todos_select_own ON public.todos FOR
SELECT TO app_user USING (
        user_id = public.current_user_id ()
    );

-- ============================================================================
-- 11. Policy مربوط به INSERT
-- ============================================================================
--
-- WITH CHECK مشخص می‌کند Row جدید اجازه insert شدن دارد یا خیر.
--
-- user_id باید برابر JWT.sub باشد.
-- ============================================================================

DROP POLICY IF EXISTS todos_insert_own ON public.todos;

CREATE POLICY todos_insert_own ON public.todos FOR INSERT TO app_user
WITH
    CHECK (
        user_id = public.current_user_id ()
    );

-- ============================================================================
-- 12. Policy مربوط به UPDATE
-- ============================================================================
--
-- USING:
--   مشخص می‌کند کاربر کدام Row را اجازه دارد پیدا/ویرایش کند.
--
-- WITH CHECK:
--   مشخص می‌کند Row بعد از تغییر همچنان معتبر است یا خیر.
--
-- این قسمت مهم است چون مانع این می‌شود که user_id بعد از UPDATE
-- به user دیگری تغییر داده شود.
-- ============================================================================

DROP POLICY IF EXISTS todos_update_own ON public.todos;

CREATE POLICY todos_update_own ON public.todos
FOR UPDATE
    TO app_user USING (
        user_id = public.current_user_id ()
    )

WITH CHECK ( user_id = public.current_user_id () );

-- ============================================================================
-- 13. Policy مربوط به DELETE
-- ============================================================================

DROP POLICY IF EXISTS todos_delete_own ON public.todos;

CREATE POLICY todos_delete_own ON public.todos FOR DELETE TO app_user USING (
    user_id = public.current_user_id ()
);

-- ============================================================================
-- 14. Policy مربوط به Admin
-- ============================================================================
--
-- app_admin تمام Rowها را می‌تواند مدیریت کند.
--
-- true یعنی هیچ محدودیت Row-level برای این role وجود ندارد.
-- ============================================================================

DROP POLICY IF EXISTS todos_admin_all ON public.todos;

CREATE POLICY todos_admin_all ON public.todos FOR ALL TO app_admin USING (true)
WITH
    CHECK (true);

-- ============================================================================
-- 15. reload کردن Schema Cache
-- ============================================================================

NOTIFY pgrst, 'reload schema';

-- ============================================================================
-- نتیجه
--
--
-- anonymous:
--
--     GET /todos
--          │
--          ▼
--         anon
--          │
--          ✗
--
--
-- authenticated:
--
--     JWT
--     {
--       "sub": "USER-A",
--       "role": "app_user"
--     }
--
--          │
--          ▼
--
--       app_user
--
--          │
--          ▼
--
--       RLS Policy
--
--          │
--          ▼
--
--     user_id = USER-A
--
--
-- بنابراین:
--
-- User A  ──────► Todo A1 ✓
--         ──────► Todo A2 ✓
--         ──────► Todo B1 ✗
--
-- User B  ──────► Todo A1 ✗
--         ──────► Todo A2 ✗
--         ──────► Todo B1 ✓
--
-- ============================================================================