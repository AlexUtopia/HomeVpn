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

# Flash: octal (32MB; CONFIG_ESP32S3_FLASH_32M выбирается chip-вариантом).
# OCT по умолчанию тянет SAMPLE_MODE_DTR (в NuttX «Not yet implemented») —
# форсируем STR.
CONFIG_ESP32S3_FLASH_MODE_OCT=y
CONFIG_ESP32S3_FLASH_SAMPLE_MODE_STR=y

# PSRAM: octal 8MB (реализация user-heap — патч nuttx-esp32s3-protected-psram-user-heap.patch)
CONFIG_ESP32S3_SPIRAM=y
CONFIG_ESP32S3_SPIRAM_MODE_OCT=y
# 80 МГц + выключенный MEMTEST: write/read всего 8 МБ PSRAM на 40 МГц при
# загрузке превышает таймаут RTC-вотчдога -> boot-loop (rst:0x10 RTCWDT_RTC_RST).
CONFIG_ESP32S3_SPIRAM_SPEED_80M=y
# CONFIG_ESP32S3_SPIRAM_MEMTEST is not set

# Simple Boot + PROTECTED: bootloader_esp32s3.o содержит assert(&_data_start <=
# &_data_end), а символы _data_start/_data_end определены только во FLAT-линкере
# (esp32s3_sections.ld). assert активен лишь при !NDEBUG — отключаем его, чтобы
# не ловить undefined reference (см. STATUS.md §9).
CONFIG_NDEBUG=y

# Boot: Simple Boot (без 2nd-stage bootloader) — kernel@0x0, user@0x80000.
# По умолчанию BUILD_PROTECTED включает ESP32S3_APP_FORMAT_LEGACY
# (`default y if BUILD_PROTECTED`), что требует ESP-IDF bootloader; здесь
# форсируем Simple Boot, чтобы не зависеть от bootloader-бинарей.
CONFIG_ESPRESSIF_SIMPLE_BOOT=y
# CONFIG_ESP32S3_APP_FORMAT_LEGACY is not set

# Kernel/user SRAM split (PROTECTED). KDRAM 286 КБ -> kernel heap ~186 КБ
# (запас ~2.3× от пикового использования ~82 КБ, мерялось JTAG по mm_maxused).
# UDRAM = 337.75КБ − 286КБ = 49.75 КБ — user .data/.bss занимают 10.5 КБ,
# остальное не нужно (user-heap в PSRAM). По умолчанию 0x30000 (192 КБ) даёт
# heap всего ~92 КБ, на пике занято 89% — риск OOM под Wi-Fi-нагрузкой.
#
# ВАЖНО (потолок): UDRAM_START (= 0x3fc98000 + KERNEL_RAM_SIZE) не должен
# попадать в тот же 64КБ-блок PMS-SRAM (g_sram_rg3_level_hlimits), что и
# ROM-reserved-область (dram0_rtos_reserved_start = 0x3fceee34, блок 8 =
# 0x3fce0000..0x3fceffff). Иначе два split-лайна PMS окажутся в одном блоке
# -> ломается разграничение доступа DRAM -> SIGSEGV в init_main при старте.
# Потолок: UDRAM_START <= 0x3fcdff00 (блок 7) => KERNEL_RAM_SIZE <= 0x47f00.
# 0x48000 (UDRAM_START=0x3fce0000) падает; берём 0x47800 с запасом.
CONFIG_ESP32S3_KERNEL_RAM_SIZE=0x47800
