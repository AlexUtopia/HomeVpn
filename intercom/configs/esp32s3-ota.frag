# OTA через MCUboot для ESP32-S3 PROTECTED (Фаза 6, вариант B — склеенный образ).
#
# Ядро (nuttx.bin) и userspace (nuttx_user.bin) склеиваются в один образ
# nuttx+user.bin, подписываются и кладутся в primary-слот MCUboot. Загрузчик
# MCUboot — в начале флеша (0x0). Слоты по 6 МБ (с запасом на будущее).
#
# Flash-раскладка (32 МБ):
#   0x0        — MCUboot bootloader
#   0x20000    — primary slot (6 МБ): [ядро][user]
#   0x620000   — secondary slot (6 МБ)
#   0xC20000   — scratch (256 КБ, для swap)

# MCUboot вместо Simple Boot (взаимоисключающие)
CONFIG_ESP32S3_APP_FORMAT_MCUBOOT=y

# Слоты OTA — 6 МБ
CONFIG_ESP32S3_OTA_SLOT_SIZE=0x600000
CONFIG_ESP32S3_OTA_PRIMARY_SLOT_OFFSET=0x20000
CONFIG_ESP32S3_OTA_SECONDARY_SLOT_OFFSET=0x620000
CONFIG_ESP32S3_OTA_SCRATCH_OFFSET=0xC20000
CONFIG_ESP32S3_OTA_SCRATCH_SIZE=0x40000

# Примечание: смещение user-образа внутри слота (primary + KERNEL_IMAGE_SIZE)
# задаётся правкой esp32s3_userspace.c (патч nuttx-esp32s3-ota-userspace-offset),
# т.к. CONFIG_ESP32S3_KERNEL_OFFSET — скрытая опция и не переключается для MCUboot.
