#!/bin/bash

IP=$(hostname -I | awk '{print $1}')
CONFIG_FILE="$(dirname "$0")/tunnel_config.conf"
DISCORD_WEBHOOK_URL=""
LOGFILE="/var/log/cloudflared_tunnel.log"
WEB_SERVER="skip"  # Default: skip web server installation

log_message() {
    echo "$(date) - $1" >> "$LOGFILE"
}

log_file_setup() {
    if [[ ! -f "$LOGFILE" ]]; then
        touch "$LOGFILE"
        chmod 644 "$LOGFILE"
        log_message "Log file created: $LOGFILE"
    else
        log_message "Log file already exists."
    fi
}

check_internet() {
    log_message "Checking internet connectivity..."
    while ! ping -c 1 -W 2 8.8.8.8 >/dev/null 2>&1; do
        log_message "No internet. Retrying in 10 seconds..."
        sleep 10
    done
    log_message "Internet is available."
}

load_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        log_message "Loading configuration from $CONFIG_FILE"
        # Load DISCORD_WEBHOOK_URL from config file if present
        if grep -q "^DISCORD_WEBHOOK_URL=" "$CONFIG_FILE"; then
            DISCORD_WEBHOOK_URL=$(grep "^DISCORD_WEBHOOK_URL=" "$CONFIG_FILE" | cut -d'=' -f2- | tr -d '"' | tr -d "'")
            log_message "Webhook loaded from config file"
        fi
    else
        log_message "No config file found at $CONFIG_FILE"
    fi
    
    # If webhook is still empty, set a placeholder
    if [[ -z "$DISCORD_WEBHOOK_URL" || ! "$DISCORD_WEBHOOK_URL" =~ ^https://discord\.com/api/webhooks/ ]]; then
        DISCORD_WEBHOOK_URL="https://discord.com/api/webhooks/placeholder/placeholder"
        echo "WARNING: No valid Discord webhook configured. Notifications will not be sent."
        echo "Create a config file at $CONFIG_FILE with: DISCORD_WEBHOOK_URL=\"your_webhook_url\""
    fi
}

install_apache_deb() {
    log_message "Installing Apache on Debian-based system..."
    apt install apache2 -y || { log_message "Failed to install apache2."; return 1; }
    systemctl enable apache2
    systemctl start apache2
    log_message "Apache installed and started successfully."
}

install_apache_rpm() {
    log_message "Installing Apache on RPM-based system..."
    yum install httpd -y || { log_message "Failed to install httpd."; return 1; }
    systemctl enable httpd
    systemctl start httpd
    log_message "Apache installed and started successfully."
}

install_nginx_deb() {
    log_message "Installing Nginx on Debian-based system..."
    apt install nginx -y || { log_message "Failed to install nginx."; return 1; }
    systemctl enable nginx
    systemctl start nginx
    log_message "Nginx installed and started successfully."
}

install_nginx_rpm() {
    log_message "Installing Nginx on RPM-based system..."
    yum install nginx -y || { log_message "Failed to install nginx."; return 1; }
    systemctl enable nginx
    systemctl start nginx
    log_message "Nginx installed and started successfully."
}

config_for_x_86_64_and_rpm_based_os() {
    check_internet
    yum update -y || { log_message "Failed to update."; exit 1; }
    yum install wget curl jq -y || { log_message "Failed to install dependencies."; exit 1; }

    if ! check_cloudflared_installed; then
        wget https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-x86_64.rpm || { log_message "Failed to download cloudflared."; exit 1; }
        rpm -ivh cloudflared-linux-x86_64.rpm || { log_message "Failed to install cloudflared."; exit 1; }
    fi

    # Install web server based on WEB_SERVER variable
    case $WEB_SERVER in
        "apache")
            install_apache_rpm
            ;;
        "nginx")
            install_nginx_rpm
            ;;
        "skip")
            log_message "Skipping web server installation as requested."
            ;;
        *)
            log_message "Unknown web server option: $WEB_SERVER. Skipping installation."
            ;;
    esac
}

config_for_x_86_64_and_deb_based_os() {
    check_internet
    apt update && apt upgrade -y || { log_message "Failed to update."; exit 1; }
    apt install wget curl jq -y || { log_message "Failed to install dependencies."; exit 1; }

    if ! check_cloudflared_installed; then
        wget https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64.deb || { log_message "Failed to download cloudflared."; exit 1; }
        dpkg -i cloudflared-linux-amd64.deb || { log_message "Failed to install cloudflared."; exit 1; }
    fi

    # Install web server based on WEB_SERVER variable
    case $WEB_SERVER in
        "apache")
            install_apache_deb
            ;;
        "nginx")
            install_nginx_deb
            ;;
        "skip")
            log_message "Skipping web server installation as requested."
            ;;
        *)
            log_message "Unknown web server option: $WEB_SERVER. Skipping installation."
            ;;
    esac
}

check_cloudflared_installed() {
    if command -v cloudflared >/dev/null 2>&1; then
        log_message "Cloudflared is already installed. Skipping installation."
        return 0
    else
        return 1
    fi
}

start_cloudflared_tunnel() {
    local port=$1
    local protocol=$2

    if [[ "$protocol" == "https" ]]; then
        log_message "Starting cloudflared tunnel with HTTPS on port $port..."
        nohup cloudflared tunnel --url "https://localhost:$port" --no-tls-verify >> "$LOGFILE" 2>&1 &
    else
        log_message "Starting cloudflared tunnel with HTTP on port $port..."
        nohup cloudflared tunnel --url "http://localhost:$port" >> "$LOGFILE" 2>&1 &
    fi

    log_message "Cloudflared tunnel started on port $port with protocol $protocol."
}

stop_cloudflared_tunnel() {
    log_message "Stopping any running cloudflared tunnels..."
    pids=$(pgrep -f "cloudflared tunnel --url")  # Get all PIDs for cloudflared tunnel

    if [[ -n "$pids" ]]; then
        for pid in $pids; do
            kill "$pid" && log_message "Successfully stopped cloudflared tunnel (PID: $pid)."
        done
        log_message "All running cloudflared tunnels have been stopped."
    else
        log_message "No running cloudflared tunnels found."
    fi
}

tunnel_status() {
    log_message "Checking cloudflared tunnel status..."

    # Fetch the full output of any running cloudflared process
    process_output=$(ps -ef | grep "[c]loudflared tunnel")

    if [[ -n "$process_output" ]]; then
        log_message "Cloudflared tunnel is running."
        echo "Cloudflared tunnel is running:"
        echo "$process_output"  # Display full output of the running tunnel
    else
        log_message "No cloudflared tunnel is currently running."
        echo "No cloudflared tunnel is currently running."
    fi
}

send_to_discord() {
    local content="$1"
    local ip_port="$IP:$port"
    
    # Only send if it's a real webhook (not placeholder)
    if [[ "$DISCORD_WEBHOOK_URL" =~ ^https://discord\.com/api/webhooks/[^/]+/[^/]+$ ]] && 
       [[ "$DISCORD_WEBHOOK_URL" != *"placeholder"* ]]; then
        local json_payload=$(jq -n --arg content "$content" --arg username "$ip_port" '{content: $content, username: $username}')
        curl -s -H "Content-Type: application/json" -X POST -d "$json_payload" "$DISCORD_WEBHOOK_URL" >/dev/null 2>&1
        log_message "Notification sent to Discord."
    else
        log_message "Skipping Discord notification (invalid or placeholder webhook)."
    fi
}

get_quick_tunnel_url() {
    URL=$(grep -A 1 "Your quick Tunnel has been created!" "$LOGFILE" | tail -n 1 | awk '{print $4}')

    if [[ "$URL" =~ ^https:// ]]; then
        # Construct the message with additional context
        local message="Cloudflare Tunnel started on port $port\nTunnel URL: $URL\nWeb Server: $WEB_SERVER"
        log_message "Latest Tunnel URL: $URL"
        send_to_discord "$message"
        echo "Tunnel URL: $URL"
    else
        log_message "Tunnel URL not found."
        echo "Tunnel URL not found. Check log file: $LOGFILE"
    fi
}

get_os_info() {
    os_info=$(cat /etc/os-release | tr '\n' ' ' | tr -d '\r')
    payload=$(jq -n --arg content "$os_info" '{content: $content}')
    send_to_discord "$payload"
}

get_cpu_architecture() {
    architecture=$(uname -m)

    if command -v apt > /dev/null 2>&1; then
        package_system="Debian-based (.deb)"
    elif command -v rpm > /dev/null 2>&1; then
        package_system="RPM-based (.rpm)"
    else
        package_system="Unknown package manager"
    fi

    echo "Processor Architecture: $architecture"
    echo "Package System: $package_system"
}

# Prompt for port if not provided
prompt_for_port() {
    if [[ -z "$port" ]]; then
        echo "No port specified. Please enter the port number for the tunnel:"
        read -r port
        # Validate port is a number
        if ! [[ "$port" =~ ^[0-9]+$ ]]; then
            echo "Invalid port number. Using default port 80."
            port=80
        fi
    fi
    echo "Using port: $port"
}

# Main Logic
log_file_setup
load_config
get_cpu_architecture

action=$1          # tunnel-start|tunnel-stop|tunnel-status
port=$2            # Port number
web_server_arg=$3  # "apache", "nginx", or empty to skip
protocol=${4:-http}  # Default protocol is HTTP

# Set WEB_SERVER based on argument
if [[ -n "$web_server_arg" ]]; then
    case $web_server_arg in
        "apache"|"nginx")
            WEB_SERVER="$web_server_arg"
            ;;
        *)
            echo "Invalid web server option: $web_server_arg. Valid options: apache, nginx"
            echo "Skipping web server installation."
            WEB_SERVER="skip"
            ;;
    esac
fi

case $action in
    "tunnel-stop")
        stop_cloudflared_tunnel
        ;;
    "tunnel-start")
        check_internet
        prompt_for_port
        
        if [[ "$architecture" == "x86_64" && "$package_system" == "Debian-based (.deb)" ]]; then
            config_for_x_86_64_and_deb_based_os
        elif [[ "$architecture" == "x86_64" && "$package_system" == "RPM-based (.rpm)" ]]; then
            config_for_x_86_64_and_rpm_based_os
        else
            log_message "Unsupported architecture or package system."
            get_os_info
            exit 1
        fi
        start_cloudflared_tunnel "$port" "$protocol"
        sleep 30
        get_quick_tunnel_url
        ;;
    "tunnel-status")
        tunnel_status
        ;;
    *)
        log_message "Invalid action: $action. Use 'tunnel-start', 'tunnel-stop', or 'tunnel-status'."
        echo "Usage: $0 {tunnel-start|tunnel-stop|tunnel-status} [port] [web-server] [protocol]"
        echo ""
        echo "Arguments:"
        echo "  action:      tunnel-start, tunnel-stop, or tunnel-status"
        echo "  port:        Port number (default: prompted if not provided)"
        echo "  web-server:  apache, nginx, or empty to skip (default: skip)"
        echo "  protocol:    http or https (default: http)"
        echo ""
        echo "Examples:"
        echo "  $0 tunnel-start 80 apache        # Start tunnel on port 80 with Apache"
        echo "  $0 tunnel-start 3000 nginx       # Start tunnel on port 3000 with Nginx"
        echo "  $0 tunnel-start 8080             # Start tunnel on port 8080 (no web server)"
        echo "  $0 tunnel-stop                   # Stop all tunnels"
        echo "  $0 tunnel-status                 # Check tunnel status"
        exit 1
        ;;
esac
