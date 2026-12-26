#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
############################################################################
# intercom/scripts/check-map-alignment.py
#
# Пост-линк-проверка выравнивания XIP-секций ядра ESP32-S3.
#
# Внешний-flash MMU мапит XIP-секции страницами по 64 КБ, поэтому у каждой
# flash-mapped секции (VMA в окнах IROM/DROM) должно выполняться
#   VMA % 64KB == LMA % 64KB.
# Если секция (например, orphan-секция Wi-Fi/BT-блоба, не описанная в
# kernel-space.ld) получает LMA, нарушающий это условие, XIP-код читается
# со сдвигом на несколько байт и падает уже на железе (см. STATUS.md §17:
# краш `esf_buf_alloc_dynamic`, сдвиг на 3 байта у `.wifiextrairam.4`).
#
# Использование:
#   check-map-alignment.py <nuttx.map>
#
# Код возврата:
#   0 — все flash-mapped секции выровнены
#   1 — есть хотя бы одна невыровненная секция (или файл не читается)
############################################################################

import re
import sys

PAGE = 0x10000  # 64 КБ — страница внешнего-flash MMU

# Flash-mapped окна ESP32-S3 (instruction / data bus).
FLASH_WINDOWS = (
    (0x42000000, 0x44000000),  # IROM (instruction bus)
    (0x3C000000, 0x3D000000),  # DROM (data bus)
)

# Заголовок output-секции в .map:
#   .flash.text     0x42000000    0x9f095 load address 0x00020000
SECTION_RE = re.compile(
    r'^\s*(\S+)\s+(0x[0-9a-fA-F]+)\s+(0x[0-9a-fA-F]+)\s+'
    r'load address\s+(0x[0-9a-fA-F]+)'
)


def in_flash_window(vma):
    return any(lo <= vma < hi for lo, hi in FLASH_WINDOWS)


def main():
    path = sys.argv[1] if len(sys.argv) > 1 else 'nuttx.map'

    try:
        with open(path, 'r', errors='replace') as f:
            lines = f.readlines()
    except OSError as exc:
        print(f'ERROR: cannot read {path}: {exc}', file=sys.stderr)
        return 1

    violations = []
    checked = 0
    for line in lines:
        match = SECTION_RE.match(line)
        if not match:
            continue
        name, vma_s, _size_s, lma_s = match.groups()
        vma = int(vma_s, 16)
        lma = int(lma_s, 16)
        if not in_flash_window(vma):
            continue
        checked += 1
        delta = (vma - lma) % PAGE
        if delta != 0:
            violations.append((name, vma, lma, delta))

    print(f'{path}: checked {checked} flash-mapped section(s)')
    if violations:
        print(f'ERROR: {len(violations)} section(s) violate '
              f'VMA % 64KB == LMA % 64KB:', file=sys.stderr)
        for name, vma, lma, delta in violations:
            print(f'  {name}: VMA 0x{vma:08x} LMA 0x{lma:08x} '
                  f'(delta 0x{delta:x}; VMA%64K=0x{vma & 0xffff:x}, '
                  f'LMA%64K=0x{lma & 0xffff:x})', file=sys.stderr)
        return 1

    print('OK: all flash-mapped sections are 64KB-aligned.')
    return 0


if __name__ == '__main__':
    sys.exit(main())
