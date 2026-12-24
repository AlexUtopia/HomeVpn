# Writable-флешка /data (LittleFS на storage-MTD) — для конфигов и секретов.
#
# board_spiflash_init() (ESP32S3_SPIFLASH_AUTO_BRINGUP, default y) монтирует FS
# на /data поверх MTD-раздела ESP32S3_STORAGE_MTD_OFFSET/SIZE (1 МБ @ 0x200000).
# Сюда кладутся: /data/wapi.conf (креды Wi-Fi), /data/dropbear_ecdsa_host_key
# (host-key SSH), позже — OTA-стейджинг. Креды НЕ зашиваются в .config/коммит.

# LittleFS вместо дефолтного SmartFS/SPIFFS (wear-leveling + устойчивость к
# обрыву питания). setup_littlefs() при первом монтировании форматирует сам.
CONFIG_ESP32S3_SPIFLASH_LITTLEFS=y
