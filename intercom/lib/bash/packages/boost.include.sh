#!/bin/bash

# @file boost.include.sh
# @brief Подготовка заголовков Boost (1.93.0) для boost::asio на NuttX
# @description
# https://www.boost.org/
# Boost 1.93 для asio + system — ПОЛНОСТЬЮ header-only (libs/system и
# libs/asio в build.jam объявлены как alias без compiled-источников). Поэтому
# компиляция через b2 НЕ нужна: достаточно распаковать заголовки
# (BOOST_SRC_PATH/boost/...), их берёт Makefile приложения через BOOST_INCDIR.
# Корутины — C++20 asio::awaitable (без boost::context, у которого нет
# Xtensa-порта).


# @set BOOST_SRC_PATH string Путь до исходников boost
# @set BOOST_BUILD_PATH string Путь до установки boost (headers + libs)
# @set NUTTX_TOOLCHAIN_PATH string Путь до тулчейна xtensa-esp-elf


# @description Скачать и распаковать исходники Boost
# @arg $1 string Версия boost (например 1.93.0)
# @exitcode 0 успешно
function boost_download() {
    local BOOST_VERSION="${1:-1.93.0}"
    local BOOST_VERSION_UNDERSCORE
    BOOST_VERSION_UNDERSCORE=$(echo "${BOOST_VERSION}" | tr '.' '_') || return $?

    local BOOST_URL="https://archives.boost.io/release/${BOOST_VERSION}/source/boost_${BOOST_VERSION_UNDERSCORE}.tar.bz2"

    if [[ -f "${BOOST_SRC_PATH}/bootstrap.sh" ]]; then
        return 0
    fi

    download_targz_and_unpack "${BOOST_URL}" "${BOOST_SRC_PATH}" "" "1" || {
        # fallback: tar.bz2 распаковка вручную
        local TEMP_ARCHIVE_PATH
        TEMP_ARCHIVE_PATH=$(mktemp) && trap_add_remove_temp_path_handler "${TEMP_ARCHIVE_PATH}" || return $?
        fs_make_dirs "${BOOST_SRC_PATH}" || return $?
        download_file "${BOOST_URL}" "${TEMP_ARCHIVE_PATH}" || return $?
        tar -xjf "${TEMP_ARCHIVE_PATH}" -C "$(dirname "${BOOST_SRC_PATH}")" --strip-components 1 || return $?
    }
    return 0
}

# @description «Собрать» Boost для xtensa-esp32s3-elf (header-only — только проверка)
# @description Boost 1.93 для asio + system не требует компиляции (header-only).
# Функция оставлена как чекпоинт: если в будущем понадобится boost::context/
# boost::thread (скомпилированные библиотеки), сюда вернётся кросс-сборка b2.
# @exitcode 0 если заголовки boost доступны
function boost_build() {
    if [[ ! -f "${BOOST_SRC_PATH}/boost/asio.hpp" ]]; then
        echo "ERROR: boost headers not found at ${BOOST_SRC_PATH}/boost" >&2
        return 1
    fi
    echo "boost: header-only (asio + system), no compilation needed"
    return 0
}
