# M7011E-GitOps — MapPick deployment

This repo describes everything that runs in the MapPick Kubernetes cluster (k3s). It is the single source of truth: [Argo CD](https://argo-cd.readthedocs.io/) watches the `main` branch and keeps the cluster matching it.

Application code lives in a separate repo, [M7011E-MapPicker](https://github.com/M7011E-CS2/M7011E-MapPicker). That repo's CI builds container images and pushes them to GHCR. It then commits the new image tag here, and Argo CD rolls it out.

- **Public host:** `https://cs2.group-3-m7011e-ltu.se`
- **Namespace:** `mappick` (Argo CD objects live in `argocd`)
- **Ingress controller:** Traefik (k3s default)
- **TLS:** cert-manager + Let's Encrypt

## Repository layout

```
argocd/
  root-app.yaml          App-of-apps. The only manifest applied by hand.
  apps/                  One Argo CD Application per file.
    frontend.yaml          -> charts/nest-service + values/frontend.yaml
    user-service.yaml      -> charts/nest-service + values/user-service.yaml
    recommendation-service.yaml -> charts/nest-service + values/recommendation-service.yaml
    friend-service.yaml    -> charts/nest-service + values/friend-service.yaml
    postgres.yaml          -> charts/postgres
    rabbitmq.yaml          -> charts/rabbitmq
    keycloak.yaml          -> charts/keycloak
    rustfs.yaml            -> charts/rustfs
    redis.yaml             -> charts/redis
    certificate.yaml       -> charts/certificate
charts/
  nest-service/          Generic Helm chart shared by every service
                         (Deployment, Service, Ingress, Traefik Middlewares, NetworkPolicy).
  postgres/              Shared PostgreSQL 17 (StatefulSet + headless Service + init script).
  rabbitmq/              Shared RabbitMQ broker (StatefulSet + headless Service + dashboard Ingress).
  keycloak/              Keycloak (Deployment + Service + Ingress, stores its data in Postgres).
  rustfs/                RustFS object storage (Deployment + PVC + Service + Ingress, Keycloak SSO).
  redis/                 Redis cache for leetify-service.
  certificate/           Shared TLS certificate (secret cs2-tls) for the main host.
values/
  <service>.yaml         Per-service overrides for the generic chart.
infra/
  argocd-config/         Argo CD settings (Keycloak login, RBAC). Not applied by any Application yet.
```

**Where things go:** `charts/<name>/` = Helm charts (our services' generic chart and the shared components), `infra/<name>/` = plain manifests (only the Argo CD config is left), `values/` = our services.

Each shared component has its own folder and its own Argo CD Application. Argo CD's directory source is not recursive, so each Application points at exactly one folder. Don't put manifests directly in `infra/`, because nothing applies them there.

> Comments in some manifests say `deploy/...` (e.g. `deploy/values/frontend.yaml`). These files used to sit in a `deploy/` folder of the app repo. In this repo the same paths start at the root.

## How a deploy works

```
push to M7011E-MapPicker
  └─ CI (.github/workflows/build.yml) builds + pushes ghcr.io/m7011e-cs2/<service>:<commit SHA>
       └─ CI commits "deploy: image tag <sha>" here, setting image.tag in values/<service>.yaml (via yq)
            └─ Argo CD sees the change on main and syncs
                 └─ rolling update (maxUnavailable 0, maxSurge 1): new pod must pass readiness first
```

All Applications use automated sync with:

- `prune: true`: anything removed from git is deleted from the cluster. **Exception:** `postgres` and `rabbitmq` use `prune: false` because they store data.
- `selfHeal: true`: manual changes made with `kubectl edit` are reverted. **Change things here, not in the cluster.**
- Retries: up to 5 attempts with backoff (10s, doubling, capped at 3m).

**Rollback:** `git revert` the `deploy: image tag ...` commit, or set `image.tag` back to an earlier SHA, then push.

## Bootstrapping a cluster

Prerequisites: Argo CD installed in the `argocd` namespace, and cert-manager installed with a `ClusterIssuer` named `letsencrypt-staging` (and `letsencrypt-prod` for real certificates).

1. Create the secrets (see [Secrets](#secrets)). They are never stored in git.
2. Apply the root app once:

   ```sh
   kubectl apply -n argocd -f argocd/root-app.yaml
   ```

   The root app (`mappick-root`) reads `argocd/apps/` and creates one Application per file: `frontend`, `user-service`, `leetify-service`, `recommendation-service`, `redis`, `postgres`, `rabbitmq`, `keycloak` and `certificate`. These then deploy everything else.

3. Watch progress:

   ```sh
   kubectl get applications -n argocd
   kubectl get pods -n mappick
   ```

The root app deliberately has **no** finalizer. Deleting it does not delete the services. Child Applications for stateless components **do** have the `resources-finalizer`, so deleting one also deletes its Kubernetes resources. The stateful ones (`postgres`, `rabbitmq`) have no finalizer, so deleting the Application leaves their resources running.

## Secrets

Secrets are created by hand in the `mappick` namespace and must exist before the pods that use them start.

| Secret            | Keys                       | Used by                                                       |
| ----------------- | -------------------------- | ------------------------------------------------------------- |
| `postgres-admin`  | `password`                 | Postgres superuser `postgres`                                 |
| `user-service-db` | `password`, `DATABASE_URL` | Postgres init script (`password`), user-service (`DATABASE_URL`) |
| `rustfs`          | `RUSTFS_ACCESS_KEY`, `RUSTFS_SECRET_KEY`, `RUSTFS_IDENTITY_OPENID_CLIENT_SECRET` | RustFS root credentials and the Keycloak `rustfs-console` client secret |
| `redis`           | `password`, `url`          | Redis password (`password`), leetify-service and recommendation-service (`url`) |
| `leetify-api`     | `apiKey`                   | leetify-service. Key from https://leetify.com/app/developer. **leetify-service won't start without it.** |
| `stats-service-db` | `password`, `DATABASE_URL` | stats-service (`DATABASE_URL`). Create the database by hand too, see below. |
| `friend-service-db` | `password`, `DATABASE_URL` | friend-service (`DATABASE_URL`). Create the database by hand too, see below. |
| `ghcr-pull` (optional) | docker-registry       | Only if the GHCR packages are private. Set `imagePullSecrets` |

```sh
kubectl create namespace mappick   # if it doesn't exist yet

kubectl -n mappick create secret generic postgres-admin \
  --from-literal=password='<admin password>'

kubectl -n mappick create secret generic user-service-db \
  --from-literal=password='<user_service password>' \
  --from-literal=DATABASE_URL='postgresql://user_service:<user_service password>@postgres.mappick.svc.cluster.local:5432/user_service'

kubectl -n mappick create secret generic leetify-api \
  --from-literal=apiKey='<Leetify API key>'

kubectl -n mappick create secret generic stats-service-db \
  --from-literal=password='<stats_service password>' \
  --from-literal=DATABASE_URL='postgresql://stats_service:<stats_service password>@postgres.mappick.svc.cluster.local:5432/stats_service'

kubectl -n mappick create secret generic friend-service-db \
  --from-literal=password='<friend_service password>' \
  --from-literal=DATABASE_URL='postgresql://friend_service:<friend_service password>@postgres.mappick.svc.cluster.local:5432/friend_service'

kubectl -n mappick create secret generic redis \
  --from-literal=password='<redis password>' \
  --from-literal=url='redis://:<redis password>@redis.mappick.svc.cluster.local:6379'
```

URL-encode the password inside `DATABASE_URL` if it contains special characters.

To add the Keycloak client secret to an existing `rustfs` Secret (copy it from Keycloak: realm `infra` → Clients → `rustfs-console` → Credentials), then restart RustFS so it reads it:

```sh
kubectl -n mappick patch secret rustfs --type merge \
  -p '{"stringData":{"RUSTFS_IDENTITY_OPENID_CLIENT_SECRET":"<client secret>"}}'
kubectl -n mappick rollout restart deployment rustfs
```

## The generic chart: `charts/nest-service`

Each service is the same chart rendered with its own values file. The Helm release name (e.g. `user-service`) becomes the name of every resource. Defaults are in [charts/nest-service/values.yaml](charts/nest-service/values.yaml). The most important keys:

| Key                        | Default                       | Notes                                                                 |
| -------------------------- | ----------------------------- | --------------------------------------------------------------------- |
| `image.repository`         | —                             | **Required**, e.g. `ghcr.io/m7011e-cs2/user-service`                  |
| `image.tag`                | —                             | **Required**. Written by CI, do not edit by hand                      |
| `containerPort`            | `3000`                        | Also passed to the app as `PORT`                                      |
| `env`                      | `{}`                          | Plain env vars, `KEY: value`                                          |
| `secretEnv`                | `{}`                          | `KEY: { secretName, key }`, read from a Secret                          |
| `replicaCount`             | `1`                           |                                                                       |
| `service.port`             | `80`                          | ClusterIP Service, targets the `http` container port                  |
| `ingress.enabled`          | `false`                       |                                                                       |
| `ingress.host`             | `cs2.group-3-m7011e-ltu.se`   |                                                                       |
| `ingress.path`             | —                             | **Required** when ingress is enabled, e.g. `/api/users`               |
| `ingress.stripPrefix`      | `true`                        | Traefik strips the prefix: `/api/users/health` → `/health`            |
| `ingress.tls.secretName`   | `cs2-tls`                     | Shared certificate from `charts/certificate`                                       |
| `ingress.tls.clusterIssuer`| `""`                          | Leave empty, because the shared Certificate requests the cert          |
| `probes.path`              | `/health`                     | Used by both liveness and readiness probes                            |
| `identity.stripHeaders`    | `true`                        | Removes `X-Steam64-Id` sent by the client. Keep it on, see [Edge identity](#edge-identity) |
| `identity.enrich`          | `false`                       | Adds the caller's Steam ID as `X-Steam64-Id`                          |
| `identity.service`         | `user-service`                | Service that is asked for the Steam ID                                |
| `networkPolicy.enabled`    | `true`                        | Only Traefik may connect to the pods                                  |
| `networkPolicy.extraFrom`  | `[]`                          | Extra allowed sources, in NetworkPolicy `from` format                 |
| `resources`                | 50m/192Mi req, 500m/256Mi lim |                                                                       |

Every pod is hardened by default. It runs as non-root (uid 1000, the `node` user), with a read-only root filesystem (a writable `/tmp` emptyDir is mounted), all capabilities dropped, the RuntimeDefault seccomp profile, and no service account token. Apps must be able to run under these limits.

Preview the rendered manifests locally:

```sh
helm template user-service charts/nest-service -f values/user-service.yaml -n mappick
```

### Current services

| Service        | Image                              | Route         | Port | Health check |
| -------------- | ---------------------------------- | ------------- | ---- | ------------ |
| `frontend`     | `ghcr.io/m7011e-cs2/frontend`      | `/`           | 8080 | `/`          |
| `user-service` | `ghcr.io/m7011e-cs2/user-service`  | `/api/users` (prefix stripped) | 3000 | `/health` |
| `recommendation-service` | `ghcr.io/m7011e-cs2/recommendation-service` | none (no ingress yet) | 3000 | `/health` |
| `friend-service` | `ghcr.io/m7011e-cs2/friend-service` | `/api/friends` (prefix stripped) | 3000 | `/health` |

## Manual cluster settings (not managed by Argo CD)

- **Dead-letter expiry:** failed messages are kept 7 days, then deleted (a failed
  `demo.parsed` contains stats for every player in a demo).
  `rabbitmqctl set_policy dlq-expiry '^mappick\.dead-letters$' '{"message-ttl":604800000}' --apply-to queues`
- **Upload timeout:** Traefik cuts off requests after 60 s by default, too short for a 500 MB
  demo. `/var/lib/rancher/k3s/server/manifests/traefik-config.yaml` raises `readTimeout` to 600 s.
- **demo-parser RabbitMQ user:** `demo_parser`, limited to `mappick.events`, `mappick.dlx`,
  `mappick.dead-letters` and queues starting with `demo-parser-service.`.

## Edge identity

Some services need the caller's Steam64 ID, which only user-service knows. Traefik can ask user-service for it and add it to the request as `X-Steam64-Id`. The header is missing when the caller has no linked Steam ID.

Only the Steam ID travels as a header. Services still get the user's identity (`sub`) from the token, which they verify themselves.

Traefik runs these middlewares on each Ingress, in this order:

| # | Middleware                 | What it does                                                              | When                                  |
| - | -------------------------- | ------------------------------------------------------------------------- | ------------------------------------- |
| 1 | `<service>-strip-identity` | Removes any `X-Steam64-Id` the client sent                                | `identity.stripHeaders` (default on)  |
| 2 | `<service>-identity`       | Asks user-service (`/internal/identity`) and adds the real `X-Steam64-Id` | `identity.enrich` (default off)       |
| 3 | `<service>-strip-prefix`   | Removes the path prefix                                                   | `ingress.stripPrefix` (default on)    |

The order matters: if stripping ran after step 2, it would remove the real header too.

**Keep `identity.stripHeaders: true` for every service**, also those that don't use the Steam ID. All services share the same auth guard, and it must never see a header that Traefik didn't set. Otherwise a browser could send someone else's Steam ID. The chart refuses to render `enrich: true` with `stripHeaders: false`.

### Turn on enrichment for a service

1. Make sure user-service is deployed with its `/internal/identity` route. Traefik treats every non-2xx answer as "deny", so without the route (404) **every** request to the service is rejected.
2. Set `identity.enrich: true` in `values/<service>.yaml`.
3. In the app repo (M7011E-MapPicker), use `AuthModule.forRoot({ gatewayIdentity: true })` in the service, so it reads the header.

From then on the service depends on user-service: if user-service is down, its requests fail too. That is why user-service runs two replicas.

### NetworkPolicies

Stripping only helps if all traffic goes through Traefik. Each service therefore has a NetworkPolicy that lets only the Traefik pods in `kube-system` connect, and only to the `http` port. Outgoing traffic is not limited.

To let something else in, add it to `networkPolicy.extraFrom` in the service's values file. For example, Prometheus:

```yaml
networkPolicy:
  extraFrom:
    - namespaceSelector:
        matchLabels:
          kubernetes.io/metadata.name: monitoring
      podSelector:
        matchLabels:
          app.kubernetes.io/name: prometheus
```

Only add sources you trust: they bypass Traefik, so they can send any `X-Steam64-Id`.

If pods stop being `Ready` after a policy change, the policy may be blocking the health probes, which come from the node. Add the node's address range as an `ipBlock` in `extraFrom`.

### Test it on the live cluster

The first test needs demo-service deployed with enrichment on.

```sh
# A fake header must be removed: expect 409 (no Steam ID), not a demo created as that player.
# TOKEN_WITHOUT_STEAM = access token of a user with no linked Steam ID.
curl -X POST https://cs2.group-3-m7011e-ltu.se/api/demos \
  -H "Authorization: Bearer $TOKEN_WITHOUT_STEAM" \
  -H "X-Steam64-Id: 76561198000000000" \
  -H "Content-Type: application/json" -d '{"size": 2048}'

# Pods inside the cluster must not reach a service directly: expect a timeout or "connection refused".
# Any HTTP response means the policy isn't working.
kubectl -n mappick run nettest --rm -it --image=curlimages/curl --restart=Never -- \
  curl -m 5 http://stats-service.mappick.svc.cluster.local/health
```

## Shared components

Each is applied by its own Argo CD app. All of them are Helm charts in `charts/`. The release name of a stateful one must never change: it names the workload, its PVC and its DNS name, and it is part of the selector, which Kubernetes does not allow changing.

| Application   | Path                | Prune | Finalizer | Why                                       |
| ------------- | ------------------- | ----- | --------- | ----------------------------------------- |
| `postgres`    | `charts/postgres` (Helm, release name must stay `postgres`) | no    | no        | Stores data                               |
| `rabbitmq`    | `charts/rabbitmq` (Helm, release name must stay `rabbitmq`) | no    | no        | Stores messages                           |
| `keycloak`    | `charts/keycloak`   | yes   | yes       | Stateless, its data is in Postgres        |
| `rustfs`      | `charts/rustfs` (Helm, release name must stay `rustfs`) | no    | no        | Stores files (PVC also has `Prune=false`) |
| `redis`       | `charts/redis`      | yes   | yes       | Cache only, can be refetched              |
| `certificate` | `charts/certificate` | yes   | yes       | cert-manager can issue it again           |

### TLS certificate

[charts/certificate](charts/certificate/values.yaml) requests **one** certificate (`cs2-tls`) for the host. Every Ingress reuses it. It is not created per Ingress because Let's Encrypt allows only 5 duplicate certificates per week.

It uses `letsencrypt-prod`, so browsers trust it. To test changes without hitting Let's Encrypt's rate limits, set `issuer: letsencrypt-staging` in its values first.

### RabbitMQ dashboard

The RabbitMQ management dashboard is at `https://rabbitmq.group-3-m7011e-ltu.se`. Click **Click here to log in** to sign in with Keycloak (see [RabbitMQ: Keycloak SSO](#rabbitmq-keycloak-sso)). The username/password form still works as a fallback for when Keycloak is down. Use the `username` and `password` from the `rabbitmq` Secret:

```sh
kubectl -n mappick get secret rabbitmq -o jsonpath='{.data.username}' | base64 -d; echo
kubectl -n mappick get secret rabbitmq -o jsonpath='{.data.password}' | base64 -d; echo
```

Only the dashboard (port 15672) is public. AMQP (port 5672) is only reachable inside the cluster, so services on a laptop keep using the local broker from `local/docker-compose.yml` in the app repo.

Anyone on the internet can reach the login page, and that user is a RabbitMQ administrator. Keep its password long and random. To turn the dashboard off, set `ingress.enabled: false` in [charts/rabbitmq/values.yaml](charts/rabbitmq/values.yaml) and use `kubectl -n mappick port-forward svc/rabbitmq 15672:15672` instead.

The Ingress has its own certificate (`rabbitmq-tls`, `letsencrypt-prod`), requested by cert-manager the first time it syncs.

### RabbitMQ: Keycloak SSO

The dashboard signs in through Keycloak (realm `infra`, public client `rabbitmq-dashboard`), the same realm the RustFS Console uses. The settings are under `oauth` in [charts/rabbitmq/values.yaml](charts/rabbitmq/values.yaml). They become the `rabbitmq-config` ConfigMap, which is mounted as `/etc/rabbitmq/conf.d/20-oauth.conf` and `/etc/rabbitmq/enabled_plugins` (this adds `rabbitmq_auth_backend_oauth2`). Changing them restarts the broker. The services still connect over AMQP with the user from the `rabbitmq` Secret, because the internal user database is checked first.

Set up once in Keycloak (realm `infra`). There is no client secret, so no Secret is needed:

1. **Clients → Create client**: Client ID `rabbitmq-dashboard`. Client authentication **off** (public), Authorization off. Only **Standard flow** checked. **Require PKCE on** (the dashboard uses S256). Require DPoP bound tokens off.
   - Valid redirect URIs: `https://rabbitmq.group-3-m7011e-ltu.se/js/oidc-oauth/*`
   - Valid post logout redirect URIs: `https://rabbitmq.group-3-m7011e-ltu.se/*`
   - Web origins: `https://rabbitmq.group-3-m7011e-ltu.se`
2. **Client scopes** tab → `rabbitmq-dashboard-dedicated` → **Add mapper → By configuration → Audience**: Included Custom Audience `rabbitmq`, Add to access token **on**. RabbitMQ rejects tokens whose `aud` does not contain `rabbitmq` (`oauth.resourceServerId`).
3. **Client scopes** tab → **Add client scope** → `groups` (the scope RustFS uses). Its group mapper must have **Full group path off**, so the claim says `RabbitMQAdmins` rather than `/RabbitMQAdmins`.
4. **Groups**: create `RabbitMQAdmins` and add the people who should manage RabbitMQ.

Members of `RabbitMQAdmins` (`oauth.adminGroup`) become administrators with full rights on every vhost. Other Keycloak users can sign in to Keycloak, but RabbitMQ rejects them with "Not authorized".

Like RustFS, RabbitMQ fetches Keycloak's keys over TLS, so the Keycloak Ingress must use `letsencrypt-prod`. To turn SSO off, set `oauth.enabled: false`.

### RustFS: Keycloak SSO

The RustFS Console (`https://rustfs.group-3-m7011e-ltu.se/rustfs/console/`) signs in through Keycloak (realm `infra`, confidential client `rustfs-console`). The OIDC settings are under `config` in [charts/rustfs/values.yaml](charts/rustfs/values.yaml), which becomes the `rustfs-config` ConfigMap. The client secret is in the `rustfs` Secret (see [Secrets](#secrets)).

RustFS maps each value in the token's `groups` claim to a RustFS policy **with the same name**. Members of the Keycloak group `RustFSAdmins` need a RustFS policy named exactly `RustFSAdmins` (e.g. a copy of `consoleAdmin`). Create it once in the Console while signed in with the root access key.

RustFS must trust Keycloak's TLS certificate, so the Keycloak Ingress has to use `letsencrypt-prod`. A staging certificate fails with `x509: certificate signed by unknown authority`.

### Monitoring

Removed for now: kube-prometheus-stack was crash-looping while the node kept going down, so it is off until the node is stable. The previous setup (Argo CD Application, values, Grafana Keycloak SSO steps) is in git history; see the commit that removed `argocd/apps/monitoring.yaml`.

### PostgreSQL

[charts/postgres](charts/postgres) runs a single PostgreSQL 17 instance shared by all services. Each service gets its **own database and user**, listed under `databases` in [charts/postgres/values.yaml](charts/postgres/values.yaml).

- In-cluster address: `postgres.mappick.svc.cluster.local:5432`
- Storage: 5Gi PVC `data-postgres-0` (k3s `local-path`). The PVC survives pod restarts and is **not** deleted with the StatefulSet.
- The `postgres-init` ConfigMap script creates one user and database per `databases` entry (currently `user_service` and `keycloak`). It runs **only on first start with an empty volume**.
- The startup probe allows up to 5 minutes for initdb or crash recovery before liveness checks begin.
- **Known workaround:** the pod runs with `appArmorProfile: Unconfined` (`appArmorUnconfined: true` in the values). On the node (Ubuntu 26.04, kernel 7.0), containerd's default AppArmor profile blocks signals between processes in the same container, and that makes Postgres crash-loop. Set it to `false` once the node is fixed.

## Common tasks

### Add a new service

1. In the app repo, make the service build an image to `ghcr.io/m7011e-cs2/<service>`. Add it to the CI tag-bump step as well.
2. Add `values/<service>.yaml`, using `values/user-service.yaml` as a template. Set `image.repository`, an initial `image.tag`, `ingress.path`, and any `env`/`secretEnv`. Don't use blank lines: `yq` strips them on each bump.
3. Copy `argocd/apps/user-service.yaml` to `argocd/apps/<service>.yaml`, then change `metadata.name`, `helm.releaseName` and `valueFiles`.
4. Push to `main`. The root app picks up the new Application automatically.

### Add a new shared component

1. Create a folder with its manifests: `charts/<name>/` for a Helm chart, `infra/<name>/` for plain manifests.
2. Copy an Application in `argocd/apps/` to `argocd/apps/<name>.yaml`, then change `metadata.name`, `path` and the comments:
   - **Stateful** (stores data): copy `postgres.yaml`. `prune: false` and **no** finalizer.
   - **Stateless:** copy `keycloak.yaml`. `prune: true` with the finalizer.
3. Create any secrets it needs by hand, then push to `main`. The root app picks up the new Application automatically.

### Give a service its own database

1. Create a `<service>-db` secret with `password` and `DATABASE_URL` (it must exist before Postgres restarts).
2. Add `{ name: <db_name>, secretName: <service>-db }` under `databases` in `charts/postgres/values.yaml`. Postgres restarts once to pick up the new password env var. This only covers fresh volumes.
3. On the **running** server, create the user and database by hand, because the init script will not run again:

   ```sh
   kubectl -n mappick exec -it postgres-0 -- psql -U postgres
   ```

4. Reference the secret's `DATABASE_URL` in the service's `secretEnv`.

### Remove a service

Delete its file in `argocd/apps/` and push. The root app prunes the Application, and the finalizer deletes its resources. This does not apply to `postgres` and `rabbitmq`: they have no finalizer, so their resources keep running and must be deleted by hand.

## Troubleshooting

```sh
kubectl get applications -n argocd                     # sync / health status
kubectl -n argocd describe application <name>          # sync errors
kubectl -n mappick get pods,ingress,certificate
kubectl -n mappick logs deploy/<service>
kubectl -n mappick describe certificate cs2-tls        # TLS issuance problems
```

- **Pod stuck in `CreateContainerConfigError`:** a referenced Secret or key is missing.
- **`ImagePullBackOff`:** the tag doesn't exist yet, or the GHCR package is private and needs `imagePullSecrets`.
- **Pod never becomes Ready:** the app doesn't answer on `probes.path`, or it tries to write outside `/tmp`.
