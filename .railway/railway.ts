// Infrastructure of the template's source project (services, databases, bucket, canvas group).
// Variables are deliberately unmanaged: secrets and generators live in Railway, never in source.
// Plan with `railway config plan`; see docs/TEMPLATE.md.
import { bucket, defineRailway, github, group, postgres, project, redis, service, volume } from "railway/iac";

export default defineRailway(() => {
  const Redis = redis("Redis", { region: "us-west2", volume: { allowOnlineResize: true, region: "us-west2", sizeMB: 5000 } });
  Redis.deploy = { multiRegionConfig: { "us-west2": { numReplicas: 1 } }, startCommand: "/bin/sh -c \"rm -rf $RAILWAY_VOLUME_MOUNT_PATH/lost+found/ && exec docker-entrypoint.sh redis-server --requirepass $REDIS_PASSWORD --save 60 1 --dir $RAILWAY_VOLUME_MOUNT_PATH\"" };
  Redis.networking = { privateNetworkEndpoint: "redis" };
  const Postgres = postgres("Postgres", { region: "us-west2", volume: { allowOnlineResize: true, region: "us-west2", sizeMB: 5000 } });
  Postgres.deploy = { multiRegionConfig: { "us-west2": { numReplicas: 1 } } };
  Postgres.networking = { privateNetworkEndpoint: "postgres" };
  const postgresVolume = volume("postgres-volume", { alerts: { usage: { "100": {}, "80": {}, "95": {} } }, allowOnlineResize: true, region: "us-west2", sizeMB: 5000 });
  const redisVolume = volume("redis-volume", { alerts: { usage: { "100": {}, "80": {}, "95": {} } }, allowOnlineResize: true, region: "us-west2", sizeMB: 5000 });
  const backups = bucket("backups", { region: "iad" });
  const zitadel = service("zitadel", {
    source: github("synapsbranch-ux/idp_zitadel_setup", { branch: "feat/railway-template", checkSuites: false, rootDirectory: "/services/zitadel" }),
    build: { buildEnvironment: "V3", builder: "RAILPACK", watchPatterns: ["/services/zitadel/**"] },
    healthcheck: "/debug/ready",
    healthcheckTimeout: 900,
    replicas: { "us-west2": 1 },
    deploy: { limitOverride: { containers: { cpu: 2, memoryBytes: 2000000000 } } },
  });
  const gateway = service("gateway", {
    source: github("synapsbranch-ux/idp_zitadel_setup", { branch: "feat/railway-template", checkSuites: false, rootDirectory: "/services/gateway" }),
    build: { buildEnvironment: "V3", builder: "RAILPACK", watchPatterns: ["/services/gateway/**"] },
    healthcheck: "/healthz",
    healthcheckTimeout: 900,
    replicas: { "us-west2": 1 },
    deploy: { limitOverride: { containers: { cpu: 1, memoryBytes: 500000000 } } },
  });
  const notify = service("notify", {
    source: github("synapsbranch-ux/idp_zitadel_setup", { branch: "feat/railway-template", checkSuites: false, rootDirectory: "/services/notify" }),
    build: { buildEnvironment: "V3", builder: "RAILPACK", watchPatterns: ["/services/notify/**"] },
    healthcheck: "/healthz",
    healthcheckTimeout: 120,
    replicas: { "us-west2": 1 },
    deploy: { limitOverride: { containers: { cpu: 0.5, memoryBytes: 250000000 } } },
  });
  const login = service("login", {
    source: github("synapsbranch-ux/idp_zitadel_setup", { branch: "feat/railway-template", checkSuites: false, rootDirectory: "/services/login" }),
    build: { buildEnvironment: "V3", builder: "RAILPACK", watchPatterns: ["/services/login/**"] },
    healthcheck: "/ui/v2/login/ready",
    healthcheckTimeout: 900,
    replicas: { "us-west2": 1 },
    deploy: { limitOverride: { containers: { cpu: 1, memoryBytes: 1000000000 } } },
  });
  const backup = service("backup", {
    source: github("synapsbranch-ux/idp_zitadel_setup", { branch: "feat/railway-template", checkSuites: false, rootDirectory: "/services/backup" }),
    build: { buildEnvironment: "V3", builder: "RAILPACK", watchPatterns: ["/services/backup/**"] },
    replicas: { "us-west2": 1 },
    deploy: { cronSchedule: "0 */6 * * *", limitOverride: { containers: { cpu: 1, memoryBytes: 1000000000 } }, restartPolicyType: "NEVER" },
  });

  return project("idp-zitadel-staging", {
    variables: { managed: false },
    resources: group("ZITADEL Identity Provider", [gateway, zitadel, login, notify, backup, Postgres, Redis, postgresVolume, redisVolume, backups], {
      icon: "https://avatars.githubusercontent.com/u/70011121?v=4",
    }),
  });
});
