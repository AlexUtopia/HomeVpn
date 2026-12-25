# Firewall (netfilter/iptables) для ESP32-S3 PROTECTED (Фаза 5).
#
# Разрешаем входящие только на порты 22 (SSH), 9000 (intercom), DHCP-ответы
# (UDP 68) и ICMP (ping). Правила применяются в rcS ДО поднятия интерфейса.
#
# Зависимости: NET_IPFILTER -> NET_IPTABLES -> SYSTEM_IPTABLES (builtin).

CONFIG_NET_IPFILTER=y
CONFIG_NET_IPTABLES=y
CONFIG_SYSTEM_IPTABLES=y
