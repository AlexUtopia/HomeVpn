# Wi-Fi STA автозапуск (Фаза 2+): питание -> Wi-Fi -> DHCP -> SSH.
#
# Креды (SSID/пароль) НЕ хранятся здесь — они лежат в конфиг-файле на
# writable-флешке (/data/wapi.conf, см. esp32s3-storage.frag). Загрузка
# кредов из файла — штатный механизм wapi: `wapi reconnect wlan0` читает
# CONFIG_WIRELESS_WAPI_CONFIG_PATH и ассоциируется.

# wapi: init/reconnect/save_config из конфиг-файла (JSON, cJSON).
CONFIG_WIRELESS_WAPI_INITCONF=y

# netinit — только локальная инициализация (MAC), сеть поднимается скриптом
# rcS (ifup + wapi reconnect + renew). NETINIT_NETLOCAL не даёт netinit самому
# лезть в сеть (иначе при пустом SSID он ничего не поднимет).
CONFIG_NETINIT_NETLOCAL=y
