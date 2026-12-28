# zabbix-grafana-installer

Script único para instalar Zabbix e/ou Grafana na versão estável mais recente.

- Distribuições: Debian, Ubuntu, RHEL/Rocky/AlmaLinux/Oracle Linux
- Banco do Zabbix: MySQL (MariaDB) ou PostgreSQL
- Menu interativo ou flags para uso automatizado

## Uso

```bash
sudo ./install.sh                          # menu interativo
sudo ./install.sh -c both -d postgres -y   # sem perguntas
sudo ./install.sh --lts                    # Zabbix LTS em vez da mais recente
```

Opções: `-c zabbix|grafana|both`, `-d mysql|postgres`, `--lts`, `--plugin`, `--no-plugin`, `-y`.

Senha do banco em `/root/zbx-grafana-credentials.txt`. Log em `/var/log/zbx-grafana-install.log`.

## Status dos testes

Testado: Debian 13 + MySQL (MariaDB). Não testado: PostgreSQL, Ubuntu e família RHEL.

Os logins padrão (`Admin/zabbix` no Zabbix, `admin/admin` no Grafana) precisam ser trocados após a instalação.
