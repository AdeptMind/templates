{{/* Resource Naming */}}

{{- define "langfuse.web.name" -}}
{{- printf "%s-langfuse-web" .Release.Name }}
{{- end }}

{{- define "langfuse.worker.name" -}}
{{- printf "%s-langfuse-worker" .Release.Name }}
{{- end }}

{{- define "langfuse.redis.name" -}}
{{- printf "%s-langfuse-redis" .Release.Name }}
{{- end }}

{{- define "langfuse.redis.volumeset.name" -}}
{{- printf "%s-langfuse-redis-vs" .Release.Name }}
{{- end }}

{{- define "langfuse.clickhouse.name" -}}
{{- printf "%s-langfuse-clickhouse" .Release.Name }}
{{- end }}

{{- define "langfuse.clickhouse.volumeset.name" -}}
{{- printf "%s-langfuse-clickhouse-vs" .Release.Name }}
{{- end }}

{{- define "langfuse.clickhouse.startup.secret.name" -}}
{{- printf "%s-langfuse-clickhouse-startup" .Release.Name }}
{{- end }}

{{- define "langfuse.clickhouse.storage.secret.name" -}}
{{- printf "%s-langfuse-clickhouse-storage" .Release.Name }}
{{- end }}

{{- define "langfuse.secret.name" -}}
{{- printf "%s-langfuse-config" .Release.Name }}
{{- end }}

{{- define "langfuse.identity.name" -}}
{{- printf "%s-langfuse-identity" .Release.Name }}
{{- end }}

{{- define "langfuse.policy.name" -}}
{{- printf "%s-langfuse-policy" .Release.Name }}
{{- end }}


{{/* Labeling */}}

{{- define "langfuse.tags" -}}
{{- include "cpln-common.tags" . }}
{{- end }}


{{/*
ClickHouse first-boot startup script. Shared by secret-clickhouse-startup.yaml
(plain-text payload) and its argocd- twin (b64enc'd payload) so the script is
written once.
*/}}
{{- define "langfuse.clickhouse.startup.script" -}}
#!/usr/bin/env bash
set -euo pipefail

CONFIG_DIR="/etc/clickhouse-server"
LOG_DIR="/var/log/clickhouse-server"
DATA_DIR="/var/lib/clickhouse"

mkdir -p "$CONFIG_DIR" "$LOG_DIR" "$DATA_DIR"

cat > "$CONFIG_DIR/config.xml" <<EOF
<clickhouse>

    <users_config>/etc/clickhouse-server/users.xml</users_config>

    <logger>
        <level>information</level>
    </logger>

    <tmp_path>/var/lib/clickhouse-tmp</tmp_path>

    <max_bytes_to_merge_at_max_space_in_pool>1073741824</max_bytes_to_merge_at_max_space_in_pool>
    <max_bytes_to_merge_at_min_space_in_pool>536870912</max_bytes_to_merge_at_min_space_in_pool>
    <max_temporary_data_on_disk_size>21474836480</max_temporary_data_on_disk_size>

    <tcp_port>9000</tcp_port>
    <http_port>8123</http_port>

    <listen_host>0.0.0.0</listen_host>
    <listen_host>::</listen_host>

    <display_name>langfuse-clickhouse</display_name>

</clickhouse>
EOF

cat > "$CONFIG_DIR/users.xml" <<EOF
<clickhouse>
    <users>
        <default>
            <password>${CLICKHOUSE_PASSWORD}</password>
            <profile>default</profile>
            <quota>default</quota>
        </default>
    </users>

    <profiles>
        <default>
            <max_memory_usage>10000000000</max_memory_usage>
            <use_uncompressed_cache>0</use_uncompressed_cache>
            <load_balancing>in_order</load_balancing>
            <log_queries>1</log_queries>
        </default>
    </profiles>
</clickhouse>
EOF

{{- if eq .Values.objectStore.provider "aws" }}
mkdir -p /var/lib/clickhouse/disks/s3_disk_metadata
mkdir -p /var/lib/clickhouse_cache/s3
echo "1" > /var/lib/clickhouse/disks/s3_disk_metadata/format_version.txt
{{- end }}

clickhouse-server --config-file="$CONFIG_DIR/config.xml" &
CH_PID=$!
trap 'kill -TERM $CH_PID; wait $CH_PID' TERM INT

echo "Waiting for ClickHouse to accept connections..."
until clickhouse-client --user default --password "$CLICKHOUSE_PASSWORD" --query "SELECT 1" &>/dev/null; do
    sleep 1
done

echo "Creating database ${CLICKHOUSE_DATABASE}..."
clickhouse-client --user default --password "$CLICKHOUSE_PASSWORD" \
    --query "CREATE DATABASE IF NOT EXISTS ${CLICKHOUSE_DATABASE} ENGINE = Atomic;"

wait $CH_PID
{{- end }}


{{/*
ClickHouse S3/GCS storage config. Shared by secret-clickhouse-storage.yaml
(plain-text payload) and its argocd- twin (b64enc'd payload) so each is written once.
*/}}
{{- define "langfuse.clickhouse.storage.aws.config" -}}
<clickhouse>
    <storage_configuration>
        <disks>
            <s3_disk>
                <type>s3</type>
                <endpoint>https://{{ .Values.objectStore.aws.bucket }}.s3.{{ .Values.objectStore.aws.region }}.amazonaws.com/clickhouse/</endpoint>
                <bucket>{{ .Values.objectStore.aws.bucket }}</bucket>
                <region>{{ .Values.objectStore.aws.region }}</region>
                <use_environment_credentials>1</use_environment_credentials>
                <use_custom_access_role>1</use_custom_access_role>
                <metadata_path>/var/lib/clickhouse/disks/s3_disk_metadata/</metadata_path>
            </s3_disk>

            <s3_cache_disk>
                <type>cache</type>
                <disk>s3_disk</disk>
                <path>s3/</path>
                <max_size>1Gi</max_size>
            </s3_cache_disk>
        </disks>

        <policies>
            <s3_main>
                <volumes>
                    <main>
                        <disk>s3_cache_disk</disk>
                    </main>
                </volumes>
            </s3_main>
        </policies>
    </storage_configuration>

    <filesystem_cache>
        <base_path>/var/lib/clickhouse_cache/</base_path>
    </filesystem_cache>

    <merge_tree>
        <storage_policy>s3_main</storage_policy>
    </merge_tree>
</clickhouse>
{{- end }}

{{- define "langfuse.clickhouse.storage.gcp.config" -}}
<clickhouse>
    <storage_configuration>
        <disks>
            <gcs_disk>
                <type>s3</type>
                <endpoint>https://storage.googleapis.com/{{ .Values.objectStore.gcp.bucket }}/clickhouse/</endpoint>
                <!-- Resolved from the container environment at startup, so the
                     HMAC pair is never written into this config file. -->
                <access_key_id from_env="GCS_ACCESS_KEY_ID"/>
                <secret_access_key from_env="GCS_SECRET_ACCESS_KEY"/>
                <bucket>{{ .Values.objectStore.gcp.bucket }}</bucket>
                <metadata_path>/var/lib/clickhouse/disks/gcs_disk_metadata/</metadata_path>
            </gcs_disk>

            <gcs_cache_disk>
                <type>cache</type>
                <disk>gcs_disk</disk>
                <path>gcs/</path>
                <max_size>1Gi</max_size>
            </gcs_cache_disk>
        </disks>

        <policies>
            <gcs_main>
                <volumes>
                    <main>
                        <disk>gcs_cache_disk</disk>
                    </main>
                </volumes>
            </gcs_main>
        </policies>
    </storage_configuration>

    <filesystem_cache>
        <base_path>/var/lib/clickhouse_cache/</base_path>
    </filesystem_cache>

    <merge_tree>
        <storage_policy>gcs_main</storage_policy>
    </merge_tree>
</clickhouse>
{{- end }}


{{/* Validation */}}

{{- define "langfuse.validate" -}}
{{- include "langfuse.validateRemovedKeys" . -}}
{{- include "langfuse.validateObjectStore" . -}}
{{- include "langfuse.validateAuth" . -}}
{{- include "langfuse.validateAccess" . -}}
{{- end }}

{{/*
Keys removed in 1.1.0. An upgrader carrying a 1.0.x values file forward is told
what to do instead of silently getting a default. There are deliberately NO
compatibility fallbacks — the version bump IS the migration path.
*/}}
{{- define "langfuse.validateRemovedKeys" -}}
{{- if .Values.langfuse.auth.nextAuthSecret -}}
  {{- fail "langfuse.auth.nextAuthSecret was removed in 1.1.0. Put it in the prerequisite dictionary secret named by langfuse.auth.secretName (key: nextAuthSecret) — see the README." -}}
{{- end -}}
{{- if .Values.langfuse.auth.encryptionKey -}}
  {{- fail "langfuse.auth.encryptionKey was removed in 1.1.0. Put it in the prerequisite dictionary secret named by langfuse.auth.secretName (key: encryptionKey) — see the README." -}}
{{- end -}}
{{- if .Values.langfuse.auth.salt -}}
  {{- fail "langfuse.auth.salt was removed in 1.1.0. Put it in the prerequisite dictionary secret named by langfuse.auth.secretName (key: salt) — see the README." -}}
{{- end -}}
{{- if .Values.objectStore.gcp.accessKeyId -}}
  {{- fail "objectStore.gcp.accessKeyId was removed in 1.1.0. Put it in the prerequisite dictionary secret named by objectStore.gcp.credentialsSecretName (key: accessKeyId) — see the README." -}}
{{- end -}}
{{- if .Values.objectStore.gcp.secretAccessKey -}}
  {{- fail "objectStore.gcp.secretAccessKey was removed in 1.1.0. Put it in the prerequisite dictionary secret named by objectStore.gcp.credentialsSecretName (key: secretAccessKey) — see the README." -}}
{{- end -}}
{{- if .Values.langfuse.firewall -}}
  {{- fail "langfuse.firewall.inboundAllowCIDR was removed in 1.1.0. Use publicAccess.enabled (true = reachable from the internet) and internalAccess.type instead." -}}
{{- end -}}
{{- end }}

{{- define "langfuse.validateAuth" -}}
{{- if not .Values.langfuse.auth.secretName -}}
  {{- fail "langfuse.auth.secretName is required: it names the prerequisite dictionary secret holding nextAuthSecret, encryptionKey, salt, adminEmail and adminPassword. Create the secret BEFORE installing." -}}
{{- end -}}
{{- if and .Values.langfuse.publicUrl (not (or (hasPrefix "http://" .Values.langfuse.publicUrl) (hasPrefix "https://" .Values.langfuse.publicUrl))) -}}
  {{- fail "langfuse.publicUrl must include the scheme, e.g. https://langfuse.example.com" -}}
{{- end -}}
{{- if not .Values.langfuse.auth.organizationName -}}
  {{- fail "langfuse.auth.organizationName is required — it names the organization created for the first-run admin." -}}
{{- end -}}
{{- if .Values.langfuse.auth.customOidc.enabled -}}
  {{- if not .Values.langfuse.auth.customOidc.name -}}
    {{- fail "langfuse.auth.customOidc.name is required when customOidc.enabled is true — it labels the SSO button." -}}
  {{- end -}}
  {{- if not .Values.langfuse.auth.customOidc.issuer -}}
    {{- fail "langfuse.auth.customOidc.issuer is required when customOidc.enabled is true." -}}
  {{- end -}}
  {{- if not .Values.langfuse.auth.customOidc.credentialsSecretName -}}
    {{- fail "langfuse.auth.customOidc.credentialsSecretName is required when customOidc.enabled is true — it names the prerequisite dictionary secret holding clientId and clientSecret. Create the secret BEFORE installing." -}}
  {{- end -}}
{{- end -}}
{{- end }}

{{- define "langfuse.validateAccess" -}}
{{- $t := .Values.internalAccess.type -}}
{{- if not (has $t (list "none" "same-gvc" "same-org" "workload-list")) -}}
  {{- fail "internalAccess.type must be one of: none, same-gvc, same-org, workload-list." -}}
{{- end -}}
{{- if and .Values.internalAccess.workloads (not (has $t (list "same-gvc" "workload-list"))) -}}
  {{- fail "internalAccess.workloads may only be set when internalAccess.type is same-gvc or workload-list." -}}
{{- end -}}
{{- end }}

{{- define "langfuse.validateObjectStore" -}}
{{- $provider := .Values.objectStore.provider -}}
{{- if not (or (eq $provider "aws") (eq $provider "gcp")) -}}
  {{- fail "objectStore.provider must be 'aws' or 'gcp'." -}}
{{- end -}}
{{- if eq $provider "aws" -}}
  {{- if not .Values.objectStore.aws.bucket -}}
    {{- fail "objectStore.aws.bucket is required." -}}
  {{- end -}}
  {{- if not .Values.objectStore.aws.region -}}
    {{- fail "objectStore.aws.region is required." -}}
  {{- end -}}
  {{- if not .Values.objectStore.aws.cloudAccountName -}}
    {{- fail "objectStore.aws.cloudAccountName is required." -}}
  {{- end -}}
  {{- if not .Values.objectStore.aws.policyName -}}
    {{- fail "objectStore.aws.policyName is required." -}}
  {{- end -}}
{{- end -}}
{{- if eq $provider "gcp" -}}
  {{- if not .Values.objectStore.gcp.bucket -}}
    {{- fail "objectStore.gcp.bucket is required." -}}
  {{- end -}}
  {{- if not .Values.objectStore.gcp.credentialsSecretName -}}
    {{- fail "objectStore.gcp.credentialsSecretName is required when objectStore.provider is 'gcp': it names the prerequisite dictionary secret holding accessKeyId and secretAccessKey. Create the secret BEFORE installing." -}}
  {{- end -}}
{{- end -}}
{{- end }}
