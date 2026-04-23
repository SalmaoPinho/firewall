# Relatório — Lab Firewall (Atividade)

Este relatório reúne evidências da configuração do lab e testes funcionais.

**Resumo**
- Redes: `net_interna` = 172.20.0.0/24, `net_dmz` = 172.21.0.0/24
- Containers: `gateway`, `cliente`, `webserver`
- Regras principais no `gateway`:
  - DNAT: porta 8080 -> `172.21.0.10:80`
  - MASQUERADE: tráfego `172.20.0.0/24` saindo pela DMZ
  - Forward permite `cliente -> webserver` TCP 80/443
  - LOG_DROP e bloqueio de telnet

**Comandos e saídas**

```
$(cat /home/samuel/Downloads/firewall/report_output.txt)
```

(Arquivo gerado em: `/home/samuel/Downloads/firewall/FIREWALL_REPORT.md`)
