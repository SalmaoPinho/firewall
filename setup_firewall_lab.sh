#!/usr/bin/env bash
set -euo pipefail
# Script de criação/config e regras para atividade (ajuste se necessário)

NET_INT="net_interna"
NET_DMZ="net_dmz"
GW_NAME="gateway"
CLIENT_NAME="cliente"
WEB_NAME="webserver"

# Subnets/IPs
SUB_INT="172.20.0.0/24"
# keep the network gateway at .1 but assign the gateway container .2 to avoid conflict
NET_GW_INT="172.20.0.1"
GW_INT_IP="172.20.0.2"
CLIENT_IP="172.20.0.10"
SUB_DMZ="172.21.0.0/24"
NET_GW_DMZ="172.21.0.1"
GW_DMZ_IP="172.21.0.2"
WEB_IP="172.21.0.10"

# Cleanup existing (ignore errors)
docker rm -f $CLIENT_NAME $GW_NAME $WEB_NAME 2>/dev/null || true
docker network rm $NET_INT $NET_DMZ 2>/dev/null || true

# Create networks
docker network create --subnet=${SUB_INT} --gateway=${NET_GW_INT} ${NET_INT}
docker network create --subnet=${SUB_DMZ} --gateway=${NET_GW_DMZ} ${NET_DMZ}

# Run gateway attached first to net_interna (we'll connect net_dmz next)
docker run -d --name ${GW_NAME} \
  --cap-add=NET_ADMIN --cap-add=NET_RAW \
  --sysctl net.ipv4.ip_forward=1 \
  --network ${NET_INT} --ip ${GW_INT_IP} alpine:3.18 sleep infinity

# Connect gateway to DMZ with specific IP
docker network connect --ip ${GW_DMZ_IP} ${NET_DMZ} ${GW_NAME}

# Run client and webserver
docker run -d --name ${CLIENT_NAME} --cap-add=NET_ADMIN --network ${NET_INT} --ip ${CLIENT_IP} alpine:3.18 sleep infinity
docker run -d --name ${WEB_NAME} --cap-add=NET_ADMIN --network ${NET_DMZ} --ip ${WEB_IP} nginx:alpine

# Install tools
docker exec ${GW_NAME} sh -c "apk update && apk add --no-cache iptables iproute2 conntrack-tools"
docker exec ${CLIENT_NAME} sh -c "apk update && apk add --no-cache wget iproute2"
docker exec ${WEB_NAME} sh -c "apk update || true" >/dev/null 2>&1 || true

# Ensure routing inside containers (idempotent)
docker exec ${CLIENT_NAME} sh -c "ip route add ${SUB_DMZ} via ${GW_INT_IP} dev eth0 2>/dev/null || true"
docker exec ${WEB_NAME} sh -c "ip route add ${SUB_INT} via ${GW_DMZ_IP} dev eth0 2>/dev/null || true"

# Detect gateway interfaces for each subnet
INTF_INT=$(docker exec ${GW_NAME} sh -c "ip -4 -o addr show | awk '/${GW_INT_IP}/ {print \$2; exit}'")
INTF_DMZ=$(docker exec ${GW_NAME} sh -c "ip -4 -o addr show | awk '/${GW_DMZ_IP}/ {print \$2; exit}'")

echo "Gateway interfaces: internal=${INTF_INT:-eth0}, dmz=${INTF_DMZ:-eth1}"

# Apply Filter rules
docker exec ${GW_NAME} sh -c "iptables -F; iptables -t nat -F; iptables -t mangle -F; iptables -X || true"
docker exec ${GW_NAME} sh -c "iptables -P INPUT DROP; iptables -P FORWARD DROP; iptables -P OUTPUT ACCEPT"
docker exec ${GW_NAME} sh -c "iptables -A INPUT -i lo -j ACCEPT"
docker exec ${GW_NAME} sh -c "iptables -A INPUT -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT"
docker exec ${GW_NAME} sh -c "iptables -A FORWARD -m conntrack --ctstate ESTABLISHED,RELATED -j ACCEPT"
# allow cliente -> webserver HTTP/HTTPS
docker exec ${GW_NAME} sh -c "iptables -A FORWARD -s ${CLIENT_IP} -d ${WEB_IP} -p tcp -m multiport --dports 80,443 -j ACCEPT"
# block DMZ -> interna
docker exec ${GW_NAME} sh -c "iptables -A FORWARD -s 172.21.0.0/24 -d 172.20.0.0/24 -j DROP"
# LOG_DROP and block telnet on INPUT
docker exec ${GW_NAME} sh -c "iptables -N LOG_DROP || true; iptables -A LOG_DROP -j LOG --log-prefix 'LOG_DROP: ' --log-level 4; iptables -A LOG_DROP -j DROP"
docker exec ${GW_NAME} sh -c "iptables -A INPUT -p tcp --dport 23 -j LOG_DROP"

# NAT rules
# POSTROUTING MASQUERADE via DMZ interface
docker exec ${GW_NAME} sh -c "iptables -t nat -A POSTROUTING -s ${SUB_INT} -o ${INTF_DMZ:-eth1} -j MASQUERADE"
# DNAT: gateway internal IP port 8080 -> webserver:80 (PREROUTING on internal iface)
docker exec ${GW_NAME} sh -c "iptables -t nat -A PREROUTING -i ${INTF_INT:-eth0} -p tcp --dport 8080 -j DNAT --to-destination ${WEB_IP}:80"
# Forward for DNAT
docker exec ${GW_NAME} sh -c "iptables -A FORWARD -p tcp -d ${WEB_IP} --dport 80 -j ACCEPT"

# Mangle rules
docker exec ${GW_NAME} sh -c "iptables -t mangle -A FORWARD -p tcp --dport 80 -j MARK --set-mark 1"
docker exec ${GW_NAME} sh -c "iptables -t mangle -A FORWARD -p tcp --dport 443 -j MARK --set-mark 2"
docker exec ${GW_NAME} sh -c "iptables -t mangle -A POSTROUTING -m mark --mark 2 -j DSCP --set-dscp-class EF"
docker exec ${GW_NAME} sh -c "iptables -t mangle -A FORWARD -p tcp --tcp-flags SYN SYN -j TCPMSS --clamp-mss-to-pmtu"

# Summary outputs for report
echo "----- docker ps -----"
docker ps --format "table {{.Names}}\t{{.Image}}\t{{.Status}}\t{{.Networks}}"
echo "----- net inspect (net_interna) -----"
docker network inspect ${NET_INT} --format '{{json .}}' | jq . || docker network inspect ${NET_INT}
echo "----- net inspect (net_dmz) -----"
docker network inspect ${NET_DMZ} --format '{{json .}}' | jq . || docker network inspect ${NET_DMZ}
echo "----- iptables filter -----"
docker exec ${GW_NAME} iptables -L -v -n --line-numbers
echo "----- iptables nat -----"
docker exec ${GW_NAME} iptables -t nat -L -v -n
echo "----- iptables mangle -----"
docker exec ${GW_NAME} iptables -t mangle -L -v -n

echo "Setup concluído. Testes sugeridos:"
echo "  docker exec cliente wget -qO- http://${WEB_IP}/"
echo "  docker exec cliente wget -qO- http://${GW_INT_IP}:8080/"
echo "  docker exec webserver ping -c 1 ${CLIENT_IP}   # deve falhar/ser bloqueado"
echo "Remova com: docker rm -f ${CLIENT_NAME} ${GW_NAME} ${WEB_NAME}; docker network rm ${NET_INT} ${NET_DMZ}"
