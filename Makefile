.PHONY: up down restart docs logs ps clean migrate migration-info migration-validate secrets

# ---------------------------------------------------------------------------
# Start
#
# ترتیب اجرا مهم است:
#
#   1. توقف PostgREST و Swagger
#      تا وقتی migration کامل نشده، هیچ APIای نباید به دیتابیس سرویس بدهد.
#   2. بالا آوردن PostgreSQL و صبر تا healthy شدن
#   3. اجرای migrationها
#   4. اعمال secretها
#   5. sync کردن مستندات Swagger
#   6. تازه در پایان، بالا آوردن PostgREST و Swagger
#
# اگر هر کدام از مراحل ۳ تا ۵ شکست بخورد، make متوقف می‌شود و
# PostgREST و Swagger خاموش باقی می‌مانند.
# ---------------------------------------------------------------------------

up:
	@printf "\n▶ Stopping API services...\n"
	@docker compose stop postgrest swagger >/dev/null 2>&1 || true

	@printf "\n▶ Starting PostgreSQL...\n"
	@docker compose up -d db >/dev/null

	@printf "⏳ Waiting for PostgreSQL..."
	@until [ "$$(docker inspect --format='{{.State.Health.Status}}' "$$(docker compose ps -q db)")" = "healthy" ]; do \
		printf "."; \
		sleep 1; \
	done
	@printf " ready\n"

	@printf "\n▶ Running database migrations...\n"
	@docker compose run --rm migrate

	@printf "\n▶ Applying secrets...\n"
	@docker compose run --rm db-secrets

	@printf "\n▶ Syncing Swagger documentation...\n"
	@docker compose run --rm swagger-docs

	@printf "\n▶ Starting PostgREST and Swagger UI...\n"
	@docker compose up -d postgrest swagger >/dev/null

	@printf "\n✓ Stack is ready\n\n"
	@printf "  PostgREST   http://localhost:$${POSTGREST_PORT:-4000}\n"
	@printf "  Swagger UI  http://localhost:$${SWAGGER_PORT:-8080}\n"
	@printf "  PostgreSQL  localhost:$${POSTGRES_PORT:-5432}\n\n"


# ---------------------------------------------------------------------------
# Swagger docs
# ---------------------------------------------------------------------------

docs:
	@printf "▶ Syncing Swagger documentation...\n"
	@docker compose run --rm swagger-docs >/dev/null
	@printf "✓ Swagger documentation updated\n"


# ---------------------------------------------------------------------------
# Migrations
#
# migrations/ تنها مرجع ساختار دیتابیس است.
#
# نکته:
# Flyway با POSTGRES_USER متصل می‌شود (هویت migration)،
# در حالی که PostgREST همیشه با authenticator متصل می‌شود (هویت runtime).
# ---------------------------------------------------------------------------

migrate:
	@printf "▶ Running database migrations...\n"
	@docker compose run --rm migrate
	@printf "✓ Migrations applied\n"

migration-info:
	@docker compose run --rm migrate info

migration-validate:
	@printf "▶ Validating migrations...\n"
	@docker compose run --rm migrate validate
	@printf "✓ Migrations valid\n"


# ---------------------------------------------------------------------------
# Secrets
#
# مسیر rotation کردن secretها:
#
#   ویرایش .env  ->  make secrets  ->  restart postgrest
# ---------------------------------------------------------------------------

secrets:
	@printf "▶ Applying secrets...\n"
	@docker compose run --rm db-secrets
	@printf "✓ Secrets applied\n"


# ---------------------------------------------------------------------------
# Status
# ---------------------------------------------------------------------------

ps:
	@docker compose ps


# ---------------------------------------------------------------------------
# Logs
# ---------------------------------------------------------------------------

logs:
	@docker compose logs -f


# ---------------------------------------------------------------------------
# Stop
# ---------------------------------------------------------------------------

down:
	@printf "▶ Stopping stack...\n"
	@docker compose --profile tools down
	@printf "✓ Stack stopped\n"


# ---------------------------------------------------------------------------
# Restart
# ---------------------------------------------------------------------------

restart: down up


# ---------------------------------------------------------------------------
# Clean
# WARNING: removes PostgreSQL data
# ---------------------------------------------------------------------------

clean:
	@printf "⚠ Removing containers and database volume...\n"
	@docker compose --profile tools down -v --remove-orphans
	@printf "✓ Environment cleaned\n"