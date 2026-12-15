#!/bin/bash

# Copyright (C) 2026 Open HamClock Backend (OHB) Contributors
#
# This program is free software: you can redistribute it and/or modify
# it under the terms of the GNU Affero General Public License as published by
# the Free Software Foundation, either version 3 of the License, or
# (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU Affero General Public License for more details.
#
# You should have received a copy of the GNU Affero General Public License
# along with this program.  If not, see <https://www.gnu.org/licenses/>.

# at release time, this value is set to the tagged release
OHB_MANAGER_VERSION=edge
# tags to use
DEFAULT_VOACAP_SERVICE_TAG=1.23
DEFAULT_PSKR_MQTT_CACHE_TAG=1.23
DEFAULT_WSPR_LIVE_CACHE_TAG=1.6

GITHUB_LATEST_RELEASE_URL="https://api.github.com/repos/openhamclock/open-hamclock-backend/releases/latest"
OHB_HTDOCS_DVC=ohb-htdocs
OHB_NETWORK=ohb
IMAGE_BASE=komacke/open-hamclock-backend

# Get our directory locations in order
HERE="$(cd "$(dirname "$0")" && pwd)"
THIS="$(basename "$0")"
STARTED_FROM="$PWD"
cd $HERE

DOCKER_PROJECT="${THIS%.sh}"
DOCKER_PROJECT="${DOCKER_PROJECT%-$OHB_MANAGER_VERSION}"
DEFAULT_TAG=$OHB_MANAGER_VERSION
GIT_TAG=$(git describe --exact-match --tags 2>/dev/null)
GIT_VERSION=$(git rev-parse --short HEAD 2>/dev/null)
CONTAINER=${IMAGE_BASE##*/}
VC_ALONE_CONTAINER=voacap-service-standalone
DEFAULT_HTTP_PORT=:80
DEFAULT_HTTPS_PORT=-
DEFAULT_CERT_PATH=-
DEFAULT_EXTERNAL_HTTP_LOG=false
# the following env is the lighttpd env file
DEFAULT_ENV_FILE="$STARTED_FROM/.env"
DEFAULT_MAP_SIZES=all
# voacap container will be disabled when not default
DEFAULT_VOACAP_SERVICE_HOST=voacap-service:8080
DEFAULT_VOACAP_MAX_CONCURRENT=4
DEFAULT_VOACAP_QUEUE_WAIT_SECS=3
# PSKR container disabled when not default
DEFAULT_PSKR_MQTT_CACHE_HOST=pskr-mqtt-cache:5000
DEFAULT_ALPHA_INSTALL="true"
DEFAULT_PROXY_MAPS="false"
DEFAULT_TRUSTED_PROXY_IPS=""
DEFAULT_HOST_HOSTNAME=$HOSTNAME
DEFAULT_SUBNET=-

# the following file is for sticky settings
STICKY_SETTINGS_FILE=$DOCKER_PROJECT.env
REQUEST_DOCKER_PULL=false
RETVAL=0

SUPPORTED_MAP_SIZES=(
    all
    1600x960
    3200x1920
    2400x1440
    800x480
)

main() {
    get_sticky_vars

    COMMAND=$1
    case $COMMAND in
        -h|--help|help)
            usage_pager
            ;;
        -v|--version|version)
            ohb_manager_version
            ;;
        check-docker)
            is_docker_installed
            ;;
        check-ohb-install)
            is_ohb_installed
            ;;
        install)
            shift && get_compose_opts "$@"
            install_ohb
            ;;
        upgrade)
            shift && get_compose_opts "$@"
            upgrade_ohb
            ;;
        full-reset)
            shift && get_compose_opts "$@"
            recreate_ohb
            ;;
        reset)
            shift && get_compose_opts "$@"
            docker_compose_reset
            ;;
        restart)
            docker_compose_restart
            ;;
        remove)
            remove_ohb
            ;;
        up)
            shift && get_compose_opts "$@"
            docker_compose_up
            ;;
        down)
            if [ "$2" == voacap-service ]; then
                REQUESTED_PROJECT=$2
                SAVE_STICKY_VARS=false
                shift
            elif [ "$1" == ohb ]; then
                REQUESTED_PROJECT=$2
                shift
            else
                REQUESTED_PROJECT=ohb
            fi
            if [ $REQUESTED_PROJECT == voacap-service ]; then
                docker_compose_down_voacap_service
            else
                docker_compose_down
            fi
            ;;
        generate-docker-compose)
            shift && get_compose_opts "$@"
            generate_docker_compose
            ;;
        add-env-file)
            shift && get_compose_opts "$@"
            determine_all_vars
            copy_env_to_container
            ;;
        upgrade-me)
            upgrade_this_script
            ;;
        *)
            echo "Invalid or missing option. Try using '$THIS help'."
            exit 1
            ;;
    esac

    if [[ "$SAVE_STICKY_VARS" == "true" && $RETVAL -eq 0 ]]; then
        save_sticky_vars
        if [ $? -ne 0 ]; then
            echo "WARNING: settings file was not saved. Check:"
            echo "    $STICKY_SETTINGS_FILE"
            echo "before trying again."
        fi
    fi
}

get_compose_opts() {
    while getopts ":a:c:C:e:h:k:l:m:n:p:q:r:s:t:v:w:" opt; do
        case $opt in
            C)
                REQUESTED_VOACAP_MAX_CONCURRENT="$OPTARG"
                if ! [[ "$REQUESTED_VOACAP_MAX_CONCURRENT" =~ ^[1-9][0-9]*$ ]]; then
                    echo "ERROR: -$opt option must be a positive integer"
                    exit 1
                fi
                ;;
            q)
                REQUESTED_VOACAP_QUEUE_WAIT_SECS="$OPTARG"
                if ! [[ "$REQUESTED_VOACAP_QUEUE_WAIT_SECS" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
                    echo "ERROR: -$opt option must be a non-negative number (seconds)"
                    exit 1
                fi
                ;;
            a)
                REQUESTED_ALPHA_INSTALL="$OPTARG"
                ;;
            c)
                REQUESTED_CERT_PATH="$OPTARG"
                ;;
            e)
                REQUESTED_ENV_FILE="$OPTARG"
                ;;
            h)
                REQUESTED_HOST_HOSTNAME="$OPTARG"
                ;;
            k)
                REQUESTED_PSKR_MQTT_CACHE_HOST="$OPTARG"
                ;;
            l)
                REQUESTED_EXTERNAL_HTTP_LOG="$OPTARG"
                if [[ "$REQUESTED_EXTERNAL_HTTP_LOG" != "true" && "$REQUESTED_EXTERNAL_HTTP_LOG" != "false" ]]; then
                    echo "ERROR: -$opt option must be <true|false>"
                    exit 1
                fi
                ;;
            m)
                REQUESTED_PROXY_MAPS="$OPTARG"
                ;;
            n)
                REQUESTED_SUBNET="$OPTARG"
                ;;
            r)
                REQUESTED_MAP_SIZES="${OPTARG,,}"
                if [[ ! " ${SUPPORTED_MAP_SIZES[*]} " =~ " ${REQUESTED_MAP_SIZES} " ]]; then
                    echo "ERROR: -$opt option must be one of:"
                    printf '    %s\n' "${SUPPORTED_MAP_SIZES[@]}"
                    exit 1
                fi
                ;;
            p)
                REQUESTED_HTTP_PORT="$OPTARG"
                ;;
            s)
                REQUESTED_HTTPS_PORT="$OPTARG"
                ;;
            t)
                REQUESTED_TAG="$OPTARG"
                ;;
            v)
                REQUESTED_VOACAP_SERVICE_HOST="$OPTARG"
                ;;
            w)
                REQUESTED_TRUSTED_PROXY_IPS="$OPTARG"
                ;;
            \?) # Handle invalid options
                echo "Command '$COMMAND': Invalid option: -$OPTARG" >&2
                exit 1
                ;;
            :) # Handle options requiring an argument but none provided
                echo "Command '$COMMAND': Option -$OPTARG requires an argument." >&2
                exit 1
                ;;
        esac
    done
    shift $((OPTIND - 1))
    if [ -n "$1" ]; then
        echo "Command '$COMMAND': Invalid option(s): $@" >&2
        exit 1
    fi

    [ -z "$SAVE_STICKY_VARS" ] && SAVE_STICKY_VARS=true
}

usage_pager () {
    if [ -t 1 ]; then
        usage | less -F -X
    else
        usage
    fi
}

usage () {
    cat<<EOF
$THIS <COMMAND> [options]:
    help:
            This message

    version:
            Show the version of this utility

    check-docker:
            checks docker and jq requirements and shows version

    check-ohb-install:
            checkif OHB is installed and report versions

    install
            do a fresh install

    upgrade
            upgrade ohb; defaults to current git tag if there is one. Otherwise you can provide one.

    full-reset
            clear out all data and start fresh

    reset:
            resets the OHB container to new but does not reset the persistent storage

    restart:
            restarts the OHB container. No file contents modified

    up:
            start an existing install

    down:
            stop a running install

    remove: 
            stop and remove the docker container, docker storage and docker image

    add-env-file [-e <env file>]:
            add .env to OHB. Defaults a file named '.env' in your PWD. The
            .env file contains secrets such as api keys for services. If OHB
            was already running, it needs to be restarted for the file
            to take effect. See the restart command. See .env.example for more info.
            -e: .env file location

    generate-docker-compose:
            writes the docker compose file to STDOUT

    upgrade-me:
            downloads the latest tagged version of itself and overwrites itself. Runs
            the new version to confirm it worked. Does an sha256 validation before
            overwriting itself.

The following arguments come after the command:
            -a: alpha install: primary node which, for example, serves sysmsg.pl
            -c: https certificate path
            -e: env file for keys, etc. See .env.example
            -h: hostname which might be different from the machine
            -k: pskr server; "-" means this machine serves
            -l: expose http log files in host folder
            -m: static maps server; "-" means this machine serves
            -n: set docker network subnet to a specific value; otherwise docker picks
            -r: map resolutions to support; "-" or "all" means all
                option must be one of: ${SUPPORTED_MAP_SIZES[@]}
            -p: <port>: set the HTTP port (default: 80 or to current setting)
            -s: <port>: set the HTTPS port (default: 443 or to current setting)
            -t: <image tag>
            -r: screen res limits number of maps generated: '${SUPPORTED_MAP_SIZES[*]}'
            -v: set voacap-service server host:port in ohb; "-" means this machine serves
            -w: trusted proxy IPs/CIDRs exempt from nginx rate limits (comma-separated; "-" clears)
            -C: maximum concurrent VOACAP calculations in voacap-service (default: 4)
            -q: seconds a queued VOACAP map waits for a slot (default: 3; 0 = no wait)

EOF
}

ohb_manager_version() {
    echo $OHB_MANAGER_VERSION
}

get_sticky_vars() {
    if [ -r $STICKY_SETTINGS_FILE ]; then
        source $STICKY_SETTINGS_FILE
    fi
    # Migrate/alias legacy STICKY_LIGHTTPD_ENV_FILE if present
    if [ -z "$STICKY_ENV_FILE" -a -n "$STICKY_LIGHTTPD_ENV_FILE" ]; then
        STICKY_ENV_FILE="$STICKY_LIGHTTPD_ENV_FILE"
    fi
}

save_sticky_vars() {
    # Use a temporary file to make the write atomic and avoid 0-byte files on interruption.
    local TMP_STICKY
    TMP_STICKY=$(mktemp "${STICKY_SETTINGS_FILE}.XXXXXX") || return 1

    if cat<<EOF > "$TMP_STICKY"; then
STICKY_HTTP_PORT="$HTTP_PORT"
STICKY_HTTPS_PORT="$HTTPS_PORT"
STICKY_ENV_FILE="$ENV_FILE"
STICKY_EXTERNAL_HTTP_LOG="$ENABLE_EXTERNAL_HTTP_LOG"
STICKY_CERT_PATH="$CERT_PATH"
STICKY_MAP_SIZES="$MAP_SIZES"
STICKY_VOACAP_SERVICE_HOST="$VOACAP_SERVICE_HOST"
STICKY_VOACAP_MAX_CONCURRENT="$VOACAP_MAX_CONCURRENT"
STICKY_VOACAP_QUEUE_WAIT_SECS="$VOACAP_QUEUE_WAIT_SECS"
STICKY_PSKR_MQTT_CACHE_HOST="$PSKR_MQTT_CACHE_HOST"
STICKY_ALPHA_INSTALL="$ALPHA_INSTALL"
STICKY_PROXY_MAPS="$PROXY_MAPS"
STICKY_TRUSTED_PROXY_IPS="$TRUSTED_PROXY_IPS"
STICKY_HOST_HOSTNAME="$HOST_HOSTNAME"
STICKY_SUBNET="$SUBNET"
EOF
        mv "$TMP_STICKY" "$STICKY_SETTINGS_FILE"
    else
        echo "ERROR: Failed to write configuration to temporary file. Disk might be full." >&2
        rm -f "$TMP_STICKY"
        return 1
    fi
}

upgrade_this_script() {
    CHECK_LATEST_JSON=$(curl -sL -A "OHB-Manager/1.0" "$GITHUB_LATEST_RELEASE_URL")

    URL_LATEST_THIS=$(echo "$CHECK_LATEST_JSON" | jq -r ".assets[] | select(.browser_download_url | contains(\"$DOCKER_PROJECT\")) | .browser_download_url")
    DIGEST_LATEST_THIS=$(echo "$CHECK_LATEST_JSON" | jq -r ".assets[] | select(.browser_download_url | contains(\"$DOCKER_PROJECT\")) | .digest")

    URL_LATEST_RELEASE=$(echo "$CHECK_LATEST_JSON" | jq -r '.html_url')
    AVAILABLE_VERSION=$(basename "$URL_LATEST_RELEASE")

    if [ "$AVAILABLE_VERSION" == "$OHB_MANAGER_VERSION" ]; then
        echo "$THIS is currently the latest version: '$OHB_MANAGER_VERSION'"
        return $RETVAL
    fi
    cat <<EOF
There is a new version: '$AVAILABLE_VERSION'. The version you have is '$OHB_MANAGER_VERSION'.

Source and release notes can be found at this URL:

  $URL_LATEST_RELEASE

Would you like to download the latest version of $THIS and overwrite your current copy?
EOF

    DEFAULT_DOIT=y
    read -p "Overwrite? [Y/n]: " DOIT
    DOIT=${DOIT:-$DEFAULT_DOIT}

    echo
    if [ "${DOIT,,}" == y ]; then
        echo "Getting new version ..."
        TMP_MGR_FILE=$(mktemp -p ./)
        curl -sLo $TMP_MGR_FILE -A "OHB-Manager/1.0" $URL_LATEST_THIS
        chmod --reference=$THIS $TMP_MGR_FILE

        DIGEST_FILE=sha256:$(sha256sum $TMP_MGR_FILE | cut -d ' ' -f1)
        if [ "$DIGEST_FILE" == "$DIGEST_LATEST_THIS" ]; then
            echo "Successfully downloaded new version. Let's run it and check its version:"
            echo
            echo "$ ./$THIS"
            mv $TMP_MGR_FILE $THIS
            exec "./$THIS" version
        else
            echo
            echo "ERROR: downloaded file '$TMP_MGR_FILE' seems to be corrupted. Not using it."
            echo "  Expected: '$DIGEST_LATEST_THIS'"
            echo "  Got:      '$DIGEST_FILE'"
            RETVAL=1
        fi
    else
        echo "Because you answered '$DOIT', we won't upgrade and overwrite. 'Y' or 'y' will do the upgrade."
    fi
}

install_ohb() {
    is_docker_installed >/dev/null || return $?
    is_dvc_created || return $?

    echo "Installing OHB ..."

    echo "Creeating persistent storage ..."
    if create_dvc; then
        echo "Persistent storage created successfully."
    else
        echo "ERROR: failed to create persistence storage." >&2
        return $RETVAL
    fi

    echo "Starting the container ..."
    if docker_compose_up; then
        echo "Container started successfully."
    else
        echo "ERROR: failed to start OHB with docker compose up" >&2
        return $RETVAL
    fi
    return $RETVAL
}

is_ohb_installed() {
    echo "$THIS version: '$OHB_MANAGER_VERSION'"

    echo
    echo "Checking for OHB source code from git ..."
    if [ -n "$GIT_VERSION" ]; then
        if [ -n "$GIT_TAG" ]; then
            echo "  release: '$GIT_TAG'"
        elif [ -n "$GIT_VERSION" ]; then
            echo "  git hash: '$GIT_VERSION'"
        fi
    else
        echo "  git checkout not found."
    fi
    TAG_FROM_GIT=$(curl -sL -A "OHB-Manager/1.0" --connect-timeout 2 "$GITHUB_LATEST_RELEASE_URL" | jq -r '.tag_name // ""')
    echo "  Latest release available from GitHub: '$TAG_FROM_GIT'"

    echo
    echo "Checking for docker ..."
    if ! is_docker_installed | sed 's/^/  /'; then
        RETVAL=1
        return $RETVAL
    fi
    echo

    echo "Checking for OHB ..."
    if is_dvc_exists; then
        echo "  OHB persistent storage found."
    else
        echo "OHB does not appear to be installed."
        RETVAL=1
        return $RETVAL
    fi

    get_current_image_tag
    if [ -z "$CURRENT_TAG" ]; then
        echo
        echo "OHB does not appear to be running. Try running '$THIS up'"
        RETVAL=1
        return $RETVAL
    else
        get_current_http_port
        get_current_https_port
        get_current_pskr_image_tag
        get_current_wspr_image_tag
        get_current_voacap_image_tag
        get_current_subnet
        echo "  OHB version:           '$CURRENT_TAG'"
        echo "  Docker image:          '$CURRENT_IMAGE_BASE:$CURRENT_TAG'"
        echo "  Docker image (pskr):   '$CURRENT_PSKR_IMAGE_BASE:$CURRENT_PSKR_TAG'"
        echo "  Docker image (wspr):   '$CURRENT_WSPR_IMAGE_BASE:$CURRENT_WSPR_TAG'"
        echo "  Docker image (voacap): '$CURRENT_VOACAP_IMAGE_BASE:$CURRENT_VOACAP_TAG'"
        echo "  HTTP PORT in use:      '$CURRENT_HTTP_PORT'"
        if [ -n "$CURRENT_HTTPS_PORT" ]; then
            echo "  HTTPS PORT in use:     '$CURRENT_HTTPS_PORT'"
        fi
        if [ "$STICKY_CERT_PATH" != "-" ]; then
            echo "  HTTPS cert path:       '$STICKY_CERT_PATH'"
        fi
        echo "  External log:          '$STICKY_EXTERNAL_HTTP_LOG'"
        echo "  Map sizes:             '$STICKY_MAP_SIZES'"
        echo "  voacap-service:        '$STICKY_VOACAP_SERVICE_HOST'"
        if [ "$STICKY_VOACAP_SERVICE_HOST" == "$DEFAULT_VOACAP_SERVICE_HOST" -o "$STICKY_VOACAP_SERVICE_HOST" == "-" ]; then
            echo "  voacap max concurrent: '${STICKY_VOACAP_MAX_CONCURRENT:-$DEFAULT_VOACAP_MAX_CONCURRENT}'"
            echo "  voacap queue wait:     '${STICKY_VOACAP_QUEUE_WAIT_SECS:-$DEFAULT_VOACAP_QUEUE_WAIT_SECS}s'"
        fi
        echo "  pskr-mqtt-cache:       '$STICKY_PSKR_MQTT_CACHE_HOST'"
        echo "  Alpha install:         '$STICKY_ALPHA_INSTALL'"
        echo "  Proxy maps:            '$STICKY_PROXY_MAPS'"
        if [ -n "$STICKY_TRUSTED_PROXY_IPS" ]; then
            echo "  Trusted proxy IPs:     '$STICKY_TRUSTED_PROXY_IPS'"
        fi
        echo "  Service hostname:      '$STICKY_HOST_HOSTNAME'"
        if [ -n "$STICKY_ENV_FILE" ]; then
            echo "  ENV file:              '$STICKY_ENV_FILE'"
        fi
        [ $STICKY_SUBNET == - ] && SUBNET_STATIC_MSG="dynamic" || SUBNET_STATIC_MSG="static"
        echo "  Docker subnet:         '$CURRENT_SUBNET' ($SUBNET_STATIC_MSG)"
    fi

    if ! is_container_running; then
        echo
        echo "OHB appears to be in a failed state. Try '$THIS up' and look for docker errors."
    fi
}

upgrade_ohb() {
    is_docker_installed >/dev/null || return $?

    get_current_http_port
    get_current_https_port
    get_current_image_tag

    echo "Upgrading OHB ..."

    # Pull updated images before removing the running container to minimize downtime,
    # and so we can read /opt/one-time-carryover.txt from the target image.
    docker_compose_yml || return $?
    echo "Pulling updated images ..."
    docker compose -f <(echo "$DOCKER_COMPOSE_YML") pull || return $?

    # Remove only the web container so docker compose create can create the upgraded
    # container for .env injection, while leaving auxiliary services running.
    if is_container_exists; then
        backup_carryover_paths
        docker rm -f $CONTAINER >/dev/null 2>&1
    fi

    echo "Starting the container ..."
    if docker_compose_up; then
        echo "Container started successfully."
    else
        echo "ERROR: failed to start OHB with docker compose up"
        return $RETVAL
    fi
    return $RETVAL
}

is_docker_installed() {
    DOCKERD_VERSION=$(docker -v 2>/dev/null)
    DOCKERD_RETVAL=$?
    DOCKER_COMPOSE_VERSION=$(docker compose version 2>/dev/null)
    DOCKER_COMPOSE_RETVAL=$?
    JQ_VERSION=$(jq --version 2>/dev/null)
    JQ_RETVAL=$?

    if [ $DOCKERD_RETVAL -ne 0 ]; then
        echo "ERROR: docker is not installed. Could not find docker." >&2
        RETVAL=$DOCKERD_RETVAL
    elif [ $DOCKER_COMPOSE_RETVAL -ne 0 ]; then
        echo "ERROR: docker compose is not installed but we found docker. Try installing docker compose." >&2
        echo "  docker version found: '$DOCKERD_VERSION'" >&2
        RETVAL=$DOCKER_COMPOSE_RETVAL
    elif [ $JQ_RETVAL -ne 0 ]; then
        echo "ERROR: jq is not installed. Could not find jq." >&2
        RETVAL=$JQ_RETVAL
    else
        echo "$DOCKERD_VERSION"
        echo "$DOCKER_COMPOSE_VERSION"
        echo "$JQ_VERSION"
    fi
    return $RETVAL
}

is_dvc_created() {
    if is_dvc_exists; then
        echo "This doesn't appear to be a fresh install. A docker volume container"
        echo "was found."
        echo
        echo "Maybe you wanted to upgrade:"
        echo "  $THIS upgrade"
        echo "or"
        echo "Maybe you wanted to reset the system and all its data:"
        echo "  $THIS full-reset"
        RETVAL=1
    fi
    return $RETVAL
}

docker_compose_up() {
    if is_container_running && [ ${FUNCNAME[1]} != upgrade_ohb ]; then
        echo "OHB is already running."
        RETVAL=1
    else
        export DOCKER_CLIENT_TIMEOUT=120
        export COMPOSE_HTTP_TIMEOUT=120
        docker_compose_yml && docker compose -f <(echo "$DOCKER_COMPOSE_YML") create
        RETVAL=$?
        if [ $RETVAL -ne 0 ]; then
            cleanup_carryover_tmp
            return $RETVAL
        fi
        determine_env_file
        if [ -n "$ENV_FILE" -a -r "$ENV_FILE" ]; then
            copy_env_to_container >/dev/null
        fi
        restore_carryover_paths
        docker compose -f <(echo "$DOCKER_COMPOSE_YML") up -d
        RETVAL=$?
    fi

    return $RETVAL
}

docker_compose_down() {
    docker_compose_yml && docker compose -f <(echo "$DOCKER_COMPOSE_YML") down -v --remove-orphans
    RETVAL=$?

    if is_container_exists; then
        RUNNING_PROJECT=$(docker inspect $CONTAINER | jq -r '.[0].Config.Labels."com.docker.compose.project"')
        if [ "$RUNNING_PROJECT" != "$DOCKER_PROJECT" ]; then
            echo "ERROR: this OHB was created with a different docker-compsose file. Please run" >&2
            echo "    'docker stop $CONTAINER'" >&2
            echo "    'docker rm $CONTAINER'" >&2
            echo "before running this utility." >&2
        else
            echo "ERROR: OHB failed to stop." >&2
        fi
        RETVAL=1
    fi
    
    return $RETVAL
}

docker_compose_down_voacap_service() {
    DOCKER_COMPOSE_YML=$( docker_compose_yml_tmpl_voacap_service )
    docker compose -f <(echo "$DOCKER_COMPOSE_YML") down -v --remove-orphans
    RETVAL=$?
    return $RETVAL
}

docker_compose_reset() {
    get_current_http_port
    get_current_https_port
    get_current_image_tag
    determine_sysmsg_file
    docker_compose_down || return $RETVAL
    docker_compose_up
}

docker_compose_restart() {
    docker restart $CONTAINER
    RETVAL=$?
}

generate_docker_compose() {
    docker_compose_yml $SERVICE && echo "$DOCKER_COMPOSE_YML"
}

remove_ohb() {
    echo "Stopping the container ..."
    if docker_compose_down; then
        echo "Container stopped successfully."
    else
        echo "ERROR: failed to stop OHB with docker compose down" >&2
        return $RETVAL
    fi
    echo "Removing persistent storage ..."
    if rm_dvc; then
        echo "Persistent storage removed successfully."
    else
        echo "ERROR: failed to remove persistence storage." >&2
        return $RETVAL
    fi
}

recreate_ohb() {
    get_current_http_port
    get_current_https_port
    get_current_image_tag

    remove_ohb || return $RETVAL
    install_ohb || return $RETVAL
}

copy_env_to_container() {
    determine_env_file

    if [ -z "$ENV_FILE" ]; then
        echo "ERROR: No ENV file specified or found." >&2
        RETVAL=1
        return $RETVAL
    fi

    if is_container_exists; then
        if [ -r "$ENV_FILE" ]; then
            docker cp $ENV_FILE $CONTAINER:/opt/hamclock-backend/.env
            RETVAL=$?
        else
            echo "ERROR: ENV file not found: '$ENV_FILE'" >&2
            RETVAL=1
        fi
    else
        echo "ERROR: the docker container needs to exist for this command." >&2
        echo "Install or start OHB first." >&2
        RETVAL=1
    fi

    return $RETVAL
}

is_dvc_exists() {
    docker volume ls | grep -qsw $OHB_HTDOCS_DVC
    return $?
}

is_container_running() {
    docker ps --format '{{.Names}}' | grep -wqs $CONTAINER
    return $?
}

is_container_exists() {
    docker ps -a --format '{{.Names}}' | grep -wqs $CONTAINER
    return $?
}

create_dvc() {
    docker volume create $OHB_HTDOCS_DVC >/dev/null
    RETVAL=$?
    return $RETVAL
}

rm_dvc() {
    docker volume rm $OHB_HTDOCS_DVC >/dev/null
    RETVAL=$?
    return $RETVAL
}

get_current_http_port() {
    DOCKER_HTTP_PORT=$(docker inspect $CONTAINER 2>/dev/null | jq -r '.[0].HostConfig.PortBindings."80/tcp"[0].HostPort')
    DOCKER_HTTP_IP=$(docker inspect $CONTAINER 2>/dev/null | jq -r '.[0].HostConfig.PortBindings."80/tcp"[0].HostIp')
    if [ "$DOCKER_HTTP_PORT" != 'null' ]; then
        if [ "$DOCKER_HTTP_IP" != 'null' ]; then
            CURRENT_HTTP_PORT=$DOCKER_HTTP_IP:$DOCKER_HTTP_PORT
        else
            CURRENT_HTTP_PORT=:$DOCKER_HTTP_PORT
        fi
    fi
}

get_current_https_port() {
    DOCKER_HTTPS_PORT=$(docker inspect $CONTAINER 2>/dev/null | jq -r '.[0].HostConfig.PortBindings."443/tcp"[0].HostPort')
    DOCKER_HTTPS_IP=$(docker inspect $CONTAINER 2>/dev/null | jq -r '.[0].HostConfig.PortBindings."443/tcp"[0].HostIp')
    if [ "$DOCKER_HTTPS_PORT" != 'null' ]; then
        if [ "$DOCKER_HTTPS_IP" != 'null' ]; then
            CURRENT_HTTPS_PORT=$DOCKER_HTTPS_IP:$DOCKER_HTTPS_PORT
        else
            CURRENT_HTTPS_PORT=:$DOCKER_HTTPS_PORT
        fi
    fi
}

get_current_subnet() {
    DOCKER_SUBNET=$(docker network inspect $OHB_NETWORK 2>/dev/null | jq -r '.[].IPAM.Config[]?.Subnet | select(. and contains("."))')
    if [ "$DOCKER_SUBNET" != 'null' ]; then
        CURRENT_SUBNET=$DOCKER_SUBNET
    else
        unset CURRENT_SUBNET
    fi
}

get_current_image_tag() {
    CURRENT_DOCKER_IMAGE=$(docker inspect $CONTAINER 2>/dev/null | jq -r '.[0].Config.Image')
    if [ "$CURRENT_DOCKER_IMAGE" != 'null' ]; then
        CURRENT_TAG=${CURRENT_DOCKER_IMAGE#*:}
        CURRENT_IMAGE_BASE=${CURRENT_DOCKER_IMAGE%:*}
    fi
}

get_current_pskr_image_tag() {
    CURRENT_PSKR_DOCKER_IMAGE=$(docker inspect pskr-mqtt-cache 2>/dev/null | jq -r '.[0].Config.Image')
    if [ "$CURRENT_PSKR_DOCKER_IMAGE" != 'null' ]; then
        CURRENT_PSKR_TAG=${CURRENT_PSKR_DOCKER_IMAGE#*:}
        CURRENT_PSKR_IMAGE_BASE=${CURRENT_PSKR_DOCKER_IMAGE%:*}
    fi
}

get_current_wspr_image_tag() {
    CURRENT_WSPR_DOCKER_IMAGE=$(docker inspect wspr-live-cache 2>/dev/null | jq -r '.[0].Config.Image')
    if [ "$CURRENT_WSPR_DOCKER_IMAGE" != 'null' ]; then
        CURRENT_WSPR_TAG=${CURRENT_WSPR_DOCKER_IMAGE#*:}
        CURRENT_WSPR_IMAGE_BASE=${CURRENT_WSPR_DOCKER_IMAGE%:*}
    fi
}

get_current_voacap_image_tag() {
    CURRENT_VOACAP_DOCKER_IMAGE=$(docker inspect voacap-service 2>/dev/null | jq -r '.[0].Config.Image')
    if [ "$CURRENT_VOACAP_DOCKER_IMAGE" != 'null' ]; then
        CURRENT_VOACAP_TAG=${CURRENT_VOACAP_DOCKER_IMAGE#*:}
        CURRENT_VOACAP_IMAGE_BASE=${CURRENT_VOACAP_DOCKER_IMAGE%:*}
    fi
}

determine_http_port() {
    get_current_http_port

    # first precedence
    if [ -n "$REQUESTED_HTTP_PORT" ]; then
        HTTP_PORT=$REQUESTED_HTTP_PORT

    # second precedence
    elif [ -n "$CURRENT_HTTP_PORT" -a "$CURRENT_HTTP_PORT" != ':' ]; then
        HTTP_PORT=$CURRENT_HTTP_PORT

    # third precedence
    elif [ -n "$STICKY_HTTP_PORT" ]; then
        HTTP_PORT=$STICKY_HTTP_PORT

    # fourth precedence
    else
        HTTP_PORT=$DEFAULT_HTTP_PORT

    fi

    # if there was a :, it was probably IP:PORT; otherwise make sure there's a colon for port only
    [[ $HTTP_PORT =~ : ]] || HTTP_PORT=":$HTTP_PORT"
}

determine_https_port() {
    get_current_https_port

    # first precedence
    if [ -n "$REQUESTED_HTTPS_PORT" ]; then
        HTTPS_PORT=$REQUESTED_HTTPS_PORT

    # second precedence
    elif [ -n "$CURRENT_HTTPS_PORT" -a "$CURRENT_HTTPS_PORT" != ':' ]; then
        HTTPS_PORT=$CURRENT_HTTPS_PORT

    # third precedence
    elif [ -n "$STICKY_HTTPS_PORT" ]; then
        HTTPS_PORT=$STICKY_HTTPS_PORT

    # fourth precedence
    else
        HTTPS_PORT=$DEFAULT_HTTPS_PORT

    fi

    if [ "$HTTPS_PORT" == "-" ]; then
        unset HTTPS_PORT_MAPPING
    else
        # if there was a :, it was probably IP:PORT; otherwise make sure there's a colon for port only
        [[ $HTTPS_PORT =~ : ]] || HTTPS_PORT=":$HTTPS_PORT"
        HTTPS_PORT_MAPPING="- $HTTPS_PORT:443"
    fi
}

determine_subnet() {
    get_current_subnet

    # first precedence
    if [ -n "$REQUESTED_SUBNET" ]; then
        SUBNET=$REQUESTED_SUBNET

    # second precedence
    elif [ -n "$CURRENT_SUBNET" -a "$CURRENT_SUBNET" != ':' ]; then
        SUBNET=$CURRENT_SUBNET

    # third precedence
    elif [ -n "$STICKY_SUBNET" ]; then
        SUBNET=$STICKY_SUBNET

    # fourth precedence
    else
        SUBNET=$DEFAULT_SUBNET

    fi

    if [ "$SUBNET" == "-" ]; then
        SUBNET_MAPPING=""
    else
        SUBNET_MAPPING="config: [{ subnet: \"$SUBNET\"}]"
    fi
}

determine_http_log() {

    # first precedence
    if [ -n "$REQUESTED_EXTERNAL_HTTP_LOG" ]; then
        ENABLE_EXTERNAL_HTTP_LOG=$REQUESTED_EXTERNAL_HTTP_LOG

    # second precedence
    elif [ -n "$STICKY_EXTERNAL_HTTP_LOG" ]; then
        ENABLE_EXTERNAL_HTTP_LOG=$STICKY_EXTERNAL_HTTP_LOG

    # third precedence
    else
        ENABLE_EXTERNAL_HTTP_LOG=$DEFAULT_EXTERNAL_HTTP_LOG

    fi

    if [ "$ENABLE_EXTERNAL_HTTP_LOG" == true ]; then
        EXTERNAL_HTTP_LOG_FOLDER="$HERE/logs/lighttpd"
        EXTERNAL_HTTP_LOG_MAPPING="- $EXTERNAL_HTTP_LOG_FOLDER:/var/log/nginx:rw,z"
        if [ "${FUNCNAME[2]}" == "docker_compose_up" ]; then
            if [ ! -e "$EXTERNAL_HTTP_LOG_FOLDER" ]; then
                mkdir -p "$EXTERNAL_HTTP_LOG_FOLDER"
            fi

            GROUP_NAME=$(stat -c "%G" "$EXTERNAL_HTTP_LOG_FOLDER")
            PERMS=$(stat -c "%A" "$EXTERNAL_HTTP_LOG_FOLDER")
            GROUP_WRITE="${PERMS:5:1}"
            WORLD_WRITE="${PERMS:8:1}"
            if { [ "$GROUP_NAME" != "root" ] && [ "$GROUP_WRITE" = "w" ]; } || [ "$WORLD_WRITE" = "w" ]; then
                echo
                echo "WARNING: '$EXTERNAL_HTTP_LOG_FOLDER' must be group root or not group writable."
                echo
            fi
        fi
    fi
}

determine_https_cert() {

    # first precedence
    if [ -n "$REQUESTED_CERT_PATH" ]; then
        CERT_PATH=$REQUESTED_CERT_PATH

    # second precedence
    elif [ -n "$STICKY_CERT_PATH" ]; then
        CERT_PATH=$STICKY_CERT_PATH

    # third precedence
    else
        CERT_PATH=$DEFAULT_CERT_PATH

    fi

    if [ "$CERT_PATH" == "-" ]; then
        HTTPS_CERT_MAPPING=""
    else
        # if there was a :, it was probably IP:PORT; otherwise make sure there's a colon for port only
        HTTPS_CERT_MAPPING="- $CERT_PATH:/etc/nginx/server.pem"
    fi
}

determine_map_sizes() {

    # first precedence
    if [ -n "$REQUESTED_MAP_SIZES" ]; then
        if [ "$REQUESTED_MAP_SIZES" == - ]; then
            MAP_SIZES=$DEFAULT_MAP_SIZES
        else
            MAP_SIZES=$REQUESTED_MAP_SIZES
        fi

    # second precedence
    elif [ -n "$STICKY_MAP_SIZES" ]; then
        MAP_SIZES=$STICKY_MAP_SIZES

    # third precedence
    else
        MAP_SIZES=$DEFAULT_MAP_SIZES

    fi

    if [ "$MAP_SIZES" == all -o "$MAP_SIZES" == "-" ]; then
        unset MAP_SIZES_MAPPING
    else
        MAP_SIZES_MAPPING="MAP_SIZES: $MAP_SIZES"
    fi
}

determine_alpha_install() {

    # first precedence
    if [ -n "$REQUESTED_ALPHA_INSTALL" ]; then
        if [ "$REQUESTED_ALPHA_INSTALL" == - ]; then
            ALPHA_INSTALL="$DEFAULT_ALPHA_INSTALL"
        else
            ALPHA_INSTALL="$REQUESTED_ALPHA_INSTALL"
        fi

    # second precedence
    elif [ -n "$STICKY_ALPHA_INSTALL" ]; then
        ALPHA_INSTALL="$STICKY_ALPHA_INSTALL"

    # third precedence
    else
        ALPHA_INSTALL="$DEFAULT_ALPHA_INSTALL"

    fi

    if [ -n "$ALPHA_INSTALL" ]; then
        ALPHA_INSTALL_MAPPING="ALPHA_INSTALL: $ALPHA_INSTALL"
    fi
}

determine_proxy_maps() {

    # first precedence
    if [ -n "$REQUESTED_PROXY_MAPS" ]; then
        if [ "$REQUESTED_PROXY_MAPS" == - ]; then
            PROXY_MAPS="$DEFAULT_PROXY_MAPS"
        else
            PROXY_MAPS="$REQUESTED_PROXY_MAPS"
        fi

    # second precedence
    elif [ -n "$STICKY_PROXY_MAPS" ]; then
        PROXY_MAPS="$STICKY_PROXY_MAPS"

    # third precedence
    else
        PROXY_MAPS="$DEFAULT_PROXY_MAPS"

    fi

    if [ -n "$PROXY_MAPS" ]; then
        PROXY_MAPS_MAPPING="PROXY_MAPS: $PROXY_MAPS"
    fi
}

determine_trusted_proxy_ips() {

    # first precedence
    if [ -n "$REQUESTED_TRUSTED_PROXY_IPS" ]; then
        if [ "$REQUESTED_TRUSTED_PROXY_IPS" == - ]; then
            TRUSTED_PROXY_IPS="$DEFAULT_TRUSTED_PROXY_IPS"
        else
            TRUSTED_PROXY_IPS="$REQUESTED_TRUSTED_PROXY_IPS"
        fi

    # second precedence
    elif [ -n "$STICKY_TRUSTED_PROXY_IPS" ]; then
        TRUSTED_PROXY_IPS="$STICKY_TRUSTED_PROXY_IPS"

    # third precedence
    else
        TRUSTED_PROXY_IPS="$DEFAULT_TRUSTED_PROXY_IPS"

    fi

    if [ -n "$TRUSTED_PROXY_IPS" ]; then
        TRUSTED_PROXY_IPS_MAPPING="TRUSTED_PROXY_IPS: \"$TRUSTED_PROXY_IPS\""
    fi
}

cleanup_carryover_tmp() {
    if [ -n "$CARRYOVER_TMP" ] && [ -d "$CARRYOVER_TMP" ]; then
        rm -rf "$CARRYOVER_TMP"
    fi
    CARRYOVER_TMP=""
}

backup_carryover_paths() {
    is_container_exists || return 0
    [ -z "$IMAGE" ] && return 0

    local carryover_list
    carryover_list=$(docker run --rm --entrypoint cat "$IMAGE" /opt/one-time-carryover.txt 2>/dev/null | grep -vE '^(\s*#|\s*$)' | tr -d '\r')
    [ -z "$carryover_list" ] && return 0

    if ! is_container_running; then
        echo "WARNING: container is not running, skipping carryover backup." >&2
        return 0
    fi

    local existing_paths
    existing_paths=$(docker exec -i "$CONTAINER" sh -c '
        while IFS= read -r p; do
            p="${p%/}"
            case "$p" in
                /*) [ -e "$p" ] && printf "%s\n" "${p#/}" ;;
                *) echo "WARNING: carryover path must be absolute, skipping: $p" >&2 ;;
            esac
        done
    ' <<< "$carryover_list")
    [ -z "$existing_paths" ] && return 0

    CARRYOVER_TMP=$(mktemp -d) || return 1
    local tar_rc=0
    docker exec -i "$CONTAINER" tar --warning=no-file-changed --warning=no-file-removed -cpf - -C / -T - <<< "$existing_paths" > "$CARRYOVER_TMP/carryover.tar" || tar_rc=$?
    if [ $tar_rc -le 1 ] && [ -s "$CARRYOVER_TMP/carryover.tar" ]; then
        echo "Saved carryover paths."
    else
        echo "WARNING: failed to archive carryover paths (tar exit $tar_rc)." >&2
        cleanup_carryover_tmp
    fi
}

restore_carryover_paths() {
    [ -z "$CARRYOVER_TMP" ] && return 0
    if [ -s "$CARRYOVER_TMP/carryover.tar" ]; then
        if docker cp "$CARRYOVER_TMP/carryover.tar" "$CONTAINER:/opt/hamclock-backend/htdocs/tmp/" 2>/dev/null; then
            echo "Staged carryover archive into new container."
        else
            echo "WARNING: failed to stage carryover archive into new container." >&2
        fi
    fi
    cleanup_carryover_tmp
}

determine_host_hostname() {

    # first precedence
    if [ -n "$REQUESTED_HOST_HOSTNAME" ]; then
        HOST_HOSTNAME="$REQUESTED_HOST_HOSTNAME"

    # second precedence
    elif [ -n "$STICKY_HOST_HOSTNAME" ]; then
        HOST_HOSTNAME="$STICKY_HOST_HOSTNAME"

    # third precedence
    else
        HOST_HOSTNAME="$DEFAULT_HOST_HOSTNAME"

    fi

}

determine_voacap_service_host() {
    # first precedence
    if [ -n "$REQUESTED_VOACAP_SERVICE_HOST" ]; then
        if [ "$REQUESTED_VOACAP_SERVICE_HOST" == - ]; then
            VOACAP_SERVICE_HOST=$DEFAULT_VOACAP_SERVICE_HOST
        else
            VOACAP_SERVICE_HOST=$REQUESTED_VOACAP_SERVICE_HOST
        fi

    # second precedence
    elif [ -n "$STICKY_VOACAP_SERVICE_HOST" ]; then
        VOACAP_SERVICE_HOST=$STICKY_VOACAP_SERVICE_HOST

    # third precedence
    else
        VOACAP_SERVICE_HOST=$DEFAULT_VOACAP_SERVICE_HOST

    fi

    if [ "$VOACAP_SERVICE_HOST" == "-" ]; then
        VOACAP_SERVICE_HOST=$DEFAULT_VOACAP_SERVICE_HOST
    fi
}

determine_voacap_max_concurrent() {
    # first precedence: requested on command line
    if [ -n "$REQUESTED_VOACAP_MAX_CONCURRENT" ]; then
        VOACAP_MAX_CONCURRENT="$REQUESTED_VOACAP_MAX_CONCURRENT"

    # second precedence: sticky setting
    elif [ -n "$STICKY_VOACAP_MAX_CONCURRENT" ]; then
        VOACAP_MAX_CONCURRENT="$STICKY_VOACAP_MAX_CONCURRENT"

    # third precedence: default
    else
        VOACAP_MAX_CONCURRENT="$DEFAULT_VOACAP_MAX_CONCURRENT"
    fi
}

determine_voacap_queue_wait_secs() {
    # first precedence: requested on command line
    if [ -n "$REQUESTED_VOACAP_QUEUE_WAIT_SECS" ]; then
        VOACAP_QUEUE_WAIT_SECS="$REQUESTED_VOACAP_QUEUE_WAIT_SECS"

    # second precedence: sticky setting
    elif [ -n "$STICKY_VOACAP_QUEUE_WAIT_SECS" ]; then
        VOACAP_QUEUE_WAIT_SECS="$STICKY_VOACAP_QUEUE_WAIT_SECS"

    # third precedence: default
    else
        VOACAP_QUEUE_WAIT_SECS="$DEFAULT_VOACAP_QUEUE_WAIT_SECS"
    fi
}

determine_pskr_mqtt_cache_host() {
    # first precedence
    if [ -n "$REQUESTED_PSKR_MQTT_CACHE_HOST" ]; then
        if [ "$REQUESTED_PSKR_MQTT_CACHE_HOST" == - ]; then
            PSKR_MQTT_CACHE_HOST=$DEFAULT_PSKR_MQTT_CACHE_HOST
        else
            PSKR_MQTT_CACHE_HOST=$REQUESTED_PSKR_MQTT_CACHE_HOST
        fi

    # second precedence
    elif [ -n "$STICKY_PSKR_MQTT_CACHE_HOST" ]; then
        PSKR_MQTT_CACHE_HOST=$STICKY_PSKR_MQTT_CACHE_HOST

    # third precedence
    else
        PSKR_MQTT_CACHE_HOST=$DEFAULT_PSKR_MQTT_CACHE_HOST

    fi

    if [ "$PSKR_MQTT_CACHE_HOST" == "-" ]; then
        PSKR_MQTT_CACHE_HOST=$DEFAULT_PSKR_MQTT_CACHE_HOST
    fi
}

determine_tag() {
    get_current_image_tag

    # first precedence
    if [ -n "$REQUESTED_TAG" ]; then
        TAG=$REQUESTED_TAG
        return
    fi

    # upgrade shouldn't use the current tag unless it's 'edge'. 
    # GIT_TAG would be empty and we'll get DEFAULT_TAG

    # second precedence
    # FUNCNAME is a stack of nested function calls
    local in_upgrade=false f
    for f in "${FUNCNAME[@]}"; do
        [ "$f" = "upgrade_ohb" ] && { in_upgrade=true; break; }
    done
    if [ -n "$CURRENT_TAG" ] && [ "$in_upgrade" = false ]; then
        TAG=$CURRENT_TAG

    # third precedence
    elif [ -n "$GIT_TAG" ]; then 
        if [ "$in_upgrade" = true ] && [ "$GIT_TAG" != "$OHB_MANAGER_VERSION" ]; then
            echo
            echo "WARNING:"
            echo "         You are in a git repository on tag: '$GIT_TAG'"
            echo "         Your version of '$THIS' is: '$OHB_MANAGER_VERSION'"
            echo
            echo "Please run upgrade again setting the version with the -t option."
            echo
            return 1
        fi
        TAG=$GIT_TAG

    # forth precedence
    else
        TAG=$DEFAULT_TAG

    fi
}

determine_sysmsg_file() {
    SYSMSG_FILE="$HERE/msg/sysmsg.txt"
    SYSMSG_FILE_PATH="$(dirname "$SYSMSG_FILE")"
    if [ "$ALPHA_INSTALL" == true ]; then
        if [ ! -e "$SYSMSG_FILE" ]; then
            mkdir -p "$SYSMSG_FILE_PATH"
            touch "$SYSMSG_FILE"
        fi
        SYSMSG_FILE_MAPPING="- \"$SYSMSG_FILE_PATH:/opt/hamclock-backend/data/msg\""
    else
        unset SYSMSG_FILE_MAPPING
    fi
}

determine_env_file() {
    # first precedence
    if [ -n "$REQUESTED_ENV_FILE" ]; then
        if [[ "$REQUESTED_ENV_FILE" == /* ]]; then
            ENV_FILE="$REQUESTED_ENV_FILE"
        else
            ENV_FILE="$STARTED_FROM/$REQUESTED_ENV_FILE"
        fi

    # second precedence
    elif [ -n "$STICKY_ENV_FILE" ]; then
        ENV_FILE="$STICKY_ENV_FILE"

    # third precedence
    elif [ -r "$DEFAULT_ENV_FILE" ]; then
        ENV_FILE="$DEFAULT_ENV_FILE"

    # fourth precedence
    else
        ENV_FILE=""
    fi
}

determine_all_vars() {
    determine_http_port
    determine_https_port
    determine_https_cert
    determine_http_log
    determine_map_sizes
    determine_voacap_service_host
    determine_voacap_max_concurrent
    determine_voacap_queue_wait_secs
    determine_pskr_mqtt_cache_host
    determine_alpha_install
    determine_proxy_maps
    determine_trusted_proxy_ips
    determine_host_hostname
    determine_sysmsg_file
    determine_subnet
    determine_env_file
}

docker_compose_yml() {
    determine_all_vars

    determine_tag || return $?
    IMAGE=$IMAGE_BASE:$TAG

    if [ "$TAG" == "$CURRENT_TAG"  -a "$REQUEST_DOCKER_PULL" == true ]; then
        echo "Doing a docker pull of the image before docker compose."
        docker pull $IMAGE
    fi

    # compose file in $DOCKER_COMPOSE_YML
    DOCKER_COMPOSE_YML=$( docker_compose_yml_tmpl )
}

docker_compose_yml_tmpl() {
    cat<<EOF
name: $DOCKER_PROJECT
services:
  web:
    container_name: $CONTAINER
    image: $IMAGE
    restart: unless-stopped
    $CPUSHARE_OHB
    environment:
      HOST_HOSTNAME: $HOST_HOSTNAME
      PSKR_UID: 1001
      WSPR_UID: 1002
      HOST_USER_GID: $(id -g)
      VOACAP_SERVICE_HOST: $VOACAP_SERVICE_HOST
      PSKR_MQTT_CACHE_HOST: $PSKR_MQTT_CACHE_HOST
      $MAP_SIZES_MAPPING
      $ALPHA_INSTALL_MAPPING
      $PROXY_MAPS_MAPPING
      $TRUSTED_PROXY_IPS_MAPPING
    networks:
      - ohb
    ports:
      - $HTTP_PORT:80
      $HTTPS_PORT_MAPPING
    volumes:
      - $OHB_HTDOCS_DVC:/opt/hamclock-backend/htdocs
      $SYSMSG_FILE_MAPPING
      $EXTERNAL_HTTP_LOG_MAPPING
      $HTTPS_CERT_MAPPING
    tmpfs:
       - /opt/hamclock-backend/upload-diags:uid=33,gid=33,mode=1700,size=16m
    healthcheck:
      test: ["CMD", "curl", "-f", "-A", "OHB-HealthCheck/1.0", "http://localhost:80/ham/HamClock/version.pl"]
      timeout: "5s"
      start_period: "20s"
    logging:
      options:
        max-size: "10m"
        max-file: "2"

EOF

    if [ $PSKR_MQTT_CACHE_HOST == $DEFAULT_PSKR_MQTT_CACHE_HOST ]; then
        cat<<EOF
  pskr:
    container_name: pskr-mqtt-cache
    image: komacke/pskr-mqtt-cache:${PSKR_MQTT_CACHE_TAG:-$DEFAULT_PSKR_MQTT_CACHE_TAG}
    init: true
    restart: unless-stopped
    $CPUSHARE_PSKR_MQTT_CACHE
    networks:
      - $OHB_NETWORK
    volumes:
      - type: volume
        source: $OHB_HTDOCS_DVC
        target: /data
        volume:
          subpath: pskr
    logging:
      options:
        max-size: "50m"
        max-file: "3"
    depends_on:
      web:
        condition: service_healthy

EOF
    fi  

    cat<<EOF
  wspr-live-cache:
    container_name: wspr-live-cache
    image: komacke/wspr-live-cache:${WSPR_LIVE_CACHE_TAG:-$DEFAULT_WSPR_LIVE_CACHE_TAG}
    init: true
    restart: unless-stopped
    $CPUSHARE_WSPR_LIVE_CACHE
    environment:
      WSPR_DB_PATH: /data/wspr-live-cache.sqlite3
      WSPR_MAX_QUERY_AGE_SECONDS: 86400
      WSPR_RESPONSE_CACHE_SECONDS: 45
      WSPR_API_UPSTREAM_DISABLED: "true"
      WSPR_RETENTION_HOURS: "24"
    networks:
      - $OHB_NETWORK
    volumes:
      - type: volume
        source: $OHB_HTDOCS_DVC
        target: /data
        volume:
          subpath: wspr
    logging:
      options:
        max-size: "50m"
        max-file: "3"
    depends_on:
      web:
        condition: service_healthy

EOF

    if [ $VOACAP_SERVICE_HOST == $DEFAULT_VOACAP_SERVICE_HOST ]; then
        cat<<EOF
  voacap-service:
    image: komacke/voacap-service:${VOACAP_SERVICE_TAG:-$DEFAULT_VOACAP_SERVICE_TAG}
    container_name: voacap-service
    restart: unless-stopped
    $CPUSHARE_VOACAP_SERVICE
    environment:
      LOG_LEVEL: INFO
      VOACAP_MAX_CONCURRENT: "$VOACAP_MAX_CONCURRENT"
      VOACAP_QUEUE_WAIT_SECS: "$VOACAP_QUEUE_WAIT_SECS"
    networks:
      - $OHB_NETWORK
    shm_size: "2gb"    # /dev/shm for fast VOACAP temp files
    mem_limit: "4gb"
    cpus: "4.0"
    tmpfs:
      - /run:size=16m
      - /tmp:size=2048m
    logging:
      options:
        max-size: "10m"
        max-file: "2"

EOF
    fi  

    cat<<EOF
networks:
  $OHB_NETWORK:
    driver: bridge
    name: $OHB_NETWORK
    enable_ipv6: true
    ipam:
      driver: default
      $SUBNET_MAPPING
    driver_opts:
      com.docker.network.bridge.name: $OHB_NETWORK

volumes:
  $OHB_HTDOCS_DVC:
    external: true
EOF
}

docker_compose_yml_tmpl_voacap_service() {
    [ -z "$REQUESTED_TAG" ] && REQUESTED_TAG=${VOACAP_SERVICE_TAG:-$DEFAULT_VOACAP_SERVICE_TAG}
    [ -z "$REQUESTED_HTTP_PORT" ] && REQUESTED_HTTP_PORT=8080

    cat<<EOF
name: $VC_ALONE_CONTAINER
services:
  voacap-service:
    image: komacke/voacap-service:$REQUESTED_TAG
    container_name: $VC_ALONE_CONTAINER
    restart: unless-stopped
    environment:
      LOG_LEVEL: INFO
      VOACAP_MAX_CONCURRENT: "${VOACAP_MAX_CONCURRENT:-$DEFAULT_VOACAP_MAX_CONCURRENT}"
      VOACAP_QUEUE_WAIT_SECS: "${VOACAP_QUEUE_WAIT_SECS:-$DEFAULT_VOACAP_QUEUE_WAIT_SECS}"
    ports:
      - $REQUESTED_HTTP_PORT:8080
    shm_size: "2gb"    # /dev/shm for fast VOACAP temp files
    mem_limit: "4gb"
    tmpfs:
      - /run:size=8m
      - /tmp:size=32m
    healthcheck:
      test: ["CMD", "wget", "-q", "-U", "OHB-HealthCheck/1.0", "-O-", "http://localhost:8080/health"]
      interval: 30s
      timeout: 5s
      retries: 3
      start_period: 15s
    logging:
      driver: json-file
      options:
        max-size: "10m"
        max-file: "3"
EOF
}

main "$@"
exit $RETVAL
