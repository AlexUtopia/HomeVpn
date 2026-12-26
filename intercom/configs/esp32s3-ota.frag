# OTA через MCUboot для ESP32-S3 PROTECTED (Фаза 6, вариант B — склеенный образ).
#
# Ядро (nuttx.bin) и userspace (nuttx_user.bin) склеиваются в один образ
# nuttx+user.bin, подписываются и кладутся в primary-слот MCUboot. Загрузчик
# MCUboot — в начале флеша (0x0).
#
# Слоты по 4 МБ (образ сейчас ~1.4 МБ, запас ~2.8x). Больше нельзя: MCUboot
# держит карту секторов слота в DRAM загрузчика (dram_seg всего ~38 КБ), и слот
# 6 МБ требует 1536 секторов -> переполнение dram_seg (см. STATUS.md §17).
#
# Flash-раскладка (32 МБ):
#   0x0        — MCUboot bootloader
#   0x20000    — primary slot (4 МБ): [ядро][user]
#   0x420000   — secondary slot (4 МБ)
#   0x820000   — scratch (256 КБ, для swap)
#   0x860000   — storage MTD /data (1 МБ, LittleFS)

# MCUboot вместо Simple Boot (взаимоисключающие)
CONFIG_ESP32S3_APP_FORMAT_MCUBOOT=y

# Слоты OTA — 4 МБ
CONFIG_ESP32S3_OTA_SLOT_SIZE=0x400000
CONFIG_ESP32S3_OTA_PRIMARY_SLOT_OFFSET=0x20000
CONFIG_ESP32S3_OTA_SECONDARY_SLOT_OFFSET=0x420000
CONFIG_ESP32S3_OTA_SCRATCH_OFFSET=0x820000
CONFIG_ESP32S3_OTA_SCRATCH_SIZE=0x40000

# Writable-флешка /data (LittleFS) — вынести из OTA-слотов (default 0x260000
# попадает внутрь primary). Переносим за scratch.
CONFIG_ESP32S3_STORAGE_MTD_OFFSET=0x860000

# Примечание: смещение user-образа внутри слота (primary + KERNEL_IMAGE_SIZE)
# задаётся правкой esp32s3_userspace.c (патч nuttx-esp32s3-ota-userspace-offset),
# т.к. CONFIG_ESP32S3_KERNEL_OFFSET — скрытая опция и не переключается для MCUboot.
