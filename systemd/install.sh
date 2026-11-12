#!/bin/bash
# AMSKY01 systemd service installer/generator
# Automaticky detekuje cesty a generuje systemd service soubory
#
# Použití:
#   ./install.sh           # generuje a instaluje služby
#   ./install.sh --dry-run # pouze vygeneruje soubory bez instalace
#   ./install.sh --remove  # odstraní služby ze systemd

# ============================================================
# KONFIGURACE — uprav dle potřeby
# ============================================================

# Název zařízení (použije se v názvech HDF5 souborů)
DEVICE_NAME="${DEVICE_NAME:-AMSKY02_SVAKOV}"

# Sériový port
SERIAL_PORT="${SERIAL_PORT:-/dev/ttyACM0}"

# Baudrate
BAUD_RATE="${BAUD_RATE:-115200}"

# Cesta pro ukládání logů (prázdné = ~/log/AMSKY)
LOG_PATH="${LOG_PATH:-}"

# Interval logování do HDF5 [s] (0 = bez omezení)
LOG_RATE="${LOG_RATE:-10}"

# rclone remote a cílová cesta pro upload
RCLONE_REMOTE="${RCLONE_REMOTE:-remote:/storage/meteo/svakov/AMSKY02}"

# Interval uploadu (systemd timer formát)
UPLOAD_INTERVAL="${UPLOAD_INTERVAL:-15min}"

# Minimální stáří souboru pro upload (aby se nenahrávaly otevřené soubory)
RCLONE_MIN_AGE="${RCLONE_MIN_AGE:-12m}"

# ============================================================
# AUTO-DETEKCE — neměnit pokud víš co děláš
# ============================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_DIR="$(dirname "$SCRIPT_DIR")"
SW_DIR="$REPO_DIR/sw"
VENV_PYTHON="$REPO_DIR/venv/bin/python3"
CURRENT_USER="$(whoami)"
CURRENT_GROUP="$(id -gn)"
USER_HOME="$(eval echo "~$CURRENT_USER")"

if [[ -z "$LOG_PATH" ]]; then
    LOG_PATH="$USER_HOME/log/AMSKY"
fi

# Názvy unit souborů
LOGGER_UNIT="amsky01-logger.service"
UPLOAD_UNIT="amsky01-upload.service"
TIMER_UNIT="amsky01-upload.timer"

# ============================================================

print_config() {
    echo "=== AMSKY01 systemd installer ==="
    echo "Repo:         $REPO_DIR"
    echo "SW dir:       $SW_DIR"
    echo "Venv Python:  $VENV_PYTHON"
    echo "User:         $CURRENT_USER:$CURRENT_GROUP"
    echo "Device:       $DEVICE_NAME"
    echo "Port:         $SERIAL_PORT @ $BAUD_RATE"
    echo "Log path:     $LOG_PATH"
    echo "Log rate:     ${LOG_RATE}s"
    echo "rclone:       $RCLONE_REMOTE (interval $UPLOAD_INTERVAL, min-age $RCLONE_MIN_AGE)"
    echo ""
}

check_prerequisites() {
    if [[ ! -f "$VENV_PYTHON" ]]; then
        echo "VAROVÁNÍ: venv python nenalezen: $VENV_PYTHON"
        echo "         Použiji systémový python3"
        VENV_PYTHON="/usr/bin/python3"
    fi

    if [[ ! -f "$SW_DIR/amsky01_viewer.py" ]]; then
        echo "CHYBA: amsky01_viewer.py nenalezen v $SW_DIR" >&2
        return 1
    fi
}

generate_services() {
    # --- Logger service ---
    cat > "$SCRIPT_DIR/$LOGGER_UNIT" <<EOF
[Unit]
Description=AMSKY01 Data Logger ($DEVICE_NAME)
After=network.target

[Service]
Type=simple
User=$CURRENT_USER
Group=$CURRENT_GROUP
WorkingDirectory=$SW_DIR
Environment=HOME=$USER_HOME
ExecStart=$VENV_PYTHON amsky01_viewer.py \\
    --port $SERIAL_PORT \\
    --baud $BAUD_RATE \\
    --no-gui \\
    --verbose \\
    --log \\
    --log-name $DEVICE_NAME \\
    --log-path $LOG_PATH \\
    --log-rate $LOG_RATE
Restart=on-failure
RestartSec=10
StandardOutput=journal
StandardError=journal

[Install]
WantedBy=multi-user.target
EOF
    echo "Vytvořen: $SCRIPT_DIR/$LOGGER_UNIT"

    # --- Upload service (oneshot) ---
    cat > "$SCRIPT_DIR/$UPLOAD_UNIT" <<EOF
[Unit]
Description=AMSKY01 Log Upload via rclone ($DEVICE_NAME)
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
User=$CURRENT_USER
Group=$CURRENT_GROUP
Environment=HOME=$USER_HOME
ExecStart=/usr/bin/rclone copy $LOG_PATH $RCLONE_REMOTE \\
    --min-age $RCLONE_MIN_AGE \\
    --log-level INFO
StandardOutput=journal
StandardError=journal
EOF
    echo "Vytvořen: $SCRIPT_DIR/$UPLOAD_UNIT"

    # --- Upload timer ---
    cat > "$SCRIPT_DIR/$TIMER_UNIT" <<EOF
[Unit]
Description=AMSKY01 periodický upload logů ($DEVICE_NAME)

[Timer]
OnBootSec=5min
OnUnitActiveSec=$UPLOAD_INTERVAL
Persistent=true

[Install]
WantedBy=timers.target
EOF
    echo "Vytvořen: $SCRIPT_DIR/$TIMER_UNIT"
}

install_services() {
    echo ""
    echo "Vytvářím adresář pro logy: $LOG_PATH"
    mkdir -p "$LOG_PATH"

    echo "Linkuji do systemd..."
    sudo systemctl link "$SCRIPT_DIR/$LOGGER_UNIT"
    sudo systemctl link "$SCRIPT_DIR/$UPLOAD_UNIT"
    sudo systemctl link "$SCRIPT_DIR/$TIMER_UNIT"
    sudo systemctl daemon-reload

    echo ""
    echo "=== Hotovo ==="
    echo ""
    echo "Pro spuštění loggeru:"
    echo "  sudo systemctl enable --now $LOGGER_UNIT"
    echo ""
    echo "Pro spuštění periodického uploadu:"
    echo "  sudo systemctl enable --now $TIMER_UNIT"
    echo ""
    echo "Kontrola stavu:"
    echo "  systemctl status $LOGGER_UNIT"
    echo "  systemctl list-timers $TIMER_UNIT"
    echo "  journalctl -u amsky01-logger -f"
}

remove_services() {
    echo "Odstraňuji služby..."
    for unit in "$LOGGER_UNIT" "$TIMER_UNIT" "$UPLOAD_UNIT"; do
        sudo systemctl stop "$unit" 2>/dev/null || true
        sudo systemctl disable "$unit" 2>/dev/null || true
    done
    sudo systemctl daemon-reload
    echo "Hotovo. Vygenerované soubory v $SCRIPT_DIR zůstaly zachovány."
}

# ============================================================
# MAIN
# ============================================================

case "${1:-}" in
    --dry-run)
        print_config
        check_prerequisites || exit 1
        generate_services
        echo ""
        echo "=== DRY RUN — soubory vygenerovány, ale neinstalováno ==="
        echo "Pro instalaci spusť:  $0"
        ;;
    --remove)
        remove_services
        ;;
    *)
        print_config
        check_prerequisites || exit 1
        generate_services
        install_services
        ;;
esac
