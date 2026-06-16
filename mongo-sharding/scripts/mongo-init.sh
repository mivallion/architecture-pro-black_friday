#!/bin/bash

###
# Инициализация кластера MongoDB Sharding
#
# Порядок инициализации:
#   1. Ожидание доступности всех сервисов
#   2. Инициализация Config Server (replica set config_server)
#   3. Инициализация Shard 1 (replica set shard1)
#   4. Инициализация Shard 2 (replica set shard2)
#   5. Добавление шардов через mongos_router
#   6. Включение шардирования для somedb.helloDoc
#   7. Вставка тестовых данных
###

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

echo -e "${YELLOW}========================================${NC}"
echo -e "${YELLOW}  Инициализация MongoDB Sharding Cluster${NC}"
echo -e "${YELLOW}========================================${NC}"

# --------------------------------------------------
# Шаг 1: Ожидание доступности сервисов
# --------------------------------------------------
wait_for_service() {
    local service=$1
    local port=$2
    local max_attempts=30
    local attempt=1

    echo -n "Ожидание $service (:$port) ..."
    while [ $attempt -le $max_attempts ]; do
        if docker compose exec -T "$service" mongosh --quiet --port "$port" --eval "db.adminCommand('ping')" > /dev/null 2>&1; then
            echo -e " ${GREEN}OK${NC}"
            return 0
        fi
        echo -n "."
        sleep 2
        attempt=$((attempt + 1))
    done
    echo -e " ${RED}FAILED${NC}"
    return 1
}

echo -e "\n${YELLOW}[1/7] Проверка доступности mongod-сервисов${NC}"
wait_for_service configSrv 27017 || exit 1
wait_for_service shard1    27018 || exit 1
wait_for_service shard2    27019 || exit 1

# --------------------------------------------------
# Шаг 2: Инициализация Config Server
# --------------------------------------------------
echo -e "\n${YELLOW}[2/7] Инициализация Config Server (config_server)${NC}"
docker compose exec -T configSrv mongosh --quiet --port 27017 --eval '
rs.initiate({
  _id: "config_server",
  configsvr: true,
  members: [{ _id: 0, host: "configSrv:27017" }]
})
' 2>/dev/null || echo -e "  ${GREEN}Config Server уже инициализирован${NC}"

sleep 3

# --------------------------------------------------
# Шаг 3: Инициализация Shard 1
# --------------------------------------------------
echo -e "\n${YELLOW}[3/7] Инициализация Shard 1 (shard1)${NC}"
docker compose exec -T shard1 mongosh --quiet --port 27018 --eval '
rs.initiate({
  _id: "shard1",
  members: [{ _id: 0, host: "shard1:27018" }]
})
' 2>/dev/null || echo -e "  ${GREEN}Shard 1 уже инициализирован${NC}"

sleep 3

# --------------------------------------------------
# Шаг 4: Инициализация Shard 2
# --------------------------------------------------
echo -e "\n${YELLOW}[4/7] Инициализация Shard 2 (shard2)${NC}"
docker compose exec -T shard2 mongosh --quiet --port 27019 --eval '
rs.initiate({
  _id: "shard2",
  members: [{ _id: 0, host: "shard2:27019" }]
})
' 2>/dev/null || echo -e "  ${GREEN}Shard 2 уже инициализирован${NC}"

sleep 3

# --------------------------------------------------
# Шаг 5: Ожидание mongos_router (теперь config_server готов)
# --------------------------------------------------
echo -e "\n${YELLOW}[5/7] Ожидание mongos_router${NC}"
wait_for_service mongos_router 27020 || exit 1

# --------------------------------------------------
# Шаг 6: Добавление шардов через mongos_router
# --------------------------------------------------
echo -e "\n${YELLOW}[6/7] Добавление шардов через mongos_router${NC}"

echo "  Добавление shard1..."
docker compose exec -T mongos_router mongosh --quiet --port 27020 --eval 'sh.addShard("shard1/shard1:27018")'

echo "  Добавление shard2..."
docker compose exec -T mongos_router mongosh --quiet --port 27020 --eval 'sh.addShard("shard2/shard2:27019")'

echo ""
echo "  Статус шардирования:"
docker compose exec -T mongos_router mongosh --quiet --port 27020 --eval 'sh.status()'

# --------------------------------------------------
# Шаг 7: Настройка шардирования и вставка данных
# --------------------------------------------------
echo -e "\n${YELLOW}[7/7] Включение шардирования somedb и вставка данных${NC}"

docker compose exec -T mongos_router mongosh --quiet --port 27020 --eval '
sh.enableSharding("somedb");
sh.shardCollection("somedb.helloDoc", { age: "hashed" });
print("Шардирование включено для somedb.helloDoc (хеш по age)");
'

echo "  Вставка 1000 тестовых документов..."
docker compose exec -T mongos_router mongosh --quiet --port 27020 <<'EOF'
use somedb
for(var i = 0; i < 1000; i++) {
  db.helloDoc.insertOne({age:i, name:"ly"+i})
}
print("Вставлено 1000 документов в somedb.helloDoc")
EOF

# --------------------------------------------------
# Проверка распределения данных по шардам
# --------------------------------------------------
echo ""
echo -e "${YELLOW}Проверка распределения данных по шардам:${NC}"

SHARD1_COUNT=$(docker compose exec -T shard1 mongosh --quiet --port 27018 --eval '
db.getSiblingDB("somedb").helloDoc.countDocuments()
' 2>/dev/null | tail -1)

SHARD2_COUNT=$(docker compose exec -T shard2 mongosh --quiet --port 27019 --eval '
db.getSiblingDB("somedb").helloDoc.countDocuments()
' 2>/dev/null | tail -1)

echo ""
echo "  docker exec -it shard1 mongosh --port 27018"
echo "  > use somedb;"
echo "  > db.helloDoc.countDocuments();"
echo "  Результат — ${SHARD1_COUNT} документов."
echo ""
echo "  docker exec -it shard2 mongosh --port 27019"
echo "  > use somedb;"
echo "  > db.helloDoc.countDocuments();"
echo "  Результат — ${SHARD2_COUNT} документов."

echo ""
echo "  Всего через mongos:"
docker compose exec -T mongos_router mongosh --quiet --port 27020 --eval '
print(db.getSiblingDB("somedb").helloDoc.countDocuments())
'

# --------------------------------------------------
# Готово
# --------------------------------------------------
echo -e "\n${GREEN}========================================${NC}"
echo -e "${GREEN}  Инициализация кластера завершена${NC}"
echo -e "${GREEN}========================================${NC}"
echo ""
echo "  Статус кластера: http://localhost:8080"
