#!/bin/bash

set -e

# --- 1. Verificación de Privilegios ---
if [[ $EUID -ne 0 ]]; then
   echo "[-] Este script debe ejecutarse como root (sudo)." 
   exit 1
fi

# Intentar instalar ipcalc solo si no existe, pero usaremos una lógica más simple
if ! command -v ipcalc &> /dev/null; then
    apt-get update && apt-get install -y ipcalc > /dev/null 2>&1
fi

# --- 2. Función de Validación de Red Robusta ---
validar_segmento_v4() {
    local ip_mask=$1
    local gateway=$2
    
    # Intentamos obtener la dirección de red de ambos
    # Si pertenecen a la misma red, ipcalc mostrará la misma "Network"
    local net_ip=$(ipcalc -n "$ip_mask" | grep "Network:" | awk '{print $2}')
    local net_gw=$(ipcalc -n "$gateway/${ip_mask#*/}" | grep "Network:" | awk '{print $2}')

    if [[ "$net_ip" == "$net_gw" && -n "$net_ip" ]]; then
        return 0 # Pertenecen a la misma red
    else
        return 1 # Redes distintas
    fi
}

# --- 3. Selección de Interfaz ---
interfaces=($(ip -o link show | awk -F': ' '{print $2}' | grep -v lo))
echo "=== CONFIGURACIÓN NETPLAN (VERSIÓN CORREGIDA) ==="
for i in "${!interfaces[@]}"; do
    echo "  $i) ${interfaces[$i]}"
done

read -rp "[?] Seleccione el número de interfaz: " idx
IFACE=${interfaces[$idx]}
[[ -z "$IFACE" ]] && { echo "Selección inválida"; exit 1; }

# --- 4. Localizar Archivo ---
EXISTING_FILE=$(grep -l "$IFACE" /etc/netplan/*.yaml | head -n 1)
CONF_FILE=${EXISTING_FILE:-"/etc/netplan/01-netcfg.yaml"}

# --- 5. Recolección de Datos IPv4 ---
read -rp "¿Usar DHCPv4? (s/n): " d4
if [[ "$d4" =~ ^[Nn]$ ]]; then
    while true; do
        read -rp "   IP/Máscara IPv4 (ej. 10.17.190.10/22): " ip4
        read -rp "   Gateway IPv4: " gw4
        if validar_segmento_v4 "$ip4" "$gw4"; then 
            break
        else
            echo "   [!] Advertencia: ipcalc no pudo confirmar el segmento o están en redes distintas."
            read -rp "   ¿Desea forzar el uso de estos datos de todos modos? (s/n): " force
            [[ "$force" =~ ^[Ss]$ ]] && break
        fi
    done
    DHCP4="no"
else
    DHCP4="yes"
fi

# --- 6. Recolección de Datos IPv6 ---
read -rp "¿Usar DHCPv6? (s/n): " d6
if [[ "$d6" =~ ^[Nn]$ ]]; then
    read -rp "   IP/Máscara IPv6: " ip6
    read -rp "   Gateway IPv6: " gw6
    DHCP6="no"
else
    DHCP6="yes"
fi

# --- 7. Procesamiento de DNS ---
# Limpiamos comas, puntos y comas o múltiples espacios
read -rp "Servidores DNS (ej: 1.1.1.1, 8.8.8.8): " dns_input
dns_list=$(echo "$dns_input" | tr ',' ' ' | tr ';' ' ')

# --- 8. Generación del Archivo ---
echo "[*] Escribiendo configuración en $CONF_FILE..."
cp "$CONF_FILE" "${CONF_FILE}.bak" 2>/dev/null || true

{
    echo "# This is the network config written by 'subiquity'"
    echo "network:"
    echo "  version: 2"
    echo "  renderer: networkd"
    echo "  ethernets:"
    echo "    $IFACE:"
    echo "      dhcp4: $DHCP4"
    echo "      dhcp6: $DHCP6"
    
    if [[ "$DHCP4" == "no" || "$DHCP6" == "no" ]]; then
        echo "      addresses:"
        [[ "$DHCP4" == "no" ]] && echo "      - $ip4"
        [[ "$DHCP6" == "no" ]] && echo "      - $ip6"
    fi

    echo "      nameservers:"
    echo "        addresses:"
    for dns in $dns_list; do
        # Limpieza extra para evitar elementos vacíos
        [[ -n "$dns" ]] && echo "        - $dns"
    done
    echo "        search: []"

    if [[ "$DHCP4" == "no" || "$DHCP6" == "no" ]]; then
        echo "      routes:"
        [[ "$DHCP4" == "no" ]] && echo "        - to: default" && echo "          via: $gw4"
        [[ "$DHCP6" == "no" ]] && echo "        - to: default" && echo "          via: $gw6"
    fi
} > "$CONF_FILE"

# --- 9. Aplicar ---
chmod 600 "$CONF_FILE"
echo "[*] Aplicando cambios..."
if netplan apply; then
    echo "[OK] Configuración aplicada exitosamente."
else
    echo "[!] Error detectado. Restaurando backup..."
    mv "${CONF_FILE}.bak" "$CONF_FILE"
    exit 1
fi
