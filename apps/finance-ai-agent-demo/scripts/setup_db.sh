#!/bin/bash
# Oracle AI Database 26ai container setup script

set -e

CONTAINER_NAME="oracle-ai-demo"
VOLUME_NAME="oracle_ai_demo_data"
ORACLE_PWD="OraclePwd_2025"
IMAGE="container-registry.oracle.com/database/free:latest"
CONTAINER_CLI="${AFSA_CONTAINER_CLI:-container}"

echo "=== Oracle AI Database Setup ==="
echo "Container runtime: ${CONTAINER_CLI}"
echo ""

if ! command -v "${CONTAINER_CLI}" >/dev/null 2>&1; then
    echo "ERROR: '${CONTAINER_CLI}' is not installed or not on your PATH."
    if [ "${CONTAINER_CLI}" = "container" ]; then
        echo "  Install Apple's container CLI, then run: container system start"
        echo "  To use Docker instead: AFSA_CONTAINER_CLI=docker bash scripts/setup_db.sh"
    fi
    exit 1
fi

if [ "${CONTAINER_CLI}" = "container" ]; then
    if ! container system status >/dev/null 2>&1; then
        echo "Apple container services are not running."
        echo "Starting them now with: container system start"
        container system start
    fi
fi

container_exists() {
    "${CONTAINER_CLI}" inspect "${CONTAINER_NAME}" >/dev/null 2>&1
}

container_is_running() {
    "${CONTAINER_CLI}" exec "${CONTAINER_NAME}" true >/dev/null 2>&1
}

container_exec() {
    "${CONTAINER_CLI}" exec "${CONTAINER_NAME}" "$@"
}

# Check if container already exists
if container_exists; then
    echo "Container '${CONTAINER_NAME}' already exists."
    if container_is_running; then
        echo "Container is already running."
    else
        echo "Starting existing container..."
        "${CONTAINER_CLI}" start "${CONTAINER_NAME}"
    fi
else
    echo "Creating new Oracle container..."
    if [ "${CONTAINER_CLI}" = "container" ]; then
        container volume inspect "${VOLUME_NAME}" >/dev/null 2>&1 || container volume create "${VOLUME_NAME}"
        "${CONTAINER_CLI}" run -d \
            --name "${CONTAINER_NAME}" \
            -p 1521:1521 -p 5500:5500 \
            -e ORACLE_PWD="${ORACLE_PWD}" \
            -e ORACLE_SID=FREE \
            -e ORACLE_PDB=FREEPDB1 \
            --mount type=volume,source="${VOLUME_NAME}",target=/opt/oracle/oradata \
            "${IMAGE}"
    else
        "${CONTAINER_CLI}" run -d \
            --name "${CONTAINER_NAME}" \
            -p 1521:1521 -p 5500:5500 \
            -e ORACLE_PWD="${ORACLE_PWD}" \
            -e ORACLE_SID=FREE \
            -e ORACLE_PDB=FREEPDB1 \
            -v "${VOLUME_NAME}":/opt/oracle/oradata \
            "${IMAGE}"
    fi
fi

echo ""
echo "Waiting for database to be ready (this may take 2-3 minutes)..."
echo ""

# Wait for database to be ready
DB_READY=0
for i in $(seq 1 60); do
    if container_exec bash -c "echo 'SELECT 1 FROM DUAL;' | sqlplus -s / as sysdba 2>/dev/null | grep -q '1'" 2>/dev/null; then
        echo "Database is ready!"
        DB_READY=1
        break
    fi
    printf "."
    sleep 5
done

echo ""

if [ "${DB_READY}" -ne 1 ]; then
    echo "ERROR: Database did not become ready in time."
    echo "Check logs with: ${CONTAINER_CLI} logs ${CONTAINER_NAME}"
    exit 1
fi

# Fix listener for ARM Macs
echo "Fixing listener configuration..."
container_exec bash -lc '
    export ORACLE_HOME=${ORACLE_HOME:-/opt/oracle/product/26ai/dbhomeFree}
    export PATH=$ORACLE_HOME/bin:$PATH
    if [ -f "$ORACLE_HOME/network/admin/listener.ora" ]; then
        sed -i "s/(HOST *= *[^)]*)/(HOST = 0.0.0.0)/" "$ORACLE_HOME/network/admin/listener.ora"
        lsnrctl stop 2>/dev/null || true
        lsnrctl start
        echo "ALTER SYSTEM REGISTER;" | sqlplus -s / as sysdba
        echo "Listener fixed."
    else
        echo "Listener.ora not found at expected path, skipping."
    fi
' 2>/dev/null || echo "Warning: Could not fix listener (may not be needed)"

# Increase vector memory pool for HNSW indexes
echo "Configuring vector memory pool (requires DB restart)..."
container_exec bash -c '
    sqlplus -s / as sysdba <<EOF
ALTER SYSTEM SET vector_memory_size=512M SCOPE=SPFILE;
SHUTDOWN IMMEDIATE;
STARTUP;
ALTER PLUGGABLE DATABASE ALL OPEN;
ALTER SYSTEM REGISTER;
EOF
' 2>/dev/null && echo "Vector memory set to 512M." || echo "Warning: Could not set vector memory (may need manual config)"

echo ""
echo "=== Setup complete ==="
echo "Connection string: 127.0.0.1:1521/FREEPDB1"
echo "Admin password: ${ORACLE_PWD}"
echo ""
