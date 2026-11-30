CREATE EXTENSION IF NOT EXISTS vector;

CREATE TABLE IF NOT EXISTS docker_deploy_health (
    id BIGSERIAL PRIMARY KEY,
    name VARCHAR(128) NOT NULL,
    created_at TIMESTAMP NOT NULL DEFAULT NOW()
);

INSERT INTO docker_deploy_health (name)
VALUES ('docker_init_ok')
ON CONFLICT DO NOTHING;