#!/bin/bash

# =============================================================================
# BunkerWeb Helm Chart Validation Script
# =============================================================================
# This script performs comprehensive validation of the BunkerWeb Helm chart
# including syntax validation, template generation, and configuration testing.

set -euo pipefail

# Colors for output
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m' # No Color

# Configuration
CHART_PATH="charts/bunkerweb"
TEMP_DIR=$(mktemp -d)
EXIT_CODE=0

# Cleanup function
cleanup() {
    rm -rf "$TEMP_DIR"
}
trap cleanup EXIT

# Logging functions
log_info() {
    echo -e "${BLUE}[INFO]${NC} $1"
}

log_success() {
    echo -e "${GREEN}[SUCCESS]${NC} $1"
}

log_warning() {
    echo -e "${YELLOW}[WARNING]${NC} $1"
}

log_error() {
    echo -e "${RED}[ERROR]${NC} $1"
    EXIT_CODE=1
}

# Check if required tools are available
check_prerequisites() {
    log_info "Checking prerequisites..."

    if ! command -v helm &> /dev/null; then
        log_error "Helm is not installed or not in PATH"
        return 1
    fi

    log_success "Prerequisites check completed"
}

# Run helm lint
run_helm_lint() {
    log_info "Running helm lint..."

    local lint_output
    if lint_output=$(helm lint "$CHART_PATH" 2>&1); then
        log_success "Helm lint passed"

        # Check for warnings
        if echo "$lint_output" | grep -q "\[WARNING\]"; then
            log_warning "Helm lint found warnings:"
            echo "$lint_output" | grep "\[WARNING\]" | sed 's/^/  /'
        fi

        # Check for info messages
        if echo "$lint_output" | grep -q "\[INFO\]"; then
            log_info "Helm lint info messages:"
            echo "$lint_output" | grep "\[INFO\]" | sed 's/^/  /'
        fi
    else
        log_error "Helm lint failed:"
        echo "$lint_output" | sed 's/^/  /'
        return 1
    fi
}

# Test template generation with various configurations
test_template_generation() {
    log_info "Testing template generation with various configurations..."

    local test_configs=(
        "default configuration"
        "redis.useConfigFile=true:Redis with config file"
        "redis.useConfigFile=false:Redis without config file"
        "bunkerweb.kind=Deployment:BunkerWeb as Deployment"
        "bunkerweb.kind=DaemonSet:BunkerWeb as DaemonSet"
        "bunkerweb.kind=StatefulSet:BunkerWeb as StatefulSet"
        "bunkerweb.hpa.enabled=true:With HPA"
        "bunkerweb.podDisruptionBudget.enabled=true:With Pod Disruption Budget"
        "prometheus.enabled=true,grafana.enabled=true:With monitoring"
        "grafana.enabled=true,grafana.ingress.enabled=true,grafana.ingress.serverName=grafana.test.com:With Grafana Ingress"
        "grafana.enabled=true,grafana.persistence.enabled=true:With Grafana PVC"
        "networkPolicy.enabled=true:With network policies"
        "mariadb.enabled=false:Without MariaDB"
        "redis.enabled=false:Without Redis"
        "ui.enabled=false:Without UI"
        "ui.logs.enabled=true:With UI logs (syslog sidecar)"
        "ui.logs.enabled=true,ui.logs.syslogAddress=:With UI logs (default address)"
        "ui.logs.enabled=true,ui.logs.syslogAddress=custom.syslog:514:With UI logs (custom address)"
        "scheduler.enabled=false:Without Scheduler"
        "controller.enabled=false:Without Controller"
        "api.enabled=false:Without API"
        "api.enabled=true,settings.api.useBearerToken.token=test-token,settings.api.ingress.enabled=true,settings.api.ingress.serverName=api.test.com:With API Ingress"
        "settings.ui.ingress.enabled=true,settings.ui.ingress.serverName=ui.test.com:With UI Ingress"
        "ingressClass.name=bw-custom:With custom IngressClass name"
    )

    for config in "${test_configs[@]}"; do
        local key="${config%%:*}"
        local description="${config##*:}"

        log_info "  Testing: $description"

        local helm_args=()
        if [[ "$key" != "default configuration" ]]; then
            IFS=',' read -ra SETTINGS <<< "$key"
            for setting in "${SETTINGS[@]}"; do
                helm_args+=(--set "$setting")
            done
        fi

        local output_file="$TEMP_DIR/test-${key//[^a-zA-Z0-9]/-}.yaml"

        if helm template test-release "$CHART_PATH" "${helm_args[@]}" --dry-run > "$output_file" 2>&1; then
            log_success "    ✓ Template generation successful"
        else
            log_error "    ✗ Template generation failed:"
            cat "$output_file" | sed 's/^/      /'
            return 1
        fi
    done

    log_success "Template generation tests completed"
}

# --- Test helpers for test_bunkerweb_specific ---

# Render `helm template test $CHART_PATH <args>`, capturing combined output into $output.
# Returns helm's exit status; does no logging.
render() {
    output=$(helm template test "$CHART_PATH" "$@" 2>&1)
}

# Render with --dry-run expecting success. Logs "<desc> works" / "<desc> failed".
assert_renders() {
    local desc=$1; shift
    if helm template test "$CHART_PATH" "$@" --dry-run > /dev/null 2>&1; then
        log_success "    ✓ $desc works"
    else
        log_error "    ✗ $desc failed"
        return 1
    fi
}

# Render with --dry-run expecting failure (auth/validation guards).
# $1 = message logged if it unexpectedly succeeds, $2 = message logged if it correctly fails.
assert_render_fails() {
    local fail_msg=$1 success_msg=$2; shift 2
    if helm template test "$CHART_PATH" "$@" --dry-run > /dev/null 2>&1; then
        log_error "    ✗ $fail_msg"
        return 1
    else
        log_success "    ✓ $success_msg"
    fi
}

# Extract the YAML document for "# Source: bunkerweb/templates/<path>" from $output.
source_block() {
    echo "$output" | awk -v src="^# Source: bunkerweb/templates/$1" '$0 ~ src {f=1} /^---/{f=0} f'
}

# True if haystack $1 contains fixed string $2.
contains() {
    [[ $(echo "$1" | grep -cF -- "$2" || true) -gt 0 ]]
}

# Extract only the named container's env from a rendered workload.
container_env() {
    source_block "$1" | awk -v container="$2" '
        /^        - name:/ { selected = ($3 == container); env = 0 }
        selected && /^          env:/ { env = 1; next }
        env && /^          [^ ]/ { env = 0 }
        env { print }
    '
}

# Require one literal env entry with the expected value, in the selected container.
assert_env_value() {
    local env=$1 name=$2 value=$3
    if ! awk -v name="$name" -v value="\"$value\"" '
        $1 == "-" && $2 == "name:" && $3 == name {
            count++; getline; sub(/^ +value: /, ""); if ($0 == value) matched++
        }
        END { exit !(count == 1 && matched == 1) }
    ' <<< "$env"; then
        log_error "    ✗ $name missing, duplicated, or incorrect (expected: $value)"
        return 1
    fi
}

# Print "<document> <container> <name>" for each env name rendered more than once
# in one container's env list of $output. Names legitimately repeat across containers.
duplicate_env_names() {
    awk '
        /^---/ { src = ""; container = ""; env = 0; next }
        /^# Source:/ { src = $3; next }
        /^        - name:/ { container = $3; env = 0; next }
        /^          env:/ { env = 1; next }
        env && /^          [^ ]/ { env = 0 }
        env && /^            - name:/ { if (seen[src SUBSEP container SUBSEP $3]++) print src " " container " " $3 }
    ' <<< "$output"
}

# Print the value of env entry $2 in the env list $1 ("<valueFrom>" for a valueFrom
# entry, quotes stripped). Fails unless the name appears exactly once.
env_entry() {
    awk -v name="$2" '
        $1 == "-" && $2 == "name:" && $3 == name {
            n++; getline
            if ($1 == "valueFrom:") v = "<valueFrom>"
            else { sub(/^ +value: /, ""); gsub(/^"|"$/, ""); v = $0 }
        }
        END { if (n != 1) exit 1; print v }
    ' <<< "$1"
}

# Require env entry $3 of container $2 in rendered workload $1 to appear once with value $4.
assert_env_entry() {
    local env got
    env=$(container_env "$1" "$2")
    if ! got=$(env_entry "$env" "$3") || [[ "$got" != "$4" ]]; then
        log_error "    ✗ $2 env $3 missing, duplicated, or not '$4' (got: ${got:-none})"
        return 1
    fi
}

# Print the secretKeyRef Secret name of env entry $2 in the env list $1.
env_secret_ref() {
    awk -v name="$2" '
        $1 == "-" && $2 == "name:" { cur = ($3 == name); next }
        cur && $1 == "name:" { gsub(/"/, "", $2); print $2; exit }
    ' <<< "$1"
}

# Print the MCP pod template annotations of the rendered $output (the lines between the pod
# template's `annotations:` and `spec:`).
mcp_pod_annotations() {
    source_block mcp-deployment.yaml | awk '/^      annotations:/ {f=1; next} /^    spec:/ {f=0} f'
}

# True if $output references the generated Secret by its exact name (not the -inline Secret).
renders_generated_secret_name() {
    [[ $(echo "$output" | grep -cE 'test-bunkerweb-mcp-websocket-token("|$)' || true) -gt 0 ]]
}

# Render NOTES.txt: `helm template` hides it, so render a scratch copy of the chart where its text
# sits in a ConfigMap-shaped template. Prints the rendered text (indented by 4).
render_notes() {
    local copy="$TEMP_DIR/notes-chart"
    rm -rf "$copy"
    cp -r "$CHART_PATH" "$copy"
    { echo '{{- define "zz.notes" -}}'; cat "$copy/templates/NOTES.txt"; echo '{{- end -}}'; } > "$copy/templates/_zz-notes.tpl"
    printf 'apiVersion: v1\nkind: ConfigMap\nmetadata:\n  name: zz-notes\ndata:\n  notes: |\n{{ include "zz.notes" . | indent 4 }}\n' > "$copy/templates/zz-notes.yaml"
    helm template test "$copy" "$@" 2>&1 | awk '/^# Source: bunkerweb\/templates\/zz-notes.yaml/ {f=1; next} /^---/ {f=0} f'
}

# extraEnvs never duplicate a chart-generated env name (issue #147) and win over it.
test_extra_envs_dedupe() {
    log_info "Testing extraEnvs dedupe (issue #147) and PDB fields..."
    local output kind dups env last
    local wa="$TEMP_DIR/wa142.yaml" every="$TEMP_DIR/extra-envs-everywhere.yaml"

    # The workaround posted on issue #142: extraEnvs naming chart-generated log envs.
    cat > "$wa" <<'EOF'
ui:
  logs:
    enabled: true
scheduler:
  extraEnvs:
    - name: ACCESS_LOG_1
      value: "syslog:server=ui-bunkerweb.bunkerweb.svc.cluster.local:514,tag=bunkerweb_access"
    - name: ERROR_LOG_1
      value: "syslog:server=ui-bunkerweb.bunkerweb.svc.cluster.local:514,tag=bunkerweb"
bunkerweb:
  extraEnvs:
    - name: LOG_TYPES
      value: "stderr syslog"
    - name: LOG_SYSLOG_ADDRESS
      value: "ui-bunkerweb.bunkerweb.svc.cluster.local:514"
EOF
    for kind in Deployment DaemonSet StatefulSet; do
        log_info "  Testing #142 workaround values on $kind"
        if ! render -f "$wa" --set bunkerweb.kind="$kind" --set controller.enabled=true --set api.enabled=true; then
            log_error "    ✗ Failed to render the #142 workaround values"
            echo "$output"
            return 1
        fi
        dups=$(duplicate_env_names)
        if [[ -n "$dups" ]]; then
            log_error "    ✗ Duplicate env names with the #142 workaround: $dups"
            return 1
        fi
        assert_env_entry "bunkerweb-${kind,,}.yaml" bunkerweb LOG_TYPES "stderr syslog" \
            && assert_env_entry "bunkerweb-${kind,,}.yaml" bunkerweb LOG_SYSLOG_ADDRESS "ui-bunkerweb.bunkerweb.svc.cluster.local:514" \
            && assert_env_entry scheduler-deployment.yaml bunkerweb-scheduler ACCESS_LOG_1 "syslog:server=ui-bunkerweb.bunkerweb.svc.cluster.local:514,tag=bunkerweb_access" \
            && assert_env_entry scheduler-deployment.yaml bunkerweb-scheduler ERROR_LOG_1 "syslog:server=ui-bunkerweb.bunkerweb.svc.cluster.local:514,tag=bunkerweb" \
            || return 1
    done
    log_success "    ✓ #142 workaround renders unique env names with the user's values"

    # Every template that renders extraEnvs: override a chart-generated name, set a
    # valueFrom override, repeat a name inside extraEnvs, and add an extra-only name.
    cat > "$every" <<'EOF'
api:
  extraEnvs:
    - {name: API_ROOT_PATH, value: user-api}
controller:
  extraEnvs:
    - {name: KUBERNETES_MODE, value: user-controller}
    - {name: CTRL_ONLY, value: kept}
grafana:
  enabled: true
  extraEnvs:
    - {name: GF_SECURITY_ADMIN_USER, value: user-grafana}
    - {name: GF_DUP, value: first}
    - {name: GF_DUP, value: last}
mariadb:
  extraEnvs:
    - {name: MARIADB_RANDOM_ROOT_PASSWORD, value: user-mariadb}
redis:
  extraEnvs:
    - name: REDIS_PASSWORD
      valueFrom: {secretKeyRef: {name: user-secret, key: pw}}
scheduler:
  extraEnvs:
    - {name: SERVER_NAME, value: user.example.com}
    - {name: BUNKERWEB_INSTANCES, value: user-instances}
ui:
  extraEnvs:
    - {name: OVERRIDE_ADMIN_CREDS, value: user-ui}
bunkerweb:
  extraEnvs:
    - {name: DNS_RESOLVERS, value: user-bunkerweb}
EOF
    for kind in Deployment DaemonSet StatefulSet; do
        log_info "  Testing extraEnvs on every component ($kind)"
        if ! render -f "$every" --set bunkerweb.kind="$kind" --set controller.enabled=true --set api.enabled=true; then
            log_error "    ✗ Failed to render extraEnvs on every component"
            echo "$output"
            return 1
        fi
        dups=$(duplicate_env_names)
        if [[ -n "$dups" ]]; then
            log_error "    ✗ Duplicate env names with extraEnvs overrides: $dups"
            return 1
        fi
        assert_env_entry api-deployment.yaml bunkerweb-api API_ROOT_PATH user-api \
            && assert_env_entry controller-deployment.yaml bunkerweb-controller KUBERNETES_MODE user-controller \
            && assert_env_entry controller-deployment.yaml bunkerweb-controller CTRL_ONLY kept \
            && assert_env_entry grafana-deployment.yaml grafana GF_SECURITY_ADMIN_USER user-grafana \
            && assert_env_entry grafana-deployment.yaml grafana GF_DUP last \
            && assert_env_entry mariadb-deployment.yaml mariadb MARIADB_RANDOM_ROOT_PASSWORD user-mariadb \
            && assert_env_entry redis-deployment.yaml redis REDIS_PASSWORD "<valueFrom>" \
            && assert_env_entry scheduler-deployment.yaml bunkerweb-scheduler SERVER_NAME user.example.com \
            && assert_env_entry scheduler-deployment.yaml bunkerweb-scheduler BUNKERWEB_INSTANCES user-instances \
            && assert_env_entry ui-deployment.yaml bunkerweb-ui OVERRIDE_ADMIN_CREDS user-ui \
            && assert_env_entry "bunkerweb-${kind,,}.yaml" bunkerweb DNS_RESOLVERS user-bunkerweb \
            || return 1
        # extraEnvs entries stay after the chart's own entries
        env=$(container_env grafana-deployment.yaml grafana)
        last=$(awk '$1 == "-" && $2 == "name:" {n = $3} END {print n}' <<< "$env")
        if [[ "$last" != GF_DUP ]]; then
            log_error "    ✗ Grafana extraEnvs must render after the chart's env (last entry: $last)"
            return 1
        fi
    done
    log_success "    ✓ extraEnvs win, repeat-last, keep valueFrom, and render after chart env on every component"

    log_info "  Testing scheduler BUNKERWEB_INSTANCES default without extraEnvs"
    if ! render || ! assert_env_entry scheduler-deployment.yaml bunkerweb-scheduler BUNKERWEB_INSTANCES ""; then
        log_error "    ✗ BUNKERWEB_INSTANCES must render once with the chart default"
        return 1
    fi
    log_success "    ✓ BUNKERWEB_INSTANCES chart default preserved"

    log_info "  Testing extraEnvs that is not a list fails with a clear message"
    if render --set-json 'scheduler.extraEnvs={"name":"X","value":"y"}' \
        || ! contains "$output" "extraEnvs must be a list"; then
        log_error "    ✗ extraEnvs given as a map must fail with the 'extraEnvs must be a list' message"
        return 1
    fi
    log_success "    ✓ non-list extraEnvs is rejected with a clear message"

    log_info "  Testing PodDisruptionBudget renders one of minAvailable / maxUnavailable"
    if ! render --set bunkerweb.replicas=2 --set bunkerweb.pdb.minAvailable=1 --set bunkerweb.pdb.maxUnavailable=1; then
        log_error "    ✗ Failed to render the PodDisruptionBudget"
        return 1
    fi
    local pdb
    pdb=$(source_block bunkerweb-poddisruptionbudget.yaml)
    if ! contains "$pdb" "minAvailable: 1" || contains "$pdb" "maxUnavailable"; then
        log_error "    ✗ PDB with minAvailable set must not render maxUnavailable"
        return 1
    fi
    render --set bunkerweb.replicas=2
    pdb=$(source_block bunkerweb-poddisruptionbudget.yaml)
    if ! contains "$pdb" "maxUnavailable: 1" || contains "$pdb" "minAvailable"; then
        log_error "    ✗ Default PDB must render only maxUnavailable: 1"
        return 1
    fi
    # Zero is a real budget: only null and "" count as unset.
    local case_args want_field want_value other
    for case_args in \
        "minAvailable|0|--set bunkerweb.pdb.minAvailable=0" \
        "minAvailable|0|--set-string bunkerweb.pdb.minAvailable=0 --set bunkerweb.pdb.maxUnavailable=2" \
        "minAvailable|50%|--set-string bunkerweb.pdb.minAvailable=50%" \
        "maxUnavailable|0|--set bunkerweb.pdb.maxUnavailable=0" \
        "maxUnavailable|0|--set-string bunkerweb.pdb.maxUnavailable=0" \
        "maxUnavailable|1|--set-string bunkerweb.pdb.maxUnavailable=" \
        "maxUnavailable|25%|--set-string bunkerweb.pdb.maxUnavailable=25%"; do
        IFS='|' read -r want_field want_value case_args <<< "$case_args"
        other=minAvailable; [[ $want_field == minAvailable ]] && other=maxUnavailable
        # shellcheck disable=SC2086  # the case's --set flags are meant to split
        if ! render --set bunkerweb.replicas=2 $case_args; then
            log_error "    ✗ Failed to render PDB case: $case_args"
            return 1
        fi
        pdb=$(source_block bunkerweb-poddisruptionbudget.yaml)
        if ! contains "$pdb" "  $want_field: $want_value" || contains "$pdb" "$other"; then
            log_error "    ✗ PDB case '$case_args' must render only '$want_field: $want_value'"
            echo "$pdb"
            return 1
        fi
    done
    log_success "    ✓ PDB renders minAvailable alone, maxUnavailable by default, and keeps a zero budget"

    log_success "extraEnvs dedupe tests completed"
}

# mcp.extraEnvs, mcp.volumes and mcp.volumeMounts render together (read-only log mount),
# and a lone mcp.secrets.websocketToken imports the generated Secret.
test_mcp_extras() {
    log_info "Testing MCP extraEnvs, volumes and volumeMounts..."
    local output dep mounts values="$TEMP_DIR/mcp-extras.yaml"

    cat > "$values" <<'EOF'
mcp:
  enabled: true
  secrets:
    existingSecret: mcp-creds
  extraEnvs:
    - {name: MCP_READ_ONLY, value: "true"}
    - {name: BUNKERWEB_LOGS_PATH, value: /var/log/bunkerweb}
    - {name: WORKERS, value: "2"}
  volumes:
    - name: bw-logs
      persistentVolumeClaim:
        claimName: bw-logs
  volumeMounts:
    - name: bw-logs
      mountPath: /var/log/bunkerweb
      readOnly: true
EOF
    if ! render -f "$values"; then
        log_error "    ✗ Failed to render the MCP extras values"
        echo "$output"
        return 1
    fi
    dep=$(source_block mcp-deployment.yaml)
    mounts=$(echo "$dep" | grep -A2 -F 'mountPath: /var/log/bunkerweb' || true)
    if [[ -n "$(duplicate_env_names)" ]]; then
        log_error "    ✗ Duplicate env names in the MCP Deployment: $(duplicate_env_names)"
        return 1
    fi
    assert_env_entry mcp-deployment.yaml mcp-bunkerweb MCP_READ_ONLY true \
        && assert_env_entry mcp-deployment.yaml mcp-bunkerweb BUNKERWEB_LOGS_PATH /var/log/bunkerweb \
        && assert_env_entry mcp-deployment.yaml mcp-bunkerweb BUNKERWEB_WEBSOCKET_TOKEN "<valueFrom>" \
        && assert_env_entry mcp-deployment.yaml mcp-bunkerweb WORKERS 2 \
        || return 1
    if ! contains "$dep" "key: websocket-token" \
        || ! contains "$dep" "claimName: bw-logs" \
        || ! contains "$mounts" "readOnly: true"; then
        log_error "    ✗ MCP Deployment lacks the websocket-token reference, the log volume or its readOnly mount"
        echo "$dep"
        return 1
    fi
    log_success "    ✓ Log volume, readOnly mount, MCP_READ_ONLY, BUNKERWEB_LOGS_PATH and websocket-token render together"

    if ! render --set mcp.enabled=true --set mcp.secrets.websocketToken=dummy; then
        log_error "    ✗ Failed to render mcp.secrets.websocketToken alone"
        echo "$output"
        return 1
    fi
    if ! contains "$(source_block mcp-secret.yaml)" "BUNKERWEB_WEBSOCKET_TOKEN" \
        || ! contains "$(source_block mcp-deployment.yaml)" "name: mcp-test-bunkerweb-secrets"; then
        log_error "    ✗ websocketToken alone must create the Secret and import it into the MCP Deployment"
        return 1
    fi
    log_success "    ✓ websocketToken alone imports the generated Secret"

    assert_render_fails \
        "mcp.extraEnvs as a string should have failed to render" \
        "mcp.extraEnvs must be a list" \
        --set mcp.enabled=true --set mcp.extraEnvs=oops || return 1

    log_success "MCP extras tests completed"
}

# bunkerweb-mcp 0.8.0 refuses to start without a websocket token: the chart generates one by
# default, and an explicit token, an existing Secret, the switch off or an extraEnvs entry wins.
test_mcp_websocket_token() {
    log_info "Testing the generated MCP websocket token..."
    local output env secret="mcp-websocket-token-secret.yaml" ref='name: "test-bunkerweb-mcp-websocket-token"'
    local on=(--set mcp.enabled=true)

    # Default: the generated Secret and the env reference render, once.
    if ! render "${on[@]}"; then
        log_error "    ✗ Failed to render MCP with default values"
        echo "$output"
        return 1
    fi
    if ! contains "$(source_block "$secret")" "websocket-token:" \
        || ! contains "$(source_block "$secret")" "helm.sh/resource-policy: keep" \
        || ! contains "$(source_block "$secret")" "name: test-bunkerweb-mcp-websocket-token" \
        || ! contains "$(source_block mcp-deployment.yaml)" "$ref" \
        || ! contains "$(source_block mcp-deployment.yaml)" "key: websocket-token"; then
        log_error "    ✗ Default MCP must render the generated websocket-token Secret and reference it"
        return 1
    fi
    assert_env_entry mcp-deployment.yaml mcp-bunkerweb BUNKERWEB_WEBSOCKET_TOKEN "<valueFrom>" || return 1
    if contains "$output" "mcp-websocket-token-inline" || [[ -n "$(mcp_pod_annotations | grep -F checksum/ || true)" ]]; then
        log_error "    ✗ Default (generated) MCP must render no -inline Secret and no token checksum annotation"
        return 1
    fi
    if [[ -n "$(duplicate_env_names)" ]]; then
        log_error "    ✗ Duplicate env names in the MCP Deployment: $(duplicate_env_names)"
        return 1
    fi
    log_success "    ✓ Default values render the generated websocket-token Secret and its env reference"

    # An explicit token, an existing Secret, the switch off and MCP off render no generated Secret.
    local case_args
    for case_args in \
        "--set mcp.secrets.websocketToken=dummy" \
        "--set mcp.secrets.existingSecret=mcp-creds" \
        "--set mcp.secrets.generateWebsocketToken=false"; do
        # shellcheck disable=SC2086  # the case's --set flags are meant to split
        if ! render "${on[@]}" $case_args; then
            log_error "    ✗ Failed to render MCP with $case_args"
            echo "$output"
            return 1
        fi
        if [[ -n "$(source_block "$secret")" ]] || contains "$output" "mcp-websocket-token"; then
            log_error "    ✗ '$case_args' must render no generated websocket-token Secret or reference"
            return 1
        fi
    done
    if ! render "${on[@]}" --set mcp.secrets.websocketToken=dummy \
        || ! contains "$(source_block mcp-secret.yaml)" "BUNKERWEB_WEBSOCKET_TOKEN: \"dummy\""; then
        log_error "    ✗ An explicit websocketToken must reach the MCP Secret"
        return 1
    fi
    render "${on[@]}" --set mcp.secrets.existingSecret=mcp-creds
    assert_env_entry mcp-deployment.yaml mcp-bunkerweb BUNKERWEB_WEBSOCKET_TOKEN "<valueFrom>" \
        && contains "$(source_block mcp-deployment.yaml)" 'name: "mcp-creds"' || return 1
    render "${on[@]}" --set mcp.secrets.generateWebsocketToken=false
    env=$(container_env mcp-deployment.yaml mcp-bunkerweb)
    if contains "$env" "BUNKERWEB_WEBSOCKET_TOKEN"; then
        log_error "    ✗ generateWebsocketToken=false must render no BUNKERWEB_WEBSOCKET_TOKEN env"
        return 1
    fi
    if ! render || [[ -n "$(source_block "$secret")" ]]; then
        log_error "    ✗ MCP disabled must render no websocket-token Secret"
        return 1
    fi
    log_success "    ✓ An explicit token, an existing Secret and the switch off each render no generated Secret"

    # websocketToken wins over existingSecret for the token only: the container gets it from a
    # Secret of its own, apart from the generated one, and the existingSecret keeps the other three
    # credentials.
    local inline_ref="test-bunkerweb-mcp-websocket-token-inline"
    if ! render "${on[@]}" --set mcp.secrets.websocketToken=inline --set mcp.secrets.existingSecret=mcp-creds; then
        log_error "    ✗ Failed to render MCP with websocketToken and existingSecret"
        echo "$output"
        return 1
    fi
    assert_env_entry mcp-deployment.yaml mcp-bunkerweb BUNKERWEB_WEBSOCKET_TOKEN "<valueFrom>" || return 1
    env=$(container_env mcp-deployment.yaml mcp-bunkerweb)
    if [[ "$(env_secret_ref "$env" BUNKERWEB_WEBSOCKET_TOKEN)" != "$inline_ref" ]] \
        || ! contains "$(source_block "$secret")" "websocket-token: \"$(printf inline | base64)\"" \
        || ! contains "$(source_block "$secret")" "name: $inline_ref" \
        || renders_generated_secret_name; then
        log_error "    ✗ websocketToken with existingSecret must come from its own -inline Secret, never the generated one"
        return 1
    fi
    local cred
    for cred in BUNKERWEB_API_TOKEN BUNKERWEB_BASIC_USERNAME BUNKERWEB_BASIC_PASSWORD; do
        if [[ "$(env_secret_ref "$env" "$cred")" != "mcp-creds" ]]; then
            log_error "    ✗ websocketToken with existingSecret must keep $cred from the existingSecret"
            return 1
        fi
    done
    if [[ -n "$(duplicate_env_names)" ]]; then
        log_error "    ✗ Duplicate env names in the MCP Deployment: $(duplicate_env_names)"
        return 1
    fi
    log_success "    ✓ websocketToken beats existingSecret for the token and the other credentials stay"

    # Rotating an inline token changes the MCP pod template, with and without existingSecret; the
    # same token renders the same annotations; the token itself is never in them.
    local mode ann_a ann_b ann_a2
    for mode in "" "--set mcp.secrets.existingSecret=mcp-creds"; do
        # shellcheck disable=SC2086  # the mode's --set flags are meant to split
        render "${on[@]}" $mode --set mcp.secrets.websocketToken=token-aaaa; ann_a=$(mcp_pod_annotations)
        # shellcheck disable=SC2086
        render "${on[@]}" $mode --set mcp.secrets.websocketToken=token-bbbb; ann_b=$(mcp_pod_annotations)
        # shellcheck disable=SC2086
        render "${on[@]}" $mode --set mcp.secrets.websocketToken=token-aaaa; ann_a2=$(mcp_pod_annotations)
        if ! contains "$ann_a" "checksum/mcp-inline-token" || [[ "$ann_a" == "$ann_b" ]] || [[ "$ann_a" != "$ann_a2" ]] \
            || contains "$ann_a" "token-aaaa"; then
            log_error "    ✗ websocketToken ${mode:-alone} must change the MCP pod annotations when it changes, stay equal when it does not, and never show the token"
            return 1
        fi
    done
    log_success "    ✓ Rotating an inline websocketToken changes the MCP pod template"

    # A user pod annotation with the chart's checksum key must not shadow it: the key renders once,
    # the value still follows the token, and the user's other annotations stay.
    local key="checksum/mcp-inline-token" user_ann=(--set "mcp.podAnnotations.checksum/mcp-inline-token=x" --set mcp.podAnnotations.team=web)
    for mode in "" "--set mcp.secrets.existingSecret=mcp-creds"; do
        # shellcheck disable=SC2086
        render "${on[@]}" $mode "${user_ann[@]}" --set mcp.secrets.websocketToken=token-aaaa; ann_a=$(mcp_pod_annotations)
        # shellcheck disable=SC2086
        render "${on[@]}" $mode "${user_ann[@]}" --set mcp.secrets.websocketToken=token-bbbb; ann_b=$(mcp_pod_annotations)
        if [[ $(echo "$ann_a" | grep -cF -- "$key:" || true) -ne 1 ]] || [[ "$ann_a" == "$ann_b" ]] \
            || contains "$ann_a" "$key: x" || ! contains "$ann_a" "team: web"; then
            log_error "    ✗ A user $key annotation (websocketToken ${mode:-alone}) must not duplicate or shadow the chart's, and other annotations must stay"
            echo "$ann_a"
            return 1
        fi
    done
    # Other modes render the user's annotation unchanged.
    render "${on[@]}" "${user_ann[@]}"
    if ! contains "$(mcp_pod_annotations)" "$key: x"; then
        log_error "    ✗ Outside inline-token mode the user's $key annotation must render unchanged"
        return 1
    fi
    log_success "    ✓ A user checksum/mcp-inline-token annotation cannot shadow the inline-token checksum"

    # An extraEnvs entry replaces the chart's, even with every other source set.
    if ! render "${on[@]}" --set 'mcp.extraEnvs[0].name=BUNKERWEB_WEBSOCKET_TOKEN' --set 'mcp.extraEnvs[0].value=mine'; then
        log_error "    ✗ Failed to render the extraEnvs override"
        echo "$output"
        return 1
    fi
    assert_env_entry mcp-deployment.yaml mcp-bunkerweb BUNKERWEB_WEBSOCKET_TOKEN mine || return 1
    if [[ -n "$(duplicate_env_names)" ]]; then
        log_error "    ✗ Duplicate env names in the MCP Deployment: $(duplicate_env_names)"
        return 1
    fi
    # No generated Secret, and no NOTES token section (the default render has one: positive control).
    if [[ -n "$(source_block "$secret")" ]] || contains "$output" "mcp-websocket-token"; then
        log_error "    ✗ An extraEnvs token must render no generated websocket-token Secret"
        return 1
    fi
    if ! contains "$(render_notes "${on[@]}")" "MCP WEBSOCKET TOKEN GENERATION"; then
        log_error "    ✗ Default NOTES must carry the MCP websocket token section"
        return 1
    fi
    if contains "$(render_notes "${on[@]}" --set 'mcp.extraEnvs[0].name=BUNKERWEB_WEBSOCKET_TOKEN' --set 'mcp.extraEnvs[0].value=mine')" "MCP WEBSOCKET TOKEN GENERATION"; then
        log_error "    ✗ An extraEnvs token must render no NOTES token section"
        return 1
    fi
    for case_args in \
        "--set mcp.secrets.existingSecret=mcp-creds" \
        "--set mcp.secrets.websocketToken=dummy"; do
        # shellcheck disable=SC2086
        render "${on[@]}" $case_args --set 'mcp.extraEnvs[0].name=BUNKERWEB_WEBSOCKET_TOKEN' --set 'mcp.extraEnvs[0].value=mine'
        assert_env_entry mcp-deployment.yaml mcp-bunkerweb BUNKERWEB_WEBSOCKET_TOKEN mine || return 1
        if [[ -n "$(source_block "$secret")" ]]; then
            log_error "    ✗ '$case_args' with an extraEnvs token must render no dedicated websocket-token Secret"
            return 1
        fi
    done
    log_success "    ✓ An extraEnvs BUNKERWEB_WEBSOCKET_TOKEN replaces the chart's and drops the Secret and the NOTES section"

    # NOTES prints the kubectl command in the workload namespace.
    local notes
    notes=$(render_notes "${on[@]}" --set namespaceOverride=workload-ns)
    if ! contains "$notes" "mcp-websocket-token -n workload-ns -o jsonpath"; then
        log_error "    ✗ NOTES kubectl command must use -n workload-ns with namespaceOverride"
        return 1
    fi
    log_success "    ✓ NOTES kubectl command follows namespaceOverride"

    log_success "MCP websocket token tests completed"
}

test_controller_rbac() {
    log_info "Testing controller RBAC and scheduler service account"
    local output role scheduler
    if ! render; then
        log_error "    ✗ Failed to render default RBAC"
        return 1
    fi
    role=$(source_block clusterrole.yaml)
    scheduler=$(source_block scheduler-deployment.yaml)
    if ! contains "$role" "kind: ClusterRole" \
        || [[ "$role" != *$'resources: ["nodes"]\n    verbs: ["list"]'* ]] \
        || ! contains "$role" "gateways/status" || ! contains "$role" 'verbs: ["patch"]' \
        || contains "$role" '"update"' || contains "$role" "referencegrants"; then
        log_error "    ✗ ClusterRole must grant list-only node access and patch-only Gateway status writes"
    fi
    if ! contains "$scheduler" "      automountServiceAccountToken: false" || ! contains "$scheduler" "      serviceAccountName: default"; then
        log_error "    ✗ Scheduler must disable token automount and use the default service account"
    fi
    if ! render --set controller.enabled=false || grep -Eq '^kind: (ClusterRole|ClusterRoleBinding|ServiceAccount)$' <<< "$output"; then
        log_error "    ✗ Disabled controller must render no ClusterRole, ClusterRoleBinding or ServiceAccount"
    fi
    [[ $EXIT_CODE -eq 0 ]] || return 1
    log_success "    ✓ Controller RBAC tightened, follows controller.enabled, scheduler token disabled"
}

# Test specific BunkerWeb configurations
test_bunkerweb_specific() {
    log_info "Testing BunkerWeb-specific configurations..."
    local output

    # Test with different service types
    local service_types=("LoadBalancer" "NodePort" "ClusterIP")
    for service_type in "${service_types[@]}"; do
        log_info "  Testing with service type: $service_type"
        assert_renders "Service type $service_type" --set service.type="$service_type" || return 1
    done

    # Test ingress configurations
    log_info "  Testing UI ingress configuration"
    assert_renders "UI ingress configuration" \
        --set settings.ui.ingress.enabled=true \
        --set settings.ui.ingress.serverName=test.example.com || return 1

    log_info "  Testing chart Ingresses follow a custom IngressClass name"
    if render --set ingressClass.name=bw-custom --set settings.ui.ingress.enabled=true --set settings.ui.ingress.serverName=ui.test.com --dry-run; then
        if contains "$(source_block ui-ingress.yaml)" "ingressClassName: bw-custom"; then
            log_success "    ✓ UI Ingress uses the custom IngressClass name"
        else
            log_error "    ✗ UI Ingress did not use the custom IngressClass name"
            return 1
        fi
    else
        log_error "    ✗ Failed to render the UI Ingress with a custom IngressClass name"
        return 1
    fi

    log_info "  Testing API auth guard (enabled without a token must fail)"
    assert_render_fails \
        "API enabled without a token should have failed to render" \
        "API auth guard correctly blocks tokenless API" \
        --set api.enabled=true --set settings.apiToken.generate=false || return 1

    log_info "  Testing default generated token reaches API-facing workloads"
    if render --set api.enabled=true --dry-run; then
        local token_ref='name: "test-bunkerweb-api-token"'
        local worker_doc scheduler_doc ui_doc api_doc
        worker_doc=$(source_block bunkerweb-deployment.yaml)
        scheduler_doc=$(source_block scheduler-deployment.yaml)
        ui_doc=$(source_block ui-deployment.yaml)
        api_doc=$(source_block api-deployment.yaml)
        if contains "$worker_doc" "$token_ref" \
            && contains "$scheduler_doc" "$token_ref" \
            && contains "$ui_doc" "$token_ref" \
            && contains "$api_doc" "$token_ref"; then
            log_success "    ✓ Default token is shared by worker, scheduler, UI, and API"
        else
            log_error "    ✗ Default token was not shared by all API-facing workloads"
            return 1
        fi
    else
        log_error "    ✗ Failed to render API with the default generated token"
        return 1
    fi

    log_info "  Testing API ACL bootstrap ConfigMap is mounted as a file"
    if render --set api.enabled=true --set settings.api.apiAclBootstrapFile=acl-cm \
        --set settings.api.apiAclBootstrapKey=custom.json --dry-run; then
        local acl_doc
        acl_doc=$(source_block api-deployment.yaml)
        if contains "$acl_doc" 'subPath: "custom.json"' \
            && contains "$acl_doc" "name: \"acl-cm\"" \
            && assert_env_entry api-deployment.yaml bunkerweb-api API_ACL_BOOTSTRAP_FILE /var/lib/bunkerweb/api_acl_bootstrap.json; then
            log_success "    ✓ ACL ConfigMap key is a file and API_ACL_BOOTSTRAP_FILE points to it"
        else
            log_error "    ✗ ACL bootstrap is not mounted with subPath, or API_ACL_BOOTSTRAP_FILE is not the file path"
            return 1
        fi
    else
        log_error "    ✗ Failed to render API with an ACL bootstrap ConfigMap"
        return 1
    fi

    log_info "  Testing UI login throttle settings render as env vars and extraEnvs win"
    if render --set ui.enabled=true \
        && [[ -z $(container_env ui-deployment.yaml bunkerweb-ui | grep -E 'LOGIN_|PROXY_NUMBERS' || true) ]] \
        && render --set ui.enabled=true --set settings.ui.loginThrottle=no --set settings.ui.loginMaxAttempts=3 \
            --set settings.ui.loginWindowMinutes=10 --set settings.ui.loginLockoutMinutes=30 --set settings.ui.proxyNumbers=0 \
            --set 'ui.extraEnvs[0].name=LOGIN_MAX_ATTEMPTS' --set-string 'ui.extraEnvs[0].value=7' \
        && assert_env_entry ui-deployment.yaml bunkerweb-ui LOGIN_THROTTLE no \
        && assert_env_entry ui-deployment.yaml bunkerweb-ui LOGIN_MAX_ATTEMPTS 7 \
        && assert_env_entry ui-deployment.yaml bunkerweb-ui LOGIN_WINDOW_MINUTES 10 \
        && assert_env_entry ui-deployment.yaml bunkerweb-ui LOGIN_LOCKOUT_MINUTES 30 \
        && assert_env_entry ui-deployment.yaml bunkerweb-ui PROXY_NUMBERS 0; then
        log_success "    ✓ UI throttle keys render nothing by default, render when set (PROXY_NUMBERS 0 included), and extraEnvs win"
    else
        log_error "    ✗ UI login throttle env vars are missing, rendered by default, duplicated, or not overridden by extraEnvs"
        return 1
    fi

    log_info "  Testing UI loginThrottle booleans (unquoted YAML no/false/true) render yes/no"
    local throttle_file="$TEMP_DIR/throttle.yaml" throttle_value throttle_want
    for throttle_value in "no:no" "false:no" "true:yes" "yes:yes" "\"NO\":NO"; do
        throttle_want=${throttle_value#*:}
        printf 'settings:\n  ui:\n    loginThrottle: %s\n' "${throttle_value%%:*}" > "$throttle_file"
        if ! render --set ui.enabled=true -f "$throttle_file" \
            || ! assert_env_entry ui-deployment.yaml bunkerweb-ui LOGIN_THROTTLE "$throttle_want"; then
            log_error "    ✗ loginThrottle: ${throttle_value%%:*} (unquoted) must render LOGIN_THROTTLE \"$throttle_want\""
            return 1
        fi
    done
    log_success "    ✓ loginThrottle no/false render \"no\", true renders \"yes\", strings pass through"

    # null is what `helm upgrade --reuse-values` from chart 1.5.0 leaves (the key is absent), and the UI exits
    # at start on int(""), so a nil or empty proxyNumbers must render no PROXY_NUMBERS at all.
    log_info "  Testing UI proxyNumbers: null or empty renders nothing, 0 renders \"0\""
    local proxy_file="$TEMP_DIR/proxy.yaml" proxy_value proxy_want
    for proxy_value in "null:" "\"\":" "0:0" "2:2" "\"1\":1"; do
        proxy_want=${proxy_value#*:}
        printf 'settings:\n  ui:\n    proxyNumbers: %s\n' "${proxy_value%%:*}" > "$proxy_file"
        if ! render --set ui.enabled=true -f "$proxy_file"; then
            log_error "    ✗ proxyNumbers: ${proxy_value%%:*} failed to render"
            return 1
        fi
        if [[ -z $proxy_want ]]; then
            if container_env ui-deployment.yaml bunkerweb-ui | grep -q 'PROXY_NUMBERS'; then
                log_error "    ✗ proxyNumbers: ${proxy_value%%:*} must render no PROXY_NUMBERS env var"
                return 1
            fi
        elif ! assert_env_entry ui-deployment.yaml bunkerweb-ui PROXY_NUMBERS "$proxy_want"; then
            log_error "    ✗ proxyNumbers: ${proxy_value%%:*} must render PROXY_NUMBERS \"$proxy_want\""
            return 1
        fi
    done
    log_success "    ✓ proxyNumbers null/empty render no env var, 0 renders \"0\""

    log_info "  Testing MCP auto-enables API (must require a token)"
    assert_render_fails \
        "MCP enabled without a token should have failed to render" \
        "MCP auto-enables API and enforces the token guard" \
        --set mcp.enabled=true --set settings.apiToken.generate=false || return 1

    log_info "  Testing API disabled"
    if render --set api.enabled=false --dry-run; then
        local api_templates
        api_templates=$(echo "$output" | grep -F "Source: bunkerweb/templates/api-" | grep -vF "api-token-secret.yaml" || true)
        if [[ -z "$api_templates" ]]; then
            log_success "    ✓ API correctly disabled"
        else
            log_error "    ✗ API templates still generated when disabled"
            return 1
        fi
    else
        log_error "    ✗ Failed to generate templates with API disabled"
        return 1
    fi

    log_info "  Testing scheduler disabled"
    if render --set scheduler.enabled=false --dry-run; then
        if [[ -z "$(source_block scheduler-deployment.yaml)" ]]; then
            log_success "    ✓ Scheduler correctly disabled"
        else
            log_error "    ✗ Scheduler Deployment still generated when disabled"
            return 1
        fi
    else
        log_error "    ✗ Failed to generate templates with scheduler disabled"
        return 1
    fi

    log_info "  Testing numeric zero in scheduler feature values"
    if render --dry-run \
        && ! contains "$(source_block scheduler-deployment.yaml)" "name: DATABASE_READ_TIMEOUT" \
        && render --set scheduler.features.databasePool.databaseReadTimeout=0 --dry-run; then
        local timeout_block
        timeout_block=$(source_block scheduler-deployment.yaml | grep -A1 'name: DATABASE_READ_TIMEOUT' || true)
        if contains "$timeout_block" 'value: "0"'; then
            log_success "    ✓ DATABASE_READ_TIMEOUT is omitted by default and numeric zero renders as a string"
        else
            log_error "    ✗ Numeric zero DATABASE_READ_TIMEOUT did not render as a string"
            return 1
        fi
    else
        log_error "    ✗ Failed to render scheduler feature timeout or default timeout was not omitted"
        return 1
    fi

    # Test scheduler custom-plugin volumes/volumeMounts/initContainers (issue #87)
    log_info "  Testing scheduler initContainers/volumes/volumeMounts (custom plugins)"
    if render \
        --set-json 'scheduler.initContainers=[{"name":"bunkerweb-scheduler-init","image":"alpine/git","command":["/bin/sh","-c"],"args":["git clone https://github.com/bunkerity/bunkerweb-plugins /data/plugins && chown -R 101:101 /data/plugins"],"volumeMounts":[{"mountPath":"/data/plugins","name":"vol-plugins"}]}]' \
        --set-json 'scheduler.volumes=[{"name":"vol-plugins","persistentVolumeClaim":{"claimName":"pvc-bunkerweb-plugins"}}]' \
        --set-json 'scheduler.volumeMounts=[{"mountPath":"/data/plugins","name":"vol-plugins"}]' \
        --dry-run; then
        scheduler_doc=$(source_block scheduler-deployment.yaml)
        if contains "$scheduler_doc" "bunkerweb-scheduler-init" \
            && contains "$scheduler_doc" "initContainers:" \
            && contains "$scheduler_doc" "pvc-bunkerweb-plugins" \
            && contains "$scheduler_doc" "/data/plugins"; then
            log_success "    ✓ Scheduler custom-plugin volumes/initContainers render correctly"
        else
            log_error "    ✗ Scheduler volumes/initContainers did not render as expected"
            return 1
        fi
    else
        log_error "    ✗ Failed to render scheduler volumes/initContainers"
        echo "$output" | sed 's/^/      /'
        return 1
    fi

    # Test worker probes: strict startupProbe gate and strict readinessProbe (issue #97)
    log_info "  Testing worker startupProbe/readinessProbe on every kind"
    local kind doc_name probe_doc startup_block readiness_block
    for kind in Deployment DaemonSet StatefulSet; do
        doc_name="bunkerweb-${kind,,}.yaml"
        if ! render --set bunkerweb.kind="$kind" --dry-run; then
            log_error "    ✗ Failed to render the $kind worker"
            return 1
        fi
        probe_doc=$(source_block "$doc_name")
        startup_block=$(echo "$probe_doc" | awk '/^ +startupProbe:/{f=1;next} f&&/^ +[a-zA-Z]+Probe:/{f=0} f')
        readiness_block=$(echo "$probe_doc" | awk '/^ +readinessProbe:/{f=1;next} f&&/^ +[a-zA-Z]+:/&&!/^ {12}/{f=0} f')
        if contains "$startup_block" "healthcheck.sh" && contains "$startup_block" "- ok" \
            && contains "$readiness_block" "healthcheck.sh" && contains "$readiness_block" "- ok"; then
            log_success "    ✓ $kind: strict startupProbe and readinessProbe"
        else
            log_error "    ✗ $kind: startupProbe/readinessProbe did not render as expected"
            return 1
        fi
        # Helm merges {} into the default map, so only null removes the probe
        if render --set bunkerweb.kind="$kind" --set-json "bunkerweb.startupProbe=null" --dry-run \
            && ! contains "$(source_block "$doc_name")" "startupProbe:"; then
            log_success "    ✓ $kind: startupProbe=null removes the probe"
        else
            log_error "    ✗ $kind: startupProbe=null did not remove the probe"
            return 1
        fi
    done

    # Test parity: initContainers on bunkerweb and controller
    log_info "  Testing bunkerweb/controller initContainers parity"
    if render \
        --set controller.enabled=true \
        --set-json 'bunkerweb.initContainers=[{"name":"bw-init","image":"busybox"}]' \
        --set-json 'controller.initContainers=[{"name":"ctrl-init","image":"busybox"}]' \
        --dry-run; then
        if contains "$output" "bw-init" && contains "$output" "ctrl-init"; then
            log_success "    ✓ bunkerweb/controller initContainers render correctly"
        else
            log_error "    ✗ bunkerweb/controller initContainers did not render"
            return 1
        fi
    else
        log_error "    ✗ Failed to render bunkerweb/controller initContainers"
        echo "$output" | sed 's/^/      /'
        return 1
    fi

    # Test PRO_LICENSE_KEY sourcing from existingSecret (PR #84)
    log_info "  Testing PRO_LICENSE_KEY from existingSecret (secretKeyRef, optional)"
    if render --set settings.existingSecret=mysecret --dry-run; then
        scheduler_doc=$(source_block scheduler-deployment.yaml)
        pro_block=$(echo "$scheduler_doc" | grep -A5 "name: PRO_LICENSE_KEY" || true)
        if contains "$pro_block" "secretKeyRef" \
            && contains "$pro_block" "key: pro-license-key" \
            && contains "$pro_block" "optional: true"; then
            log_success "    ✓ PRO_LICENSE_KEY sourced from existingSecret with optional secretKeyRef"
        else
            log_error "    ✗ PRO_LICENSE_KEY existingSecret env did not render as expected"
            return 1
        fi
    else
        log_error "    ✗ Failed to render scheduler with existingSecret"
        echo "$output" | sed 's/^/      /'
        return 1
    fi

    # Test PRO_LICENSE_KEY sourcing from plain proLicenseKey value (PR #84)
    log_info "  Testing PRO_LICENSE_KEY from plain proLicenseKey value"
    if render --set scheduler.proLicenseKey=TESTKEY --dry-run; then
        scheduler_doc=$(source_block scheduler-deployment.yaml)
        pro_block=$(echo "$scheduler_doc" | grep -A2 "name: PRO_LICENSE_KEY" || true)
        if contains "$pro_block" "TESTKEY"; then
            log_success "    ✓ PRO_LICENSE_KEY sourced from plain proLicenseKey value"
        else
            log_error "    ✗ PRO_LICENSE_KEY plain value env did not render as expected"
            return 1
        fi
    else
        log_error "    ✗ Failed to render scheduler with proLicenseKey"
        echo "$output" | sed 's/^/      /'
        return 1
    fi

    # Test feature secrets sourcing from existingSecret (secretKeyRef, optional)
    log_info "  Testing feature secrets from existingSecret (CROWDSEC_API_KEY, SESSIONS_SECRET)"
    if render --set settings.existingSecret=mysecret --dry-run; then
        scheduler_doc=$(source_block scheduler-deployment.yaml)
        crowdsec_block=$(echo "$scheduler_doc" | grep -A5 "name: CROWDSEC_API_KEY" || true)
        sessions_block=$(echo "$scheduler_doc" | grep -A5 "name: SESSIONS_SECRET" || true)
        if contains "$crowdsec_block" "secretKeyRef" \
            && contains "$crowdsec_block" "key: crowdsec-api-key" \
            && contains "$crowdsec_block" "optional: true" \
            && contains "$sessions_block" "secretKeyRef" \
            && contains "$sessions_block" "key: sessions-secret" \
            && contains "$sessions_block" "optional: true"; then
            log_success "    ✓ Feature secrets sourced from existingSecret with optional secretKeyRef"
        else
            log_error "    ✗ Feature secrets existingSecret envs did not render as expected"
            return 1
        fi
    else
        log_error "    ✗ Failed to render scheduler feature secrets with existingSecret"
        echo "$output" | sed 's/^/      /'
        return 1
    fi

    # Test Redis ConfigMap does not leak existingSecret name as requirepass (bug fix)
    # redis.config.file="" forces the chart's built-in redis.conf template (the buggy path)
    log_info "  Testing Redis ConfigMap requirepass with existingSecret + useConfigFile"
    if render \
        --set settings.existingSecret=mysecret \
        --set redis.enabled=true \
        --set redis.useConfigFile=true \
        --set redis.config.file="" \
        --dry-run; then
        redis_cm=$(source_block redis-configmap.yaml)
        redis_deploy=$(source_block redis-deployment.yaml)
        if ! contains "$redis_cm" "requirepass mysecret" \
            && contains "$redis_deploy" "key: redis-password" \
            && contains "$redis_deploy" "--requirepass"; then
            log_success "    ✓ Redis ConfigMap omits secret-name requirepass; deployment injects password from secret"
        else
            log_error "    ✗ Redis ConfigMap/deployment auth did not render as expected (existingSecret)"
            return 1
        fi
    else
        log_error "    ✗ Failed to render Redis with existingSecret + useConfigFile"
        echo "$output" | sed 's/^/      /'
        return 1
    fi

    # Test Redis ConfigMap keeps plain requirepass when no existingSecret
    # redis.config.file="" forces the chart's built-in redis.conf template
    log_info "  Testing Redis ConfigMap plain requirepass without existingSecret"
    if render \
        --set redis.enabled=true \
        --set redis.useConfigFile=true \
        --set redis.config.file="" \
        --set redis.config.password=changeme \
        --dry-run; then
        redis_cm=$(source_block redis-configmap.yaml)
        if contains "$redis_cm" "requirepass changeme"; then
            log_success "    ✓ Redis ConfigMap carries plain requirepass from redis.config.password"
        else
            log_error "    ✗ Redis ConfigMap plain requirepass did not render as expected"
            return 1
        fi
    else
        log_error "    ✗ Failed to render Redis with useConfigFile (plain)"
        echo "$output" | sed 's/^/      /'
        return 1
    fi

    # Issue #142: inspect actual container env, not matching strings elsewhere in the chart.
    local logging_mode address component env duplicates
    local logging_args=()
    for kind in Deployment DaemonSet StatefulSet; do
        for logging_mode in disabled default custom; do
            logging_args=(--set ui.logs.enabled=false)
            address="ui-test-bunkerweb.default.svc.cluster.local:514"
            if [[ "$logging_mode" != disabled ]]; then
                logging_args=(--set ui.logs.enabled=true --set ui.logs.syslogAddress=)
                if [[ "$logging_mode" == custom ]]; then
                    address="custom-syslog.example.com:1514"
                    logging_args+=(--set "ui.logs.syslogAddress=$address")
                fi
            fi
            log_info "  Testing $kind logging: $logging_mode"
            if ! render --set bunkerweb.kind="$kind" --set scheduler.enabled=true \
                --set controller.enabled=true --set ui.enabled=true --set api.enabled=true \
                "${logging_args[@]}"; then
                log_error "    ✗ Failed to render $kind logging: $logging_mode"
                echo "$output"
                return 1
            fi
            for component in bunkerweb scheduler controller ui api; do
                doc_name="$component-deployment.yaml"
                local container="bunkerweb-$component"
                if [[ "$component" == bunkerweb ]]; then
                    doc_name="bunkerweb-${kind,,}.yaml"
                    container=bunkerweb
                fi
                env=$(container_env "$doc_name" "$container")
                if [[ -z "$env" ]]; then
                    log_error "    ✗ $doc_name: $container env missing"
                    return 1
                fi
                duplicates=$(awk '$1 == "-" && $2 == "name:" {print $3}' <<< "$env" | sort | uniq -d)
                if [[ -n "$duplicates" ]]; then
                    log_error "    ✗ $container has duplicate env names: $duplicates"
                    return 1
                fi
                if [[ "$logging_mode" == disabled ]]; then
                    if contains "$env" 'name: LOG_TYPES' || contains "$env" 'name: LOG_SYSLOG_ADDRESS' \
                        || contains "$env" 'name: ACCESS_LOG_1' || contains "$env" 'name: ERROR_LOG_1'; then
                        log_error "    ✗ $container has automatic syslog env with logging disabled"
                        return 1
                    fi
                else
                    log_info "    Checking $container logging env"
                    assert_env_value "$env" LOG_TYPES "stderr syslog" || return 1
                    # The UI shares its pod with the syslog-ng sidecar and logs over loopback (BW-2324)
                    if [[ "$component" == ui && "$logging_mode" == default ]]; then
                        assert_env_value "$env" LOG_SYSLOG_ADDRESS "127.0.0.1:514" || return 1
                    else
                        assert_env_value "$env" LOG_SYSLOG_ADDRESS "$address" || return 1
                    fi
                    if [[ "$component" == bunkerweb || "$component" == scheduler ]]; then
                        assert_env_value "$env" ACCESS_LOG_1 "syslog:server=$address,tag=bunkerweb_access" || return 1
                        assert_env_value "$env" ERROR_LOG_1 "syslog:server=$address,tag=bunkerweb" || return 1
                    fi
                fi
            done
            log_success "    ✓ $kind logging: $logging_mode env values and unique names"
        done
    done
    log_info "  Testing UI container logs to its own syslog sidecar over loopback (BW-2324)"
    local fqdn="ui-test-bunkerweb.default.svc.cluster.local:514"
    if ! render --set ui.enabled=true --set ui.logs.enabled=true --set controller.enabled=true \
        || ! assert_env_entry ui-deployment.yaml bunkerweb-ui LOG_SYSLOG_ADDRESS 127.0.0.1:514 \
        || ! assert_env_entry scheduler-deployment.yaml bunkerweb-scheduler LOG_SYSLOG_ADDRESS "$fqdn" \
        || ! assert_env_entry controller-deployment.yaml bunkerweb-controller LOG_SYSLOG_ADDRESS "$fqdn"; then
        log_error "    ✗ UI must log to 127.0.0.1:514 while scheduler and controller keep the Service address"
        return 1
    fi
    if ! render --set ui.enabled=true --set ui.logs.enabled=true --set controller.enabled=true \
        --set api.enabled=true --set ui.logs.syslogAddress=collector:514 \
        || ! assert_env_entry ui-deployment.yaml bunkerweb-ui LOG_SYSLOG_ADDRESS collector:514 \
        || ! assert_env_entry scheduler-deployment.yaml bunkerweb-scheduler LOG_SYSLOG_ADDRESS collector:514 \
        || ! assert_env_entry controller-deployment.yaml bunkerweb-controller LOG_SYSLOG_ADDRESS collector:514 \
        || ! assert_env_entry api-deployment.yaml bunkerweb-api LOG_SYSLOG_ADDRESS collector:514; then
        log_error "    ✗ an explicit ui.logs.syslogAddress must win for every component"
        return 1
    fi
    if ! render --set ui.enabled=true --set ui.logs.enabled=true \
        --set 'ui.extraEnvs[0].name=LOG_SYSLOG_ADDRESS' --set-string 'ui.extraEnvs[0].value=10.0.0.9:514' \
        || ! assert_env_entry ui-deployment.yaml bunkerweb-ui LOG_SYSLOG_ADDRESS 10.0.0.9:514 \
        || ! assert_env_entry ui-deployment.yaml bunkerweb-ui LOG_TYPES "stderr syslog"; then
        log_error "    ✗ ui.extraEnvs LOG_SYSLOG_ADDRESS must win on the UI, with one entry"
        return 1
    fi
    log_success "    ✓ UI uses 127.0.0.1:514, an explicit address wins everywhere, extraEnvs win on the UI"

    log_info "  Testing scheduler extraEnvs override NGINX log destinations"
    if ! render --set ui.logs.enabled=true --set scheduler.enabled=true \
        --set-json 'scheduler.extraEnvs=[{"name":"ACCESS_LOG_1","value":"/dev/stdout"},{"name":"ERROR_LOG_1","value":"stderr"}]'; then
        log_error "    ✗ Failed to render scheduler NGINX log overrides"
        echo "$output"
        return 1
    fi
    env=$(container_env scheduler-deployment.yaml bunkerweb-scheduler)
    local log_name log_value
    for log_name in ACCESS_LOG_1 ERROR_LOG_1; do
        log_value=/dev/stdout
        if [[ "$log_name" == ERROR_LOG_1 ]]; then
            log_value=stderr
        fi
        if ! awk -v name="$log_name" -v value="$log_value" '
            $1 == "-" && $2 == "name:" && $3 == name {
                getline; sub(/^ +value: /, ""); last = $0; found = 1
            }
            END { exit !(found && (last == value || last == "\"" value "\"")) }
        ' <<< "$env"; then
            log_error "    ✗ Scheduler $log_name override must appear last (expected: $log_value)"
            return 1
        fi
    done
    log_success "    ✓ Scheduler extraEnvs override both NGINX log destinations"

    if ! render --set ui.logs.enabled=true --set scheduler.enabled=false \
        || [[ -n "$(source_block scheduler-deployment.yaml)" ]]; then
        log_error "    ✗ UI logging must not enable the disabled scheduler"
        return 1
    fi
    log_success "    ✓ UI logging preserves scheduler.enabled=false"

    # Test DaemonSet rollout controls
    log_info "  Testing DaemonSet rollout controls (defaults)"
    if render --set bunkerweb.kind=DaemonSet; then
        local ds
        ds=$(source_block bunkerweb-daemonset.yaml)
        if contains "$ds" "type: RollingUpdate" && contains "$ds" "maxUnavailable: 1" && contains "$ds" "minReadySeconds: 0"; then
            log_success "    ✓ DaemonSet renders RollingUpdate, maxUnavailable 1, minReadySeconds 0"
        else
            log_error "    ✗ DaemonSet rollout defaults did not render as expected"
            return 1
        fi
    else
        log_error "    ✗ Failed to render DaemonSet with default rollout settings"
        return 1
    fi

    log_info "  Testing DaemonSet custom rollout budgets"
    for budget in 2 50%; do
        if render --set bunkerweb.kind=DaemonSet --set "bunkerweb.updateStrategy.rollingUpdate.maxUnavailable=$budget"; then
            ds=$(source_block bunkerweb-daemonset.yaml)
            if ! contains "$ds" "maxUnavailable: $budget"; then
                log_error "    ✗ Custom DaemonSet maxUnavailable was not preserved"
                return 1
            fi
        else
            log_error "    ✗ Failed to render custom DaemonSet maxUnavailable"
            return 1
        fi
    done
    if render --set bunkerweb.kind=DaemonSet --set bunkerweb.hostPorts=false \
        --set bunkerweb.updateStrategy.rollingUpdate.maxUnavailable=0 \
        --set bunkerweb.updateStrategy.rollingUpdate.maxSurge=1; then
        ds=$(source_block bunkerweb-daemonset.yaml)
        if ! contains "$ds" "maxUnavailable: 0" || ! contains "$ds" "maxSurge: 1" || contains "$ds" "hostPort:"; then
            log_error "    ✗ Surge rollout settings did not render as expected"
            return 1
        fi
    else
        log_error "    ✗ Failed to render DaemonSet surge strategy without host ports"
        return 1
    fi
    log_success "    ✓ Custom integer/percentage budgets and surge settings are preserved"

    log_info "  Testing DaemonSet OnDelete strategy and custom minReadySeconds"
    if render \
        --set bunkerweb.kind=DaemonSet \
        --set bunkerweb.updateStrategy.type=OnDelete \
        --set bunkerweb.minReadySeconds=30; then
        ds=$(source_block bunkerweb-daemonset.yaml)
        if contains "$ds" "type: OnDelete" && ! contains "$ds" "rollingUpdate:" && contains "$ds" "minReadySeconds: 30"; then
            log_success "    ✓ OnDelete omits rollingUpdate and honours minReadySeconds"
        else
            log_error "    ✗ OnDelete rollout settings did not render as expected"
            return 1
        fi
    else
        log_error "    ✗ Failed to render DaemonSet with OnDelete strategy"
        return 1
    fi

    log_info "  Testing Deployment/StatefulSet ignore DaemonSet rollout controls"
    if render --set bunkerweb.kind=Deployment --set bunkerweb.minReadySeconds=30 \
        && ! contains "$(source_block bunkerweb-deployment.yaml)" "minReadySeconds" \
        && ! contains "$(source_block bunkerweb-deployment.yaml)" "updateStrategy" \
        && render --set bunkerweb.kind=StatefulSet --set bunkerweb.minReadySeconds=30 \
        && ! contains "$(source_block bunkerweb-statefulset.yaml)" "minReadySeconds" \
        && ! contains "$(source_block bunkerweb-statefulset.yaml)" "updateStrategy"; then
        log_success "    ✓ Deployment and StatefulSet carry no DaemonSet rollout fields"
    else
        log_error "    ✗ DaemonSet rollout fields leaked into Deployment or StatefulSet"
        return 1
    fi

    # Test the production release publishes the exact chart archive that passed validation
    log_info "  Testing prebuilt chart publication"
    local publish_test_dir publish_chart publish_args
    publish_test_dir=$(mktemp -d)
    publish_chart="$publish_test_dir/bunkerweb-test.tgz"
    publish_args="$publish_test_dir/curl-args"
    printf 'validated chart archive\n' > "$publish_chart"
    curl() {
        printf '%s\n' "$@" > "$PUBLISH_ARGS_FILE"
    }
    export -f curl
    if PUBLISH_ARGS_FILE="$publish_args" REPO_BEARER_TOKEN=test \
        ./scripts/publish-chart.sh prod "$publish_chart" \
        && contains "$(cat "$publish_args")" "chart=@$publish_chart;type=application/gzip"; then
        log_success "    ✓ Publisher reuses the validated chart archive"
    else
        unset -f curl
        rm -r "$publish_test_dir"
        log_error "    ✗ Publisher did not reuse the validated chart archive"
        return 1
    fi
    unset -f curl
    rm -r "$publish_test_dir"

    log_success "BunkerWeb-specific tests completed"
}

# Main execution
main() {
    echo "========================================"
    echo "BunkerWeb Helm Chart Validation"
    echo "========================================"
    echo

    # Change to repository root if script is run from scripts directory
    if [[ $(basename "$(pwd)") == "scripts" ]]; then
        cd ..
    fi

    # Verify we're in the right directory
    if [[ ! -d "$CHART_PATH" ]]; then
        log_error "Chart not found at $CHART_PATH. Are you in the right directory?"
        exit 1
    fi

    # Run all validation steps
    check_prerequisites
    run_helm_lint
    test_template_generation
    test_controller_rbac
    test_bunkerweb_specific
    test_extra_envs_dedupe
    test_mcp_extras
    test_mcp_websocket_token

    echo
    echo "========================================"
    if [[ $EXIT_CODE -eq 0 ]]; then
        log_success "All validations passed! 🎉"
        echo "Your BunkerWeb Helm chart is ready for deployment."
    else
        log_error "Some validations failed! ❌"
        echo "Please review the errors above and fix them before deployment."
    fi
    echo "========================================"

    exit $EXIT_CODE
}

# Show help
show_help() {
    cat << EOF
BunkerWeb Helm Chart Validation Script

Usage: $0 [options]

Options:
    -h, --help          Show this help message

Examples:
    $0                           # Run all validations
EOF
}

# Parse command line arguments
while [[ $# -gt 0 ]]; do
    case $1 in
        -h|--help)
            show_help
            exit 0
            ;;
        *)
            log_error "Unknown option: $1"
            show_help
            exit 1
            ;;
    esac
done

# Run main function
main "$@"
