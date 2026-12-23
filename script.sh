#!/bin/bash

show_help() {
  cat << EOF
Использование: $(basename "$0") [ПАРАМЕТР]

Скрипт для сбора и вывода информации о хосте или пользователях.

Параметры:
  -h, --host  Вывести информацию о хосте (имя, ОС, ядро, аптайм, IP, память)
  -u, --user  Вывести информацию о текущем и активных пользователях системы
  --help  Показать справку и выйти

При запуске без параметров выводится данная справка.
EOF
}

show_host_info() {
  echo "==================== ИНФОРМАЦИЯ О ХОСТЕ ===================="

  # 1.Количество ядер CPU (из /proc/cpuinfo)
  local cores
  cores=$(grep -c '^processor' /proc/cpuinfo)
  echo "Количество ядер CPU: $cores"

  # 2.Объем оперативной памяти и использованная память (из /proc/meminfo)
  awk '
    /^MemTotal:/ { total = $2 }
    /^MemAvailable:/ { avail = $2 }
    END {
      used = total - avail
      printf "Оперативная память (ОЗУ): всего %.2f ГБ / использовано %.2f ГБ\n", total/1024/1024, used/1024/1024
    }
  ' /proc/meminfo

  # 3.Средняя загрузка системы (из /proc/loadavg)
  local l1 l5 l15 _
  read -r l1 l5 l15 _ < /proc/loadavg
  echo "Средняя загрузка (load average): 1 мин: $l1 | 5 мин: $l5 | 15 мин: $l15"

  # 4.Текущее время в системе
  echo "Текущее системное время: $(date '+%Y-%m-%d %H:%M:%S %Z')"

  # 5. Время работы системы (из /proc/uptime)
  awk '{
    days = int($1 / 86400)
    hours = int(($1 % 86400) / 3600)
    mins = int(($1 % 3600) / 60)
    printf "Время работы системы (uptime): %d дн. %d ч. %d мин.\n", days, hours, mins
  }' /proc/uptime

  # 6.Информация о дисках (размер, % свободного места и ошибки ввода-вывода)
  echo -e "\n--- Диски и файловые системы ---"
  {
    printf "Устройство\tРазмер\tСвободно(%%)\tОшибки I/O\n"
    # Проходим по физическим и блочным дискам (исключая loop и ram)
      while read -r name size type; do
      if [[ "$type" == "disk" ]]; then
        # Свободное место в % (если диск или его разделы смонтированы, берём суммарно через df)
        local free_pct
        free_pct=$(df -P "/dev/$name"* 2>/dev/null | awk '
          NR>1 && $1 ~ /^\/dev\// {
            if (!seen[$1]++) { tot+=$2; avail+=$4 }
          }
          END {
            if (tot>0) printf "%.1f%%", (avail/tot)*100
            else print "не смонтирован"
          }')
        # Количество ошибок ввода-вывода из sysfs
        local io_err="0"
        if [[ -r "/sys/block/$name/device/ioerr_cnt" ]]; then
          io_err=$(printf "%d" "$(cat "/sys/block/$name/device/ioerr_cnt")" 2>/dev/null || echo "0")
        fi
        printf "/dev/%s\t%s\t%s\t%s\n" "$name" "$size" "$free_pct" "$io_err"
      fi
    done < <(lsblk -d -n -o NAME,SIZE,TYPE)
  } | column -t -s $'\t'

  # 7.Сетевые интерфейсы (статус, IP, RX/TX пакеты, ошибки из /proc/net/dev)
  echo -e "\n--- Сетевые интерфейсы ---"
  {
    printf "Интерфейс\tСтатус\tIP-адрес\tRX пакетов\tTX пакетов\tОшибки\n"
    for iface_path in /sys/class/net/*; do
      local iface state ip_addr rx_pkts tx_pkts errs
      iface=$(basename "$iface_path")
      state=$(cat "$iface_path/operstate" 2>/dev/null || echo "unknown")
      ip_addr=$(ip -4 -o addr show dev "$iface" 2>/dev/null | awk '{print $4}' | paste -sd "," -)
      [[ -z "$ip_addr" ]] && ip_addr="-"
      # Парсим /proc/net/dev: 3-е поле (rx packets), 4-е (rx errs), 11-е (tx packets), 12-е (tx errs)
      read -r rx_pkts tx_pkts errs < <(awk -F'[: ]+' -v dev="$iface" '
        $1 == dev || $2 == dev {
          for (i=1; i<=NF; i++) if ($i == dev) { idx=i; break }
          rx_p = $(idx+2)
          rx_e = $(idx+3)
          tx_p = $(idx+10)
          tx_e = $(idx+11)
          print rx_p, tx_p, rx_e + tx_e
        }
      ' /proc/net/dev)
      printf "%s\t%s\t%s\t%s\t%s\t%s\n" "$iface" "$state" "$ip_addr" "${rx_pkts:-0}" "${tx_pkts:-0}" "${errs:-0}"
    done
  } | column -t -s $'\t'

  # 8.Listen порты на системе
  echo -e "\n--- Listen порты ---"
  if command -v ss >/dev/null 2>&1; then
    if [[ $EUID -ne 0 ]]; then
      echo "(Примечание: для отображения имён всех процессов запустите скрипт через sudo)"
    fi
    ss -tulnp
  elif command -v lsof >/dev/null 2>&1; then
    if [[ $EUID -ne 0 ]]; then
      echo "Для полного вывода lsof требуются права суперпользователя (sudo)"
    fi
    lsof -i -P -n | grep LISTEN
  else
    echo "Утилиты ss и lsof не найдены в системе" >&2
  fi
  echo
}

show_user_info() {
  echo "================ ИНФОРМАЦИЯ О ПОЛЬЗОВАТЕЛЯХ ================"

  # 1.Список всех пользователей в системе (/etc/passwd)
  echo "--- Все пользователи в системе (/etc/passwd) ---"
  awk -F: '{printf "%-20s (UID: %-6s GID: %-6s Shell: %s)\n", $1, $3, $4, $7}' /etc/passwd

  # 2.Список root-пользователей (UID == 0 и участники групп root/sudo/wheel)
  echo -e "\n--- Root-пользователи и пользователи с правами суперпользователя ---"
  echo "Пользователи с UID 0:"
  awk -F: '$3 == 0 {print "  - " $1}' /etc/passwd

  echo "Пользователи в привилегированных группах (root, sudo, wheel):"
  awk -F: '/^(root|sudo|wheel):/ && $4 != "" {print "  - Группа " $1 ": " $4}' /etc/group

  # 3.Список залогиненных пользователей в момент запуска скрипта
  echo -e "\n--- Залогиненные пользователи в данный момент ---"
  if [[ -n "$(who)" ]]; then
    who
  else
    echo "Активных интерактивных сессий не обнаружено"
  fi
  echo
}

# Если скрипт запущен без параметров то выводится справка
if [[ $# -eq 0 ]]; then
  show_help
  exit 0
fi

# Разбор параметров с помощью GNU getopt
# В getopt передаем параметры самой getopt(-o, -l, -n) и параметры которые передал пользователь при запуске скрипта($@)
# -o Список разрешённых коротких однобуквенных опций
# -l Список разрешённых длинных опций
PARSED_ARGS=$(getopt -o "hu" -l "host,user,help" -n "$(basename "$0")" -- "$@")

# Если getopt вернул ошибку (например, передан неизвестный флаг)
if [[ $? -ne 0 ]]; then
  echo "Попробуйте '$(basename "$0") --help' для получения списка параметров" >&2
  exit 1
fi

# Перезаписываем позиционные параметры нормализованным выводом getopt
eval set -- "$PARSED_ARGS"

# Флаги действий
DO_HOST=false
DO_USER=false

while true; do
  case "$1" in
    -h|--host)
      DO_HOST=true
      shift
      ;;
    -u|--user)
      DO_USER=true
      shift
      ;;
    --help)
      show_help
      exit 0
      ;;
    --)
      shift
      break
      ;;
    *)
      echo "Внутренняя ошибка разбора параметров!" >&2
      exit 1
      ;;
  esac
done

# Проверка на лишние позиционные аргументы без флагов
if [[ $# -gt 0 ]]; then
  echo "Ошибка: неизвестные аргументы: $*" >&2
  show_help
  exit 1
fi

if [[ "$DO_HOST" == true ]]; then
  show_host_info
fi

if [[ "$DO_USER" == true ]]; then
  show_user_info
fi
