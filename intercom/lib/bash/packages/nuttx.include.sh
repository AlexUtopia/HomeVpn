#!/bin/bash

# @file nuttx.include.sh
# @brief Функции сборки NuttX для ESP32-S3-DevKit (ESP32-S3-WROOM-2 N32R8)
# @description
# https://nuttx.apache.org/
# https://github.com/apache/nuttx
#
# Актуальный режим — PROTECTED (esp32s3-devkit:ksta_softap, CONFIG_BUILD_PROTECTED=y):
#   - сборка одним `make` (2PASS: kernel + user image, без export/import/romfs);
#   - NSH загружается из user-образа (nuttx_user.bin, flash @0x80000);
#   - прошивка Simple Boot: 0x0 nuttx.bin + 0x80000 nuttx_user.bin.
# Валидировано на ESP32-S3-WROOM-2-N32R8V (32MB octal flash + 8MB PSRAM).
#
# Режим KERNEL (esp32s3-devkit:kernel_oct) — отложен (см. STATUS.md §4.3);
# функции *_kernel сохранены как чекпоинт (цепочка make -> export -> import
# -> mkromfsimg -> make).
#
# Использует готовые функции из lib/bash репозитория HomeVpn.


# @set NUTTX_TOOLCHAIN_PATH string Путь до тулчейна xtensa-esp-elf (GCC 14.2.0)
# @set NUTTX_SRC_PATH string Путь до исходников nuttx
# @set NUTTX_APPS_PATH string Путь до исходников nuttx-apps
# @set NUTTX_VENV_PATH string Путь до python venv (esptool + kconfiglib)
# @set NUTTX_HOST_TOOLS_PATH string Путь до host-инструментов (genromfs)
# @set NUTTX_SERIAL_PORT string Последовательный порт платы (/dev/ttyUSB0)
# @set NUTTX_BOARD_CONFIG string Конфигурация платы (esp32s3-devkit:kernel_oct)
# @set NUTTX_CONFIG_FRAGMENT string Путь до файла-фрагмента .config (опции NET/WiFi/BLE/C++)


# @description Добавить в PATH всё необходимое для сборки/прошивки
# @exitcode 0 успешно
function nuttx_export_path() {
    export PATH="${NUTTX_HOST_TOOLS_PATH}/bin:${NUTTX_VENV_PATH}/bin:${NUTTX_TOOLCHAIN_PATH}/bin:${PATH}"
    return 0
}

# @description Создать симлинк приложения intercom в nuttx-apps (идемпотентно)
# Исходники приложения живут в ${INTERCOM_ROOT}/src (не патч), а в nuttx-apps
# кладётся симлинк examples/intercom -> ${INTERCOM_ROOT}/src. Вызывается до
# configure.sh (Kconfig приложения должен быть виден при конфигурации).
# @exitcode 0 успешно
function nuttx_link_intercom_app() {
    local APP_SRC="${INTERCOM_ROOT}/src"
    local APP_LINK="${NUTTX_APPS_PATH}/examples/intercom"

    if [[ ! -d "${APP_SRC}" ]]; then
        echo "WARN: intercom app source not found: ${APP_SRC}" >&2
        return 0
    fi

    if [[ -L "${APP_LINK}" ]]; then
        # Уже симлинк — проверить, куда указывает.
        if [[ "$(readlink "${APP_LINK}")" == "${APP_SRC}" ]]; then
            return 0
        fi
        rm -f "${APP_LINK}"
    elif [[ -e "${APP_LINK}" ]]; then
        # Реальный каталог/файл (остаток от старого патча) — убрать.
        rm -rf "${APP_LINK}"
    fi

    ln -s "${APP_SRC}" "${APP_LINK}"
    echo "Linked ${APP_LINK} -> ${APP_SRC}"
    return 0
}

# @description Установить/проверить зависимости сборки NuttX
# @exitcode 0 успешно
function nuttx_setup_dependencies() {
    # Хост-пакеты (cmake, picocom, curl, xz-utils, flex, bison, gperf, git)
    package_manager_install_packages "cmake picocom curl xz-utils flex bison gperf git" || return $?

    # Тулчейн xtensa-esp-elf
    if [[ ! -x "${NUTTX_TOOLCHAIN_PATH}/bin/xtensa-esp32s3-elf-gcc" ]]; then
        nuttx_download_toolchain || return $?
    fi

    # Python venv: esptool + kconfiglib (+ pyserial для проверки консоли)
    if [[ ! -x "${NUTTX_VENV_PATH}/bin/esptool" ]]; then
        python3 -m venv "${NUTTX_VENV_PATH}" || return $?
        "${NUTTX_VENV_PATH}/bin/pip" install --quiet "esptool>=4.8.1" kconfiglib pyserial || return $?
    fi

    # genromfs (host-инструмент для mkromfsimg.sh). Собираем из исходников.
    if [[ ! -x "${NUTTX_HOST_TOOLS_PATH}/bin/genromfs" ]]; then
        nuttx_build_genromfs || return $?
    fi
    return 0
}

# @description Скачать тулчейн xtensa-esp-elf 14.2.0 (Espressif crosstool-NG)
# @exitcode 0 успешно
function nuttx_download_toolchain() {
    local TOOLCHAIN_VERSION="14.2.0_20241119"
    local TOOLCHAIN_URL="https://github.com/espressif/crosstool-NG/releases/download/esp-${TOOLCHAIN_VERSION}/xtensa-esp-elf-${TOOLCHAIN_VERSION}-x86_64-linux-gnu.tar.xz"
    local TEMP_ARCHIVE_PATH
    TEMP_ARCHIVE_PATH=$(mktemp) && trap_add_remove_temp_path_handler "${TEMP_ARCHIVE_PATH}" || return $?

    fs_make_dirs "${NUTTX_TOOLCHAIN_PATH}" || return $?
    download_file "${TOOLCHAIN_URL}" "${TEMP_ARCHIVE_PATH}" || return $?
    tar -C "${NUTTX_TOOLCHAIN_PATH}" --strip-components 1 -xJf "${TEMP_ARCHIVE_PATH}" || return $?
    return 0
}

# @description Собрать genromfs из исходников (нужен для генерации ROMFS)
# @exitcode 0 успешно
function nuttx_build_genromfs() {
    local GENROMFS_SRC_PATH="${NUTTX_HOST_TOOLS_PATH}/src/genromfs"
    fs_make_dirs "$(dirname "${GENROMFS_SRC_PATH}")" || return $?

    if [[ ! -d "${GENROMFS_SRC_PATH}" ]]; then
        git_clone_or_fetch "https://github.com/chexum/genromfs" "${GENROMFS_SRC_PATH}" "master" || return $?
    fi

    pushd "${GENROMFS_SRC_PATH}" || return $?
    make
    local COMMAND_CHAIN_RESULT=$?
    popd
    [[ ${COMMAND_CHAIN_RESULT} -eq 0 ]] || return ${COMMAND_CHAIN_RESULT}

    fs_make_dirs "${NUTTX_HOST_TOOLS_PATH}/bin" || return $?
    cp "${GENROMFS_SRC_PATH}/genromfs" "${NUTTX_HOST_TOOLS_PATH}/bin/genromfs" || return $?
    return 0
}

# @description Клонировать/обновить исходники nuttx и nuttx-apps (ветка master)
# @exitcode 0 успешно
function nuttx_clone_or_fetch() {
    git_setup || return $?

    git_clone_or_fetch "https://github.com/apache/nuttx" "${NUTTX_SRC_PATH}" "master" || return $?
    git_clone_or_fetch "https://github.com/apache/nuttx-apps" "${NUTTX_APPS_PATH}" "master" || return $?

    # Зафиксировать воспроизводимый коммит (опционально)
    if [[ -n "${NUTTX_PIN_COMMIT:-}" ]]; then
        pushd "${NUTTX_SRC_PATH}" || return $?
        git checkout "${NUTTX_PIN_COMMIT}"
        local COMMAND_CHAIN_RESULT=$?
        popd
        [[ ${COMMAND_CHAIN_RESULT} -eq 0 ]] || return ${COMMAND_CHAIN_RESULT}
    fi
    return 0
}

# @description Сконфигурировать NuttX (KERNEL) и применить правки .config
# Использует sed для host-настройки (kconfig-tweak из kconfig-frontends может отсутствовать)
# @exitcode 0 успешно
function nuttx_configure_kernel() {
    nuttx_export_path || return $?

    pushd "${NUTTX_SRC_PATH}" || return $?

    make distclean || true

    # configure.sh -a <app-dir> ожидает путь *относительно* каталога nuttx
    # (см. tools/configure.sh: "-a <app-dir> is the path to the apps/ directory,
    # relative to the nuttx"). Абсолютный путь ломает проверку
    # "${TOPDIR}/${posappdir}" и приводит к тому, что CONFIG_APPS_DIR не
    # прописывается (Kconfig потом падает с "..apps/Kconfig not found").
    local APPS_DIR_REL
    APPS_DIR_REL="$(realpath --relative-to="${NUTTX_SRC_PATH}" "${NUTTX_APPS_PATH}")" \
        || return $?
    ./tools/configure.sh -a "${APPS_DIR_REL}" "${NUTTX_BOARD_CONFIG}" || return $?

    # Host-настройка: sethost.sh использует kconfig-tweak, которого может не быть.
    # Для Linux: CONFIG_HOST_LINUX=y вместо CONFIG_HOST_MACOS/y.
    sed -i 's/^CONFIG_HOST_MACOS=y$/CONFIG_HOST_LINUX=y/' .config

    # Применить пользовательский фрагмент конфига (NET/WiFi/BLE/C++)
    if [[ -n "${NUTTX_CONFIG_FRAGMENT:-}" && -f "${NUTTX_CONFIG_FRAGMENT}" ]]; then
        cat "${NUTTX_CONFIG_FRAGMENT}" >> .config
    fi

    make olddefconfig || return $?

    local COMMAND_CHAIN_RESULT=$?
    popd
    return ${COMMAND_CHAIN_RESULT}
}

# @description Собрать ядро KERNEL и приложения (NSH, wapi, dropbear) в ROMFS
# Цепочка: make -> make export -> (apps) mkimport -> make import -> mkromfsimg -> make
# @exitcode 0 успешно
function nuttx_build_kernel() {
    nuttx_export_path || return $?

    pushd "${NUTTX_SRC_PATH}" || return $?

    make -j"$(nproc --all)" || return $?
    make export || return $?

    local EXPORT_ARCHIVE
    EXPORT_ARCHIVE=$(ls -1 nuttx-export-*.tar.gz | head -n 1) || return $?

    pushd "${NUTTX_APPS_PATH}" || return $?
    ./tools/mkimport.sh -z -x "${NUTTX_SRC_PATH}/${EXPORT_ARCHIVE}" || return $?
    make import -j"$(nproc --all)" || return $?
    ./tools/mkromfsimg.sh "${NUTTX_SRC_PATH}/boards/xtensa/esp32s3/esp32s3-devkit/src/romfs_boot.c" || return $?
    local COMMAND_CHAIN_RESULT=$?
    popd

    [[ ${COMMAND_CHAIN_RESULT} -eq 0 ]] || return ${COMMAND_CHAIN_RESULT}

    make -j"$(nproc --all)" || return $?

    popd
    return 0
}

# @description Сконфигурировать NuttX (PROTECTED) и применить правки .config
# Базис esp32s3-devkit:ksta_softap (PROTECTED + Wi-Fi STA+SoftAP + сетевой стек),
# поверх — board-вариант WROOM2N32R8V и Simple Boot вместо ESP-IDF bootloader
# (см. esp32s3-n32r8v.frag).
# @exitcode 0 успешно
function nuttx_configure_protected() {
    nuttx_export_path || return $?

    # Симлинк приложения intercom в nuttx-apps (до configure.sh — иначе его
    # Kconfig не увидится при конфигурации).
    nuttx_link_intercom_app || return $?

    pushd "${NUTTX_SRC_PATH}" || return $?

    make distclean || true

    # configure.sh -a ожидает путь относительно nuttx (см. nuttx_configure_kernel)
    local APPS_DIR_REL
    APPS_DIR_REL="$(realpath --relative-to="${NUTTX_SRC_PATH}" "${NUTTX_APPS_PATH}")" \
        || return $?
    ./tools/configure.sh -a "${APPS_DIR_REL}" "${NUTTX_BOARD_CONFIG}" || return $?

    # Board-вариант: ksta_softap по умолчанию WROOM1N4 -> WROOM2N32R8V (32MB octal + 8MB PSRAM).
    # choice-опция — меняем sed'ом (kconfig-tweak из kconfig-frontends отсутствует).
    sed -i 's/^CONFIG_ARCH_CHIP_ESP32S3WROOM1N4=y$/CONFIG_ARCH_CHIP_ESP32S3WROOM2N32R8V=y/' .config

    # Host: sethost.sh требует kconfig-tweak (нет) — форсируем Linux.
    sed -i 's/^CONFIG_HOST_MACOS=y$/CONFIG_HOST_LINUX=y/' .config
    grep -q '^CONFIG_HOST_LINUX=y$' .config || echo 'CONFIG_HOST_LINUX=y' >> .config

    # Фрагмент платы N32R8V (flash octal/PSRAM octal/Simple Boot) — всегда.
    local PROTECTED_BASE_FRAG="${INTERCOM_ROOT}/configs/esp32s3-n32r8v.frag"
    if [[ -f "${PROTECTED_BASE_FRAG}" ]]; then
        cat "${PROTECTED_BASE_FRAG}" >> .config
    fi

    # Доп. фрагменты (Wi-Fi/dropbear/BLE/C++) — опционально. Список,
    # разделённый пробелами (один путь тоже работает).
    local frag
    for frag in ${NUTTX_CONFIG_FRAGMENT:-}; do
        if [[ -f "${frag}" ]]; then
            cat "${frag}" >> .config
        else
            echo "WARN: config fragment not found: ${frag}" >&2
        fi
    done

    make olddefconfig || return $?

    local COMMAND_CHAIN_RESULT=$?
    popd
    return ${COMMAND_CHAIN_RESULT}
}

# @description Применить наши esp-hal-3rdparty патчи (применяются ПОСЛЕ
# make context, который сбрасывает esp-hal-3rdparty через git reset --hard).
# @exitcode 0 успешно
function nuttx_apply_esp_hal_patches() {
    local ESP_HAL_PATH="${NUTTX_SRC_PATH}/arch/xtensa/src/esp32s3/esp-hal-3rdparty"
    local ESP_HAL_PATCHES_DIR="${INTERCOM_ROOT}/patches"
    local patch

    if [[ ! -d "${ESP_HAL_PATH}" ]]; then
        echo "WARN: esp-hal-3rdparty not found at ${ESP_HAL_PATH}" >&2
        return 0
    fi

    for patch in "${ESP_HAL_PATCHES_DIR}"/esp-hal-3rdparty-protected-*.patch; do
        [[ -f "${patch}" ]] || continue
        echo "Applying esp-hal-3rdparty patch: $(basename "${patch}")"
        if ! git -C "${ESP_HAL_PATH}" apply --check "${patch}" 2>/dev/null; then
            echo "  (already applied or does not apply cleanly — skipping)"
            continue
        fi
        git -C "${ESP_HAL_PATH}" apply "${patch}" || return $?
    done
    return 0
}

# @description Применить наши патчи к клонированному mcuboot (идемпотентно)
# mcuboot клонируется при первом `make bootloader` (Bootloader.mk). Патчи
# применяются ПОСЛЕ клона и ДО сборки bootloader (см. nuttx_build_ota).
# @exitcode 0 успешно
function nuttx_apply_mcuboot_patches() {
    local MCUBOOT_PATH="${NUTTX_SRC_PATH}/arch/xtensa/src/esp32s3/bootloader/mcuboot"
    local MCUBOOT_PATCHES_DIR="${INTERCOM_ROOT}/patches"
    local patch

    if [[ ! -d "${MCUBOOT_PATH}/boot/espressif" ]]; then
        echo "WARN: mcuboot not cloned yet at ${MCUBOOT_PATH}" >&2
        return 0
    fi

    for patch in "${MCUBOOT_PATCHES_DIR}"/mcuboot-*.patch; do
        [[ -f "${patch}" ]] || continue
        echo "Applying mcuboot patch: $(basename "${patch}")"
        if ! git -C "${MCUBOOT_PATH}" apply --check "${patch}" 2>/dev/null; then
            echo "  (already applied or does not apply cleanly — skipping)"
            continue
        fi
        git -C "${MCUBOOT_PATH}" apply "${patch}" || return $?
    done
    return 0
}

# @description Пост-линк-проверка выравнивания XIP-секций ядра (64 КБ MMU)
# Внешний-flash MMU мапит XIP-секции страницами по 64 КБ, поэтому у каждой
# flash-mapped секции (IROM/DROM окна) должно быть VMA % 64KB == LMA % 64KB.
# Если секция (например, orphan-секция Wi-Fi/BT-блоба, не описанная в
# kernel-space.ld) получает LMA с нарушением — XIP-код читается со сдвигом и
# падает на железе (см. STATUS.md §17). Проверка ловит это на этапе сборки.
# @arg $1 string Путь к nuttx.map (по умолчанию ${NUTTX_SRC_PATH}/nuttx.map)
# @exitcode 0 выравнивание корректно (или скрипт/карта отсутствуют); 1 нарушение
function nuttx_check_map_alignment() {
    local MAP_PATH="${1:-${NUTTX_SRC_PATH}/nuttx.map}"
    local CHECK_SCRIPT="${INTERCOM_ROOT}/scripts/check-map-alignment.py"

    if [[ ! -f "${CHECK_SCRIPT}" ]]; then
        echo "WARN: check-map-alignment.py not found: ${CHECK_SCRIPT}" >&2
        return 0
    fi

    if [[ ! -f "${MAP_PATH}" ]]; then
        echo "WARN: nuttx.map not found: ${MAP_PATH}" >&2
        return 0
    fi

    python3 "${CHECK_SCRIPT}" "${MAP_PATH}" || return $?
    return 0
}

# @description Собрать ядро PROTECTED + user-образ (NSH)
# Два этапа: `make context` готовит esp-hal-3rdparty (checkout + внутренние
# mbedtls-патчи), затем наши esp-hal-3rdparty патчи, затем полный `make`
# (context пропускается, т.к. маркер .context уже свежий). Один `make` даёт
# nuttx.bin (kernel) и nuttx_user.bin (user).
# @exitcode 0 успешно
function nuttx_build_protected() {
    nuttx_export_path || return $?

    pushd "${NUTTX_SRC_PATH}" || return $?

    # Этап 1: подготовить esp-hal-3rdparty (git checkout + mbedtls-патчи).
    make context || return $?

    # Этап 2: применить наши esp-hal-3rdparty патчи (теряются при make context).
    nuttx_apply_esp_hal_patches || return $?

    # Этап 3: полная сборка (context уже выполнен).
    make -j"$(nproc --all)" || return $?

    # Этап 4: пост-линк-проверка выравнивания XIP-секций (64 КБ MMU).
    nuttx_check_map_alignment || return $?

    local COMMAND_CHAIN_RESULT=$?
    popd
    return ${COMMAND_CHAIN_RESULT}
}

# @description Собрать MCUboot bootloader (требует MCUBOOT_SIGN_KEY)
# Генерирует mcuboot-esp32s3.bin с вшитым публичным ключом ECDSA P-256.
# Ключ (приватный, СЕКРЕТ) задаётся переменной окружения MCUBOOT_SIGN_KEY —
# путь вне репозитория (см. .gitignore: *.pem/*.key/ota-keys/).
# @exitcode 0 успешно
function nuttx_build_bootloader() {
    nuttx_export_path || return $?

    if [[ -z "${MCUBOOT_SIGN_KEY:-}" || ! -f "${MCUBOOT_SIGN_KEY}" ]]; then
        echo "ERROR: MCUBOOT_SIGN_KEY не задан или файл не найден: ${MCUBOOT_SIGN_KEY:-<не задан>}" >&2
        return 1
    fi

    pushd "${NUTTX_SRC_PATH}" || return $?
    make bootloader || return $?
    local COMMAND_CHAIN_RESULT=$?
    popd
    return ${COMMAND_CHAIN_RESULT}
}

# @description Собрать OTA-образ (вариант B): MCUboot bootloader + склеенный
# подписанный образ (kernel + user в одном nuttx.bin). Требует MCUBOOT_SIGN_KEY.
# Шаги: make context -> esp-hal-3rdparty патчи -> make bootloader -> make
# (MKIMAGE склеивает nuttx.hex + nuttx_user.hex и подписывает ECDSA P-256).
# @exitcode 0 успешно
function nuttx_build_ota() {
    nuttx_export_path || return $?

    if [[ -z "${MCUBOOT_SIGN_KEY:-}" || ! -f "${MCUBOOT_SIGN_KEY}" ]]; then
        echo "ERROR: MCUBOOT_SIGN_KEY не задан или файл не найден: ${MCUBOOT_SIGN_KEY:-<не задан>}" >&2
        return 1
    fi

    pushd "${NUTTX_SRC_PATH}" || return $?

    # Этап 1: подготовить esp-hal-3rdparty (git checkout + mbedtls-патчи).
    make context || return $?

    # Этап 2: применить наши esp-hal-3rdparty патчи (теряются при make context).
    nuttx_apply_esp_hal_patches || return $?

    # Этап 3: MCUboot bootloader (первый проход — клонирует mcuboot, если его
    # ещё нет, и собирает с дефолтным MCUBOOT_MAX_IMG_SECTORS).
    make bootloader || return $?

    # Этап 4: применить патчи mcuboot (MCUBOOT_MAX_IMG_SECTORS конфигурируемый),
    # затем пересобрать bootloader с учётом патчей (build-dir удаляется после
    # каждой сборки, поэтому форс через удаление бинаря).
    nuttx_apply_mcuboot_patches || return $?
    rm -f mcuboot-esp32s3.bin
    make bootloader || return $?

    # Этап 5: полная сборка (kernel + user склеиваются и подписываются в MKIMAGE).
    make -j"$(nproc --all)" || return $?

    # Этап 6: пост-линк-проверка выравнивания XIP-секций (64 КБ MMU).
    nuttx_check_map_alignment || return $?

    local COMMAND_CHAIN_RESULT=$?
    popd
    return ${COMMAND_CHAIN_RESULT}
}

# @description Прошить плату
# @arg $1 string Порт (по умолчанию NUTTX_SERIAL_PORT)
# @exitcode 0 успешно
function nuttx_flash() {
    local PORT="${1:-${NUTTX_SERIAL_PORT}}"
    nuttx_export_path || return $?

    pushd "${NUTTX_SRC_PATH}" || return $?
    make flash ESPTOOL_PORT="${PORT}" ESPTOOL_BINDIR=./ -j"$(nproc --all)" || return $?
    popd
    return 0
}

# @description Прочитать консоль после сброса и записать в файл
# Использует корректную последовательность сброса (DTR=False -> нормальная загрузка,
# импульс RTS -> сброс EN). Вывод пишется в stdout.
# @arg $1 string Порт
# @arg $2 string Секунды чтения (по умолчанию 10)
# @exitcode 0 успешно
function nuttx_serial_boot_log() {
    local PORT="${1:-${NUTTX_SERIAL_PORT}}"
    local READ_SECONDS="${2:-10}"

    "${NUTTX_VENV_PATH}/bin/python" - "${PORT}" "${READ_SECONDS}" <<'PYEOF' || return $?
import serial, time, sys
port = sys.argv[1]
seconds = float(sys.argv[2])
ser = serial.Serial(port, 115200, timeout=0.1)
ser.setDTR(False)   # IO0 HIGH -> normal boot
ser.setRTS(True)    # EN LOW  -> reset
time.sleep(0.15)
ser.setRTS(False)   # EN HIGH -> release, boot
end = time.time() + seconds
while time.time() < end:
    d = ser.read(4096)
    if d:
        sys.stdout.write(d.decode('utf-8', errors='replace'))
        sys.stdout.flush()
    else:
        time.sleep(0.02)
ser.close()
PYEOF
    return 0
}

# @description Проверить, что NSH поднялся: читает лог после сброса и ищет приглашение
# @arg $1 string Порт (по умолчанию NUTTX_SERIAL_PORT)
# @arg $2 string Секунды ожидания (по умолчанию 10)
# @exitcode 0 если в логе встретился "nsh>"; 1 иначе
function nuttx_serial_check() {
    local PORT="${1:-${NUTTX_SERIAL_PORT}}"
    local READ_SECONDS="${2:-10}"
    local LOG

    LOG="$(nuttx_serial_boot_log "${PORT}" "${READ_SECONDS}")" || return $?
    printf '%s\n' "${LOG}"

    if [[ "${LOG}" == *"nsh>"* ]]; then
        echo "OK: NSH prompt detected."
        return 0
    fi
    echo "FAIL: NSH prompt not detected." >&2
    return 1
}
