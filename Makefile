.PHONY: up down restart docs logs ps clean

# ---------------------------------------------------------------------------
# Start
# ---------------------------------------------------------------------------

up:
	@printf "\n▶ Starting PostgreSQL...\n"
	@docker compose up -d db >/dev/null

	@printf "⏳ Waiting for PostgreSQL..."
	@until [ "$$(docker inspect --format='{{.State.Health.Status}}' "$$(docker compose ps -q db)")" = "healthy" ]; do \
		printf "."; \
		sleep 1; \
	done
	@printf " ready\n"

	@printf "\n▶ Syncing Swagger documentation...\n"
	@docker compose run --rm swagger-docs >/dev/null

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
	@docker compose down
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
	@docker compose down -v --remove-orphans
	@printf "✓ Environment cleaned\n"