#!/bin/bash
# Pruebas de la segunda pasada (ODOO_CERRAR=1). No tocan Odoo ni PostgreSQL:
# usan un conf falso y psql/systemctl/runuser falsos al frente del PATH.
# Uso: bash pruebas/cerrar.sh   (en Ubuntu 24.04, como root)

SCRIPT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/odoo19CE_install_v2.sh"
FALLOS=0
SALIDA=""
CODIGO=0
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

ETC="$TMP/etc"
mkdir -p "$ETC/nginx/sites-available" "$TMP/bin"

# Programas falsos: psql imprime $FAKE_BASES para la consulta de bases;
# runuser se salta "-u postgres --"; systemctl y apt-get no hacen nada real.
cat > "$TMP/bin/runuser" <<'FAKE'
#!/bin/sh
shift 3
exec "$@"
FAKE
cat > "$TMP/bin/psql" <<'FAKE'
#!/bin/sh
case "$*" in
    *pg_database*) printf '%s' "$FAKE_BASES" ;;
    *) exit 0 ;;
esac
FAKE
printf '#!/bin/sh\necho "systemctl FALSO $*" >> "$FAKE_LOG"\n' > "$TMP/bin/systemctl"
printf '#!/bin/sh\necho "apt-get FALSO: la instalación no debía empezar"\nexit 1\n' > "$TMP/bin/apt-get"
chmod +x "$TMP/bin/"*

ok() { echo "OK    $1"; }
falla() { echo "FALLA $1"; FALLOS=$((FALLOS + 1)); }
esperar_codigo() { # nombre codigo_esperado
    if [ "$CODIGO" -eq "$2" ]; then ok "$1"; else falla "$1 (código $CODIGO, se esperaba $2)"; fi
}
esperar_texto() { # nombre texto
    if [[ "$SALIDA" == *"$2"* ]]; then ok "$1"; else falla "$1 (falta «$2»)"; fi
}
esperar_sin_texto() { # nombre texto
    if [[ "$SALIDA" != *"$2"* ]]; then ok "$1"; else falla "$1 (sobra «$2»)"; fi
}
esperar_igual() { # nombre valor_obtenido valor_esperado
    if [ "$2" = "$3" ]; then ok "$1"; else falla "$1 (obtuve «$2», esperaba «$3»)"; fi
}

# correr "<entrada>" "<comandos>" -> carga solo las funciones del script.
correr() {
    printf '%b' "$1" > "$TMP/entrada"
    SALIDA="$(ODOO_ETC="$ETC" ODOO_ENTRADA="$TMP/entrada" ODOO_SOLO_FUNCIONES=1 \
        bash -c "source '$SCRIPT'; $2" 2>&1)"
    CODIGO=$?
}

# cerrar "<entrada>" [VAR=valor ...] -> corre el script completo con ODOO_CERRAR=1.
cerrar() {
    local entrada="$1"; shift
    printf '%b' "$entrada" > "$TMP/entrada"
    : > "$TMP/log"
    SALIDA="$(env PATH="$TMP/bin:$PATH" ODOO_ETC="$ETC" ODOO_ENTRADA="$TMP/entrada" \
        FAKE_LOG="$TMP/log" ODOO_CERRAR=1 "$@" bash "$SCRIPT" 2>&1)"
    CODIGO=$?
}

# Conf como el que genera el paso 11 del instalador.
conf_nuevo() { # archivo
    cat > "$1" <<'CONF'
[options]

admin_passwd = secreta

db_host = False
db_port = False
db_user = odoo19
db_password = False

addons_path = /opt/odoo_sdluxes/odoo/addons,/opt/odoo_sdluxes/odoo-custom-addons

http_port = 8069
gevent_port = 8072
proxy_mode = True
http_interface = 127.0.0.1

; Si usa más de una base de datos, descomente y especifique el filtro.
; dbfilter = ^nombre_base$

; Producción: oculta el administrador de bases (/web/database/manager).
; Descomentar DESPUÉS de crear la base de datos.
; list_db = False
CONF
}

cuenta() { grep -cE "$2" "$1" || true; }

# --- Tarea 1: conf_poner / conf_leer ---------------------------------------

F="$TMP/a.conf"
conf_nuevo "$F"
correr "" "conf_poner '$F' list_db False"
esperar_igual "list_db comentado pasa a activo (1 línea)" "$(cuenta "$F" '^list_db = False$')" "1"
esperar_igual "no sobra otra línea list_db" "$(cuenta "$F" 'list_db')" "1"

correr "" "conf_poner '$F' dbfilter '^SDLuxes_Prod\$'"
esperar_igual "dbfilter queda en una sola línea" "$(cuenta "$F" '^dbfilter = \^SDLuxes_Prod\$$')" "1"
esperar_igual "no sobra el dbfilter de ejemplo" "$(cuenta "$F" 'nombre_base')" "0"

conf_nuevo "$F"; sed -i 's/^; list_db = False$/list_db=True/' "$F"
correr "" "conf_poner '$F' list_db False"
esperar_igual "list_db=True sin espacios queda False" "$(cuenta "$F" '^list_db = False$')" "1"
esperar_igual "list_db=True sin espacios: una línea" "$(cuenta "$F" 'list_db')" "1"

conf_nuevo "$F"; sed -i 's/^; list_db = False$/   list_db   =   True   /' "$F"
correr "" "conf_poner '$F' list_db False"
esperar_igual "list_db con espacios al inicio queda limpio" "$(cuenta "$F" '^list_db = False$')" "1"

conf_nuevo "$F"; echo "list_db = True" >> "$F"; echo ";list_db = False" >> "$F"
correr "" "conf_poner '$F' list_db False"
esperar_igual "list_db repetido se reduce a una línea" "$(cuenta "$F" 'list_db')" "1"

conf_nuevo "$F"
correr "" "conf_poner '$F' log_level warn; conf_poner '$F' log_level warn"
esperar_igual "clave que no estaba se agrega" "$(cuenta "$F" '^log_level = warn$')" "1"
esperar_igual "agregarla dos veces no duplica" "$(cuenta "$F" 'log_level')" "1"

conf_nuevo "$F"
correr "" "conf_leer '$F' list_db"
esperar_igual "conf_leer de clave comentada: vacío" "$SALIDA" ""
correr "" "conf_leer '$F' http_port"
esperar_igual "conf_leer de clave activa" "$SALIDA" "8069"

# --- Tarea 1: buscar_conf, dominio, proyecto -------------------------------

rm -f "$ETC"/*.conf
conf_nuevo "$ETC/odoo19.conf"; conf_nuevo "$ETC/odoo19_otro.conf"
correr "" 'ODOO_USER=""; buscar_conf'
esperar_codigo "dos instancias sin entrada: error" 1
esperar_texto "dos instancias: pide ODOO_USER" "ODOO_USER"

correr "odoo19_otro\n" 'ODOO_USER=""; buscar_conf; echo "U=$ODOO_USER"'
esperar_texto "dos instancias: se elige una preguntando" "U=odoo19_otro"

rm -f "$ETC/odoo19_otro.conf"
correr "" 'ODOO_USER=""; buscar_conf; echo "U=$ODOO_USER C=$ODOO_CONF"'
esperar_texto "una sola instancia: ODOO_USER=odoo19" "U=odoo19 "

correr "" 'ODOO_USER=nada; buscar_conf'
esperar_codigo "ODOO_USER que no existe: error" 1

rm -f "$ETC/odoo19.conf"
correr "" 'ODOO_USER=""; buscar_conf'
esperar_codigo "sin instalaciones: error" 1
esperar_texto "sin instalaciones: mensaje" "No encontré ninguna instalación de Odoo"
conf_nuevo "$ETC/odoo19.conf"

printf 'server {\n    listen 80;\n    server_name cliente.com www.cliente.com;\n}\n' > "$ETC/nginx/sites-available/odoo19"
correr "" 'dominio_instalado odoo19'
esperar_igual "dominio_instalado lee el server_name" "$SALIDA" "cliente.com"

rm -f "$ETC/nginx/sites-available/odoo19"
correr "otro.com\n" 'DOMAIN=""; dominio_instalado odoo19'
esperar_texto "sin sitio de nginx: pregunta el dominio" "otro.com"

correr "" "proyecto_instalado '$ETC/odoo19.conf'"
esperar_igual "proyecto_instalado" "$SALIDA" "odoo_sdluxes"

# --- Tarea 2: cerrar_base (sin tocar nada real) ----------------------------

printf 'server {\n    server_name cliente.com www.cliente.com;\n}\n' > "$ETC/nginx/sites-available/odoo19"
conf_nuevo "$ETC/odoo19.conf"
SUMA="$(md5sum < "$ETC/odoo19.conf")"

cerrar "" FAKE_BASES=""
esperar_codigo "sin bases: código 1" 1
esperar_texto "sin bases: avisa que primero se crea" "primero crea la base"
esperar_igual "sin bases: conf sin cambios" "$(md5sum < "$ETC/odoo19.conf")" "$SUMA"

cerrar "" FAKE_BASES=$'SDLuxes_Prod\n' ODOO_BASE=Otra
esperar_codigo "ODOO_BASE mal escrito: código 1" 1
esperar_texto "ODOO_BASE mal escrito: lista las bases" "SDLuxes_Prod"
esperar_igual "ODOO_BASE mal escrito: conf sin cambios" "$(md5sum < "$ETC/odoo19.conf")" "$SUMA"

cerrar "n\n" FAKE_BASES=$'SDLuxes_Prod\n' ODOO_BASE=SDLuxes_Prod
esperar_codigo "responder n termina con 0" 0
esperar_texto "responder n no toca nada" "No se tocó nada"
esperar_igual "responder n: conf sin cambios" "$(md5sum < "$ETC/odoo19.conf")" "$SUMA"
esperar_igual "responder n: no reinicia" "$(cat "$TMP/log")" ""

cerrar "" FAKE_BASES=$'SDLuxes_Prod\n' ODOO_BASE=SDLuxes_Prod
esperar_codigo "sin terminal y sin ODOO_SI: código 1" 1
esperar_igual "sin ODOO_SI: conf sin cambios" "$(md5sum < "$ETC/odoo19.conf")" "$SUMA"

cerrar "n\n" FAKE_BASES=$'SDLuxes_Prod\n' ODOO_BASE=SDLuxes_Prod
esperar_sin_texto "ODOO_CERRAR nunca llama a apt-get" "apt-get FALSO"
esperar_sin_texto "ODOO_CERRAR no pregunta datos de instalación" "DATOS DE LA INSTALACIÓN"

echo
if [ "$FALLOS" -eq 0 ]; then echo "Todas las pruebas pasaron."; else echo "$FALLOS prueba(s) fallaron."; exit 1; fi
