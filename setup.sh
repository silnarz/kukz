#!/bin/bash
set -e

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
RED='\033[0;31m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

INSTALL_DIR="/opt/mikvideo"
CONTAINER="mediamtx"
IMAGE="bluenviron/mediamtx:latest"
PORT=8889

echo -e "${BOLD}=== Установка MikVideo ===${NC}"
echo ""

# --- Проверка root ---
if [ "$EUID" -ne 0 ]; then
    echo -e "${RED}Запустите от root: sudo bash setup.sh${NC}"
    exit 1
fi

# --- Установка Docker ---
if ! command -v docker &>/dev/null; then
    echo -e "${CYAN}[1/6] Установка Docker...${NC}"
    curl -fsSL https://get.docker.com | sh
    systemctl enable docker
    systemctl start docker
    echo -e "  ${GREEN}Docker установлен${NC}"
else
    echo -e "${CYAN}[1/6] Docker уже установлен${NC}"
    systemctl is-active docker &>/dev/null || systemctl start docker
fi

# --- Проверка docker compose ---
if docker compose version &>/dev/null; then
    COMPOSE="docker compose"
elif docker-compose version &>/dev/null; then
    COMPOSE="docker-compose"
else
    echo -e "${YELLOW}Установка docker compose...${NC}"
    apt-get update && apt-get install -y docker-compose-plugin 2>/dev/null || true
    COMPOSE="docker compose"
fi

# --- Создание директории ---
echo -e "${CYAN}[2/6] Подготовка файлов...${NC}"
mkdir -p "$INSTALL_DIR"

# --- mediamtx.yml ---
cat > "$INSTALL_DIR/mediamtx.yml" << 'CONF'
protocols: [webrtc, rtsp]
rtspAddress: :8554
webrtcAddress: :8889
httpAddress: :8888
apiAddress: :9997

paths:
  ch01:
    source: rtsp://85.141.86.60:5050/ch01/0
    sourceProtocol: tcp
CONF

# --- index.html ---
cat > "$INSTALL_DIR/index.html" << 'HTML'
<!DOCTYPE html>
<html lang="ru">
<head>
<meta charset="UTF-8">
<meta name="viewport" content="width=device-width, initial-scale=1.0">
<title>Video</title>
<style>
  * { margin: 0; padding: 0; }
  html, body { width: 100%; height: 100%; background: #000; overflow: hidden; }
  video { width: 100%; height: 100%; object-fit: contain; display: block; }
</style>
</head>
<body>
<video id="video" autoplay muted playsinline></video>
<script>
const video = document.getElementById('video');
const wsPort = location.port || '8889';
const baseUrl = `${location.protocol}//${location.hostname}:${wsPort}`;
const streamPath = 'ch01';

async function start() {
  const pc = new RTCPeerConnection();
  pc.addTransceiver('video', { direction: 'recvonly' });
  pc.addTransceiver('audio', { direction: 'recvonly' });

  pc.ontrack = (e) => {
    if (e.track.kind === 'video' || !video.srcObject) {
      video.srcObject = e.streams[0];
    }
  };

  pc.oniceconnectionstatechange = () => {
    if (pc.iceConnectionState === 'disconnected' || pc.iceConnectionState === 'failed') {
      pc.close();
      setTimeout(start, 3000);
    }
  };

  const offer = await pc.createOffer();
  await pc.setLocalDescription(offer);

  const res = await fetch(`${baseUrl}/${streamPath}/whep`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/sdp' },
    body: offer.sdp
  });

  if (!res.ok) {
    console.error('WHEP error:', res.status);
    pc.close();
    setTimeout(start, 3000);
    return;
  }

  const answerSdp = await res.text();
  await pc.setRemoteDescription({ type: 'answer', sdp: answerSdp });
}

start();
</script>
</body>
</html>
HTML

echo -e "  ${GREEN}Файлы созданы${NC}"

# --- Остановка старого контейнера ---
echo -e "${CYAN}[3/6] Очистка...${NC}"
docker rm -f "$CONTAINER" &>/dev/null || true
echo -e "  ${GREEN}Готово${NC}"

# --- Запуск ---
echo -e "${CYAN}[4/6] Запуск MediaMTX...${NC}"
docker run -d \
    --name "$CONTAINER" \
    --restart unless-stopped \
    -p "${PORT}:${PORT}" \
    -p "8554:8554" \
    -p "8888:8888" \
    -p "9997:9997" \
    -v "${INSTALL_DIR}/mediamtx.yml:/mediamtx.yml" \
    "$IMAGE" &>/dev/null

echo -e "  ${GREEN}MediaMTX запущен${NC}"

# --- Ожидание готовности ---
echo -e "${CYAN}[5/6] Ожидание подключения к RTSP...${NC}"
MAX_WAIT=30
WAITED=0
while [ $WAITED -lt $MAX_WAIT ]; do
    if docker logs "$CONTAINER" 2>&1 | grep -q "ready"; then
        echo -e "  ${GREEN}Поток подключён${NC}"
        break
    fi
    sleep 1
    WAITED=$((WAITED + 1))
done
if [ $WAITED -ge $MAX_WAIT ]; then
    echo -e "  ${YELLOW}Таймаут. Проверьте: docker logs $CONTAINER${NC}"
fi

# --- Публичный IP ---
echo -e "${CYAN}[6/6] Определение IP...${NC}"
PUBLIC_IP=$(curl -s --max-time 5 ifconfig.me 2>/dev/null || \
            curl -s --max-time 5 icanhazip.com 2>/dev/null || \
            hostname -I | awk '{print $1}')

# --- Открытие порта в файрволе ---
if command -v ufw &>/dev/null; then
    ufw allow $PORT/tcp &>/dev/null || true
elif command -v firewall-cmd &>/dev/null; then
    firewall-cmd --permanent --add-port=$PORT/tcp &>/dev/null || true
    firewall-cmd --reload &>/dev/null || true
fi

# --- Результат ---
echo ""
echo -e "${BOLD}============================================${NC}"
echo -e "${BOLD}  Установка завершена!${NC}"
echo -e "${BOLD}============================================${NC}"
echo ""
echo -e "  Адрес для просмотра:"
echo -e "  ${GREEN}${BOLD}http://${PUBLIC_IP}:${PORT}${NC}"
echo ""
echo -e "  Управление:"
echo -e "  Статус:      ${CYAN}docker ps${NC}"
echo -e "  Логи:        ${CYAN}docker logs -f $CONTAINER${NC}"
echo -e "  Перезапуск:  ${CYAN}docker restart $CONTAINER${NC}"
echo -e "  Остановка:   ${CYAN}docker stop $CONTAINER${NC}"
echo ""
