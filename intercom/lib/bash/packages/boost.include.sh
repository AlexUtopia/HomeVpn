#!/bin/bash

# @file boost.include.sh
# @brief Функции сборки Boost (1.93.0) под xtensa-esp32s3-elf (NuttX, POSIX-режим)
# @description
# https://www.boost.org/
# Кросс-компиляция через b2 с user-config.jam. Собираем libboost_system
# (нужна boost::asio для error_code). Корутины — C++20 asio::awaitable (без boost::context,
# у которого нет Xtensa-порта).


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

# @description Собрать Boost (b2) для xtensa-esp32s3-elf
# @exitcode 0 успешно
function boost_build() {
    local BOOST_CXX_COMPILER="${NUTTX_TOOLCHAIN_PATH}/bin/xtensa-esp32s3-elf-g++"

    pushd "${BOOST_SRC_PATH}" || return $?

    # b2 (bootstrap) — собирается хост-компилятором
    if [[ ! -x "./b2" ]]; then
        ./bootstrap.sh --without-libraries=python || return $?
    fi

    # user-config.jam для кросс-компиляции
    local USER_CONFIG_PATH="${BOOST_SRC_PATH}/user-config.jam"
    fs_create_file \
        "using gcc : xtensa : ${BOOST_CXX_COMPILER} : <compileflags>-std=gnu++20 <cxxflags>-fcoroutines ;" \
        "${USER_CONFIG_PATH}" "" "rewrite_if_exist" || return $?

    ./b2 \
        --user-config="${USER_CONFIG_PATH}" \
        toolset=gcc-xtensa \
        target-os=linux \
        threadapi=pthread \
        link=static \
        runtime-link=static \
        variant=release \
        cxxflags="-std=gnu++20 -fcoroutines -fno-exceptions" \
        --with-system \
        --with-thread \
        --prefix="${BOOST_BUILD_PATH}" \
        -j"$(nproc --all)" \
        install || return $?

    popd
    return 0
}
