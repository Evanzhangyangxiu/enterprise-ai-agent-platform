.PHONY: init build up down restart logs ps api-logs db-shell redis-shell health clean prod-up prod-down

init:
	cp .env.example .env
	mkdir -p logs storage

build:
	docker compose build

up:
	docker compose up -d --build

down:
	docker compose down

restart:
	docker compose restart

logs:
	docker compose logs -f

api-logs:
	docker compose logs -f api

ps:
	docker compose ps

db-shell:
	docker compose exec postgres psql -U agent_user -d agent_db

redis-shell:
	docker compose exec redis redis-cli

health:
	curl -s http://127.0.0.1:8000/api/v1/docker-deploy/health | python -m json.tool

nginx-health:
	curl -s http://127.0.0.1:8080/api/v1/docker-deploy/health | python -m json.tool

clean:
	docker compose down -v
	rm -rf logs/* storage/*

prod-up:
	docker compose -f docker-compose.yml -f docker-compose.prod.yml up -d --build

prod-down:
	docker compose -f docker-compose.yml -f docker-compose.prod.yml down