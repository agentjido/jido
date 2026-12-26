# External service checks

These checks are opt-in. The normal `mix test`, `mix test.ci`, and
`mix test.all` commands must not select the `:service` tag.

Each active check owns its service or creates one unique bucket. It uses only
the test credentials shown here. It removes the owned resource after the test.

## Bedrock

Run the Bedrock checks alone with the test dependencies installed.

```console
mix deps.get --check-locked
mix test.services test/external/bedrock --warnings-as-errors
```

In GitHub Actions, select **CI**, then **Run workflow** and enable
`run_services`. The **External services** job pulls the Redis and
PostgreSQL images and runs all configured service tests, including Bedrock.

The [Bedrock tests](bedrock/bedrock_test.exs) start a real single-node
cluster on the local BEAM. They use EPMD, a loopback node, a temporary
directory, and a separate key prefix per test. They need no credentials.
The test supervisor stops the cluster before cleanup removes its files.

The suite checks the Store contract, concurrent writes, paged scans,
key and value limits, and lease renewal and replacement. The single-node
configuration uses relaxed durability. It does not test replication or
recovery after a disk failure.

## Redis

Prerequisite:

```console
docker pull redis:7-alpine
```

Run:

```console
mix test.services test/external/redis/redis_test.exs
```

The test starts and removes its own container. It publishes Redis only on a
random localhost port.

## PostgreSQL

Prerequisite:

```console
docker pull postgres:17-alpine
```

Run:

```console
mix test.services test/external/postgres/postgres_test.exs
```

The test starts and removes its own container. It uses the database
`jido_system`, user `postgres`, and password `jido-system-only` on a random
localhost port.

## MinIO

Start one dedicated MinIO service with test-only credentials. Set these values
to that exact service:

```console
export JIDO_SYSTEM_MINIO_URL=http://127.0.0.1:9000
export JIDO_SYSTEM_MINIO_ACCESS_KEY=jido-system-only
export JIDO_SYSTEM_MINIO_SECRET_KEY=jido-system-only-secret
mix test.services test/external/minio/minio_test.exs
```

The test creates a random bucket, removes all objects that it wrote, and
removes the bucket. If the three variables are absent, the MinIO tests are
reported as excluded.

The live AI provider boundary is under `test/external/jido_ai` and uses the
separate `mix test.live` command documented in that directory.
