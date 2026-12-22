# Changelog

All notable changes to the BunkerWeb Helm chart are documented here. Versions refer to the
**chart version** (`version` in `charts/bunkerweb/Chart.yaml`); the bundled BunkerWeb app version
is noted per entry. Entries are tagged `[SECURITY]`, `[BUGFIX]`, `[FEATURE]`, `[DEPS]`, `[DOCS]`,
or `[CI]`.

> When cutting a release, follow [`.github/RELEASING.md`](.github/RELEASING.md). A signed
> `vX.Y.Z` tag starts CI, which validates and packages the chart once, opens a draft GitHub
> release, then publishes that exact archive. Entries before `v0.0.5` are folded into an
> initial-development note because those `0.0.x` numbers were reused across the `1.6.0-rc`
> rollbacks.

## v1.6.1 - 2026/12/22

App version: `1.6.20`.

- [SECURITY] The scheduler no longer mounts the controller's Kubernetes API token. Provide separate, least-privilege credentials for any scheduler init container or sidecar that relied on it. (Refs #163)
- [SECURITY] With `controller.enabled=false`, the chart no longer creates the ServiceAccount, ClusterRole or ClusterRoleBinding. Move dependent workloads to their own service accounts and RBAC before upgrading. (Refs #163)
- [SECURITY] The controller's ClusterRole now writes only to Ingress and Gateway API status subresources (`patch`), keeps only `list` on nodes and drops `referencegrants`. (Refs #163)

## v1.6.0 - 2026/12/10

App version: `1.6.20`.

- [DEPS] upgrade to BunkerWeb 1.6.20. No setting changes. The scheduler runs a version-only database migration on first start, and a 1.6.19 scheduler then refuses the database: back up the database before upgrading, and restore that backup if you roll back to chart 1.5.0.
- [SECURITY] upstream: NGINX 1.30.9 (CVE-2026-137663, CVE-2026-141128, CVE-2026-141132, CVE-2026-141133, CVE-2026-141135 and CVE-2026-141138) and Alpine `sqlite-libs` 3.54.1-r0 (CVE-2026-119373, CVE-2026-119374, CVE-2026-119379 and seven lower-severity SQLite CVEs).
- [BUGFIX] `settings.api.apiAclBootstrapFile` now works: the ConfigMap key is mounted as the file `/var/lib/bunkerweb/api_acl_bootstrap.json` and `API_ACL_BOOTSTRAP_FILE` points to it. Before, the path was a directory and the variable held the ConfigMap name, so the API created none of your ACL users: re-check them after upgrading. Another key name goes in the new `settings.api.apiAclBootstrapKey`; edits reach the API after a pod restart (`subPath`). If you worked around the old mount with an `api.extraEnvs` entry `API_ACL_BOOTSTRAP_FILE=/var/lib/bunkerweb/api_acl_bootstrap.json/<key>`, remove it and set `apiAclBootstrapKey` to `<key>` before upgrading: it still wins but now points inside a file, so the API skips ACL bootstrap. Remove any post-renderer or Kustomize mount at that path.
- [DOCS] An `apiAclBootstrapFile` without a token or user/pass needs an `"admin": true` user in the file, or the API exits at start and the pod crash-loops; the chart cannot read the ConfigMap, so the install guard accepts the setting alone. The guard message, install notes and `values.yaml` now say so, with a bcrypt `password_hash` example.
- [FEATURE] New `settings.ui` keys, empty by default (nothing rendered): `loginThrottle` (`yes`/`no` or a boolean), `loginMaxAttempts`, `loginWindowMinutes`, `loginLockoutMinutes` and `proxyNumbers` (the 1.6.18 UI login lock). Set `proxyNumbers` to `0` when users reach the UI directly (`kubectl port-forward`), or higher behind more trusted proxies, or the lock hits the proxy IP. `ui.extraEnvs` still wins.
- [BUGFIX] With `ui.logs.enabled`, UI startup lines now reach `bw-ui.log`: the UI sends to its sidecar on `127.0.0.1:514`, since the Service has no endpoint until the pod is Ready. Drop any `LOG_SYSLOG_ADDRESS` workaround from `ui.extraEnvs` (it still wins if kept). An explicit `ui.logs.syslogAddress` still applies everywhere.

## v1.5.0 - 2026/12/07

App version: `1.6.19`.

- [SECURITY] **Breaking for MCP clients:** `bunkerweb-mcp` 0.8.0 refuses to start without a token, and checks it as `Authorization: Bearer` on `/mcp/`, `/rpc` and `/ws` (`/tools`, `/health`, `/ready` and `/metrics` stay public). The chart now generates it in the Secret `<fullname>-mcp-websocket-token` (`mcp.secrets.generateWebsocketToken`, on by default, kept on upgrade and uninstall), unless one is set, in this order: a `BUNKERWEB_WEBSOCKET_TOKEN` entry in `mcp.extraEnvs`, `mcp.secrets.websocketToken`, then the `websocket-token` key of `mcp.secrets.existingSecret`. An inline token next to `existingSecret` goes into its own Secret `<fullname>-mcp-websocket-token-inline`, and changing it rolls the MCP pod. MCP clients must now send the token: read it with the command in the install notes (or the `values.yaml` comment). To opt out, set `MCP_READ_ONLY=true` or `MCP_ALLOW_UNAUTHENTICATED=true` through `mcp.extraEnvs` and `mcp.secrets.generateWebsocketToken=false`. GitOps (`helm template`, Argo CD) cannot see the stored Secret: use `generateWebsocketToken: false` with `existingSecret`.
- [FEATURE] `mcp.extraEnvs`, `mcp.volumes` and `mcp.volumeMounts` add environment variables, volumes and mounts to the MCP Deployment, for example `MCP_READ_ONLY=true`, or a read-only log mount with `BUNKERWEB_LOGS_PATH`.
- [BUGFIX] With `bunkerweb.hpa.enabled` and `hpa.targetKind` matching `bunkerweb.kind`, the Deployment or StatefulSet no longer sets `spec.replicas`, so `helm upgrade` and GitOps syncs stop resetting the HPA's count, and the PodDisruptionBudget follows `hpa.minReplicas` (#150). The first `helm upgrade` from chart 1.4.0 (or when you first enable the HPA) removes `spec.replicas` from the live workload, which Kubernetes resets to 1. The HPA restores `hpa.minReplicas` within about 15 seconds, without waiting for `scaleUp` stabilization, but only to `minReplicas`, and pods need time to start. To avoid the dip, set `bunkerweb.hpa.minReplicas` to your current replica count for that upgrade and lower it afterwards, or upgrade at low traffic.
- [BUGFIX] `mcp.secrets.websocketToken` set alone now reaches the MCP container: the chart created the Secret but never imported it.
- [DEPS] upgrade to BunkerWeb 1.6.19. The scheduler migrates the database on first start and a 1.6.18 scheduler then refuses it: back up the database before upgrading, and restore that backup if you roll back to chart 1.4.0.
- [DEPS] `mcp.tag` now defaults to `0.8.0` (was `0.1.0`). Set `mcp.tag` to keep the old image.
- [SECURITY] upstream: NGINX 1.30.8 (CVE-2026-132779 and others), libinjection 4.0.3 (a tab or carriage return inside `javascript:` evaded `@detectXSS`, so the CRS XSS rules), Alpine `openssl`, `busybox`, `libxml2` and `libexpat` fixes, secret setting values hidden from UI and API users without write rights, and Let's Encrypt DNS credentials limited to admins. Upgrade to get them.
- [DOCS] upstream: `BISCUIT_PRIVATE_KEY` and `BISCUIT_PUBLIC_KEY` now replace the stored key files, so issued API tokens stop working if yours differ. An `apiAclBootstrapFile` entry set to `false` now revokes the permission, `"admin": false` removes the admin flag, and a value that is not a JSON boolean (`"admin": "false"` was read as true in 1.6.18) is ignored: check the file and the stored rights.
- [DOCS] upstream: the Web UI now honours `settings.redis.redisSslVerify` (upstream default `no`) for all its Redis TLS connections, as the WAF does. To keep verification, set it to `yes` before upgrading and make sure the UI trusts the issuing CA.
- [DOCS] upstream mTLS (no chart section, set through `extraEnvs`): plain HTTP requests mTLS should protect are redirected to HTTPS (`MTLS_HTTP_POLICY=allow` restores the old behavior), a whitelisted client now needs a client certificate where mTLS requires one (`PLUGINS_ORDER_ACCESS=ssl whitelist mtls` restores the old order), and a missing or invalid certificate no longer counts toward Bad Behavior bans (`MTLS_COUNT_BAD_BEHAVIOR=yes` counts it again).
- [BUGFIX] upstream: the controller no longer loops on an expired Kubernetes watch, and a scheduler that restarts without its plugin files (stateless pod) no longer deletes the jobs and cache of external and PRO plugins.
- [FEATURE] New 1.6.19 settings: `scheduler.features.global.dnsFailureCacheTime`, `antibot.antibotAltchaFrontendUrl` / `antibotAltchaBackendUrl` / `antibotAltchaSitekey` (self-hosted ALTCHA challenge, `useAntibot: altcha`; inject `ANTIBOT_ALTCHA_SECRET` from a Secret through `scheduler.extraEnvs`).
- [CI] `.github/workflows/mcp-tag.yml` opens a pull request each week when `bunkerity/bunkerweb-mcp` has a newer release on Docker Hub.

## v1.4.0 - 2026/11/20

App version: `1.6.18`.

- [DEPS] upgrade to BunkerWeb 1.6.18. The scheduler migrates the database on first start and a 1.6.17 scheduler then refuses it: back up the database before upgrading, and restore that backup if you roll back to chart 1.3.1.
- [SECURITY] upstream: NGINX 1.30.7 (nine CVEs, HTTP/2 and HTTP/3), a stored XSS in the Web UI bulk-action modals, `API_DOCS_URL` no longer exposes other API routes without authentication, multi-line file settings can no longer add other settings, the controller no longer logs secret values, and Alpine `openssl` and `libpq` fixes. Upgrade to get them.
- [FEATURE] New 1.6.18 settings: `scheduler.features.antibot.antibotIncludeUri`, `blacklist.blacklistUrlsRefreshInterval`, `whitelist.whitelistUrlsRefreshInterval`, `greylist.greylistUrlsRefreshInterval`, `compression.useZstd` / `zstdCompLevel` / `zstdMinLength` / `zstdTypes`, `bunkerNet.bunkernetFilterHeaders`, `crowdSec.crowdSecCacheSize` / `crowdSecMetadataCacheSize`, `modsecurity.modsecuritySecAuditLogFormat`.
- [DOCS] upstream: `antibotIgnoreUri` and `geoBlocking.countryIgnoreUri` now match the normalized request path, so re-check patterns written for the raw path. BunkerWeb's own ModSecurity rules move to IDs 9,800,000-9,809,999: update custom exclusions that name an old ID.
- [DOCS] upstream: the Data-Shield Critical preset in `blacklist.blacklistCommunityLists` now downloads the free Community Standard list; Critical became the paid Data-Shield Pro feed, served through a relay as the [blacklist docs](https://docs.bunkerweb.io/latest/features/#blacklist) describe. An enabled `settings.api.whitelist` whose non-empty `whitelistIps` holds no valid IP or CIDR now denies every API request (an empty list still skips the check): check your entries before upgrading.
- [DOCS] upstream: the Web UI locks a client IP or username for 15 minutes after five failed logins within 15 minutes; set `LOGIN_THROTTLE=no` through `ui.extraEnvs` to turn it off. It reads the client IP `PROXY_NUMBERS` forwarding hops back (default `1`, right when only BunkerWeb forwards to the UI): set it through `ui.extraEnvs` to the number of trusted forwarding proxies, or to `0` when users reach the UI directly, for example with `kubectl port-forward`.

## v1.3.1 - 2026/11/20

App version: `1.6.17`.

- [BUGFIX] `ui.logs.enabled` now configures scheduler NGINX syslog destinations and Python syslog logging on every worker kind; temporary logging `extraEnvs` overrides are no longer needed but can stay (see below). (Refs #142)
- [BUGFIX] An `extraEnvs` entry naming an env var the chart also sets (for example `SERVER_NAME`, `LOG_TYPES`) now replaces the chart's entry instead of rendering a duplicate, which could make `helm upgrade` fail on `$setElementOrder` or keep the chart's value instead of yours. A name repeated inside `extraEnvs` keeps its last entry, and on the scheduler, controller, UI and API `extraEnvs` now also win over the logging env. (Refs #147)
- [BUGFIX] An `extraEnvs` override that referenced the chart's value, such as `DNS_RESOLVERS: "$(DNS_RESOLVERS) 192.0.2.53"`, now stays literal: write the full value.
- [BUGFIX] `bunkerweb.pdb.minAvailable` renders alone (Kubernetes rejects both fields), and a `0` in `minAvailable` or `maxUnavailable` is honoured instead of falling back to `maxUnavailable: 1`.
- [FEATURE] `bunkerweb.strategy` sets the update strategy of the BunkerWeb Deployment (`bunkerweb.kind: Deployment`); the default `{}` keeps the Kubernetes defaults. (#145, #146, thanks @anthosz)
- **Upgrade step:** a release whose deployed manifest renders an env name twice in one container (an `extraEnvs` name the chart also sets, a name repeated inside `extraEnvs`, or the #142 logging workaround on an unreleased `dev` chart) loses that variable on the first `helm upgrade` to this version and runs pods without it until a second identical upgrade. Run the check in [Upgrading to 1.3.1](docs/README.md#upgrading-to-131) first; it reads the last deployed revision of the release. If it lists anything, follow that section's steps: pause the listed Deployments (`OnDelete` for a DaemonSet or StatefulSet), run `helm upgrade` twice without `--wait`, `--atomic` or `--force`, verify the variables, then restore the recorded update strategies and resume the Deployments, so Kubernetes rolls the pods itself (a workload recorded as `OnDelete` keeps its pods until you replace them).

## v1.3.0 - 2026/10/21

App version: `1.6.17`.

- [DEPS] upgrade to BunkerWeb 1.6.17.
- [SECURITY] upstream: NGINX 1.30.6 (five CVEs), a custom-config `rewrite` no longer skips the access checks (bans, lists, rate limit, antibot, ModSecurity), and the TLS ban check matches nginx's address for IPv4-mapped IPv6 clients. Upgrade to get them.
- [BUGFIX] A numeric `0` in a `scheduler.features` value (for example `databaseReadTimeout: 0`, `metricsRedisTtl: 0`) is rendered instead of dropped, so it no longer falls back to the upstream default.
- [FEATURE] `scheduler.enabled` (default `true`): set it to `false` to skip the scheduler Deployment when a scheduler in another release or cluster manages this release's workers. The value was previously not read. (#117, thanks @ReyhZhao)
- [FEATURE] New 1.6.17 settings: `scheduler.features.databasePool.databaseConnectTimeout` and `databaseReadTimeout` (bound database calls, so a vanished database no longer blocks the scheduler, UI or API), `scheduler.features.badBehavior.badBehaviorReportMaxEvents` and `badBehaviorReportMaxStringSize` (bound ban evidence stored in Redis).

## v1.2.0 - 2026/10/15

App version: `1.6.16`.

- [DEPS] upgrade to BunkerWeb 1.6.16.
- [BUGFIX] Worker pods no longer drop out of the Service on each reload: on 1.6.15, `/healthz` answered `loading` during a reload, failing the strict readiness probe on every pod at once. If you pin `bunkerweb.tag: 1.6.15`, drop `ok` from `bunkerweb.readinessProbe.exec.command`. (Refs #97)
- [BUGFIX] New `bunkerweb.startupProbe` (`healthcheck.sh ok`, up to 15 minutes, then the kubelet restarts the container) keeps a starting or restarted worker out of the Service until it holds its configuration. `bunkerweb.readinessProbe.initialDelaySeconds` goes from `30` to `0`. (Refs #97)
- [BUGFIX] `settings.kubernetes.skipForeignClasses` (default `true`, BunkerWeb 1.6.16+): the controller ignores Ingresses and Gateways whose class belongs to another controller.
- [FEATURE] `settings.kubernetes.gatewayClass` sets `KUBERNETES_GATEWAY_CLASS`.
- [BUGFIX] The UI, API, MCP and Grafana Ingresses default their `ingressClassName` to `ingressClass.name`.
- [FEATURE] `rbac`: the ClusterRole can read `ingressclasses`, which `settings.kubernetes.skipForeignClasses` needs.
- [FEATURE] New 1.6.16 settings: `scheduler.features.global.bansTlsDropReasons`, `scheduler.features.antibot.antibotJavascriptDifficulty` and `scheduler.features.crowdSec.crowdSecBanRefresh`.
- [FEATURE] `settings.redis.redisClusterNodes` (`REDIS_CLUSTER_NODES`): Redis Cluster seed nodes. It needs `redis.enabled: false` and excludes Sentinel; switching to cluster mode starts from an empty keyspace.
- [CI] `dev.yml`: the checkout step no longer persists credentials.

## v1.1.0 - 2026/09/21

App version: `1.6.15`.

- [DEPS] upgrade to BunkerWeb 1.6.15.
- [SECURITY] the worker's instance API on port 5000 is no longer reachable without a credential (GHSA-xcv3-gjwr-rwxw). An empty `API_TOKEN` means no authentication at all upstream, and the chart set it on no component: any pod inside `settings.misc.apiWhitelistIp`, which covers the whole RFC1918 span by default, could upload an NGINX tree through `POST /confs` and activate it with `POST /reload`, which is code execution as `nginx`. New `settings.apiToken` resolves one cluster-wide token from your `existingSecret` (key `api-token`), an inline value, the legacy `settings.api.useBearerToken` pair, or, when none is given, a generated 48-character token kept in a `<release>-api-token` Secret that upgrades reuse. It reaches the worker, scheduler, Web UI, API and MCP; the controller never calls the instance API and is left alone. **That token is also the API's admin override bearer while `api.enabled` is true, so treat it as an admin credential.** Set `settings.apiToken.generate: false` with your own Secret if you render manifests with `helm template` in a GitOps pipeline, where a generated value is not reproducible. The upstream fix for the same advisory ships in BunkerWeb 1.6.15.
- [FEATURE] `networkPolicy.ingress`: the policy is no longer egress only. When `networkPolicy.enabled` is true it now also restricts ingress to the worker pods: `allowWeb` keeps 8080/8443 open, every port in `apiPorts` (`5000` and `5443`, the HTTP and HTTPS listeners) is admitted only from the scheduler, Web UI and API pods, and `allowMetrics` admits the metrics port from this chart's Prometheus pods plus anything in `metricsFrom`, or from everywhere with `metricsAllowAll`. With no peer to admit the metrics rule is omitted rather than rendered with an empty `from`, which a NetworkPolicy reads as every source. Any other listener you enable, a stream service on `LISTEN_STREAM_PORT` for instance, goes in `networkPolicy.ingress.extraRules`. Enforcement needs a CNI that implements NetworkPolicy; the token is the layer that holds regardless.
- [SECURITY] upstream: a value rendered into an NGINX directive by the `reverseproxy` and `grpc` plugins is rejected when it carries a character that terminates or escapes the directive, so an upstream, header or include value can no longer inject configuration (shipped defaults are unaffected); a folder cache or Let's Encrypt import is verified link by link, so a chain of relative symlinks can no longer write outside the cache directory; `PATCH /configs` needs `config_update` on the destination service; `cache_delete` can no longer trigger another plugin's jobs; the Web UI escapes user data in flash messages, settings editors and session details; the ASN and country MMDB downloads are checked against the published checksums; ModSecurity rejects the RFC 2231 `filename*` parameter in multipart parts; `USE_WHITELIST=no` no longer lifts an active ban. Also NGINX 1.30.5 (CVE-2026-90439, HTTP/3 buffer overflow) and CrowdSec 1.8.0 in the all-in-one image.
- [FEATURE] `scheduler.features`: header-based list and ignore criteria, new in 1.6.15, are exposed on the six plugins that gained them - `antibot.antibotIgnoreHeaderName` / `Value`, `blacklist.blacklistHeaderName` / `Value` and the matching `blacklistIgnoreHeader*`, `whitelist.whitelistHeaderName` / `Value`, `greylist.greylistHeaderName` / `Value`, `geoBlocking.countryIgnoreHeaderName` / `Value`, `dnsbl.dnsblIgnoreHeaderName` / `Value`. The value is a PCRE regex, empty matching on the header name alone. **Any client can send the header**, so treat the value as a shared secret between your edge and BunkerWeb; inject it from a Secret through `scheduler.extraEnvs` if you do not want it in `values.yaml`.
- [FEATURE] `scheduler.features.reverseProxy`, `scheduler.features.grpc`: present a client certificate to the upstream for mutual TLS and pin the upstream CRL, TLS versions and ciphers - `reverseProxySslCert` / `Data`, `reverseProxySslKey` / `Data`, `reverseProxySslCertPriority`, `reverseProxySslCrl` / `Data`, `reverseProxySslProtocols`, `reverseProxySslCiphers`, plus `reverseProxySslTrustedCertificateData` / `Priority` (previously reachable only through `scheduler.extraEnvs`) and `reverseProxyMaxClientSize` for a per-location body limit. The `grpc` section gains the same family plus `grpcSslVerify` / `VerifyDepth` / `TrustedCertificate*`, matching the reverse proxy for the first time. The `*Data` keys take base64 or plaintext PEM and only apply with the matching `*Priority: "data"`, which is the usual Kubernetes case - no file to mount on the scheduler pod. The deeper gRPC NGINX knobs added in 1.6.15 (`GRPC_AUTH_REQUEST*`, `GRPC_BUFFER_SIZE`, `GRPC_HEADERS_CLIENT`, `GRPC_PASS_HEADERS`, `GRPC_IGNORE_HEADERS`, `GRPC_UNDERSCORES_IN_HEADERS`) stay unexposed, as their reverse-proxy counterparts always have been; reach them via `scheduler.extraEnvs`.
- [FEATURE] `scheduler.features.modsecurity`: audit logging is exposed - `modsecuritySecAuditEngine`, `modsecuritySecAuditLog`, and the Concurrent writer added in 1.6.15 (`modsecuritySecAuditLogType`, `modsecuritySecAuditLogStorageDir`). Serial locks one file, so on more than one replica give each pod its own path; Concurrent writes one file per transaction into a directory that must already exist and be writable on every BunkerWeb pod - mount it via `bunkerweb.volumes` / `bunkerweb.volumeMounts`, an `emptyDir` is enough for local inspection. The audit log path must end in `.log`.
- [FEATURE] `scheduler.features.crowdSec`: `crowdSecManagementLogin` / `crowdSecManagementPassword` register the dedicated management machine that 1.6.15 uses to investigate alerts and remove decisions from the Web UI. This is not the bouncer key: `settings.existingSecret` sources the password from the optional key `crowdsec-management-password`. Leave both empty for a read-only bouncer.
- [FEATURE] `scheduler.features.sessions.sessionsRevocationMemorySize` (`SESSIONS_REVOCATION_MEMORY_SIZE`, default `16m`) sizes the per-instance store of revoked session identifiers.
- [FEATURE] `service.loadBalancerIP`: bind the external Service to a floating IP when `service.type` is `LoadBalancer`. Empty by default, which leaves the assignment to the cloud provider. (#108, thanks @OdyX)
- [BUGFIX] `settings.misc.dnsResolvers` defaults to `kube-dns.kube-system.svc.cluster.local` instead of `coredns.kube-system.svc.cluster.local`. The cluster DNS Service is named `kube-dns` on kubeadm, k3s, EKS, GKE and AKS even where CoreDNS is the implementation, so the old default resolved to nothing and every DNS-dependent feature (DNSBL, reverse DNS checks, runtime resolution of reverse-proxy upstream names) silently failed unless the value was overridden. Upstream fixed the same value in its own manifests (Refs #2524). Override it if your cluster really does expose a `coredns` Service.
- [BUGFIX] `controller.resources`: the controller deployment now renders it. `values.yaml` documents the key as a commented example and the template never read it, so the controller pod ran with no requests or limits whatever you set. (#107, thanks @OdyX)
- [DOCS] upstream `REDIS_KEEPALIVE_POOL` now defaults to `64` per NGINX worker instead of `10`. With the chart's bundled Redis, size `maxclients` in `redis.config.file` from `WORKER_PROCESSES x 64 x instances` before scaling `bunkerweb.replicas` up; the default config file sets no `maxclients`, so Redis uses its own 10000.
- [DOCS] upstream `UI_USE_REDIS=no` takes the Web UI off Redis on its own, where `settings.redis.useRedis: "no"` also stops sharing bans and reports between instances. The chart does not expose it; set it through `ui.extraEnvs`.
- [DOCS] upstream: `/healthz` answers `loading` while an instance is loading or reloading instead of always `ok`, so the chart's readiness probe no longer marks a configuration-less pod Ready; on Kubernetes the scheduler now pushes to a running pod that is not Ready yet, which is what unblocks that probe. A `letsencrypt` wildcard fix re-issues certificates for affected services on first start after the upgrade.

## v1.0.26 - 2026/08/24

App version: `1.6.14`.

- [DEPS] upgrade to BunkerWeb 1.6.14.
- [SECURITY] upstream: `X-SSL-*` request headers from clients are stripped before reaching an upstream (spoofable `X-SSL-Client-Verify: SUCCESS` with mTLS header forwarding off, or on any PHP-FPM service); UI session revocations are stored in Redis instead of a file outside the persistent volume, so they survive pod recreation and reach every replica; the year-long "remember me" token is removed (raise `settings.ui.sessionLifetimeHours` / `sessionAbsoluteHours` instead); TOTP codes can no longer be replayed; API config pushes no longer empty the target directory on a live instance mid-copy; Biscuit tokens with appended blocks are rejected; the database password is no longer logged on a malformed `DATABASE_URI`. Also OWASP CRS (GHSA-6jp8-c2w2-x7wr, GHSA-f5qm-3h4p-8qhg), Mbed TLS 4.2.0, and Alpine `python3` 3.14.7-r0 (CVE-2026-7210).
- [FEATURE] `mariadb`: new `mariadb.securityContext` — pod-level security context, needed to set `fsGroup` when running a non-root MariaDB image. (#94, thanks @martinbfrey)
- [FEATURE] `scheduler.features.metrics`: new `metricsRedisTtl` (`METRICS_REDIS_TTL`) — TTL in seconds for metrics keys in Redis (default `2592000`; `0` keeps them permanent), refreshed on every sync so abandoned metrics stay evictable under `volatile-lru`.
- [BUGFIX] upstream `scheduler`: pod restarts no longer strand an instance on its loading configuration (stale `.bw-applied` marker), the initial push waits for the instance to answer, and the job environment is refreshed on reload — a DNS-01 service created in the web UI previously needed a container restart to get its certificate.
- [BUGFIX] upstream `core`: an empty setting no longer renders an argument-less directive (`gzip_proxied ;`) that NGINX refuses to start on, and deleting a plugin cache entry no longer wipes that plugin's cache directory (which destroyed Let's Encrypt ACME accounts and live certificate links).
- [DOCS] `MTLS_CA_CERTIFICATE_DATA` / `MTLS_CRL_DATA` (new in 1.6.14) supply the client CA bundle and CRL inline as base64 or PEM instead of a path every instance must read — the usual Kubernetes case. As in v1.0.23, the chart does not expose the `mtls` plugin; reach these via `scheduler.extraEnvs`.
- [DOCS] upstream: `CROWDSEC_*` settings are now `multisite` (the chart's `scheduler.features.crowdSec` keys still apply globally); `KEEP_CONFIG_ON_RESTART` is no longer a setting — set it via `bunkerweb.extraEnvs`; `QUERY` is allowed by default in `ALLOWED_METHODS`.

## v1.0.25 - 2026/07/17

App version: `1.6.13` (unchanged).

- [FEATURE] `scheduler`: when `settings.existingSecret` is set, the PRO license key and the optional feature secrets are now sourced from it (keys `pro-license-key`, `zerossl-api-key`, `custom-ssl-key`, `sessions-secret`, `auth-basic-password`, `darkvisitors-token`, `crowdsec-api-key`; all optional, taking precedence over their plain values.yaml equivalents). (#84 for the PRO license key, thanks @anthosz)
- [BUGFIX] `scheduler.features`: `redirect.redirectToStatusCode` and `php.remotephpPath` now render their env vars (`REDIRECT_TO_STATUS_CODE`, `REMOTE_PHP_PATH`) — in all earlier chart versions both were silently ignored due to template guard bugs.
- [CI] internal template refactor (`_helpers.tpl` consolidation) and streamlined dev/prod release workflows.
- [CI] GitHub Actions bumps: `actions/checkout` 7.0.0, `azure/setup-helm` 5.0.1, `softprops/action-gh-release` 3.0.2.
- [DOCS] `values.yaml`: note that the `pro-license-key` key in `existingSecret` is optional for non-PRO deployments.

## v1.0.24 - 2026/07/17

App version: `1.6.13`.

- [DEPS] upgrade to BunkerWeb 1.6.13.
- [SECURITY] upstream: NGINX 1.30.4 (CVE-2026-42533, CVE-2026-60005, CVE-2026-56434); fixes for rDNS spoof block bypass (GHSA-q54j-5484-pvjm), ACME challenge token path traversal (GHSA-79fm-4xj6-pp5g), instances destination validation (GHSA-rwch-jhxx-cx5f), and TOTP recovery-code rotation enforcement (GHSA-j63f-j59c-q626).
- [FEATURE] `scheduler.features.rateLimit`: new `useLimitReqGlobal` / `limitReqGlobalRate` (`USE_LIMIT_REQ_GLOBAL`, `LIMIT_REQ_GLOBAL_RATE`) — cap the aggregate request rate for a whole service across all clients and URLs.
- [FEATURE] `scheduler.features.geoBlocking`: new `countryIgnoreUri` (`COUNTRY_IGNORE_URI`) — PCRE URI patterns excluded from country checks.
- [FEATURE] `scheduler.features.antibot`: new `antibotSuccessUri` (`ANTIBOT_SUCCESS_URI`) — fixed URI to redirect clients to after solving a challenge.
- [DOCS] upstream fix: `KEEP_UPSTREAM_HEADERS` now preserves `Content-Security-Policy-Report-Only`.

## v1.0.23 - 2026/07/10

App version: `1.6.12`.

- [DEPS] upgrade to BunkerWeb 1.6.12.
- [SECURITY] `api`: new `settings.api.allowedHosts` (`API_ALLOWED_HOSTS`) — an opt-in `Host` header allowlist (space- or comma-separated, wildcards like `*.example.com`). Empty disables the check.
- [SECURITY] `ui`: new `settings.ui.allowedHosts` (`UI_ALLOWED_HOSTS`) — the same opt-in `Host` header allowlist for the web UI.
- [FEATURE] `scheduler.features.reverseProxy`: verify the upstream HTTPS certificate with the new `reverseProxySslVerify`, `reverseProxySslVerifyDepth` and `reverseProxySslTrustedCertificate` keys ([bunkerity/bunkerweb#574](https://github.com/bunkerity/bunkerweb/issues/574)). The CA must exist on the scheduler pod — mount it via `scheduler.volumes` / `scheduler.volumeMounts`. To supply it inline instead, set `REVERSE_PROXY_SSL_TRUSTED_CERTIFICATE_DATA` and `REVERSE_PROXY_SSL_TRUSTED_CERTIFICATE_PRIORITY=data` via `scheduler.extraEnvs`.
- [FEATURE] `scheduler`: new `scheduler.maxWorkers` (`SCHEDULER_MAX_WORKERS`) caps the job-executor thread pool to bound database pool pressure on shared MariaDB/MySQL/PostgreSQL.
- [FEATURE] `controller`: new `controller.settingsRecheckInterval` (`AUTOCONF_SETTINGS_RECHECK_INTERVAL`) re-applies service labels when the set of valid settings changes (a PRO license installing PRO plugins, an external plugin being added). Defaults to upstream's `300`s; `0` disables.
- [DOCS] `MTLS_URL` (new in BunkerWeb 1.6.12) is reachable via `scheduler.extraEnvs`; the chart does not expose the `mtls` plugin.
- [DOCS] `ANTIBOT_IGNORE_URI` patterns now match the full request URI including the query string (upstream behavior change in 1.6.12).

## v1.0.22 - 2026/07/10

App version: `1.6.11`.

- [FEATURE] `scheduler`: expose `volumes`, `volumeMounts` and `initContainers` so custom plugins can be mounted. (#87)

## v1.0.21 - 2026/06/15

App version: `1.6.11`.

- [DEPS] upgrade to BunkerWeb 1.6.11.
- [FEATURE] `redis`: native Redis Sentinel support. New `settings.redis` keys `redisSentinelHosts`, `redisSentinelMaster`, `redisSentinelUsername`, `redisSentinelPassword`, plus `redisPort`, `redisDatabase`, `redisSsl`, `redisSslVerify`, and `redisTimeout`. These previously required `extraEnvs`, and on Kubernetes had to be set on `scheduler.extraEnvs` specifically (the scheduler is what configures the BunkerWeb instances) — a common source of confusion (reported via [bunkerity/bunkerweb#3639](https://github.com/bunkerity/bunkerweb/issues/3639)). `REDIS_HOST` is now omitted automatically when Sentinel hosts are set.
- [FEATURE] `existingSecret`: support the new `redis-sentinel-username` and `redis-sentinel-password` keys for Sentinel authentication.
- [DOCS] document Redis Sentinel configuration and the new `settings.redis` keys, and add a Redis Sentinel example (`examples/redis-sentinel.yaml`).
- [CI] add Dependabot configuration for GitHub Actions and pin workflow actions to commit SHAs.

## v1.0.20 - 2026/05/22

App version: `1.6.10`.

- [SECURITY] `api`: gate the ingress and HTTPRoute on `api.enabled`.
- [BUGFIX] `clusterrole`: add the missing `nodes` resource required by instance discovery.
- [BUGFIX] `mariadb`: use `mariadb.resources` instead of `ui.resources`.
- [FEATURE] `controller`: add the `BUNKERWEB_NAMESPACE` environment variable so it can run outside the default `bunkerweb` namespace.
- [DOCS] document the `existingSecret` auth pattern, scope Redis/API upgrade notices to upgrades, fix `generate-docs.py` binding keys, and clarify that monitored namespaces are space-separated.
- [CI] add CodeRabbit integration configuration.
- [CONTRIBUTION] Thank you [anthosz](https://github.com/anthosz) for adding the missing `nodes` ClusterRole resource. (#71)
- [CONTRIBUTION] Thank you [vunguyen-it](https://github.com/vunguyen-it) for fixing the MariaDB deployment to use `mariadb.resources`. (#68)
- [CONTRIBUTION] Thank you [scs-zke](https://github.com/scs-zke) for the namespace documentation fix. (#72)

## v1.0.19 - 2026/05/22

App version: `1.6.10`.

- [SECURITY] `api`: disabled by default and guarded against unauthenticated startup.

## v1.0.18 - 2026/05/22

App version: `1.6.10`.

- [FEATURE] `controller`: add volume support so `sslCaCert` can mount a CA bundle.
- [FEATURE] `redis`: align defaults to 1.6.10 best practices (`volatile-lru` eviction, `redis:8-alpine` image).

## v1.0.17 - 2026/05/21

App version: `1.6.10`.

- [DEPS] upgrade to BunkerWeb 1.6.10: session lifetimes, additional Kubernetes controller knobs, per-backend reverse-proxy controls, request-body limits, and LRU bounds.

## v1.0.16 - 2026/03/23

App version: `1.6.9`.

- [BUGFIX] `mcp`: disable MCP by default and fix the API URL and version handling.
- [FEATURE] `redis`: enable `useConfig`.

## v1.0.15 - 2026/03/13

App version: `1.6.9`.

- [DEPS] upgrade to BunkerWeb 1.6.9: gRPC, database connection pool, NGINX timeouts, ZeroSSL, stream mode, and RBAC support.
- [FEATURE] add experimental MCP support.
- [BUGFIX] make NodePorts adjustable and allow specifying the service used for IP discovery.
- [CONTRIBUTION] Thank you [setiseta](https://github.com/setiseta) for making NodePorts adjustable and letting the IP-discovery service be specified. (#62)

## v1.0.14 - 2026/02/25

App version: `1.6.8`.

- [FEATURE] set `KUBERNETES_REVERSE_PROXY_SUFFIX_START` on the controller to avoid UI/API template clashes.
- [BUGFIX] update readiness/liveness probes.

## v1.0.13 - 2026/02/04

App version: `1.6.8`.

- [DEPS] upgrade to BunkerWeb 1.6.8.
- [FEATURE] experimental Gateway API implementation (disabled by default).
- [FEATURE] add a logrotate cronjob and apply Redis settings directly to BunkerWeb.
- [CONTRIBUTION] Thank you [rayshoo](https://github.com/rayshoo) for the logrotate cronjob, log-cleanup script, and service-logging examples. (#57)

## v1.0.12 - 2026/01/12

App version: `1.6.7`.

- [DEPS] upgrade to BunkerWeb 1.6.7.
- [FEATURE] add the external API component and expose the BunkerWeb API from the StatefulSet.
- [BUGFIX] update image names to comply with Kubernetes v1.34 short-name enforcement.

## v1.0.11 - 2025/12/01

App version: `1.6.6`.

- [FEATURE] add an integrated log-forwarding system with a syslog sidecar.

## v1.0.10 - 2025/11/26

App version: `1.6.6`.

- [DEPS] upgrade to BunkerWeb 1.6.6.

## v1.0.9 - 2025/11/18

App version: `1.6.5`.

- [BUGFIX] fix a wrong condition on the BunkerWeb `enabled` parameter.

## v1.0.8 - 2025/11/18

App version: `1.6.5`.

- [FEATURE] add an enable/disable toggle for BunkerWeb to support sidecar use cases.
- [CONTRIBUTION] Thank you [fca44](https://github.com/fca44) for fixing the missing mapping for the controller `extraEnvs` variable. (#39)

## v1.0.7 - 2025/10/28

App version: `1.6.5`.

- [FEATURE] add HorizontalPodAutoscaler scaling behavior and Kubernetes ignore annotations.

## v1.0.6 - 2025/10/10

App version: `1.6.5`.

- [FEATURE] add HorizontalPodAutoscaler support, a headless service option, and MariaDB custom args.
- [CONTRIBUTION] Thank you [hkraal](https://github.com/hkraal) for exposing port 5000 for the BunkerWeb API. (#37)

## v1.0.5 - 2025/10/07

App version: `1.6.5`.

- [DEPS] upgrade to BunkerWeb 1.6.5.
- [FEATURE] add a Grafana ingress.

## v1.0.4 - 2025/09/09

App version: `1.6.4`.

- [FEATURE] allow mounting custom volumes in BunkerWeb.
- [BUGFIX] fix the PodDisruptionBudget.
- [CI] add the chart validation script and CI.

## v1.0.3 - 2025/09/03

App version: `1.6.4`.

- [FEATURE] add RBAC ingress/status rights and namespace/external-service environment variables for the controller.
- [FEATURE] make Redis persistent and connect using the service's full domain name.
- [CONTRIBUTION] Thank you [OLED1](https://github.com/OLED1) for making Redis persistent and connecting via the service's full domain name. (#29)
- [CONTRIBUTION] Thank you [fca44](https://github.com/fca44) for the controller RBAC ingress/status rights and namespace/external-service environment variables. (#32)
- [CONTRIBUTION] Thank you [makavity](https://github.com/makavity) for fixing the scheduler liveness/readiness probes. (#31)
- [CONTRIBUTION] Thank you [cjprinse](https://github.com/cjprinse) for the MariaDB indentation fix. (#27)

## v1.0.2 - 2025/09/02

App version: `1.6.4`.

- [DEPS] upgrade to BunkerWeb 1.6.4.
- [FEATURE] refine the intra-namespace network policy.

## v1.0.1 - 2025/07/15

App version: `1.6.2`.

- [BUGFIX] fix scheduler probes and Redis host resolution.

## v1.0.0 - 2025/07/04

App version: `1.6.2`.

- [FEATURE] first `1.0.x` chart release.
- [FEATURE] add the StatefulSet kind for BunkerWeb (Deployment and DaemonSet already supported).
- [FEATURE] add liveness/readiness probes and a network policy.

## v0.1.0 - 2025/06/06

App version: `1.6.1`.

- [FEATURE] add the Prometheus + Grafana monitoring stack with Loki/Promtail log aggregation.
- [FEATURE] add the Deployment kind option, optional controller, and custom `BUNKERWEB_INSTANCES`.
- [FEATURE] add optional Redis configuration, topology spread constraints, and per-component resources.

## v0.0.7 - 2025/03/13

App version: `1.6.1`.

- [DEPS] upgrade to BunkerWeb 1.6.1.
- [FEATURE] add custom args to MariaDB.

## v0.0.6 - 2025/03/11

App version: `1.6.0`.

- [BUGFIX] only set `externalTrafficPolicy` when the service is `NodePort` or `LoadBalancer`.

## v0.0.5 - 2025/02/13

App version: `1.6.0`.

- [FEATURE] first stable release: DaemonSet deployment of BunkerWeb with scheduler, controller, UI, MariaDB, and Redis.
- [FEATURE] `existingSecret` support for sensitive values; optional ingress for the web UI.
- [CI] dev/prod pipelines that package the chart and publish it to the BunkerWeb Helm repository.

## v0.0.1 - 2025/01/27

App version: `1.6.0-rc`.

- [FEATURE] initial development releases (`0.0.1`–`0.0.4`, iterating on the BunkerWeb `1.6.0-rc` series): core chart templates, BunkerWeb/scheduler/controller/UI/MariaDB/Redis components, and the groundwork for `existingSecret`-based credentials.
