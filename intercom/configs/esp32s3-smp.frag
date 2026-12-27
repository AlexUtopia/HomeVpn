# SMP для ESP32-S3 (два ядра LX7): всё по умолчанию прибито к CPU0,
# CPU1 зарезервирован под ЦОС (intercom — следующий шаг).
#
# CONFIG_SMP_DEFAULT_CPUSET=0x1 — affinity idle-тасков = только CPU0. Все
# задачи (kthread'ы ядра и потоки nuttx-apps) наследуют affinity родителя, а
# «родитель всех задач — idle-таск» (nx_start.c/task_setup.c), поэтому все
# прибиты к CPU0. CPU1 остаётся свободным: у него свой CPU_LOCKED idle-таск,
# туда позже мигрирует intercom через sched_setaffinity().
#
# CONFIG_SPINLOCK / CONFIG_IRQCOUNT тянутся автоматически (select SMP).

CONFIG_SMP=y
CONFIG_NCPUS=2
CONFIG_SMP_DEFAULT_CPUSET=0x1
