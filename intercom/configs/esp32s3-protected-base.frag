# ESP32-S3-WROOM-2-N32R8V base config for PROTECTED mode (esp32s3-devkit:knsh)
#
# Применяется поверх `esp32s3-devkit:knsh` (CONFIG_BUILD_PROTECTED=y).
# Два момента не укладываются в фрагмент (choice-опции) и делаются sed'ом
# в nuttx_configure_protected():
#   - CONFIG_ARCH_CHIP_ESP32S3WROOM1N4 -> CONFIG_ARCH_CHIP_ESP32S3WROOM2N32R8V
#   - CONFIG_HOST_* -> CONFIG_HOST_LINUX (sethost.sh требует kconfig-tweak, которого нет)
#
# Валидировано 2026-12-20: NSH загружается, `uname -a` и `free`/`ps` работают.

# Flash: octal (32MB; CONFIG_ESP32S3_FLASH_32M выбирается chip-вариантом)
CONFIG_ESP32S3_FLASH_MODE_OCT=y

# PSRAM: octal 8MB
CONFIG_ESP32S3_SPIRAM=y
CONFIG_ESP32S3_SPIRAM_MODE_OCT=y

# Boot: Simple Boot (без 2nd-stage bootloader) — kernel@0x0, user@0x80000.
# По умолчанию knsh (BUILD_PROTECTED) включает ESP32S3_APP_FORMAT_LEGACY
# (`default y if BUILD_PROTECTED`), что требует ESP-IDF bootloader; здесь
# форсируем Simple Boot, чтобы не зависеть от bootloader-бинарей.
CONFIG_ESPRESSIF_SIMPLE_BOOT=y
# CONFIG_ESP32S3_APP_FORMAT_LEGACY is not set
