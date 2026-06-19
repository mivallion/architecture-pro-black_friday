#!/bin/bash

###
# Настройка репликации Redis: 1 мастер + 2 реплики
###

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${YELLOW}Настройка Redis Master-Replica репликации...${NC}"

echo "  redis_1 (173.17.0.2:6379) — мастер"
echo "  redis_2 (173.17.0.3:6379) — реплика"
echo "  redis_3 (173.17.0.4:6379) — реплика"

docker exec redis_2 redis-cli REPLICAOF 173.17.0.2 6379
docker exec redis_3 redis-cli REPLICAOF 173.17.0.2 6379

echo ""
echo "  Статус репликации:"
docker exec redis_1 redis-cli INFO replication | grep -E 'role|connected_slaves|slave[0-9]'

echo -e "\n${GREEN}Redis репликация настроена${NC}"
