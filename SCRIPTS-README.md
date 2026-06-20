# Phase 2 Scripts & Configs

Files trong bundle này (ngoài docs):

## scripts/
- `create-db.sh` - Provision Postgres database + user cho app
- `create-redis-user.sh` - Provision Redis ACL user
- `deprovision-app.sh` - Cleanup hoàn toàn 1 app (đã fix bug heredoc)

## configs/
- `postgres/docker-compose.yml` - Postgres 16 container
- `redis/docker-compose.yml` - Redis 7 container với healthcheck fixed
- `redis/redis.conf` - Redis config (KHÔNG có inline comments)

## Install scripts vào /srv

```bash
sudo cp scripts/*.sh /srv/scripts/
sudo chmod +x /srv/scripts/create-db.sh /srv/scripts/create-redis-user.sh /srv/scripts/deprovision-app.sh
```

## Update configs (chỉ khi cần fix)

```bash
sudo cp configs/postgres/docker-compose.yml /srv/databases/postgres/docker-compose.yml
sudo cp configs/redis/docker-compose.yml /srv/databases/redis/docker-compose.yml
sudo cp configs/redis/redis.conf /srv/databases/redis/redis.conf

cd /srv/databases/postgres && sudo docker compose up -d --force-recreate
cd /srv/databases/redis && sudo docker compose up -d --force-recreate
```
