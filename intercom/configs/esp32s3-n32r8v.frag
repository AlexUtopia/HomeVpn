# ESP32-S3-WROOM-2-N32R8V board config for PROTECTED mode (esp32s3-devkit:ksta_softap)
#
# Применяется поверх `esp32s3-devkit:ksta_softap` (CONFIG_BUILD_PROTECTED=y,
# Wi-Fi STA+SoftAP + сетевой стек уже включены). ksta_softap по умолчанию
# зашит на WROOM1N4 (4 МБ flash, без PSRAM, LEGACY boot), поэтому здесь
# только то, что отличает нашу плату WROOM2N32R8V (32 МБ octal + 8 МБ octal).
# Два момента не укладываются в фрагмент (choice-опции) и делаются sed'ом
# в nuttx_configure_protected():
#   - CONFIG_ARCH_CHIP_ESP32S3WROOM1N4 -> CONFIG_ARCH_CHIP_ESP32S3WROOM2N32R8V
#   - CONFIG_HOST_* -> CONFIG_HOST_LINUX (sethost.sh требует kconfig-tweak, которого нет)
#
# Валидировано 2026-12-24: NSH + Wi-Fi STA + DHCP + ping работают.

# Flash: octal (32MB; CONFIG_ESP32S3_FLASH_32M выбирается chip-вариантом)
CONFIG_ESP32S3_FLASH_MODE_OCT=y

# PSRAM: octal 8MB (реализация user-heap — патч nuttx-esp32s3-protected-psram-user-heap.patch)
CONFIG_ESP32S3_SPIRAM=y
CONFIG_ESP32S3_SPIRAM_MODE_OCT=y

# Boot: Simple Boot (без 2nd-stage bootloader) — kernel@0x0, user@0x80000.
# По умолчанию BUILD_PROTECTED включает ESP32S3_APP_FORMAT_LEGACY
# (`default y if BUILD_PROTECTED`), что требует ESP-IDF bootloader; здесь
# форсируем Simple Boot, чтобы не зависеть от bootloader-бинарей.
CONFIG_ESPRESSIF_SIMPLE_BOOT=y
# CONFIG_ESP32S3_APP_FORMAT_LEGACY is not set
