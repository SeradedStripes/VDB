# VDB

VDB is a Database written entirely in V. It uses a custom V based Query Language (VQL) and is designed to be super lightweight and efficient.

## Status

VDB is in early development.

## What is does

- Relational database support through custom VQL.
- Transaction blocks with snapshot rollback.
- Snapshot and write-ahead log persistence with crash recovery.
- Password-authenticated TCP networking with parallel connections.
- Checkpointing and WAL compaction through maintenance policies.
- Graceful shutdown and structured logging.
- Custom VQL syntax is specified in [VDB/vql/syntax.md](VDB/vql/syntax.md).

## Install

See [docker/VDB/README.md](docker/VDB/README.md) for Docker or nerdctl instructions.
See [VDB/config/README.md](VDB/config/README.md) for local configuration.

## License

VDB is licensed under Apache 2.0.
See [LICENSE.md](LICENSE.md) for details.
