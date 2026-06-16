#!/bin/bash

###
# Инициализация кластера MongoDB Sharding + Replication
#
# Топология:
#   Config Server — 3 узла (config_server replica set)
#   Shard 1      — 3 узла (shard1 replica set)
#   Shard 2      — 3 узла (shard2 replica set)
#   mongos_router — 1 экземпляр
#
# Порядок инициализации:
#   1. Ожидание всех mongod-сервисов
#   2. Инициализация Config Server (config_server) — 3 ноды
#   3. Инициализация Shard 1 (shard1) — 3 ноды
#   4. Инициализация Shard 2 (shard2) — 3 ноды
#   5. Ожидание mongos_router
#   6. Добавление шардов
#   7. Включение шардирования и вставка данных
###

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
NC='\033[0m'

echo -e "${YELLOW}========================================${NC}"
echo -e "${YELLOW}  Инициализация MongoDB Sharding + Repl${NC}"
echo -e "${YELLOW}========================================${NC}"

# --------------------------------------------------
# Шаг 1: Ожидание доступности mongod-сервисов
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
wait_for_service configSrv-1 27017 || exit 1
wait_for_service configSrv-2 27027 || exit 1
wait_for_service configSrv-3 27037 || exit 1
wait_for_service shard1-1 27018 || exit 1
wait_for_service shard1-2 27028 || exit 1
wait_for_service shard1-3 27038 || exit 1
wait_for_service shard2-1 27019 || exit 1
wait_for_service shard2-2 27029 || exit 1
wait_for_service shard2-3 27039 || exit 1

# --------------------------------------------------
# Шаг 2: Инициализация Config Server (3 ноды)
# --------------------------------------------------
echo -e "\n${YELLOW}[2/7] Инициализация Config Server (config_server)${NC}"
docker compose exec -T configSrv-1 mongosh --quiet --port 27017 --eval '
rs.initiate({
  _id: "config_server",
  configsvr: true,
  members: [
    { _id: 0, host: "configSrv-1:27017" },
    { _id: 1, host: "configSrv-2:27027" },
    { _id: 2, host: "configSrv-3:27037" }
  ]
})
' 2>/dev/null || echo -e "  ${GREEN}Config Server уже инициализирован${NC}"

sleep 5

# --------------------------------------------------
# Шаг 3: Инициализация Shard 1 (3 ноды)
# --------------------------------------------------
echo -e "\n${YELLOW}[3/7] Инициализация Shard 1 (shard1)${NC}"
docker compose exec -T shard1-1 mongosh --quiet --port 27018 --eval '
rs.initiate({
  _id: "shard1",
  members: [
    { _id: 0, host: "shard1-1:27018" },
    { _id: 1, host: "shard1-2:27028" },
    { _id: 2, host: "shard1-3:27038" }
  ]
})
' 2>/dev/null || echo -e "  ${GREEN}Shard 1 уже инициализирован${NC}"

sleep 5

# --------------------------------------------------
# Шаг 4: Инициализация Shard 2 (3 ноды)
# --------------------------------------------------
echo -e "\n${YELLOW}[4/7] Инициализация Shard 2 (shard2)${NC}"
docker compose exec -T shard2-1 mongosh --quiet --port 27019 --eval '
rs.initiate({
  _id: "shard2",
  members: [
    { _id: 0, host: "shard2-1:27019" },
    { _id: 1, host: "shard2-2:27029" },
    { _id: 2, host: "shard2-3:27039" }
  ]
})
' 2>/dev/null || echo -e "  ${GREEN}Shard 2 уже инициализирован${NC}"

sleep 5

# --------------------------------------------------
# Шаг 5: Ожидание mongos_router
# --------------------------------------------------
echo -e "\n${YELLOW}[5/7] Ожидание mongos_router${NC}"
wait_for_service mongos_router 27020 || exit 1

# --------------------------------------------------
# Шаг 6: Добавление шардов через mongos_router
# --------------------------------------------------
echo -e "\n${YELLOW}[6/7] Добавление шардов через mongos_router${NC}"

echo "  Добавление shard1..."
docker compose exec -T mongos_router mongosh --quiet --port 27020 --eval \
  'sh.addShard("shard1/shard1-1:27018,shard1-2:27028,shard1-3:27038")'

echo "  Добавление shard2..."
docker compose exec -T mongos_router mongosh --quiet --port 27020 --eval \
  'sh.addShard("shard2/shard2-1:27019,shard2-2:27029,shard2-3:27039")'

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

SHARD1_COUNT=$(docker compose exec -T shard1-1 mongosh --quiet --port 27018 --eval '
db.getSiblingDB("somedb").helloDoc.countDocuments()
' 2>/dev/null | tail -1)

SHARD2_COUNT=$(docker compose exec -T shard2-1 mongosh --quiet --port 27019 --eval '
db.getSiblingDB("somedb").helloDoc.countDocuments()
' 2>/dev/null | tail -1)

echo ""
echo "  Shard 1 (primary shard1-1:27018): ${SHARD1_COUNT} документов"
echo "  Shard 2 (primary shard2-1:27019): ${SHARD2_COUNT} документов"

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
echo "  Топология: Config Server (3 узла) + Shard 1 (3 узла) + Shard 2 (3 узла)"
echo "  Статус кластера: http://localhost:8080"
