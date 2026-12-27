#!/bin/bash

# @file build-nuttx-esp32s3.sh
# @brief Собрать NuttX (PROTECTED) для ESP32-S3-DevKit (WROOM-2 N32R8) + приложение intercom
# @description
# Полный цикл: окружение -> тулчейн -> исходники -> конфигурация (PROTECTED + C++20) ->
# сборка ядра/user-образа -> прошивка -> проверка.
# Использует готовые функции из lib/bash репозитория и intercom/lib/bash/packages.


# set -x # Раскомментировать для отладки

INTERCOM_ROOT="$(dirname "$(readlink -f "${0}")")/.."
HOME_VPN_PROJECT_ROOT="$(dirname "$(readlink -f "${0}")")/../.."

# --- Конфигурация ---
export NUTTX_TOOLCHAIN_PATH="/opt/src/xtensa-esp-elf-gcc"
export NUTTX_SRC_PATH="/opt/src/nuttx"
export NUTTX_APPS_PATH="/opt/src/nuttx-apps"
export NUTTX_VENV_PATH="/opt/src/venv"
export NUTTX_HOST_TOOLS_PATH="/opt/src/host-tools"
export NUTTX_SERIAL_PORT="/dev/ttyUSB0"
export NUTTX_BOARD_CONFIG="esp32s3-devkit:ksta_softap"
# Доп. фрагменты (Фаза 2+), разделённые пробелами. Фрагмент платы N32R8V
# (esp32s3-n32r8v.frag) применяется nuttx_configure_protected автоматически.
export NUTTX_CONFIG_FRAGMENT="${INTERCOM_ROOT}/configs/esp32s3-storage.frag ${INTERCOM_ROOT}/configs/esp32s3-wifi.frag ${INTERCOM_ROOT}/configs/esp32s3-dropbear.frag ${INTERCOM_ROOT}/configs/esp32s3-cxx.frag ${INTERCOM_ROOT}/configs/esp32s3-firewall.frag ${INTERCOM_ROOT}/configs/esp32s3-smp.frag"

# Приватный ключ подписи ECDSA P-256 для MCUboot (СЕКРЕТ, вне репозитория).
# Переопределяется через переменную окружения MCUBOOT_SIGN_KEY.
export MCUBOOT_SIGN_KEY="${MCUBOOT_SIGN_KEY:-/opt/src/ota-keys/mcuboot-ecdsa.pem}"

export BOOST_SRC_PATH="/home/utopia/boost/src"
export BOOST_BUILD_PATH="/home/utopia/boost/install"
export BOOST_VERSION="1.93.0"
# Каталог boost-заголовков для приложения intercom (см. intercom/src/Makefile).
export NUTTX_BOOST_INCDIR="${BOOST_SRC_PATH}"

# Источник функций
source "${HOME_VPN_PROJECT_ROOT}/lib/bash/os.include.sh"
source "${HOME_VPN_PROJECT_ROOT}/lib/bash/config.include.sh"
source "${HOME_VPN_PROJECT_ROOT}/lib/bash/bash.include.sh"
source "${HOME_VPN_PROJECT_ROOT}/lib/bash/fs.include.sh"
source "${HOME_VPN_PROJECT_ROOT}/lib/bash/git.include.sh"
source "${HOME_VPN_PROJECT_ROOT}/lib/bash/download.include.sh"
source "${HOME_VPN_PROJECT_ROOT}/lib/bash/package_manager.include.sh"

source "${INTERCOM_ROOT}/lib/bash/packages/nuttx.include.sh"
source "${INTERCOM_ROOT}/lib/bash/packages/boost.include.sh"


# @description Фаза 0: окружение + тулчейн + исходники
function phase0_setup() {
    nuttx_setup_dependencies || return $?
    nuttx_clone_or_fetch || return $?
    return 0
}

# @description Фаза 1: конфигурация PROTECTED + C++ и сборка ядра/user-образа
function phase1_build_kernel() {
    nuttx_configure_protected || return $?
    nuttx_build_protected || return $?
    return 0
}

# @description Фаза 1: прошивка и проверка NSH
function phase1_flash_and_check() {
    nuttx_flash || return $?
    nuttx_serial_check || return $?
    return 0
}

# @description Фаза 4: сборка приложения intercom (CMake, boost::asio)
function phase4_build_app() {
    boost_download "${BOOST_VERSION}" || return $?
    boost_build || return $?
    return 0
}

# @description Фаза 6: сборка OTA-образа (MCUboot + склеенный kernel+user)
# Поверх базовой PROTECTED-конфигурации применяется esp32s3-ota.frag
# (MCUboot + слоты 6 МБ), затем bootloader + подписанный склеенный образ.
function phase6_build_ota() {
    export NUTTX_CONFIG_FRAGMENT="${NUTTX_CONFIG_FRAGMENT} ${INTERCOM_ROOT}/configs/esp32s3-ota.frag"
    nuttx_configure_protected || return $?
    nuttx_build_ota || return $?
    return 0
}

# @description Фаза 6: прошивка OTA-образа и проверка NSH
function phase6_flash_ota() {
    nuttx_flash || return $?
    nuttx_serial_check || return $?
    return 0
}


# @description Точка входа
function main() {
    local PHASE="${1:-all}"

    case "${PHASE}" in
        phase0)          phase0_setup ;;
        phase1-build)    phase1_build_kernel ;;
        phase1-flash)    phase1_flash_and_check ;;
        phase4-app)      phase4_build_app ;;
        phase6-ota-build) phase6_build_ota ;;
        phase6-ota-flash) phase6_flash_ota ;;
        all)
            phase0_setup &&
            phase1_build_kernel &&
            phase1_flash_and_check
            ;;
        *)
            echo "Usage: ${0} [phase0|phase1-build|phase1-flash|phase4-app|phase6-ota-build|phase6-ota-flash|all]"
            return 1
            ;;
    esac
    return $?
}

main "${@}"
